//
//  AgentChatViews.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import SwiftUI

/// A project folder in the list. Clicking anywhere on it opens or closes it, and its context menu starts new chats
/// in it.
struct AgentChatGroupHeader: View {
    let group: AgentChatGroup
    let isExpanded: Bool
    let toggle: () -> Void
    /// Starts a new chat with an agent in the folder.
    let startChat: (AgentChat.Tool, URL) -> Void

    var body: some View {
        Button(action: toggle) {
            label
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            let folder = group.folder.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            ForEach(AgentChat.Tool.allCases, id: \.self) { tool in
                Button("New \(tool.name) Chat Here") {
                    if let folder {
                        startChat(tool, folder)
                    }
                }
                .disabled(folder == nil)
            }
            Divider()
            Button("Show in Finder") {
                if let folder {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                }
            }
            .disabled(folder == nil)
        }
        .accessibilityLabel("\(group.title), \(group.chats.count) chats")
        .accessibilityValue(isExpanded ? "expanded" : "collapsed")
    }

    private var label: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 10)
                .foregroundStyle(.secondary)
            Image(systemName: isExpanded ? "folder.fill" : "folder")
            Text(group.title)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            // When the project was last active, so recent projects stand out while folders are collapsed.
            Text(AgentChatFormatting.shortAge(of: group.lastActive))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
            Text("\(group.chats.count)")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .help(group.folder?.path ?? group.title)
    }
}

struct AgentChatRow: View {
    let chat: AgentChat
    /// The project the row is listed in, or `nil` in the top sections, where the row names the project.
    let groupFolder: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                if let activity = chat.activity {
                    AgentChatActivityDot(activity: activity)
                }
                Text(chat.displayName)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(chat.mark == .hidden ? .secondary : .primary)
                Spacer(minLength: 4)
                if chat.mark == .pinned && groupFolder != nil {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                Text(AgentChatFormatting.shortAge(of: chat.lastActive))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .help(help)
    }

    private var help: String {
        var lines = [chat.displayName]
        if chat.alias != nil {
            lines.append("Original name: \(chat.title)")
        }
        if let activity = chat.activity {
            lines.append(AgentChatActivityDot.description(of: activity, inTerminalHere: chat.terminalID != nil))
        }
        return lines.joined(separator: "\n")
    }

    /// Where the chat ran (in its project, or the project itself in the top sections), and its branch.
    private var subtitle: String? {
        var parts: [String] = []
        if let folder = chat.folder?.standardizedFileURL {
            if let base = groupFolder?.standardizedFileURL.path {
                if folder.path.hasPrefix(base + "/") {
                    parts.append(String(folder.path.dropFirst(base.count + 1)))
                }
            } else {
                parts.append(folder.lastPathComponent)
            }
        }
        if let branch = chat.gitBranch {
            parts.append(branch)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Green while the agent works, orange while it waits for you.
struct AgentChatActivityDot: View {
    let activity: AgentChat.Activity

    var body: some View {
        Circle()
            .fill(activity == .working ? Color.green : Color.orange)
            .frame(width: 7, height: 7)
            .accessibilityLabel(activity == .working ? "Working" : "Waiting for you")
    }

    static func description(of activity: AgentChat.Activity, inTerminalHere: Bool) -> String {
        let state = activity == .working ? "Working now" : "Waiting for you"
        return inTerminalHere ? "\(state), in a terminal here" : state
    }
}

/// The commands for a chat, in its context menu.
struct AgentChatMenuItems: View {
    let chat: AgentChat
    let store: AgentChatStore
    let resume: () -> Void
    let rename: () -> Void

    var body: some View {
        if chat.terminalID != nil {
            Button("Show Terminal", action: resume)
            Button("Close Session") {
                AgentTerminalActions.closeSession(of: chat)
            }
        } else if chat.canResume {
            Button("Resume in Terminal", action: resume)
        }
        Divider()
        AgentChatMarkButtons(chat: chat) { store.setMark($0, for: chat) }
        Divider()
        Button("Rename…", action: rename)
        if chat.alias != nil {
            Button("Use Original Name") {
                store.rename(chat, to: "")
            }
        }
    }
}

/// Pin, Mark as Done and Hide, which each turn into their opposite when the chat has that mark.
struct AgentChatMarkButtons: View {
    let chat: AgentChat
    let setMark: (AgentChat.Mark?) -> Void

    var body: some View {
        button(.pinned, "Pin", "Unpin")
        button(.done, "Mark as Done", "Mark as Not Done")
        button(.hidden, "Hide", "Unhide")
    }

    private func button(_ mark: AgentChat.Mark, _ title: String, _ undoTitle: String) -> some View {
        Button(chat.mark == mark ? undoTitle : title) {
            setMark(chat.mark == mark ? nil : mark)
        }
    }
}

enum AgentChatFormatting {
    /// "5m", "3h", "2d", or a date for anything older than a week.
    static func shortAge(of date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "now"
        case ..<3_600: return "\(Int(seconds / 60))m"
        case ..<86_400: return "\(Int(seconds / 3_600))h"
        case ..<604_800: return "\(Int(seconds / 86_400))d"
        default: return date.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    /// The path from `folder` when the file is in it, and otherwise the whole path, with `~` for the home folder.
    static func path(of url: URL, from folder: URL?) -> String {
        let path = url.standardizedFileURL.path
        if let base = folder?.standardizedFileURL.path, path.hasPrefix(base + "/") {
            return String(path.dropFirst(base.count + 1))
        }
        return (path as NSString).abbreviatingWithTildeInPath
    }
}
