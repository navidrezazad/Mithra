//
//  AgentChat.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

/// A conversation with a coding agent, read from the agent's own files: Claude Code keeps them in
/// `~/.claude/projects`, Codex in `~/.codex/sessions`, and Antigravity (`agy`) in `~/.gemini/antigravity-cli`.
struct AgentChat: Identifiable, Hashable, Sendable {
    enum Tool: String, CaseIterable, Sendable {
        case claude
        case codex
        case agy

        var name: String {
            switch self {
            case .claude: return "Claude Code"
            case .codex: return "Codex"
            case .agy: return "Antigravity"
            }
        }

        var assistantName: String {
            switch self {
            case .claude: return "Claude"
            case .codex: return "Codex"
            case .agy: return "Antigravity"
            }
        }

        /// The command that starts a new chat.
        var command: String {
            rawValue
        }
    }

    enum Kind: Sendable {
        /// A chat you started.
        case chat
        /// A thread an agent started (Codex).
        case agentThread
        /// A session the tool ran on its own, such as Codex's guardian reviews or a Claude Code or Antigravity
        /// subagent.
        case automatic
    }

    /// How you sorted the chat in the Agents tab. Kept with your names for chats, not in the tools' files.
    enum Mark: String, CaseIterable, Sendable {
        /// Listed at the top, above the projects.
        case pinned
        /// Folded away in its project, like archived chats.
        case done
        /// Left out of the list unless hidden chats are shown.
        case hidden
    }

    /// Whether the agent was in the middle of its turn when the chat's file was last written.
    enum TurnState: Sendable {
        case inProgress
        case finished
    }

    /// What the chat is doing now (see ``AgentChatActivity``).
    enum Activity: Sendable {
        /// The agent is working on its turn.
        case working
        /// The agent finished its turn, or asked for something, and waits for you.
        case waitingForYou
    }

    /// The file's path (an Antigravity conversation's database): unique even for subagent files that share their
    /// parent's session ID.
    var id: String { fileURL.path }
    let tool: Tool
    let sessionID: String
    let kind: Kind
    let title: String
    /// The folder the chat ran in.
    let folder: URL?
    let gitBranch: String?
    let started: Date?
    let lastActive: Date
    let fileURL: URL
    let size: Int
    let isArchived: Bool
    /// Your name for the chat, if you renamed it in the Agents tab (see ``AgentChatStore/rename(_:to:)``).
    var alias: String?
    var mark: Mark?
    /// Read from the end of the file, for chats written to in the last few hours.
    var turnState: TurnState?
    var activity: Activity?
    /// The terminal the chat runs in, when it was started or resumed from CodeEdit and is still running.
    var terminalID: UUID?

    /// The name shown: yours if you renamed the chat, otherwise the one the tool gave it (``title``).
    var displayName: String {
        alias ?? title
    }

    /// What your name for the chat is saved under: its session, or its file for a session a tool ran on its own
    /// (a Claude Code subagent shares its parent's session).
    var aliasKey: String {
        kind == .automatic ? "\(tool.rawValue):\(fileURL.lastPathComponent)" : "\(tool.rawValue):\(sessionID)"
    }

    /// The command that continues the chat, run in a terminal opened in its folder.
    var resumeCommand: String {
        switch tool {
        case .claude: return "claude --resume \(sessionID)"
        case .codex: return "codex resume \(sessionID)"
        case .agy: return "agy --conversation \(sessionID)"
        }
    }

    var canResume: Bool {
        kind != .automatic
    }
}

/// One project's chats, split so that the chats you started come first and the rest fold away.
struct AgentChatGroup: Identifiable {
    let id: String
    let title: String
    let folder: URL?
    var chats: [AgentChat] = []
    var agentThreads: [AgentChat] = []
    var automatic: [AgentChat] = []
    var archived: [AgentChat] = []
    /// Chats you marked as done.
    var done: [AgentChat] = []
    /// Chats you hid, when hidden chats are shown.
    var hidden: [AgentChat] = []
    var lastActive: Date = .distantPast
}

/// What the Agents tab lists for one tool.
struct AgentChatListing {
    /// Chats an agent is working in, or that wait for you.
    var running: [AgentChat] = []
    var pinned: [AgentChat] = []
    var groups: [AgentChatGroup] = []
    /// Hidden chats in the scope, which are listed only when hidden chats are shown.
    var hiddenCount = 0

    var isEmpty: Bool {
        running.isEmpty && pinned.isEmpty && groups.isEmpty
    }
}

enum AgentChatGrouping {
    struct Placement: Equatable {
        let key: String
        let title: String
        let folder: URL?
        let isInWorkspace: Bool
    }

    /// Which chats are listed.
    struct Scope {
        let tool: AgentChat.Tool
        let workspaceRoot: URL?
        /// Whether chats that ran outside the workspace are listed too.
        let includingOutside: Bool
        var filter: String = ""
        /// Only chats that ran in this folder or in a folder inside it.
        var folder: URL?
        var showsHidden = false
    }

    /// The chats in the scope: running chats first, then pinned ones, then the rest grouped by project.
    static func listing(of chats: [AgentChat], in scope: Scope) -> AgentChatListing {
        var listing = AgentChatListing()
        var rest: [AgentChat] = []
        let rootPath = scope.workspaceRoot?.standardizedFileURL.path
        for chat in chats where isInScope(chat, scope, rootPath: rootPath) {
            if chat.mark == .hidden && !scope.showsHidden {
                listing.hiddenCount += 1
            } else if chat.activity != nil && chat.kind != .automatic && !chat.isArchived {
                listing.running.append(chat)
            } else if chat.mark == .pinned {
                listing.pinned.append(chat)
            } else {
                rest.append(chat)
            }
        }
        listing.running.sort(by: newestFirst)
        listing.pinned.sort(by: newestFirst)
        listing.groups = grouped(rest, rootPath: rootPath)
        return listing
    }

    /// One tool's chats grouped by project: the top-level folder of the workspace they ran in, or their own folder
    /// when they ran outside it. The most recently active projects come first, and in each the most recent chats.
    static func groups(
        of chats: [AgentChat],
        tool: AgentChat.Tool,
        workspaceRoot: URL?,
        includingOutside: Bool,
        filter: String
    ) -> [AgentChatGroup] {
        let scope = Scope(tool: tool, workspaceRoot: workspaceRoot, includingOutside: includingOutside, filter: filter)
        let rootPath = workspaceRoot?.standardizedFileURL.path
        return grouped(chats.filter { isInScope($0, scope, rootPath: rootPath) }, rootPath: rootPath)
    }

    private static func grouped(_ chats: [AgentChat], rootPath: String?) -> [AgentChatGroup] {
        var groups: [String: AgentChatGroup] = [:]
        for chat in chats {
            let placement = place(chat, rootPath: rootPath)
            var group = groups[placement.key]
                ?? AgentChatGroup(id: placement.key, title: placement.title, folder: placement.folder)
            if chat.mark == .hidden {
                group.hidden.append(chat)
            } else if chat.isArchived {
                group.archived.append(chat)
            } else if chat.mark == .done {
                group.done.append(chat)
            } else {
                switch chat.kind {
                case .chat: group.chats.append(chat)
                case .agentThread: group.agentThreads.append(chat)
                case .automatic: group.automatic.append(chat)
                }
            }
            group.lastActive = max(group.lastActive, chat.lastActive)
            groups[placement.key] = group
        }

        return groups.values.map { group in
            var group = group
            for keyPath in [\AgentChatGroup.chats, \.agentThreads, \.automatic, \.archived, \.done, \.hidden] {
                group[keyPath: keyPath].sort(by: newestFirst)
            }
            return group
        }
        .sorted { $0.lastActive > $1.lastActive }
    }

    private static let newestFirst: (AgentChat, AgentChat) -> Bool = { $0.lastActive > $1.lastActive }

    /// Chats you started in the scope, the number shown next to each tool.
    static func chatCount(
        of chats: [AgentChat],
        tool: AgentChat.Tool,
        workspaceRoot: URL?,
        includingOutside: Bool,
        folder: URL? = nil
    ) -> Int {
        let scope = Scope(tool: tool, workspaceRoot: workspaceRoot, includingOutside: includingOutside, folder: folder)
        let rootPath = workspaceRoot?.standardizedFileURL.path
        return chats.filter { chat in
            chat.kind == .chat && !chat.isArchived && chat.mark != .hidden && isInScope(chat, scope, rootPath: rootPath)
        }.count
    }

    private static func isInScope(_ chat: AgentChat, _ scope: Scope, rootPath: String?) -> Bool {
        guard chat.tool == scope.tool, matches(chat, scope.filter.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            return false
        }
        if let folder = scope.folder {
            return isInside(chat.folder, folder)
        }
        return scope.includingOutside || place(chat, rootPath: rootPath).isInWorkspace
    }

    /// Whether `url` is `folder` or inside it.
    static func isInside(_ url: URL?, _ folder: URL) -> Bool {
        guard let path = url?.standardizedFileURL.path else { return false }
        let folderPath = folder.standardizedFileURL.path
        return path == folderPath || path.hasPrefix(folderPath.hasSuffix("/") ? folderPath : folderPath + "/")
    }

    static func place(_ chat: AgentChat, rootPath: String?) -> Placement {
        guard let folder = chat.folder?.standardizedFileURL else {
            return Placement(key: "", title: "Unknown Folder", folder: nil, isInWorkspace: false)
        }
        let path = folder.path
        if let rootPath {
            if path == rootPath {
                let name = URL(fileURLWithPath: rootPath).lastPathComponent
                return Placement(key: path, title: "\(name) (top level)", folder: folder, isInWorkspace: true)
            }
            if path.hasPrefix(rootPath + "/"),
               let project = path.dropFirst(rootPath.count + 1).split(separator: "/").first {
                let projectPath = rootPath + "/" + project
                return Placement(
                    key: projectPath,
                    title: String(project),
                    folder: URL(fileURLWithPath: projectPath, isDirectory: true),
                    isInWorkspace: true
                )
            }
        }
        let title = (path as NSString).abbreviatingWithTildeInPath
        return Placement(key: path, title: title, folder: folder, isInWorkspace: false)
    }

    private static func matches(_ chat: AgentChat, _ query: String) -> Bool {
        query.isEmpty
            || chat.displayName.localizedCaseInsensitiveContains(query)
            || chat.title.localizedCaseInsensitiveContains(query)
            || (chat.folder?.path.localizedCaseInsensitiveContains(query) ?? false)
            || (chat.gitBranch?.localizedCaseInsensitiveContains(query) ?? false)
    }
}
