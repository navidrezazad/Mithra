//
//  AgentTerminalNamingTests.swift
//  CodeEditTests
//
//  Created by Claude on 18/11/2026.
//

import XCTest
@testable import CodeEdit

/// Tests for finding the agent chat a terminal runs, from the command its shell reports, and for keeping the
/// terminal's name and the chat's name the same.
final class AgentTerminalNamingTests: XCTestCase {
    private var root: URL!
    private var roots: AgentChatScanner.Roots!
    private var folder: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "AgentTerminalNamingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        roots = AgentChatScanner.Roots(
            claudeProjects: root.appending(path: "claude/projects", directoryHint: .isDirectory),
            codex: root.appending(path: "codex", directoryHint: .isDirectory),
            agy: root.appending(path: "agy", directoryHint: .isDirectory)
        )
        folder = root.appending(path: "Projects/App", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Commands

    func testAgentCommands() {
        let id = "11111111-2222-3333-4444-555555555555"
        XCTAssertEqual(AgentCommand.parse("claude"), .start(.claude))
        XCTAssertEqual(AgentCommand.parse("claude \"fix the build\""), .start(.claude))
        XCTAssertEqual(AgentCommand.parse("/opt/homebrew/bin/claude --model opus"), .start(.claude))
        XCTAssertEqual(AgentCommand.parse("DEBUG=1 claude --resume \(id)"), .resume(.claude, sessionID: id))
        XCTAssertEqual(AgentCommand.parse("claude -r \(id)"), .resume(.claude, sessionID: id))
        XCTAssertEqual(AgentCommand.parse("claude --resume=\(id)"), .resume(.claude, sessionID: id))
        XCTAssertEqual(AgentCommand.parse("claude --resume"), .resumeChosen(.claude), "The picker")
        XCTAssertEqual(AgentCommand.parse("claude -c"), .resumeChosen(.claude))
        XCTAssertNil(AgentCommand.parse("claude -p \"summarize\""), "Printing doesn't open a chat")
        XCTAssertNil(AgentCommand.parse("claude mcp list"))

        XCTAssertEqual(AgentCommand.parse("codex"), .start(.codex))
        XCTAssertEqual(AgentCommand.parse("codex \"add tests\""), .start(.codex))
        XCTAssertEqual(
            AgentCommand.parse("codex resume AAAAAAAA-0000-0000-0000-000000000001"),
            .resume(.codex, sessionID: "aaaaaaaa-0000-0000-0000-000000000001")
        )
        XCTAssertEqual(AgentCommand.parse("codex resume --last"), .resumeChosen(.codex))
        XCTAssertNil(AgentCommand.parse("codex exec \"run the tests\""))

        XCTAssertEqual(AgentCommand.parse("cd app && claude"), .start(.claude), "After other commands")
        XCTAssertEqual(AgentCommand.parse("cd app; codex resume \(id)"), .resume(.codex, sessionID: id))
        XCTAssertNil(AgentCommand.parse("echo claude | pbcopy"))

        XCTAssertNil(AgentCommand.parse("git status"))
        XCTAssertNil(AgentCommand.parse("claudette"))
        XCTAssertNil(AgentCommand.parse(""))
    }

    // MARK: - Names

    private func writeChat(_ session: String, prompt: String, started: Date) throws -> URL {
        let url = roots.claudeProjects.appending(path: "app/\(session).jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let timestamp = ISO8601DateFormatter().string(from: started)
        let lines: [[String: Any]] = [
            [
                "type": "user", "sessionId": session, "cwd": folder.path, "timestamp": timestamp,
                "message": ["role": "user", "content": prompt]
            ],
            [
                "type": "assistant", "sessionId": session, "timestamp": timestamp,
                "message": ["role": "assistant", "stop_reason": "end_turn", "content": [["type": "text", "text": "Ok"]]]
            ]
        ]
        let text = try lines.map { line in
            String(bytes: try JSONSerialization.data(withJSONObject: line), encoding: .utf8) ?? ""
        }
        try (text.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// A store whose terminals are all running an agent, and that records the names it gives terminals.
    @MainActor
    private func store(naming names: @escaping @MainActor (UUID, String) -> Void) async -> AgentChatStore {
        let store = AgentChatStore(
            scanner: AgentChatScanner(roots: roots),
            namesURL: root.appending(path: "names.json")
        )
        store.terminalState = { _ in AgentChatActivity.TerminalState(needsAttention: false, isRunningCommand: true) }
        store.nameTerminal = { id, name in
            names(id, name)
            return true
        }
        await scan(store)
        return store
    }

    /// Scans until `condition` holds. A scan already running finishes first, so scans start again until then.
    @MainActor
    private func scan(_ store: AgentChatStore, until condition: @MainActor () -> Bool = { true }) async {
        let previous = store.lastScan
        let deadline = Date().addingTimeInterval(10)
        repeat {
            store.refresh()
            try? await Task.sleep(nanoseconds: 50_000_000)
        } while (store.lastScan == previous || !condition()) && Date() < deadline
    }

    @MainActor
    func testTerminalAndChatKeepTheSameName() async throws {
        _ = try writeChat("s1", prompt: "Start the release", started: Date().addingTimeInterval(-3_600))
        var names: [UUID: String] = [:]
        let store = await store { names[$0] = $1 }
        let terminal = UUID()

        // `claude --resume s1` typed in a terminal: the terminal takes the chat's name.
        store.noteCommand(.resume(.claude, sessionID: "s1"), in: terminal, folder: folder)
        XCTAssertEqual(names[terminal], "Start the release")
        XCTAssertEqual(store.chats.first?.terminalID, terminal)

        // Renaming the chat renames the terminal.
        store.rename(try XCTUnwrap(store.chats.first), to: "Release prep")
        XCTAssertEqual(names[terminal], "Release prep")

        // Renaming the terminal renames the chat, and an empty name goes back to the chat's original one.
        store.terminalWasRenamed(terminal, to: "Hotfix")
        XCTAssertEqual(store.chats.first?.displayName, "Hotfix")
        XCTAssertEqual(names[terminal], "Release prep", "The terminal already has the name you gave it")
        store.terminalWasRenamed(terminal, to: "")
        XCTAssertNil(store.chats.first?.alias)
        XCTAssertEqual(names[terminal], "Start the release")
    }

    @MainActor
    func testAChatLeavesItsTerminalWhenAnotherCommandStarts() async throws {
        _ = try writeChat("s1", prompt: "Start the release", started: Date().addingTimeInterval(-3_600))
        let store = await store { _, _ in }
        var state = AgentChatActivity.TerminalState(needsAttention: false, isRunningCommand: true, commandNumber: 4)
        store.terminalState = { _ in state }
        let terminal = UUID()

        store.noteCommand(.resume(.claude, sessionID: "s1"), in: terminal, folder: folder)
        XCTAssertEqual(store.chats.first?.terminalID, terminal)
        XCTAssertEqual(store.isTerminalOpenedForChat(terminal), false, "You typed it in a terminal of your own")

        // The agent quit and the next command started before a scan noticed: the chat isn't in the terminal anymore.
        state.commandNumber = 5
        store.updateActivity()
        XCTAssertNil(store.chats.first?.terminalID)
        XCTAssertNil(store.isTerminalOpenedForChat(terminal))

        // A terminal the Agents tab opened for the chat is closed with the chat's session.
        let opened = UUID()
        store.noteResumed(try XCTUnwrap(store.chats.first), in: opened)
        XCTAssertEqual(store.isTerminalOpenedForChat(opened), true)
        store.noteCommand(.resume(.claude, sessionID: "s1"), in: opened, folder: folder)
        XCTAssertEqual(store.chats.first?.terminalID, opened, "Its own command doesn't replace it")
        state.commandNumber = 6
        store.updateActivity()
        XCTAssertNil(store.chats.first?.terminalID)
        store.forgetTerminal(opened)
        XCTAssertNil(store.isTerminalOpenedForChat(opened))
    }

    @MainActor
    func testNewAndChosenChatsAreFoundAndNamed() async throws {
        let old = try writeChat("old", prompt: "An older chat", started: Date().addingTimeInterval(-7_200))
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-7_000)], ofItemAtPath: old.path
        )
        var names: [UUID: String] = [:]
        let store = await store { names[$0] = $1 }

        // `claude` in the folder: the new chat it writes is found, and names the terminal.
        let newTerminal = UUID()
        store.noteCommand(.start(.claude), in: newTerminal, folder: folder, at: Date().addingTimeInterval(-5))
        XCTAssertNil(names[newTerminal], "Not until the agent writes the chat")
        _ = try writeChat("new", prompt: "Make the build faster", started: Date())
        await scan(store) { store.chats.count == 2 }
        XCTAssertEqual(names[newTerminal], "Make the build faster")

        // `claude --continue`: the chat written to after the command is the one it continues.
        let chosenTerminal = UUID()
        let chosenAt = Date().addingTimeInterval(-2)
        store.noteCommand(.resumeChosen(.claude), in: chosenTerminal, folder: folder, at: chosenAt)
        let handle = try FileHandle(forWritingTo: old)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"type\":\"last-prompt\"}\n".utf8))
        try handle.close()
        await scan(store) { names[chosenTerminal] != nil }
        XCTAssertEqual(names[chosenTerminal], "An older chat")
        XCTAssertEqual(store.chats.first { $0.sessionID == "old" }?.terminalID, chosenTerminal)
    }
}
