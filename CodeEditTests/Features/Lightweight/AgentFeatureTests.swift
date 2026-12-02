//
//  AgentFeatureTests.swift
//  CodeEditTests
//
//  Created by Claude on 18/11/2026.
//

import AppKit
import XCTest
@testable import CodeEdit

/// Tests for what the Agents tab shows about chats: what the agents do, your marks, and the files they changed.
final class AgentFeatureTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "AgentFeatureTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ objects: [[String: Any]], to url: URL, append: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lines = try objects.map { object in
            String(bytes: try JSONSerialization.data(withJSONObject: object), encoding: .utf8) ?? ""
        }
        let text = lines.joined(separator: "\n") + "\n"
        if append, let handle = try? FileHandle(forWritingTo: url) {
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
        } else {
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func makeChat(
        tool: AgentChat.Tool = .claude,
        id: String = "1",
        kind: AgentChat.Kind = .chat,
        folder: String = "/Projects/App",
        lastActive: Date = Date(),
        file: URL? = nil
    ) -> AgentChat {
        AgentChat(
            tool: tool,
            sessionID: id,
            kind: kind,
            title: "Chat \(id)",
            folder: URL(fileURLWithPath: folder, isDirectory: true),
            gitBranch: nil,
            started: lastActive,
            lastActive: lastActive,
            fileURL: file ?? URL(fileURLWithPath: "/chats/\(tool.rawValue)-\(id).jsonl"),
            size: 0,
            isArchived: false
        )
    }

    // MARK: - What agents do

    func testClaudeTurnStateFollowsTheLastMessage() throws {
        let url = root.appending(path: "claude.jsonl")
        func user(_ content: Any) -> [String: Any] {
            ["type": "user", "message": ["role": "user", "content": content]]
        }
        func assistant(_ stop: String, _ items: [[String: Any]]) -> [String: Any] {
            ["type": "assistant", "message": ["role": "assistant", "stop_reason": stop, "content": items]]
        }
        let toolUse: [[String: Any]] = [["type": "tool_use", "name": "Bash", "input": [:] as [String: Any]]]
        try write([user("Fix the build"), assistant("tool_use", toolUse)], to: url)
        XCTAssertEqual(AgentChatActivity.turnState(of: url, tool: .claude), .inProgress)

        try write([user([["type": "tool_result", "content": "ok"]])], to: url, append: true)
        XCTAssertEqual(AgentChatActivity.turnState(of: url, tool: .claude), .inProgress)

        // Lines that aren't messages come after the turn ends.
        try write([
            assistant("end_turn", [["type": "text", "text": "Done."]]),
            ["type": "system", "subtype": "turn_duration"],
            ["type": "last-prompt", "lastPrompt": "Fix the build"],
            user("Caveat: added by the tool").merging(["isMeta": true]) { $1 }
        ], to: url, append: true)
        XCTAssertEqual(AgentChatActivity.turnState(of: url, tool: .claude), .finished)

        try write([user("Now the tests")], to: url, append: true)
        XCTAssertEqual(AgentChatActivity.turnState(of: url, tool: .claude), .inProgress)
        try write([user([["type": "text", "text": "[Request interrupted by user]"]])], to: url, append: true)
        XCTAssertEqual(AgentChatActivity.turnState(of: url, tool: .claude), .finished)
    }

    func testCodexTurnStateFollowsTurnMarks() throws {
        let url = root.appending(path: "codex.jsonl")
        func event(_ type: String) -> [String: Any] {
            ["type": "event_msg", "payload": ["type": type]]
        }
        try write([["type": "session_meta", "payload": ["id": "x"]]], to: url)
        XCTAssertNil(AgentChatActivity.turnState(of: url, tool: .codex))
        try write([event("task_started"), event("token_count"), event("item_completed")], to: url, append: true)
        XCTAssertEqual(AgentChatActivity.turnState(of: url, tool: .codex), .inProgress)
        try write([event("task_complete"), event("thread_settings_applied")], to: url, append: true)
        XCTAssertEqual(AgentChatActivity.turnState(of: url, tool: .codex), .finished)
        try write([event("task_started"), event("turn_aborted")], to: url, append: true)
        XCTAssertEqual(AgentChatActivity.turnState(of: url, tool: .codex), .finished)
    }

    func testActivityFromTheTurnAndTheTerminal() {
        let now = Date()
        func activity(
            _ state: AgentChat.TurnState?,
            minutesAgo: Double,
            terminal: AgentChatActivity.TerminalState? = nil,
            kind: AgentChat.Kind = .chat
        ) -> AgentChat.Activity? {
            var chat = makeChat(kind: kind, lastActive: now.addingTimeInterval(-minutesAgo * 60))
            chat.turnState = state
            return AgentChatActivity.activity(of: chat, terminal: terminal, now: now)
        }
        let running = AgentChatActivity.TerminalState(needsAttention: false, isRunningCommand: true)
        let unknown = AgentChatActivity.TerminalState(needsAttention: false, isRunningCommand: nil)
        let quit = AgentChatActivity.TerminalState(needsAttention: false, isRunningCommand: false)

        XCTAssertEqual(activity(.inProgress, minutesAgo: 1), .working)
        XCTAssertNil(activity(.inProgress, minutesAgo: 11), "Its agent may have quit")
        XCTAssertEqual(activity(.finished, minutesAgo: 1), .waitingForYou)
        XCTAssertNil(activity(.finished, minutesAgo: 30))
        XCTAssertNil(activity(nil, minutesAgo: 1))
        XCTAssertNil(activity(.inProgress, minutesAgo: 1, kind: .automatic), "Sessions the tools run aren't listed")

        // In a terminal here, the agent still runs.
        XCTAssertEqual(activity(.finished, minutesAgo: 30, terminal: unknown), .waitingForYou)
        XCTAssertEqual(activity(nil, minutesAgo: 600, terminal: running), .waitingForYou)
        XCTAssertNil(activity(nil, minutesAgo: 600, terminal: unknown))
        XCTAssertEqual(activity(.inProgress, minutesAgo: 1, terminal: running), .working)
        XCTAssertEqual(activity(.inProgress, minutesAgo: 30, terminal: running), .waitingForYou, "Likely asks you")
        XCTAssertEqual(
            activity(.inProgress, minutesAgo: 1, terminal: .init(needsAttention: true, isRunningCommand: true)),
            .waitingForYou,
            "The terminal asked for attention"
        )
        XCTAssertNil(activity(.finished, minutesAgo: 30, terminal: quit), "The agent quit")
    }

    // MARK: - Listing

    func testListingPutsActiveAndPinnedChatsFirstAndFoldsDoneAndHiddenOnes() {
        var working = makeChat(id: "working")
        working.activity = .working
        var automatic = makeChat(id: "review", kind: .automatic)
        automatic.activity = .working
        var pinned = makeChat(id: "pinned")
        pinned.mark = .pinned
        var done = makeChat(id: "done")
        done.mark = .done
        var hidden = makeChat(id: "hidden")
        hidden.mark = .hidden
        let plain = makeChat(id: "plain")
        let elsewhere = makeChat(id: "elsewhere", folder: "/Projects/Other/Tool")
        let chats = [working, automatic, pinned, done, hidden, plain, elsewhere]
        let workspace = URL(fileURLWithPath: "/Projects", isDirectory: true)

        var scope = AgentChatGrouping.Scope(tool: .claude, workspaceRoot: workspace, includingOutside: false)
        var listing = AgentChatGrouping.listing(of: chats, in: scope)
        XCTAssertEqual(listing.running.map(\.sessionID), ["working"])
        XCTAssertEqual(listing.pinned.map(\.sessionID), ["pinned"])
        XCTAssertEqual(listing.hiddenCount, 1)
        let app = listing.groups.first { $0.title == "App" }
        XCTAssertEqual(Set(app?.chats.map(\.sessionID) ?? []), ["plain"])
        XCTAssertEqual(app?.done.map(\.sessionID), ["done"])
        XCTAssertEqual(app?.automatic.map(\.sessionID), ["review"])
        XCTAssertEqual(app?.hidden.count, 0)

        scope.showsHidden = true
        listing = AgentChatGrouping.listing(of: chats, in: scope)
        XCTAssertEqual(listing.hiddenCount, 0)
        XCTAssertEqual(listing.groups.first { $0.title == "App" }?.hidden.map(\.sessionID), ["hidden"])

        // Only one folder's chats.
        scope.folder = URL(fileURLWithPath: "/Projects/Other", isDirectory: true)
        listing = AgentChatGrouping.listing(of: chats, in: scope)
        XCTAssertEqual(listing.groups.flatMap(\.chats).map(\.sessionID), ["elsewhere"])
        XCTAssertTrue(listing.running.isEmpty)
        XCTAssertFalse(AgentChatGrouping.isInside(URL(fileURLWithPath: "/Projects/OtherThing"), scope.folder!))

        XCTAssertEqual(
            AgentChatGrouping.chatCount(of: chats, tool: .claude, workspaceRoot: workspace, includingOutside: true),
            5,
            "Hidden chats and sessions the tools ran aren't counted"
        )
    }

    // MARK: - The store

    @MainActor
    private func loadedStore(roots: AgentChatScanner.Roots, namesURL: URL) async -> AgentChatStore {
        let store = AgentChatStore(scanner: AgentChatScanner(roots: roots), namesURL: namesURL)
        store.terminalState = { _ in nil }
        store.refresh()
        let deadline = Date().addingTimeInterval(10)
        while store.lastScan == nil, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return store
    }

    private func writeClaudeChat(session: String, folder: URL, started: String, in projects: URL) throws -> URL {
        let url = projects.appending(path: "project/\(session).jsonl")
        try write([
            [
                "type": "user", "sessionId": session, "cwd": folder.path, "timestamp": started,
                "message": ["role": "user", "content": "Start"]
            ],
            [
                "type": "assistant", "sessionId": session, "timestamp": started,
                "message": ["role": "assistant", "stop_reason": "end_turn", "content": [["type": "text", "text": "Hi"]]]
            ]
        ], to: url)
        return url
    }

    @MainActor
    func testMarksAreKeptWithNamesAndOlderFilesStillLoad() async throws {
        let roots = AgentChatScanner.Roots(
            claudeProjects: root.appending(path: "claude/projects", directoryHint: .isDirectory),
            codex: root.appending(path: "codex", directoryHint: .isDirectory),
            agy: root.appending(path: "agy", directoryHint: .isDirectory)
        )
        let folder = root.appending(path: "Projects/App", directoryHint: .isDirectory)
        _ = try writeClaudeChat(
            session: "s1", folder: folder, started: "2026-11-17T10:00:00Z", in: roots.claudeProjects
        )
        let namesURL = root.appending(path: "names.json")
        // The first version kept names only.
        try JSONSerialization.data(withJSONObject: ["version": 1, "names": ["claude:s1": "Mine"]]).write(to: namesURL)

        let store = await loadedStore(roots: roots, namesURL: namesURL)
        let chat = try XCTUnwrap(store.chats.first)
        XCTAssertEqual(chat.displayName, "Mine")
        store.setMark(.pinned, for: chat)
        XCTAssertEqual(store.chats.first?.mark, .pinned)

        let reloaded = await loadedStore(roots: roots, namesURL: namesURL)
        XCTAssertEqual(reloaded.chats.first?.mark, .pinned)
        XCTAssertEqual(reloaded.chats.first?.displayName, "Mine")
        reloaded.setMark(nil, for: try XCTUnwrap(reloaded.chats.first))
        XCTAssertNil(reloaded.chats.first?.mark)
    }

    @MainActor
    func testNewChatsAreMatchedWithTheirTerminal() async throws {
        let roots = AgentChatScanner.Roots(
            claudeProjects: root.appending(path: "claude/projects", directoryHint: .isDirectory),
            codex: root.appending(path: "codex", directoryHint: .isDirectory),
            agy: root.appending(path: "agy", directoryHint: .isDirectory)
        )
        let folder = root.appending(path: "Projects/App", directoryHint: .isDirectory)
        let now = Date()
        func timestamp(_ date: Date) -> String {
            ISO8601DateFormatter().string(from: date)
        }
        _ = try writeClaudeChat(
            session: "old", folder: folder, started: timestamp(now.addingTimeInterval(-7_200)), in: roots.claudeProjects
        )
        let store = await loadedStore(roots: roots, namesURL: root.appending(path: "names.json"))
        let terminalID = UUID()
        var terminal = AgentChatActivity.TerminalState(needsAttention: false, isRunningCommand: true)
        store.terminalState = { $0 == terminalID ? terminal : nil }
        store.noteStarted(.claude, in: folder, terminalID: terminalID, at: now.addingTimeInterval(-60))

        _ = try writeClaudeChat(session: "new", folder: folder, started: timestamp(now), in: roots.claudeProjects)
        store.refresh()
        let deadline = Date().addingTimeInterval(10)
        while store.chats.count < 2, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let new = try XCTUnwrap(store.chats.first { $0.sessionID == "new" })
        XCTAssertEqual(new.terminalID, terminalID)
        XCTAssertEqual(new.activity, .waitingForYou, "It finished its turn, and the agent still runs")
        XCTAssertNil(store.chats.first { $0.sessionID == "old" }?.terminalID, "It started before the terminal")

        terminal.needsAttention = true
        store.updateActivity()
        XCTAssertEqual(store.chats.first { $0.sessionID == "new" }?.activity, .waitingForYou)

        // The agent quit: the chat no longer runs in the terminal.
        terminal = AgentChatActivity.TerminalState(needsAttention: false, isRunningCommand: false)
        store.updateActivity()
        XCTAssertNil(store.chats.first { $0.sessionID == "new" }?.terminalID)
    }
}
