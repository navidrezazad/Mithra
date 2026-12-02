//
//  AgyConversation.swift
//  CodeEdit
//
//  Created by Claude on 02/12/2026.
//

import Foundation
import GRDB

/// Reads Antigravity's (`agy`) conversations. Unlike Claude Code and Codex, it keeps them in SQLite databases in
/// `~/.gemini/antigravity-cli`: an index, `conversation_summaries.db`, with each conversation's title, folder and
/// whether it runs, and a database for each conversation, `conversations/<id>.db`, whose steps (your messages, its
/// answers, its tool calls) are protocol buffers.
///
/// The databases are only ever opened read-only, and a step is read field by field (see ``ProtobufMessage``), so
/// fields Antigravity adds later are skipped.
enum AgyConversation {
    /// What the index says about a conversation.
    struct Summary: Equatable, Sendable {
        let id: String
        /// The title Antigravity gave the conversation, empty until it has one.
        let title: String
        let stepCount: Int
        /// The first workspace folder the conversation ran in.
        let folder: URL?
        /// `CASCADE_RUN_STATUS_IDLE`, `…_RUNNING`, `…_BUSY` or `…_CANCELING`.
        let status: String
        /// A subagent's conversation names the conversation that started it.
        let parentID: String
    }

    /// A step of a conversation, as stored in its `steps` table.
    struct Step: Sendable {
        let index: Int
        let type: Int
        let status: Int
        let payload: ProtobufMessage
        let date: Date?
    }

    /// The step types read here (`CortexStepType`).
    enum StepType {
        static let codeAction = 5
        static let userInput = 14
        static let plannerResponse = 15
        static let fileChange = 86
        static let move = 87
    }

    /// The step statuses read here (`CortexStepStatus`).
    enum StepStatus {
        static let done = 3
        static let invalid = 4
        static let cleared = 5
    }

    /// The fields of a step (`CortexStep`) that hold what each type of step did.
    private enum StepField {
        static let metadata = 5
        static let codeAction = 10
        static let userInput = 19
        static let plannerResponse = 20
        static let fileChange = 98
        static let move = 100
    }

    static func indexURL(in root: URL) -> URL {
        root.appending(path: "conversation_summaries.db")
    }

    static func conversationURL(of id: String, in root: URL) -> URL {
        root.appending(path: "conversations", directoryHint: .isDirectory).appending(path: "\(id).db")
    }

    // MARK: - Index

    /// The conversations in the index, by ID.
    static func summaries(in indexURL: URL) -> [String: Summary] {
        guard let queue = openReadOnly(indexURL) else { return [:] }
        let rows = (try? queue.read { database in
            try Row.fetchAll(database, sql: """
                SELECT conversation_id, title, step_count, workspace_uris, status, parent_conversation_id
                FROM conversation_summaries
                """)
        }) ?? []
        var summaries: [String: Summary] = [:]
        for row in rows {
            guard let id = text(row, "conversation_id"), !id.isEmpty else { continue }
            summaries[id] = Summary(
                id: id,
                title: text(row, "title")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                stepCount: Int.fromDatabaseValue(row["step_count"]) ?? 0,
                folder: text(row, "workspace_uris").flatMap(firstFolder(inWorkspaceURIs:)),
                status: text(row, "status") ?? "",
                parentID: text(row, "parent_conversation_id") ?? ""
            )
        }
        return summaries
    }

    /// The conversation's folder from the index, and its first prompt and when it was sent from its database. `nil`
    /// for an empty conversation: one that was opened and closed without a message.
    static func details(of url: URL, summary: Summary) -> AgentChatScanner.Details? {
        let prompt = firstPrompt(in: url)
        guard prompt != nil || summary.stepCount > 0 else { return nil }
        return AgentChatScanner.Details(
            sessionID: summary.id,
            kind: .chat,
            title: prompt.map { AgentChatTranscript.title(from: $0.text) },
            folder: summary.folder,
            gitBranch: nil,
            started: prompt?.date
        )
    }

    /// The first folder in the index's list of workspaces, a JSON array of `file://` URLs.
    static func firstFolder(inWorkspaceURIs json: String) -> URL? {
        guard let uris = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String] else { return nil }
        let folder = uris.lazy.compactMap { path(fromURIOrPath: $0) }.first
        return folder.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    // MARK: - Steps

    /// The conversation's steps of the given types, from step `index` on, in order. With `last`, only that many of
    /// the latest ones.
    static func steps(in url: URL, types: [Int], from index: Int = 0, last: Int? = nil) -> [Step] {
        readSteps(in: url, types: types, from: index, last: last).steps
    }

    /// The steps, and the number of steps the conversation has (the index after its last step).
    private static func readSteps(
        in url: URL,
        types: [Int],
        from index: Int,
        last: Int?
    ) -> (steps: [Step], end: Int) {
        guard let queue = openReadOnly(url), !types.isEmpty else { return ([], index) }
        let typeList = types.map(String.init).joined(separator: ", ")
        var sql = """
            SELECT idx, step_type, status, metadata, step_payload FROM steps
            WHERE step_type IN (\(typeList)) AND idx >= ?
            """
        if let last {
            sql += " ORDER BY idx DESC LIMIT \(last)"
        } else {
            sql += " ORDER BY idx"
        }
        let result = try? queue.read { database -> ([Row], Int?) in
            let rows = try Row.fetchAll(database, sql: sql, arguments: [index])
            let lastIndex = try Int.fetchOne(database, sql: "SELECT MAX(idx) FROM steps")
            return (rows, lastIndex)
        }
        guard let result else { return ([], index) }
        let (rows, lastIndex) = result
        let steps = rows.compactMap { row -> Step? in
            guard let index = Int.fromDatabaseValue(row["idx"]),
                  let payload = Data.fromDatabaseValue(row["step_payload"]).flatMap(ProtobufMessage.init) else {
                return nil
            }
            // A step's metadata is also in its payload, for steps written before the column had it.
            let metadata = Data.fromDatabaseValue(row["metadata"]).flatMap(ProtobufMessage.init)
                ?? payload.message(StepField.metadata)
            return Step(
                index: index,
                type: Int.fromDatabaseValue(row["step_type"]) ?? 0,
                status: Int.fromDatabaseValue(row["status"]) ?? 0,
                payload: payload,
                date: metadata?.message(1).flatMap(date(fromTimestamp:))
            )
        }
        return (last == nil ? steps : steps.reversed(), max(index, (lastIndex ?? -1) + 1))
    }

    // MARK: - Messages

    /// What you wrote and what the agent answered, without tool calls. With `lastSteps`, only the messages in that
    /// many of the latest steps.
    static func messages(in url: URL, lastSteps: Int? = nil) -> [AgentChatMessage] {
        let steps = steps(in: url, types: [StepType.userInput, StepType.plannerResponse], last: lastSteps)
        var messages: [AgentChatMessage] = []
        for step in steps where step.status != StepStatus.invalid && step.status != StepStatus.cleared {
            guard let found = message(in: step) else { continue }
            messages.append(AgentChatMessage(id: messages.count, role: found.role, text: found.text, date: step.date))
        }
        return messages
    }

    /// Your first message, for a conversation that has no title yet, and when it was sent.
    static func firstPrompt(in url: URL) -> (text: String, date: Date?)? {
        let steps = steps(in: url, types: [StepType.userInput], last: nil)
        for step in steps {
            if let found = message(in: step) {
                return (found.text, step.date)
            }
        }
        return nil
    }

    static func message(in step: Step) -> (role: AgentChatMessage.Role, text: String)? {
        switch step.type {
        case StepType.userInput:
            guard let input = step.payload.message(StepField.userInput) else { return nil }
            // `user_response`, or the text of the items you sent (`items`).
            var text = input.string(2) ?? ""
            if text.isEmpty {
                text = input.messages(3).compactMap { $0.string(1) }.joined(separator: "\n\n")
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : (.user, trimmed)
        case StepType.plannerResponse:
            guard let response = step.payload.message(StepField.plannerResponse) else { return nil }
            // `modified_response` when Antigravity changed what was shown, otherwise `response`. Steps that only call
            // tools have neither.
            let modified = response.string(8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let text = modified.isEmpty
                ? response.string(1)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                : modified
            return text.isEmpty ? nil : (.assistant, text)
        default:
            return nil
        }
    }

    // MARK: - Changed files

    /// A file a finished edit changed.
    struct Change: Equatable, Sendable {
        let path: String
        let isDeletion: Bool
        let date: Date?
    }

    /// The files the conversation's finished edits changed, from step `index` on, and the index to go on reading from
    /// next time.
    static func changes(in url: URL, from index: Int = 0) -> (changes: [Change], readUpTo: Int) {
        let (steps, end) = readSteps(
            in: url,
            types: [StepType.codeAction, StepType.fileChange, StepType.move],
            from: index,
            last: nil
        )
        var changes: [Change] = []
        for step in steps where step.status == StepStatus.done {
            for (path, isDeletion) in self.changes(in: step) {
                changes.append(Change(path: path, isDeletion: isDeletion, date: step.date))
            }
        }
        return (changes, end)
    }

    /// The files one step changed. A move changes both files: the old one goes away.
    static func changes(in step: Step) -> [(path: String, isDeletion: Bool)] {
        switch step.type {
        case StepType.fileChange:
            // `absolute_path_uri`, and `file_change_type`, which is 3 for a deletion.
            guard let change = step.payload.message(StepField.fileChange),
                  let path = change.string(1).flatMap(path(fromURIOrPath:)) else {
                return []
            }
            return [(path, change.int(2) == 3)]
        case StepType.move:
            guard let move = step.payload.message(StepField.move) else { return [] }
            var found: [(path: String, isDeletion: Bool)] = []
            if let source = move.string(1).flatMap(path(fromURIOrPath:)) {
                found.append((source, true))
            }
            if let destination = move.string(2).flatMap(path(fromURIOrPath:)) {
                found.append((destination, false))
            }
            return found
        case StepType.codeAction:
            return step.payload.message(StepField.codeAction).map(codeActionChanges) ?? []
        default:
            return []
        }
    }

    /// The file a code action changed, from its `action_spec`: an edit of a file (`command.file`), a new file
    /// (`create_file.path`), or a deletion (`delete_file.path`).
    private static func codeActionChanges(_ action: ProtobufMessage) -> [(path: String, isDeletion: Bool)] {
        guard let spec = action.message(1) else { return [] }
        if let path = spec.message(1)?.message(4).flatMap(path(fromPathScope:)) {
            return [(path, false)]
        }
        if let path = spec.message(2)?.message(2).flatMap(path(fromPathScope:)) {
            return [(path, false)]
        }
        if let path = spec.message(4)?.message(1).flatMap(path(fromPathScope:)) {
            return [(path, true)]
        }
        return []
    }

    /// The path in a `PathScopeItem`: its absolute path, or its absolute URI.
    private static func path(fromPathScope item: ProtobufMessage) -> String? {
        item.string(1).flatMap(path(fromURIOrPath:)) ?? item.string(5).flatMap(path(fromURIOrPath:))
    }

    static func path(fromURIOrPath text: String) -> String? {
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("file:") {
            guard let url = URL(string: text), url.isFileURL, !url.path.isEmpty else { return nil }
            return url.path
        }
        return text
    }

    // MARK: - Reading

    /// Opens a database read-only. Antigravity may be writing to it, so a read waits for it a moment.
    private static func openReadOnly(_ url: URL) -> DatabaseQueue? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var configuration = Configuration()
        configuration.readonly = true
        configuration.busyMode = .timeout(1)
        return try? DatabaseQueue(path: url.path, configuration: configuration)
    }

    private static func text(_ row: Row, _ column: String) -> String? {
        String.fromDatabaseValue(row[column])
    }

    /// A `google.protobuf.Timestamp`: seconds, and nanoseconds.
    static func date(fromTimestamp timestamp: ProtobufMessage) -> Date? {
        guard let seconds = timestamp.int(1), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds) + TimeInterval(timestamp.int(2) ?? 0) / 1e9)
    }
}

/// A protocol buffer message read without its schema: its fields by number. Only what the fields hold is kept:
/// numbers, and bytes (text or messages inside it).
struct ProtobufMessage: Sendable {
    enum Value: Sendable {
        case number(UInt64)
        case bytes(Data)
    }

    private(set) var fields: [(number: Int, value: Value)] = []

    /// `nil` when the data isn't a whole message.
    init?(_ data: Data) {
        let bytes = [UInt8](data)
        var index = 0
        while index < bytes.count {
            guard let key = Self.varint(bytes, &index), key >> 3 > 0 else { return nil }
            let number = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let value = Self.varint(bytes, &index) else { return nil }
                fields.append((number, .number(value)))
            case 1, 5:
                // Fixed-size numbers, which aren't read here.
                let size = key & 7 == 1 ? 8 : 4
                guard index + size <= bytes.count else { return nil }
                index += size
            case 2:
                guard let length = Self.varint(bytes, &index), length <= UInt64(bytes.count - index) else {
                    return nil
                }
                fields.append((number, .bytes(Data(bytes[index..<index + Int(length)]))))
                index += Int(length)
            default:
                return nil
            }
        }
    }

    private static func varint(_ bytes: [UInt8], _ index: inout Int) -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while index < bytes.count, shift < 64 {
            let byte = bytes[index]
            index += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 {
                return value
            }
            shift += 7
        }
        return nil
    }

    func values(_ number: Int) -> [Value] {
        fields.filter { $0.number == number }.map(\.value)
    }

    func int(_ number: Int) -> Int? {
        for case let .number(value) in values(number) {
            return Int(truncatingIfNeeded: value)
        }
        return nil
    }

    func string(_ number: Int) -> String? {
        for case let .bytes(data) in values(number) {
            return String(data: data, encoding: .utf8)
        }
        return nil
    }

    func message(_ number: Int) -> ProtobufMessage? {
        messages(number).first
    }

    func messages(_ number: Int) -> [ProtobufMessage] {
        values(number).compactMap { value in
            guard case let .bytes(data) = value else { return nil }
            return ProtobufMessage(data)
        }
    }
}
