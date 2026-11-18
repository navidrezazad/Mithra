//
//  AgentChatsBars.swift
//  CodeEdit
//
//  Created by Claude on 18/11/2026.
//

import SwiftUI

/// The Agents tab's toolbar: which agent's chats, from which folders, the filter, and looking for new chats.
struct AgentChatsToolbar: View {
    @Binding var toolName: String
    @Binding var includesOtherFolders: Bool
    @Binding var filterText: String
    /// While the list has only one folder's chats, the folder choice doesn't apply.
    let isFolderFiltered: Bool
    @ObservedObject var store: AgentChatStore
    let count: (AgentChat.Tool) -> Int

    var body: some View {
        PaneToolbarSection {
            Picker("Agent", selection: $toolName) {
                ForEach(AgentChat.Tool.allCases, id: \.self) { tool in
                    Text("\(tool.name)  \(count(tool))")
                        .tag(tool.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Picker("Folders", selection: $includesOtherFolders) {
                Text("This Workspace").tag(false)
                Text("All Folders").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(isFolderFiltered)
        }
        Spacer()
        PaneToolbarSection {
            UtilityAreaFilterTextField(title: "Filter", text: $filterText)
                .frame(maxWidth: 175)
            Button {
                store.refresh()
            } label: {
                if store.isScanning {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .help("Look for new chats")
        }
    }
}

/// Shown while the list has only the chats of a folder (Show Agent Chats in the project navigator).
struct AgentChatsFolderBar: View {
    let folder: URL
    let clear: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                Text("Chats in \(folder.lastPathComponent)")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button(action: clear) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Show the chats of every folder")
            }
            .font(.system(size: 11))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .help(folder.path)
            Divider()
        }
    }
}

/// Opening a chat's transcript, and the files it changed.
@MainActor
enum AgentChatOpening {
    /// Opens the chat as a Markdown note in a tab.
    static func openTranscript(of chat: AgentChat, in workspace: WorkspaceDocument) {
        Task {
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try AgentChatTranscript.writeMarkdown(for: chat)
                }.value
                workspace.editorManager?.openTab(item: CEWorkspaceFile(url: url))
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    /// Opens a file in the workspace when it's in it, and otherwise the way CodeEdit opens any file.
    static func open(_ url: URL, in workspace: WorkspaceDocument) {
        if let root = workspace.fileURL, AgentChatGrouping.isInside(url, root),
           let file = workspace.workspaceFileManager?.getFile(url.path, createIfNotFound: true) {
            workspace.editorManager?.openTab(item: file)
        } else {
            CodeEditDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        }
    }
}
