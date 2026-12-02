//
//  AgentChatFiles.swift
//  CodeEdit
//
//  Created by Claude on 18/11/2026.
//

import Foundation

/// A file an agent changed in a chat.
struct AgentChatFileChange: Identifiable, Equatable, Sendable {
    var id: String { url.path }
    let url: URL
    /// How many times the agent changed the file.
    var count: Int
    /// When the agent last changed it, if the file says.
    var lastChanged: Date?
    /// Whether the agent's last change deleted the file (or moved it away).
    var wasDeleted: Bool
}

/// Finds the files an agent changed in a chat: Claude Code's edits and writes, the files Codex's patches changed, and
/// Antigravity's finished edits.
///
/// Only lines that can hold a change are decoded, and only the end of a very long chat is read.
enum AgentChatFiles {
    /// At most this much of the end of the file is read.
    static let maximumLength = 64 * 1024 * 1024

    private static let claudeTools: Set<String> = ["Edit", "MultiEdit", "Write", "NotebookEdit"]
    private static let claudeMarkers = [Data("\"file_path\"".utf8), Data("\"notebook_path\"".utf8)]
    private static let codexMarkers = [Data("\"FileChange\"".utf8), Data("\"patch_apply_end\"".utf8)]

    /// The files the chat changed, the most recently changed first: in the whole file (or its end, for a very long
    /// chat), or from `offset` on, for what a chat added since it was last read. Also returns where to go on
    /// reading next time. Stops early, with what it found, when the task is cancelled.
    ///
    /// For an Antigravity conversation, which is a database, the offset is the number of the step to read from.
    static func changes(
        in chat: AgentChat,
        from offset: UInt64? = nil
    ) -> (changes: [AgentChatFileChange], readUpTo: UInt64) {
        if chat.tool == .agy {
            return agyChanges(in: chat, from: offset)
        }
        let size = UInt64(max(chat.size, 0))
        let offset = offset ?? (size > UInt64(maximumLength) ? size - UInt64(maximumLength) : 0)
        let markers = chat.tool == .claude ? claudeMarkers : codexMarkers
        var changes: [String: AgentChatFileChange] = [:]
        var lineCount = 0
        // A line still being written is read next time, whole.
        let end = JSONLines.forEachLine(
            in: chat.fileURL,
            from: offset,
            limit: maximumLength,
            readsUnfinishedLine: false
        ) { line in
            lineCount += 1
            if lineCount % 2_000 == 0, Task.isCancelled {
                return false
            }
            guard markers.contains(where: { line.range(of: $0) != nil }), let object = JSONLines.object(line) else {
                return true
            }
            let date = AgentChatDates.date(object["timestamp"])
            let found = chat.tool == .claude ? claudeChanges(object) : codexChanges(object)
            for (path, isDeletion) in found {
                let url = resolve(path, in: chat.folder)
                var change = changes[url.path]
                    ?? AgentChatFileChange(url: url, count: 0, lastChanged: nil, wasDeleted: false)
                change.count += 1
                change.lastChanged = date ?? change.lastChanged
                change.wasDeleted = isDeletion
                changes[url.path] = change
            }
            return true
        }
        return (sorted(Array(changes.values)), end)
    }

    private static func agyChanges(
        in chat: AgentChat,
        from offset: UInt64?
    ) -> (changes: [AgentChatFileChange], readUpTo: UInt64) {
        let (found, end) = AgyConversation.changes(in: chat.fileURL, from: Int(clamping: offset ?? 0))
        var changes: [String: AgentChatFileChange] = [:]
        for found in found {
            let url = resolve(found.path, in: chat.folder)
            var change = changes[url.path]
                ?? AgentChatFileChange(url: url, count: 0, lastChanged: nil, wasDeleted: false)
            change.count += 1
            change.lastChanged = found.date ?? change.lastChanged
            change.wasDeleted = found.isDeletion
            changes[url.path] = change
        }
        return (sorted(Array(changes.values)), UInt64(max(end, 0)))
    }

    /// Changes found later added to the ones found before.
    static func merge(_ earlier: [AgentChatFileChange], _ later: [AgentChatFileChange]) -> [AgentChatFileChange] {
        var changes = Dictionary(earlier.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for change in later {
            if var known = changes[change.id] {
                known.count += change.count
                known.lastChanged = change.lastChanged ?? known.lastChanged
                known.wasDeleted = change.wasDeleted
                changes[change.id] = known
            } else {
                changes[change.id] = change
            }
        }
        return sorted(Array(changes.values))
    }

    /// The most recently changed first.
    private static func sorted(_ changes: [AgentChatFileChange]) -> [AgentChatFileChange] {
        changes.sorted { lhs, rhs in
            (lhs.lastChanged ?? .distantPast, rhs.url.path) > (rhs.lastChanged ?? .distantPast, lhs.url.path)
        }
    }

    /// The files a line of a Claude Code transcript changes: its edit and write tool calls.
    static func claudeChanges(_ object: [String: Any]) -> [(path: String, isDeletion: Bool)] {
        guard object["type"] as? String == "assistant",
              let items = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] else {
            return []
        }
        return items.compactMap { item in
            guard item["type"] as? String == "tool_use", let name = item["name"] as? String,
                  claudeTools.contains(name), let input = item["input"] as? [String: Any],
                  let path = input["file_path"] as? String ?? input["notebook_path"] as? String,
                  !path.isEmpty else {
                return nil
            }
            return (path, false)
        }
    }

    /// The files a line of a Codex session changes: a completed file change, or (in older sessions) an applied
    /// patch. A move changes both files: the old one goes away.
    static func codexChanges(_ object: [String: Any]) -> [(path: String, isDeletion: Bool)] {
        guard object["type"] as? String == "event_msg", let payload = object["payload"] as? [String: Any] else {
            return []
        }
        let changes: [String: Any]?
        switch payload["type"] as? String {
        case "item_completed":
            guard let item = payload["item"] as? [String: Any], item["type"] as? String == "FileChange",
                  item["status"] as? String != "failed" else {
                return []
            }
            changes = item["changes"] as? [String: Any]
        case "patch_apply_end":
            guard payload["success"] as? Bool != false else { return [] }
            changes = payload["changes"] as? [String: Any]
        default:
            return []
        }
        var found: [(path: String, isDeletion: Bool)] = []
        for (path, value) in (changes ?? [:]).sorted(by: { $0.key < $1.key }) {
            let change = value as? [String: Any] ?? [:]
            // Newer sessions name the kind of change; older ones key the change by it.
            let kind = change["type"] as? String ?? change.keys.first
            let update = change["update"] as? [String: Any]
            if let destination = change["move_path"] as? String ?? update?["move_path"] as? String {
                found.append((path, true))
                found.append((destination, false))
            } else {
                found.append((path, kind == "delete"))
            }
        }
        return found
    }

    private static func resolve(_ path: String, in folder: URL?) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") || folder == nil {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return URL(fileURLWithPath: expanded, relativeTo: folder).absoluteURL.standardizedFileURL
    }
}

/// The committed version of a file, read with Git, to show what changed in it since.
enum CommittedFileVersion {
    enum Failure: Error, Equatable {
        case notInRepository
        /// The repository's files are in iCloud and not downloaded, and reading them could take long.
        case repositoryNotDownloaded
        /// The file is new: it isn't in the last commit.
        case notCommitted
        case timedOut
        case failed
    }

    static let timeout: TimeInterval = 5
    /// Larger versions aren't compared.
    static let maximumLength = 8 * 1024 * 1024

    /// The file's text in the last commit (`HEAD`).
    static func text(of url: URL, timeout: TimeInterval = Self.timeout) -> Result<String, Failure> {
        guard let gitFolder = gitFolder(above: url.deletingLastPathComponent()) else {
            return .failure(.notInRepository)
        }
        if isDataless(gitFolder.appending(path: "HEAD")) || isDataless(gitFolder.appending(path: "index")) {
            return .failure(.repositoryNotDownloaded)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = url.deletingLastPathComponent()
        // `./name` is relative to the folder Git runs in.
        process.arguments = ["show", "HEAD:./\(url.lastPathComponent)"]
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .failure(.failed)
        }
        let timer = DispatchWorkItem {
            if process.isRunning {
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        // Only the timer stops Git.
        if process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGTERM {
            return .failure(.timedOut)
        }
        guard process.terminationStatus == 0 else {
            return .failure(.notCommitted)
        }
        guard data.count <= maximumLength, let text = String(data: data, encoding: .utf8) else {
            return .failure(.failed)
        }
        return .success(text)
    }

    /// The `.git` folder of the repository that contains `folder`, looking in it and the folders above it.
    static func gitFolder(above folder: URL) -> URL? {
        var path = folder.standardizedFileURL.path
        while !path.isEmpty {
            let candidate = (path as NSString).appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory) {
                // A worktree's `.git` is a file that points to the repository's folder.
                return URL(fileURLWithPath: isDirectory.boolValue ? candidate : path)
            }
            // The root folder is the last one.
            guard path != "/" else { return nil }
            path = (path as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// Whether the file's contents are in iCloud only.
    private static func isDataless(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return info.st_flags & UInt32(SF_DATALESS) != 0
    }
}
