//
//  AgyConversationTests.swift
//  CodeEditTests
//
//  Created by Claude on 02/12/2026.
//

import XCTest
import GRDB
@testable import CodeEdit

/// Tests for reading Antigravity (`agy`) conversations from sample databases in its format: an index of
/// conversations, and a database for each, whose steps are protocol buffers.
final class AgyConversationTests: XCTestCase {
    private var root: URL!
    private var roots: AgentChatScanner.Roots!
    private let appFolder = "/Users/me/Mobile Documents/Projects/App"

    private let first = "11111111-aaaa-4aaa-8aaa-000000000001"
    private let second = "11111111-aaaa-4aaa-8aaa-000000000002"
    private let empty = "11111111-aaaa-4aaa-8aaa-000000000003"
    private let subagent = "11111111-aaaa-4aaa-8aaa-000000000004"
    private let started = Date(timeIntervalSince1970: 1_796_251_997)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "AgyConversationTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        roots = AgentChatScanner.Roots(
            claudeProjects: root.appending(path: "claude/projects", directoryHint: .isDirectory),
            codex: root.appending(path: "codex", directoryHint: .isDirectory),
            agy: root.appending(path: "agy", directoryHint: .isDirectory)
        )
        try writeIndex()
        try writeConversations()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Sample files

    private var workspaceURIs: String {
        "[\"file:///Users/me/Mobile%20Documents/Projects/App\"]"
    }

    private func writeIndex() throws {
        try FileManager.default.createDirectory(at: roots.agy, withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: AgyConversation.indexURL(in: roots.agy).path)
        try queue.write { database in
            try database.execute(sql: """
                CREATE TABLE conversation_summaries (conversation_id text, title text NOT NULL DEFAULT "",
                step_count integer NOT NULL DEFAULT 0, last_modified_time datetime NOT NULL,
                workspace_uris text NOT NULL, status text NOT NULL DEFAULT "",
                parent_conversation_id text NOT NULL DEFAULT "", PRIMARY KEY (conversation_id))
                """)
            let rows: [[DatabaseValueConvertible]] = [
                [first, "Add agy support", 8, workspaceURIs, "CASCADE_RUN_STATUS_IDLE", ""],
                [second, "", 1, workspaceURIs, "CASCADE_RUN_STATUS_RUNNING", ""],
                [empty, "", 0, workspaceURIs, "CASCADE_RUN_STATUS_IDLE", ""],
                [subagent, "Look for tests", 1, workspaceURIs, "CASCADE_RUN_STATUS_IDLE", first]
            ]
            for row in rows {
                try database.execute(
                    sql: """
                        INSERT INTO conversation_summaries (conversation_id, title, step_count, last_modified_time,
                        workspace_uris, status, parent_conversation_id) VALUES (?, ?, ?, '2026-12-02 22:53:21+00:00',
                        ?, ?, ?)
                        """,
                    arguments: StatementArguments(row.map { $0.databaseValue })
                )
            }
        }
    }

    /// A step: its type, its status, when it was made, and what it holds in its type's field.
    private struct SampleStep {
        let type: Int
        var status = 3
        let field: Int
        let body: [UInt8]
    }

    private func writeConversations() throws {
        let path = appFolder
        try writeConversation(first, steps: [
            SampleStep(type: 14, field: 19, body: Proto.field(2, "Add agy support\nto the Agents tab")),
            SampleStep(type: 15, field: 20, body: Proto.field(1, "Sure") + Proto.field(8, "Sure, done.")),
            // A response that only calls tools.
            SampleStep(type: 15, field: 20, body: Proto.field(7, Proto.field(1, "edit_file"))),
            // An edit of a file.
            SampleStep(type: 86, field: 98, body: Proto.field(1, "file://\(path)/A.swift") + Proto.field(2, 2)),
            // A new file: `action_spec.create_file.path.absolute_path`.
            SampleStep(type: 5, field: 10, body: Proto.field(1, Proto.field(2, Proto.field(2, Proto.field(
                1, "\(path)/New.swift"
            ))))),
            SampleStep(type: 87, field: 100, body: Proto.field(1, "file://\(path)/B.swift")
                + Proto.field(2, "file://\(path)/C.swift")),
            // An edit that failed.
            SampleStep(type: 86, status: 7, field: 98, body: Proto.field(1, "file://\(path)/Failed.swift")),
            // A deletion: `action_spec.delete_file.path.absolute_uri`.
            SampleStep(type: 5, field: 10, body: Proto.field(1, Proto.field(4, Proto.field(1, Proto.field(
                5, "file://\(path)/Gone.swift"
            )))))
        ])
        try writeConversation(second, steps: [
            SampleStep(type: 14, field: 19, body: Proto.field(3, Proto.field(1, "# Second conversation\nDetails")))
        ])
        try writeConversation(empty, steps: [])
        try writeConversation(subagent, steps: [
            SampleStep(type: 14, field: 19, body: Proto.field(2, "Find the tests"))
        ])
    }

    private func writeConversation(_ id: String, steps: [SampleStep]) throws {
        let url = AgyConversation.conversationURL(of: id, in: roots.agy)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { database in
            try database.execute(sql: """
                CREATE TABLE steps (idx integer, step_type integer NOT NULL DEFAULT 0,
                status integer NOT NULL DEFAULT 0, metadata blob, step_payload blob, PRIMARY KEY (idx))
                """)
            for (index, step) in steps.enumerated() {
                let seconds = UInt64(started.timeIntervalSince1970) + UInt64(index)
                let metadata = Proto.field(1, Proto.field(1, seconds) + Proto.field(2, 500_000_000))
                let payload = Proto.field(1, UInt64(step.type)) + Proto.field(5, metadata)
                    + Proto.field(step.field, step.body)
                try database.execute(
                    sql: "INSERT INTO steps (idx, step_type, status, metadata, step_payload) VALUES (?, ?, ?, ?, ?)",
                    arguments: [index, step.type, step.status, Data(metadata), Data(payload)]
                )
            }
        }
    }

    private func scannedChats() async -> [AgentChat] {
        await AgentChatScanner(roots: roots).scan().filter { $0.tool == .agy }
    }

    // MARK: - Listing

    func testListsConversations() async throws {
        let chats = await scannedChats()
        XCTAssertEqual(Set(chats.map(\.sessionID)), [first, second, subagent], "The empty conversation isn't listed")

        let named = try XCTUnwrap(chats.first { $0.sessionID == first })
        XCTAssertEqual(named.title, "Add agy support", "The index's title")
        XCTAssertEqual(named.folder?.path, appFolder)
        XCTAssertEqual(named.kind, .chat)
        XCTAssertEqual(named.resumeCommand, "agy --conversation \(first)")
        let namedStarted = try XCTUnwrap(named.started)
        XCTAssertEqual(namedStarted.timeIntervalSince1970, started.timeIntervalSince1970 + 0.5, accuracy: 0.001)
        XCTAssertEqual(named.fileURL, AgyConversation.conversationURL(of: first, in: roots.agy))
        XCTAssertEqual(named.turnState, .finished, "Idle")

        let untitled = try XCTUnwrap(chats.first { $0.sessionID == second })
        XCTAssertEqual(untitled.title, "Second conversation", "The first prompt, without its heading mark")
        XCTAssertEqual(untitled.turnState, .inProgress, "Running")

        let sub = try XCTUnwrap(chats.first { $0.sessionID == subagent })
        XCTAssertEqual(sub.kind, .automatic, "A subagent's conversation")
        XCTAssertFalse(sub.canResume)
        XCTAssertNil(sub.turnState)
    }

    func testFolderFromWorkspaceURIs() {
        XCTAssertEqual(AgyConversation.firstFolder(inWorkspaceURIs: workspaceURIs)?.path, appFolder)
        XCTAssertNil(AgyConversation.firstFolder(inWorkspaceURIs: "[]"))
        XCTAssertNil(AgyConversation.firstFolder(inWorkspaceURIs: ""))
    }

    func testTurnStates() {
        XCTAssertEqual(AgentChatActivity.agyTurnState(status: "CASCADE_RUN_STATUS_RUNNING"), .inProgress)
        XCTAssertEqual(AgentChatActivity.agyTurnState(status: "CASCADE_RUN_STATUS_BUSY"), .inProgress)
        XCTAssertEqual(AgentChatActivity.agyTurnState(status: "CASCADE_RUN_STATUS_IDLE"), .finished)
        XCTAssertNil(AgentChatActivity.agyTurnState(status: ""))
    }

    // MARK: - Messages

    func testMessages() async throws {
        let url = AgyConversation.conversationURL(of: first, in: roots.agy)
        let messages = AgyConversation.messages(in: url)
        XCTAssertEqual(messages.map(\.role), [.user, .assistant], "Responses that only call tools are left out")
        XCTAssertEqual(messages.first?.text, "Add agy support\nto the Agents tab")
        XCTAssertEqual(messages.last?.text, "Sure, done.", "The response as shown")
        XCTAssertNotNil(messages.first?.date)

        XCTAssertEqual(AgyConversation.messages(in: url, lastSteps: 2).map(\.text), ["Sure, done."])

        let chats = await scannedChats()
        let chat = try XCTUnwrap(chats.first { $0.sessionID == first })
        XCTAssertEqual(AgentChatTranscript.recentMessages(of: chat).count, 2)
        let markdown = try String(contentsOf: AgentChatTranscript.writeMarkdown(for: chat), encoding: .utf8)
        XCTAssertTrue(markdown.contains("**Antigravity**"))
        XCTAssertTrue(markdown.contains("Sure, done."))
        XCTAssertFalse(markdown.contains("Only the most recent part"))
    }

    // MARK: - Changed files

    func testChangedFiles() async throws {
        let chats = await scannedChats()
        let chat = try XCTUnwrap(chats.first { $0.sessionID == first })
        let (changes, readUpTo) = AgentChatFiles.changes(in: chat)
        let byName = Dictionary(uniqueKeysWithValues: changes.map { ($0.url.lastPathComponent, $0) })
        let names: Set<String> = ["A.swift", "New.swift", "B.swift", "C.swift", "Gone.swift"]
        XCTAssertEqual(Set(byName.keys), names, "Failed edits aren't listed")
        XCTAssertEqual(byName["A.swift"]?.url.path, "\(appFolder)/A.swift")
        XCTAssertEqual(byName["B.swift"]?.wasDeleted, true, "Moved away")
        XCTAssertEqual(byName["C.swift"]?.wasDeleted, false)
        XCTAssertEqual(byName["Gone.swift"]?.wasDeleted, true)
        XCTAssertEqual(changes.first?.url.lastPathComponent, "Gone.swift", "The most recently changed first")
        XCTAssertEqual(readUpTo, 8, "The step after the last one")

        XCTAssertTrue(AgentChatFiles.changes(in: chat, from: readUpTo).changes.isEmpty, "Nothing new")
    }

    // MARK: - Commands

    func testAgyCommands() {
        let id = "11111111-2222-3333-4444-555555555555"
        XCTAssertEqual(AgentCommand.parse("agy"), .start(.agy))
        XCTAssertEqual(AgentCommand.parse("/opt/homebrew/bin/agy --model gemini"), .start(.agy))
        XCTAssertEqual(AgentCommand.parse("agy -i \"fix the build\""), .start(.agy), "A first prompt, interactive")
        XCTAssertEqual(AgentCommand.parse("agy --conversation \(id)"), .resume(.agy, sessionID: id))
        XCTAssertEqual(AgentCommand.parse("agy --conversation=\(id)"), .resume(.agy, sessionID: id))
        XCTAssertEqual(AgentCommand.parse("agy -r \(id)"), .resume(.agy, sessionID: id))
        XCTAssertEqual(AgentCommand.parse("agy --resume \(id.uppercased())"), .resume(.agy, sessionID: id))
        XCTAssertEqual(AgentCommand.parse("agy --continue"), .resumeChosen(.agy))
        XCTAssertEqual(AgentCommand.parse("cd app && agy"), .start(.agy))
        XCTAssertNil(AgentCommand.parse("agy -p \"summarize\""), "A headless run doesn't open a chat")
        XCTAssertNil(AgentCommand.parse("agy --print \"summarize\""))
        XCTAssertNil(AgentCommand.parse("agy plugin list"))
        XCTAssertNil(AgentCommand.parse("agy update"))
    }

    // MARK: - Protocol buffers

    func testProtobufMessage() throws {
        let message = try XCTUnwrap(ProtobufMessage(Data(
            Proto.field(1, 150) + Proto.field(2, "text") + Proto.field(3, Proto.field(1, "inner")) + [0x25, 1, 2, 3, 4]
        )))
        XCTAssertEqual(message.int(1), 150)
        XCTAssertEqual(message.string(2), "text")
        XCTAssertEqual(message.message(3)?.string(1), "inner")
        XCTAssertNil(message.int(4), "Fixed-size numbers aren't read")

        XCTAssertNil(ProtobufMessage(Data([0x12, 0x05, 0x61])), "Cut short")
        XCTAssertNil(ProtobufMessage(Data([0x0B])), "Groups aren't read")
        XCTAssertNotNil(ProtobufMessage(Data()))
    }
}

/// Writing protocol buffer fields, for sample steps.
private enum Proto {
    static func varint(_ value: UInt64) -> [UInt8] {
        var value = value
        var bytes: [UInt8] = []
        repeat {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value != 0 {
                byte |= 0x80
            }
            bytes.append(byte)
        } while value != 0
        return bytes
    }

    static func field(_ number: Int, _ value: UInt64) -> [UInt8] {
        varint(UInt64(number) << 3) + varint(value)
    }

    static func field(_ number: Int, _ bytes: [UInt8]) -> [UInt8] {
        varint(UInt64(number) << 3 | 2) + varint(UInt64(bytes.count)) + bytes
    }

    static func field(_ number: Int, _ text: String) -> [UInt8] {
        field(number, Array(text.utf8))
    }
}
