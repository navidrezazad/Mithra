//
//  AgentChatScanner.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

/// Lists the chats in Claude Code's, Codex's and Antigravity's files.
///
/// Transcripts can be hundreds of megabytes, so only the start of each file is read (Codex's and Antigravity's titles
/// come from their own indexes), and files that haven't changed since the last scan aren't read again.
actor AgentChatScanner {
    struct Roots: Sendable {
        /// `~/.claude/projects`
        var claudeProjects: URL
        /// `~/.codex`
        var codex: URL
        /// `~/.gemini/antigravity-cli`
        var agy: URL

        static var standard: Roots {
            let home = FileManager.default.homeDirectoryForCurrentUser
            return Roots(
                claudeProjects: home.appending(path: ".claude/projects", directoryHint: .isDirectory),
                codex: home.appending(path: ".codex", directoryHint: .isDirectory),
                agy: home.appending(path: ".gemini/antigravity-cli", directoryHint: .isDirectory)
            )
        }
    }

    /// What's read from a file. A Codex chat's title comes from Codex's index when it has one.
    struct Details: Sendable {
        let sessionID: String
        let kind: AgentChat.Kind
        let title: String?
        let folder: URL?
        let gitBranch: String?
        let started: Date?
    }

    private struct Stamp: Equatable {
        let modified: Int
        let size: Int

        init?(of url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            modified = Int(info.st_mtimespec.tv_sec)
            size = Int(info.st_size)
        }

        /// A SQLite database's, with its write-ahead log: what's written goes to the log first.
        init?(ofDatabase url: URL) {
            guard let database = Stamp(of: url) else { return nil }
            let log = Stamp(of: URL(fileURLWithPath: url.path + "-wal"))
            modified = max(database.modified, log?.modified ?? 0)
            size = database.size + (log?.size ?? 0)
        }
    }

    private struct CacheEntry {
        let stamp: Stamp
        let details: Details
        let turnState: AgentChat.TurnState?
    }

    /// At most this much of the start of a file is read looking for the first prompt.
    static let headLength = 512 * 1024

    private let roots: Roots
    private var cache: [String: CacheEntry] = [:]
    /// Codex's names for its threads, read again when its index changes.
    private var codexNames: (stamp: Stamp?, names: [String: String])?
    /// Antigravity's index, read again when it changes.
    private var agySummaries: (stamp: Stamp?, summaries: [String: AgyConversation.Summary])?

    init(roots: Roots = .standard) {
        self.roots = roots
    }

    func scan() -> [AgentChat] {
        var seen = Set<String>()
        let chats = claudeChats(seen: &seen) + codexChats(seen: &seen) + agyChats(seen: &seen)
        cache = cache.filter { seen.contains($0.key) }
        return chats
    }

    // MARK: - Claude Code

    private func claudeChats(seen: inout Set<String>) -> [AgentChat] {
        let fileManager = FileManager.default
        func contents(of folder: URL) -> [URL] {
            (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        }
        let projects = contents(of: roots.claudeProjects)
        var chats: [AgentChat] = []
        for project in projects {
            for item in contents(of: project) {
                if item.pathExtension == "jsonl" {
                    chats += [chat(at: item, tool: .claude, seen: &seen)].compactMap { $0 }
                } else {
                    // A session's subagents: <session>/subagents/*.jsonl
                    let subagents = item.appending(path: "subagents", directoryHint: .isDirectory)
                    for file in contents(of: subagents) where file.pathExtension == "jsonl" {
                        chats += [chat(at: file, tool: .claude, kind: .automatic, seen: &seen)].compactMap { $0 }
                    }
                }
            }
        }
        return chats
    }

    /// The chat's summary or first real prompt, and the folder and branch it ran in. `nil` for an empty session:
    /// one that was opened and closed without a message.
    static func claudeDetails(of url: URL, size: Int) -> Details? {
        var sessionID: String?
        var summary: String?
        var prompt: String?
        var lastPrompt: String?
        var command: String?
        var folder: URL?
        var branch: String?
        var started: Date?
        var hasMessages = false
        JSONLines.forEachLine(in: url, limit: headLength) { line in
            guard let object = JSONLines.object(line) else { return true }
            let type = object["type"] as? String
            sessionID = sessionID ?? object["sessionId"] as? String
            // Newer versions record the folder on system lines too, before the first message.
            if folder == nil, let cwd = object["cwd"] as? String {
                folder = URL(fileURLWithPath: cwd, isDirectory: true)
            }
            if branch == nil, let gitBranch = object["gitBranch"] as? String, !gitBranch.isEmpty {
                branch = gitBranch
            }
            switch type {
            case "summary":
                summary = summary ?? (object["summary"] as? String).map(AgentChatTranscript.title(from:))
            case "last-prompt":
                lastPrompt = lastPrompt ?? (object["lastPrompt"] as? String).map(AgentChatTranscript.title(from:))
            case "user", "assistant":
                hasMessages = true
                started = started ?? AgentChatDates.date(object["timestamp"])
                if prompt == nil, let message = AgentChatTranscript.message(fromClaude: object), message.role == .user {
                    prompt = AgentChatTranscript.title(from: message.text)
                }
                command = command ?? AgentChatTranscript.commandName(fromClaude: object)
            default:
                break
            }
            return folder == nil || prompt == nil
        }
        guard hasMessages || size > headLength else { return nil }
        return Details(
            sessionID: sessionID ?? url.deletingPathExtension().lastPathComponent,
            kind: .chat,
            title: summary ?? prompt ?? lastPrompt ?? command,
            folder: folder,
            gitBranch: branch,
            started: started
        )
    }

    // MARK: - Codex

    private func codexChats(seen: inout Set<String>) -> [AgentChat] {
        let names = currentCodexNames()
        var chats: [AgentChat] = []
        for (folder, isArchived) in [("sessions", false), ("archived_sessions", true)] {
            let directory = roots.codex.appending(path: folder, directoryHint: .isDirectory)
            guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
                continue
            }
            for case let url as URL in enumerator where url.pathExtension == "jsonl" {
                if let chat = chat(at: url, tool: .codex, isArchived: isArchived, names: names, seen: &seen) {
                    chats.append(chat)
                }
            }
        }
        return chats
    }

    private func currentCodexNames() -> [String: String] {
        let url = roots.codex.appending(path: "session_index.jsonl")
        let stamp = Stamp(of: url)
        if let codexNames, codexNames.stamp == stamp {
            return codexNames.names
        }
        let names = Self.codexThreadNames(in: url)
        codexNames = (stamp, names)
        return names
    }

    /// Codex's names for its threads. The index only grows, so a thread's last entry is its current name.
    static func codexThreadNames(in url: URL) -> [String: String] {
        var names: [String: String] = [:]
        JSONLines.forEachLine(in: url, limit: 64 * 1024 * 1024) { line in
            if let object = JSONLines.object(line), let id = object["id"] as? String,
               let name = (object["thread_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                names[id] = name
            }
            return true
        }
        return names
    }

    /// The session's ID, kind and folder from its first line, and its first prompt when Codex has no name for it.
    static func codexDetails(of url: URL, names: [String: String]) -> Details? {
        var meta: [String: Any]?
        var prompt: String?
        var needsPrompt = false
        JSONLines.forEachLine(in: url, limit: headLength) { line in
            guard let object = JSONLines.object(line) else { return meta == nil }
            if meta == nil {
                guard object["type"] as? String == "session_meta",
                      let payload = object["payload"] as? [String: Any] else {
                    return false
                }
                meta = payload
                let id = payload["id"] as? String ?? ""
                needsPrompt = names[id] == nil && codexKind(of: payload) != .automatic
                return needsPrompt
            }
            if let message = AgentChatTranscript.message(fromCodex: object), message.role == .user {
                prompt = AgentChatTranscript.title(from: message.text)
                return false
            }
            return true
        }
        guard let meta else { return nil }
        let fileID = url.deletingPathExtension().lastPathComponent.suffix(36)
        return Details(
            sessionID: meta["id"] as? String ?? meta["session_id"] as? String ?? String(fileID),
            kind: codexKind(of: meta),
            title: prompt,
            folder: (meta["cwd"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true) },
            gitBranch: nil,
            started: AgentChatDates.date(meta["timestamp"])
        )
    }

    private static func codexKind(of meta: [String: Any]) -> AgentChat.Kind {
        if meta["source"] is [String: Any] {
            return .automatic
        }
        return meta["thread_source"] as? String == "agent_created_thread" ? .agentThread : .chat
    }

    // MARK: - Files

    private func chat(
        at url: URL,
        tool: AgentChat.Tool,
        kind: AgentChat.Kind? = nil,
        isArchived: Bool = false,
        names: [String: String] = [:],
        agySummary: AgyConversation.Summary? = nil,
        seen: inout Set<String>
    ) -> AgentChat? {
        guard let stamp = tool == .agy ? Stamp(ofDatabase: url) : Stamp(of: url) else { return nil }
        seen.insert(url.path)

        let entry: CacheEntry
        if let cached = cache[url.path], cached.stamp == stamp {
            entry = cached
        } else {
            let read: Details?
            switch tool {
            case .claude: read = Self.claudeDetails(of: url, size: stamp.size)
            case .codex: read = Self.codexDetails(of: url, names: names)
            case .agy: read = agySummary.flatMap { AgyConversation.details(of: url, summary: $0) }
            }
            guard let read else {
                return nil
            }
            // Whether the agent is in the middle of its turn, for chats written to lately.
            let age = Date().timeIntervalSince1970 - TimeInterval(stamp.modified)
            let isRecent = age <= AgentChatActivity.turnStateWindow && (kind ?? read.kind) != .automatic
            entry = CacheEntry(
                stamp: stamp,
                details: read,
                turnState: isRecent ? AgentChatActivity.turnState(of: url, tool: tool) : nil
            )
            cache[url.path] = entry
        }
        let details = entry.details
        // Antigravity's index says whether it runs, and it changes without the conversation's database changing.
        var turnState = entry.turnState
        if let agySummary, (kind ?? details.kind) != .automatic {
            let age = Date().timeIntervalSince1970 - TimeInterval(stamp.modified)
            turnState = age <= AgentChatActivity.turnStateWindow
                ? AgentChatActivity.agyTurnState(status: agySummary.status)
                : nil
        }

        return AgentChat(
            tool: tool,
            sessionID: details.sessionID,
            kind: kind ?? details.kind,
            title: names[details.sessionID] ?? details.title ?? "Untitled Chat",
            folder: details.folder,
            gitBranch: details.gitBranch,
            started: details.started,
            lastActive: Date(timeIntervalSince1970: TimeInterval(stamp.modified)),
            fileURL: url,
            size: stamp.size,
            isArchived: isArchived,
            turnState: turnState
        )
    }
}

// MARK: - Antigravity

extension AgentChatScanner {
    private func agyChats(seen: inout Set<String>) -> [AgentChat] {
        var chats: [AgentChat] = []
        for summary in currentAgySummaries().values {
            let url = AgyConversation.conversationURL(of: summary.id, in: roots.agy)
            let chat = chat(
                at: url,
                tool: .agy,
                // A subagent's conversation.
                kind: summary.parentID.isEmpty ? nil : .automatic,
                names: summary.title.isEmpty ? [:] : [summary.id: summary.title],
                agySummary: summary,
                seen: &seen
            )
            if let chat {
                chats.append(chat)
            }
        }
        return chats
    }

    private func currentAgySummaries() -> [String: AgyConversation.Summary] {
        let url = AgyConversation.indexURL(in: roots.agy)
        let stamp = Stamp(ofDatabase: url)
        if let agySummaries, agySummaries.stamp == stamp {
            return agySummaries.summaries
        }
        let summaries = AgyConversation.summaries(in: url)
        agySummaries = (stamp, summaries)
        return summaries
    }
}

/// Reading JSON Lines files a little at a time.
enum JSONLines {
    /// Calls `body` with each line from `offset` in the file (the start by default) until it returns `false`, or
    /// `limit` bytes were read. From an offset inside a line, that line is left out. A last line without a newline,
    /// which may still be being written, is read only when `readsUnfinishedLine` is `true`.
    ///
    /// Returns the offset just after the last line that ended with a newline, where reading can go on later.
    @discardableResult
    static func forEachLine(
        in url: URL,
        from offset: UInt64 = 0,
        limit: Int,
        readsUnfinishedLine: Bool = true,
        _ body: (Data) -> Bool
    ) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return offset }
        defer { try? handle.close() }
        var skipsPartialLine = false
        if offset > 0 {
            guard (try? handle.seek(toOffset: offset - 1)) != nil else { return offset }
            skipsPartialLine = (try? handle.read(upToCount: 1)) != Data([0x0A])
        }
        // The unfinished line, which starts at `pendingOffset` in the file. Only bytes added since the last search
        // are searched for a newline, so long lines (tool output can be megabytes) are read once.
        var pending = Data()
        var pendingOffset = offset
        var searched = 0
        var bytesRead = 0
        while bytesRead < limit,
              let chunk = try? handle.read(upToCount: min(64 * 1024, limit - bytesRead)),
              !chunk.isEmpty {
            bytesRead += chunk.count
            pending.append(chunk)
            var lineStart = 0
            while let newline = newlineIndex(in: pending, from: max(searched, lineStart)) {
                if skipsPartialLine {
                    skipsPartialLine = false
                } else if newline > lineStart, !body(pending[lineStart..<newline]) {
                    return pendingOffset + UInt64(newline + 1)
                }
                lineStart = newline + 1
            }
            if lineStart > 0 {
                pendingOffset += UInt64(lineStart)
                pending = pending.subdata(in: lineStart..<pending.count)
            }
            searched = pending.count
        }
        // The last line, when the file doesn't end with a newline.
        if readsUnfinishedLine, bytesRead < limit, !pending.isEmpty, !skipsPartialLine {
            _ = body(pending)
        }
        return pendingOffset
    }

    /// The index of the first newline in `data` (which starts at index 0) at or after `start`.
    private static func newlineIndex(in data: Data, from start: Int) -> Int? {
        guard start < data.count else { return nil }
        return data.withUnsafeBytes { buffer -> Int? in
            guard let base = buffer.baseAddress, let found = memchr(base + start, 0x0A, buffer.count - start) else {
                return nil
            }
            return base.distance(to: UnsafeRawPointer(found))
        }
    }

    /// The complete lines in the last `length` bytes of the file, and whether that's the whole file.
    static func tail(of url: URL, length: Int) -> (lines: [Data], isWholeFile: Bool) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ([], true) }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(length) ? size - UInt64(length) : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        var lines = data.split(separator: 0x0A).map { Data($0) }
        if start > 0, !lines.isEmpty {
            lines.removeFirst()
        }
        return (lines, start == 0)
    }

    static func object(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }
}

enum AgentChatDates {
    private static let withFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plain = ISO8601DateFormatter()

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return withFraction.date(from: text) ?? plain.date(from: text)
    }
}
