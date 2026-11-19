//
//  UtilityAreaAgentsView.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import SwiftUI

/// The Agents tab: Claude Code and Codex chats, with the ones agents work in (or that wait for you) and the ones you
/// pinned at the top, then the rest grouped by project, where sessions the tools ran on their own fold away.
struct UtilityAreaAgentsView: View {
    @EnvironmentObject private var workspace: WorkspaceDocument
    @EnvironmentObject private var utilityAreaViewModel: UtilityAreaViewModel
    @ObservedObject private var store: AgentChatStore

    @AppStorage("agentChatsTool")
    private var toolName = AgentChat.Tool.claude.rawValue
    @AppStorage("agentChatsIncludeOtherFolders")
    private var includesOtherFolders = false
    @AppStorage("agentChatsShowHidden")
    private var showsHidden = false

    @State private var filterText = ""
    @State private var selectedID: AgentChat.ID?
    @State private var fullyShownGroups: Set<String> = []
    /// The chat whose name is being edited.
    @State private var renamingID: AgentChat.ID?

    /// Chats shown in a group before "Show More".
    private static let shownChats = 8
    /// Automatic sessions listed in a group (the newest).
    private static let shownAutomaticSessions = 200

    private var tool: AgentChat.Tool {
        AgentChat.Tool(rawValue: toolName) ?? .claude
    }

    private var scope: AgentChatGrouping.Scope {
        AgentChatGrouping.Scope(
            tool: tool,
            workspaceRoot: workspace.fileURL,
            includingOutside: includesOtherFolders,
            filter: filterText,
            folder: utilityAreaViewModel.agentChatsFolder,
            showsHidden: showsHidden
        )
    }

    /// `store` is the shared one unless a test passes its own.
    @MainActor
    init(store: AgentChatStore? = nil, selection: AgentChat.ID? = nil) {
        _store = ObservedObject(wrappedValue: store ?? .shared)
        _selectedID = State(initialValue: selection)
    }

    var body: some View {
        UtilityAreaTabView(model: utilityAreaViewModel.tabViewModel) { _ in
            HSplitView {
                VStack(spacing: 0) {
                    if let folder = utilityAreaViewModel.agentChatsFolder {
                        AgentChatsFolderBar(folder: folder) {
                            utilityAreaViewModel.agentChatsFolder = nil
                        }
                    }
                    chatList
                }
                .frame(minWidth: 220, idealWidth: 340, maxWidth: 640, maxHeight: .infinity)
                detail
                    .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
            }
            .paneToolbar {
                AgentChatsToolbar(
                    toolName: $toolName,
                    includesOtherFolders: $includesOtherFolders,
                    filterText: $filterText,
                    isFolderFiltered: utilityAreaViewModel.agentChatsFolder != nil,
                    store: store,
                    count: count(of:)
                )
            }
        }
        .onAppear {
            store.refreshIfStale()
        }
        .task {
            await followAgents()
        }
        .onReceive(TerminalActivityMonitor.shared.$needsAttention.dropFirst()) { _ in
            store.updateActivity()
        }
    }

    /// While the tab is on screen, the files are scanned again every few seconds, so the list shows new chats and
    /// what the agents do. Unchanged files aren't read again.
    private func followAgents() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(AgentChatStore.liveInterval))
            if !Task.isCancelled, NSApp.isActive, !utilityAreaViewModel.isCollapsed {
                store.refresh(quietly: true)
            }
        }
    }

    // MARK: - List

    @ViewBuilder private var chatList: some View {
        let listing = AgentChatGrouping.listing(of: store.chats, in: scope)
        if listing.isEmpty && listing.hiddenCount == 0 {
            CEContentUnavailableView(
                store.isScanning || store.lastScan == nil ? "Looking for Chats…" : "No \(tool.name) Chats",
                description: store.isScanning || store.lastScan == nil ? nil : emptyDescription,
                systemImage: "bubble.left.and.bubble.right"
            )
        } else {
            List(selection: $selectedID) {
                if !listing.running.isEmpty {
                    Section("Active") {
                        ForEach(listing.running) { chat in
                            row(chat, groupFolder: nil)
                        }
                    }
                }
                if !listing.pinned.isEmpty {
                    Section("Pinned") {
                        ForEach(listing.pinned) { chat in
                            row(chat, groupFolder: nil)
                        }
                    }
                }
                ForEach(listing.groups) { group in
                    Section {
                        if isExpanded(group) {
                            rows(of: group)
                        }
                    } header: {
                        AgentChatGroupHeader(group: group, isExpanded: isExpanded(group)) {
                            toggle(group)
                        } startChat: { tool, folder in
                            AgentTerminalActions.startChat(with: tool, in: folder, workspace: workspace)
                        }
                    }
                }
                if listing.hiddenCount > 0 || showsHidden {
                    Button(showsHidden ? "Leave Out Hidden Chats" : hiddenChatsLabel(listing.hiddenCount)) {
                        showsHidden.toggle()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }
            }
            .listStyle(.sidebar)
            // Return renames the selected chat, as in Finder.
            .onKeyPress(.return) {
                guard let selectedID, renamingID == nil else { return .ignored }
                renamingID = selectedID
                return .handled
            }
            .onChange(of: selectedID) { _, newSelection in
                if renamingID != newSelection {
                    renamingID = nil
                }
            }
        }
    }

    private func hiddenChatsLabel(_ count: Int) -> String {
        "Show \(count) Hidden Chat\(count == 1 ? "" : "s")"
    }

    @ViewBuilder
    private func rows(of group: AgentChatGroup) -> some View {
        let showsAll = fullyShownGroups.contains(group.id)
        ForEach(showsAll ? group.chats : Array(group.chats.prefix(Self.shownChats))) { chat in
            row(chat, groupFolder: group.folder)
        }
        if !showsAll && group.chats.count > Self.shownChats {
            Button("Show \(group.chats.count - Self.shownChats) More") {
                fullyShownGroups.insert(group.id)
            }
            .buttonStyle(.link)
            .font(.system(size: 11))
        }
        foldedRows(
            group.agentThreads,
            group: group,
            label: ("thread started by agents", "threads started by agents"),
            systemImage: "arrow.triangle.branch"
        )
        foldedRows(
            Array(group.automatic.prefix(Self.shownAutomaticSessions)),
            count: group.automatic.count,
            group: group,
            label: tool == .codex
                ? ("automatic review or subagent", "automatic reviews and subagents")
                : ("subagent session", "subagent sessions"),
            systemImage: "gearshape.2"
        )
        foldedRows(group.done, group: group, label: ("done chat", "done chats"), systemImage: "checkmark.circle")
        foldedRows(group.archived, group: group, label: ("archived chat", "archived chats"), systemImage: "archivebox")
        foldedRows(group.hidden, group: group, label: ("hidden chat", "hidden chats"), systemImage: "eye.slash")
    }

    @ViewBuilder
    private func foldedRows(
        _ chats: [AgentChat],
        count: Int? = nil,
        group: AgentChatGroup,
        label: (singular: String, plural: String),
        systemImage: String
    ) -> some View {
        if !chats.isEmpty {
            let total = count ?? chats.count
            DisclosureGroup {
                ForEach(chats) { chat in
                    row(chat, groupFolder: group.folder)
                }
            } label: {
                Label("\(total) \(total == 1 ? label.singular : label.plural)", systemImage: systemImage)
                    .foregroundStyle(.secondary)
                    .font(.system(size: 11))
            }
        }
    }

    /// A chat in the list. `groupFolder` is its project's folder; rows in the top sections show the project.
    private func row(_ chat: AgentChat, groupFolder: URL?) -> some View {
        AgentChatRow(chat: chat, groupFolder: groupFolder)
            .tag(chat.id)
            .contextMenu {
                AgentChatMenuItems(chat: chat, store: store) {
                    AgentTerminalActions.resume(chat, workspace: workspace)
                } rename: {
                    selectedID = chat.id
                    renamingID = chat.id
                }
            }
    }

    // MARK: - Detail

    @ViewBuilder private var detail: some View {
        if let chat = store.chats.first(where: { $0.id == selectedID }) {
            AgentChatDetailView(
                chat: chat,
                isRenaming: Binding(
                    get: { renamingID == chat.id },
                    set: { renamingID = $0 ? chat.id : nil }
                ),
                actions: AgentChatDetailView.Actions(
                    rename: { store.rename(chat, to: $0) },
                    setMark: { store.setMark($0, for: chat) },
                    resume: { AgentTerminalActions.resume(chat, workspace: workspace) },
                    openTranscript: { AgentChatOpening.openTranscript(of: chat, in: workspace) },
                    openFile: { AgentChatOpening.open($0, in: workspace) }
                )
            )
            .id(chat.id)
        } else {
            CEContentUnavailableView(
                "No Chat Selected",
                description: "Select a chat to see its latest messages and the files it changed, resume it in a "
                    + "terminal, or read it.",
                systemImage: "bubble.left.and.bubble.right"
            )
        }
    }
}

// MARK: - Folders and counts

extension UtilityAreaAgentsView {
    /// Folders start collapsed. While filtering, every folder with a match is open, so the matches show.
    private func isExpanded(_ group: AgentChatGroup) -> Bool {
        !filterText.isEmpty || store.expandedGroupIDs.contains(group.id)
    }

    private func toggle(_ group: AgentChatGroup) {
        if store.expandedGroupIDs.contains(group.id) {
            store.expandedGroupIDs.remove(group.id)
        } else {
            store.expandedGroupIDs.insert(group.id)
        }
    }

    private func count(of tool: AgentChat.Tool) -> Int {
        AgentChatGrouping.chatCount(
            of: store.chats,
            tool: tool,
            workspaceRoot: workspace.fileURL,
            includingOutside: includesOtherFolders,
            folder: utilityAreaViewModel.agentChatsFolder
        )
    }

    private var emptyDescription: String {
        if !filterText.isEmpty {
            return "No chats match “\(filterText)”."
        }
        if let folder = utilityAreaViewModel.agentChatsFolder {
            return "No \(tool.name) chats ran in \(folder.lastPathComponent)."
        }
        return includesOtherFolders
            ? "Chats you have with \(tool.name) appear here."
            : "No \(tool.name) chats ran in this workspace. Choose All Folders to see the others."
    }
}
