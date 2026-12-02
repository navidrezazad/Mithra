//
//  AgentChatTests.swift
//  CodeEditTests
//
//  Created by Claude on 17/11/2026.
//

import XCTest
@testable import CodeEdit

/// Tests for reading Claude Code and Codex chats from sample files in their formats.
final class AgentChatTests: XCTestCase {
    private var root: URL!
    private var workspace: URL!
    private var roots: AgentChatScanner.Roots!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "AgentChatTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        workspace = root.appending(path: "Projects", directoryHint: .isDirectory)
        roots = AgentChatScanner.Roots(
            claudeProjects: root.appending(path: "claude/projects", directoryHint: .isDirectory),
            codex: root.appending(path: "codex", directoryHint: .isDirectory),
            agy: root.appending(path: "agy", directoryHint: .isDirectory)
        )
        try writeClaudeChat()
        try writeCodexSessions()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func writeLines(_ objects: [[String: Any]], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lines = try objects.map { object in
            String(bytes: try JSONSerialization.data(withJSONObject: object), encoding: .utf8) ?? ""
        }
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private var appFolder: String {
        workspace.appending(path: "App/Sources").path
    }

    private func writeClaudeChat() throws {
        let session = "11111111-1111-1111-1111-111111111111"
        func user(_ content: Any, meta: Bool = false) -> [String: Any] {
            [
                "type": "user", "sessionId": session, "cwd": appFolder, "gitBranch": "main", "isMeta": meta,
                "timestamp": "2026-11-17T10:00:00.000Z", "message": ["role": "user", "content": content]
            ]
        }
        try writeLines([
            ["type": "mode", "mode": "normal", "sessionId": session],
            user("<command-name>/clear</command-name>"),
            user("Caveat: injected", meta: true),
            user("Fix the iCloud freeze\nIt hangs when a file isn't downloaded."),
            [
                "type": "assistant", "sessionId": session, "timestamp": "2026-11-17T10:01:00.000Z",
                "message": ["role": "assistant", "content": [
                    ["type": "text", "text": "Looking at the file manager."],
                    ["type": "tool_use", "name": "Read", "input": [:] as [String: Any]]
                ]]
            ],
            user([["type": "tool_result", "content": "file contents"]]),
            [
                "type": "assistant", "sessionId": session, "timestamp": "2026-11-17T10:02:00.000Z",
                "message": ["role": "assistant", "content": [["type": "text", "text": "Fixed it."]]]
            ]
        ], to: roots.claudeProjects.appending(path: "-Projects/\(session).jsonl"))

        // Opened and closed without a message: not listed.
        try writeLines([
            ["type": "mode", "mode": "normal", "sessionId": "empty"],
            ["type": "system", "cwd": appFolder, "sessionId": "empty"]
        ], to: roots.claudeProjects.appending(path: "-Projects/22222222-2222-2222-2222-222222222222.jsonl"))
        // Only a slash command: named after it.
        try writeLines([
            ["type": "system", "cwd": appFolder, "sessionId": "command"],
            [
                "type": "user", "sessionId": "command", "timestamp": "2026-11-17T11:00:00.000Z",
                "message": ["role": "user", "content": "<command-name>/model</command-name>"]
            ]
        ], to: roots.claudeProjects.appending(path: "-Projects/33333333-3333-3333-3333-333333333333.jsonl"))
    }

    private func writeCodexSessions() throws {
        func meta(_ id: String, source: Any, threadSource: String, cwd: String) -> [String: Any] {
            [
                "type": "session_meta", "timestamp": "2026-11-17T09:00:00.000Z",
                "payload": [
                    "id": id, "cwd": cwd, "source": source, "thread_source": threadSource,
                    "timestamp": "2026-11-17T09:00:00.000Z", "base_instructions": ["text": "You are Codex."]
                ]
            ]
        }
        func message(_ role: String, _ texts: [String]) -> [String: Any] {
            [
                "type": "response_item", "timestamp": "2026-11-17T09:01:00.000Z",
                "payload": [
                    "type": "message", "role": role,
                    "content": texts.map { ["type": role == "user" ? "input_text" : "output_text", "text": $0] }
                ]
            ]
        }
        let sessions = roots.codex.appending(path: "sessions/2026/11/17", directoryHint: .isDirectory)
        try writeLines([
            meta("aaaaaaaa-0000-0000-0000-000000000001", source: "vscode", threadSource: "user", cwd: appFolder),
            message("developer", ["Follow the rules."]),
            message("user", ["<environment_context>cwd</environment_context>", "Speed up Open Quickly"]),
            message("assistant", ["Using Spotlight now."])
        ], to: sessions.appending(path: "rollout-2026-11-17T09-00-00-aaaaaaaa-0000-0000-0000-000000000001.jsonl"))
        try writeLines([
            meta("aaaaaaaa-0000-0000-0000-000000000002", source: "vscode", threadSource: "user", cwd: appFolder),
            message("user", ["Untitled prompt that has no name in the index"])
        ], to: sessions.appending(path: "rollout-2026-11-17T09-10-00-aaaaaaaa-0000-0000-0000-000000000002.jsonl"))
        try writeLines([
            meta(
                "aaaaaaaa-0000-0000-0000-000000000003",
                source: ["subagent": ["other": "guardian"]],
                threadSource: "guardian_review",
                cwd: appFolder
            )
        ], to: sessions.appending(path: "rollout-2026-11-17T09-20-00-aaaaaaaa-0000-0000-0000-000000000003.jsonl"))
        try writeLines([
            meta(
                "aaaaaaaa-0000-0000-0000-000000000004",
                source: "vscode",
                threadSource: "agent_created_thread",
                cwd: root.appending(path: "Elsewhere").path
            )
        ], to: sessions.appending(path: "rollout-2026-11-17T09-30-00-aaaaaaaa-0000-0000-0000-000000000004.jsonl"))
        let named = "aaaaaaaa-0000-0000-0000-000000000001"
        try writeLines([
            ["id": named, "thread_name": "Old name", "updated_at": "1"],
            ["id": named, "thread_name": "Spotlight for Open Quickly", "updated_at": "2"]
        ], to: roots.codex.appending(path: "session_index.jsonl"))
    }

    // MARK: - Scanning

    func testReadsClaudeAndCodexChats() async throws {
        let chats = await AgentChatScanner(roots: roots).scan()
        XCTAssertEqual(chats.count, 6, "The empty session isn't listed")
        XCTAssertEqual(chats.first { $0.sessionID == "command" }?.title, "/model")
        XCTAssertEqual(chats.first { $0.sessionID == "command" }?.folder?.path, appFolder, "From a system line")

        let claude = try XCTUnwrap(chats.first { $0.tool == .claude && $0.sessionID.hasPrefix("1111") })
        XCTAssertEqual(claude.title, "Fix the iCloud freeze", "Tool-added messages aren't the title")
        XCTAssertEqual(claude.folder?.path, appFolder)
        XCTAssertEqual(claude.gitBranch, "main")
        XCTAssertEqual(claude.kind, .chat)
        XCTAssertEqual(claude.resumeCommand, "claude --resume 11111111-1111-1111-1111-111111111111")

        let codex = chats.filter { $0.tool == .codex }
        let named = try XCTUnwrap(codex.first { $0.sessionID.hasSuffix("1") })
        XCTAssertEqual(named.title, "Spotlight for Open Quickly", "The index's last name wins")
        XCTAssertEqual(named.resumeCommand, "codex resume aaaaaaaa-0000-0000-0000-000000000001")
        let unnamed = codex.first { $0.sessionID.hasSuffix("2") }
        XCTAssertEqual(unnamed?.title, "Untitled prompt that has no name in the index")
        XCTAssertEqual(codex.first { $0.sessionID.hasSuffix("3") }?.kind, .automatic)
        XCTAssertEqual(codex.first { $0.sessionID.hasSuffix("4") }?.kind, .agentThread)
        XCTAssertFalse(try XCTUnwrap(codex.first { $0.sessionID.hasSuffix("3") }).canResume)
    }

    func testGroupsByProjectWithChatsFirst() async {
        let chats = await AgentChatScanner(roots: roots).scan()
        let inWorkspace = AgentChatGrouping.groups(
            of: chats, tool: .codex, workspaceRoot: workspace, includingOutside: false, filter: ""
        )
        XCTAssertEqual(inWorkspace.map(\.title), ["App"])
        XCTAssertEqual(inWorkspace.first?.chats.count, 2)
        XCTAssertEqual(inWorkspace.first?.automatic.count, 1)
        XCTAssertEqual(inWorkspace.first?.agentThreads.count, 0, "The agent's thread ran outside the workspace")

        let everywhere = AgentChatGrouping.groups(
            of: chats, tool: .codex, workspaceRoot: workspace, includingOutside: true, filter: ""
        )
        XCTAssertEqual(everywhere.count, 2)
        XCTAssertEqual(
            AgentChatGrouping.chatCount(of: chats, tool: .codex, workspaceRoot: workspace, includingOutside: false),
            2
        )

        let filtered = AgentChatGrouping.groups(
            of: chats, tool: .codex, workspaceRoot: workspace, includingOutside: true, filter: "spotlight"
        )
        XCTAssertEqual(filtered.flatMap(\.chats).map(\.title), ["Spotlight for Open Quickly"])
    }

    func testRescanReusesUnchangedFiles() async throws {
        let scanner = AgentChatScanner(roots: roots)
        let first = await scanner.scan()
        let second = await scanner.scan()
        XCTAssertEqual(first.map(\.id).sorted(), second.map(\.id).sorted())

        // A deleted chat disappears.
        let claude = try XCTUnwrap(first.first { $0.tool == .claude && $0.sessionID.hasPrefix("1111") })
        try FileManager.default.removeItem(at: claude.fileURL)
        let third = await scanner.scan()
        XCTAssertEqual(third.count, first.count - 1)
    }

    // MARK: - Messages

    func testRecentMessagesLeaveOutToolsAndAddedContext() async throws {
        let chats = await AgentChatScanner(roots: roots).scan()
        let claude = try XCTUnwrap(chats.first { $0.tool == .claude && $0.sessionID.hasPrefix("1111") })
        XCTAssertEqual(
            AgentChatTranscript.recentMessages(of: claude).map(\.text),
            [
                "Fix the iCloud freeze\nIt hangs when a file isn't downloaded.",
                "Looking at the file manager.",
                "Fixed it."
            ]
        )

        let codex = try XCTUnwrap(chats.first { $0.tool == .codex && $0.sessionID.hasSuffix("1") })
        let messages = AgentChatTranscript.recentMessages(of: codex)
        XCTAssertEqual(messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(
            messages.first?.text,
            "Speed up Open Quickly",
            "Environment context and developer messages are left out"
        )
    }

    func testTranscriptIsAMarkdownNote() async throws {
        let chats = await AgentChatScanner(roots: roots).scan()
        let codex = try XCTUnwrap(chats.first { $0.tool == .codex && $0.sessionID.hasSuffix("1") })
        let url = try AgentChatTranscript.writeMarkdown(for: codex)
        defer { try? FileManager.default.removeItem(at: url) }
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# Spotlight for Open Quickly\n"))
        XCTAssertTrue(text.contains("**You**"))
        XCTAssertTrue(text.contains("**Codex**"))
        XCTAssertTrue(text.contains("Using Spotlight now."))
        XCTAssertFalse(text.contains("environment_context"))
        XCTAssertFalse(text.contains("Only the most recent part"))
    }

    // MARK: - Your names for chats

    @MainActor
    func testRenamedChatsKeepYourNameAndTheOriginal() async throws {
        let namesURL = root.appending(path: "names/agent-chat-names.json")
        func loadedStore() async -> AgentChatStore {
            let store = AgentChatStore(scanner: AgentChatScanner(roots: roots), namesURL: namesURL)
            store.refresh()
            let deadline = Date().addingTimeInterval(10)
            while store.chats.isEmpty, Date() < deadline {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            return store
        }

        let store = await loadedStore()
        let chat = try XCTUnwrap(store.chats.first { $0.tool == .codex && $0.sessionID.hasSuffix("1") })
        store.rename(chat, to: "  Open Quickly via Spotlight  ")
        let renamed = try XCTUnwrap(store.chats.first { $0.id == chat.id })
        XCTAssertEqual(renamed.displayName, "Open Quickly via Spotlight")
        XCTAssertEqual(renamed.title, "Spotlight for Open Quickly", "The tool's name stays as the original")

        // The name is kept for the next launch, and found by the filter.
        let reloaded = await loadedStore()
        let again = try XCTUnwrap(reloaded.chats.first { $0.id == chat.id })
        XCTAssertEqual(again.displayName, "Open Quickly via Spotlight")
        let matches = AgentChatGrouping.groups(
            of: reloaded.chats, tool: .codex, workspaceRoot: workspace, includingOutside: true, filter: "via spotlight"
        )
        XCTAssertEqual(matches.flatMap(\.chats).map(\.id), [chat.id])

        // An empty name, or the original one, goes back to the original.
        reloaded.rename(again, to: "")
        XCTAssertNil(reloaded.chats.first { $0.id == chat.id }?.alias)
        reloaded.rename(again, to: "Spotlight for Open Quickly")
        XCTAssertNil(reloaded.names[chat.aliasKey])
    }

    func testShortAges() {
        let now = Date()
        XCTAssertEqual(AgentChatFormatting.shortAge(of: now.addingTimeInterval(-30), now: now), "now")
        XCTAssertEqual(AgentChatFormatting.shortAge(of: now.addingTimeInterval(-600), now: now), "10m")
        XCTAssertEqual(AgentChatFormatting.shortAge(of: now.addingTimeInterval(-7_200), now: now), "2h")
        XCTAssertEqual(AgentChatFormatting.shortAge(of: now.addingTimeInterval(-172_800), now: now), "2d")
    }
}
