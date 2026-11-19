//
//  AgentChatDetailView.swift
//  CodeEdit
//
//  Created by Claude on 18/11/2026.
//

import SwiftUI

/// The selected chat: its name, what the agent does, the files it changed and its latest messages.
struct AgentChatDetailView: View {
    struct Actions {
        let rename: (String) -> Void
        let setMark: (AgentChat.Mark?) -> Void
        /// Resumes the chat in a terminal, or shows the terminal it runs in.
        let resume: () -> Void
        let openTranscript: () -> Void
        let openFile: (URL) -> Void
    }

    let chat: AgentChat
    @Binding var isRenaming: Bool
    let actions: Actions

    @State private var messages: [AgentChatMessage]?
    @State private var draftName = ""
    @FocusState private var nameFieldIsFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                title
                if let activity = chat.activity {
                    HStack(spacing: 6) {
                        AgentChatActivityDot(activity: activity)
                        Text(AgentChatActivityDot.description(of: activity, inTerminalHere: chat.terminalID != nil))
                    }
                    .font(.system(size: 11, weight: .medium))
                }
                details
                actionButtons
                AgentChatFilesView(chat: chat, openFile: actions.openFile)
                Divider()
                recentMessages
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The latest messages follow the chat while the agent writes to it.
        .task(id: chat.size) {
            let chat = chat
            messages = await Task.detached(priority: .userInitiated) {
                AgentChatTranscript.recentMessages(of: chat)
            }.value
        }
    }

    /// The chat's name, which you can change. The tool's name for it stays as the original.
    @ViewBuilder private var title: some View {
        if isRenaming {
            HStack(spacing: 6) {
                TextField("Name", text: $draftName, prompt: Text(chat.title))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, weight: .semibold))
                    .focused($nameFieldIsFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { isRenaming = false }
                Button("Rename", action: commitRename)
                Button("Cancel") {
                    isRenaming = false
                }
            }
            .controlSize(.small)
            .onAppear {
                draftName = chat.displayName
                nameFieldIsFocused = true
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if chat.mark == .pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .help("Pinned")
                }
                Text(chat.displayName)
                    .font(.system(size: 14, weight: .semibold))
                    .textSelection(.enabled)
                Button {
                    isRenaming = true
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .help("Rename this chat")
            }
        }
        if let alias = chat.alias, alias != chat.title {
            HStack(spacing: 6) {
                Text("Original name: \(chat.title)")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Button("Use Original Name") {
                    actions.rename("")
                    isRenaming = false
                }
                .buttonStyle(.link)
            }
            .font(.system(size: 11))
        }
    }

    private func commitRename() {
        actions.rename(draftName)
        isRenaming = false
    }

    private var details: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            if let folder = chat.folder {
                detailRow("Folder", (folder.path as NSString).abbreviatingWithTildeInPath)
            }
            if let branch = chat.gitBranch {
                detailRow("Branch", branch)
            }
            if let started = chat.started {
                detailRow("Started", started.formatted(date: .abbreviated, time: .shortened))
            }
            detailRow("Last active", chat.lastActive.formatted(date: .abbreviated, time: .shortened))
            detailRow("Size", ByteCountFormatter.string(fromByteCount: Int64(chat.size), countStyle: .file))
            detailRow("Session", chat.sessionID)
            if let mark = chat.mark, mark != .pinned {
                detailRow("Marked", mark == .done ? "Done" : "Hidden")
            }
        }
        .font(.system(size: 11))
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            if chat.terminalID != nil {
                Button("Show Terminal", action: actions.resume)
                    .help("This chat runs in a terminal here.")
                Button("Close Session") {
                    AgentTerminalActions.closeSession(of: chat)
                }
                .help("Close the terminal the chat runs in. The chat is saved, so you can resume it later.")
            } else {
                Button("Resume in Terminal", action: actions.resume)
                    .disabled(!chat.canResume)
                    .help(chat.canResume ? chat.resumeCommand : "Sessions the tool ran on its own can't be resumed.")
            }
            Button("Open Transcript", action: actions.openTranscript)
            Menu {
                AgentChatMarkButtons(chat: chat, setMark: actions.setMark)
                Divider()
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([chat.fileURL])
                }
                Button("Copy Session ID") {
                    copy(chat.sessionID)
                }
                if chat.canResume {
                    Button("Copy Resume Command") {
                        copy(chat.resumeCommand)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Pin, mark as done, hide, and more")
        }
        .controlSize(.small)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @ViewBuilder private var recentMessages: some View {
        Text("Latest Messages")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
        if let messages {
            if messages.isEmpty {
                Text("No messages found near the end of this chat.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            ForEach(messages) { message in
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.role == .user ? "You" : chat.tool.assistantName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(message.role == .user ? Color.accentColor : .secondary)
                    Text(message.text)
                        .font(.system(size: 11))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            ProgressView()
                .controlSize(.small)
        }
    }
}

/// The files the agent changed in the chat. They're read when the chat is shown, and then only what the agent adds.
struct AgentChatFilesView: View {
    let chat: AgentChat
    let openFile: (URL) -> Void

    @State private var changes: [AgentChatFileChange]?
    /// Where reading the chat's file for `changes` goes on.
    @State private var readUpTo: UInt64 = 0
    /// The size of the chat's file when it was last read.
    @State private var readSize = 0
    @State private var showsAll = false

    /// Files listed before "Show All".
    private static let shownFiles = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("Files Changed")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                if let changes, !changes.isEmpty {
                    Text("\(changes.count)")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }
            if let changes {
                if changes.isEmpty {
                    Text("The agent didn't change any files in this chat.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                ForEach(showsAll ? changes : Array(changes.prefix(Self.shownFiles))) { change in
                    row(change)
                }
                if !showsAll && changes.count > Self.shownFiles {
                    Button("Show All \(changes.count)") {
                        showsAll = true
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .task(id: chat.size) {
            await load()
        }
    }

    private func row(_ change: AgentChatFileChange) -> some View {
        HStack(spacing: 6) {
            Image(systemName: change.wasDeleted ? "trash" : "doc.text")
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Button {
                openFile(change.url)
            } label: {
                Text(AgentChatFormatting.path(of: change.url, from: chat.folder))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(.link)
            .disabled(change.wasDeleted)
            .help(change.wasDeleted ? "The agent deleted this file." : change.url.path)
            if change.count > 1 {
                Text("×\(change.count)")
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .help("Changed \(change.count) times")
            }
            Spacer(minLength: 4)
            Button {
                DiskChangesWindow.showChangesSinceCommit(of: change.url)
            } label: {
                Image(systemName: "plusminus")
            }
            .buttonStyle(.borderless)
            .help("Show what changed in this file since the last commit")
        }
        .font(.system(size: 11))
        .contextMenu {
            Button("Open") { openFile(change.url) }
                .disabled(change.wasDeleted)
            Button("Show Changes Since Last Commit") {
                DiskChangesWindow.showChangesSinceCommit(of: change.url)
            }
            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([change.url])
            }
            .disabled(change.wasDeleted)
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(change.url.path, forType: .string)
            }
        }
    }

    /// Reads the chat's file for changes: all of it the first time, and then only what was added.
    private func load() async {
        let chat = chat
        let isUpdate = changes != nil && chat.size > readSize
        guard changes == nil || isUpdate else { return }
        let offset: UInt64? = isUpdate ? readUpTo : nil
        let task = Task.detached(priority: .utility) {
            AgentChatFiles.changes(in: chat, from: offset)
        }
        let found = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled else { return }
        changes = isUpdate ? AgentChatFiles.merge(changes ?? [], found.changes) : found.changes
        readUpTo = found.readUpTo
        readSize = chat.size
    }
}
