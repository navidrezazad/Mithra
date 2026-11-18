//
//  AgentChatFilesTests.swift
//  CodeEditTests
//
//  Created by Claude on 18/11/2026.
//

import XCTest
@testable import CodeEdit

/// Tests for finding the files agents changed in their chats, and the committed versions to compare them with.
final class AgentChatFilesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "AgentChatFilesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ objects: [[String: Any]], to url: URL, append: Bool = false) throws {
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

    // MARK: - Files the agents changed

    func testFilesClaudeChanged() throws {
        let url = root.appending(path: "claude-files.jsonl")
        func tools(_ time: String, _ uses: [(String, String)]) -> [String: Any] {
            [
                "type": "assistant", "timestamp": time,
                "message": ["role": "assistant", "content": uses.map { name, path in
                    ["type": "tool_use", "name": name, "input": ["file_path": path]] as [String: Any]
                }]
            ]
        }
        try write([
            tools("2026-11-17T10:00:00Z", [("Read", "/p/Read.swift"), ("Edit", "/p/A.swift")]),
            ["type": "user", "message": ["role": "user", "content": "the text mentions \"file_path\" too"]],
            tools("2026-11-17T10:05:00Z", [("Write", "/p/B.swift"), ("Edit", "/p/A.swift")]),
            tools("2026-11-17T10:06:00Z", [("MultiEdit", "Sources/C.swift")])
        ], to: url)
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        let chat = AgentChat(
            tool: .claude, sessionID: "1", kind: .chat, title: "",
            folder: URL(fileURLWithPath: "/p", isDirectory: true), gitBranch: nil, started: nil,
            lastActive: Date(), fileURL: url, size: size, isArchived: false
        )
        let (changes, readUpTo) = AgentChatFiles.changes(in: chat)
        XCTAssertEqual(changes.map(\.url.path), ["/p/Sources/C.swift", "/p/A.swift", "/p/B.swift"])
        XCTAssertEqual(changes.first { $0.url.lastPathComponent == "A.swift" }?.count, 2)
        XCTAssertEqual(readUpTo, UInt64(size))

        // What a chat adds later is read on its own and added. A line the agent is still writing waits.
        try write([tools("2026-11-17T10:09:00Z", [("Edit", "/p/B.swift")])], to: url, append: true)
        let line = tools("2026-11-17T10:10:00Z", [("Write", "/p/D.swift")])
        let unfinished = try JSONSerialization.data(withJSONObject: line)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: unfinished)
        let added = AgentChatFiles.changes(in: chat, from: readUpTo)
        XCTAssertEqual(added.changes.map(\.url.path), ["/p/B.swift"], "Not the line without its newline yet")
        let merged = AgentChatFiles.merge(changes, added.changes)
        XCTAssertEqual(merged.first?.url.path, "/p/B.swift")
        XCTAssertEqual(merged.first?.count, 2)

        try handle.write(contentsOf: Data("\n".utf8))
        try handle.close()
        let finished = AgentChatFiles.changes(in: chat, from: added.readUpTo)
        XCTAssertEqual(finished.changes.map(\.url.path), ["/p/D.swift"], "Read once, whole")
    }

    func testFilesCodexChanged() throws {
        func fileChange(_ changes: [String: Any], status: String = "completed") -> [String: Any] {
            [
                "type": "event_msg", "timestamp": "2026-11-17T10:00:00Z",
                "payload": [
                    "type": "item_completed",
                    "item": ["type": "FileChange", "status": status, "changes": changes]
                ]
            ]
        }
        let lines: [[String: Any]] = [
            fileChange(["/p/New.swift": ["type": "add", "content": "x"]]),
            fileChange(["/p/Old.swift": ["type": "update", "unified_diff": "", "move_path": "/p/Moved.swift"]]),
            fileChange(["/p/Gone.swift": ["type": "delete", "content": "x"]]),
            fileChange(["/p/Failed.swift": ["type": "add", "content": "x"]], status: "failed"),
            // Older sessions.
            [
                "type": "event_msg",
                "payload": [
                    "type": "patch_apply_end", "success": true, "changes": ["/p/Patched.swift": ["update": [:]]]
                ]
            ]
        ]
        let found = lines.flatMap { AgentChatFiles.codexChanges($0) }
        XCTAssertEqual(
            found.map(\.path),
            ["/p/New.swift", "/p/Old.swift", "/p/Moved.swift", "/p/Gone.swift", "/p/Patched.swift"]
        )
        XCTAssertEqual(found.map(\.isDeletion), [false, true, false, true, false])
    }

    func testReadingFromAnOffsetSkipsThePartLine() throws {
        let url = root.appending(path: "lines.jsonl")
        try "first\nsecond\nthird\n".write(to: url, atomically: true, encoding: .utf8)
        func lines(from offset: UInt64) -> [String] {
            var lines: [String] = []
            JSONLines.forEachLine(in: url, from: offset, limit: 1_000) { line in
                lines.append(String(bytes: line, encoding: .utf8) ?? "")
                return true
            }
            return lines
        }
        XCTAssertEqual(lines(from: 0), ["first", "second", "third"])
        XCTAssertEqual(lines(from: 2), ["second", "third"])
        XCTAssertEqual(lines(from: 6), ["second", "third"], "At the start of a line, the line is read")
    }

    // MARK: - Committed versions

    private func git(_ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = folder
        process.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"]
            + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
    }

    func testCommittedVersionOfAFile() throws {
        let repository = root.appending(path: "repo with space", directoryHint: .isDirectory)
        let sources = repository.appending(path: "Sources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let file = sources.appending(path: "Main.swift")
        try "committed\n".write(to: file, atomically: true, encoding: .utf8)
        try git(["init", "-q"], in: repository)
        try git(["add", "."], in: repository)
        try git(["commit", "-q", "-m", "First"], in: repository)
        try "changed\n".write(to: file, atomically: true, encoding: .utf8)

        XCTAssertEqual(CommittedFileVersion.text(of: file), .success("committed\n"))
        let new = sources.appending(path: "New.swift")
        try "new".write(to: new, atomically: true, encoding: .utf8)
        XCTAssertEqual(CommittedFileVersion.text(of: new), .failure(.notCommitted))
        let outside = root.appending(path: "outside/Note.md")
        XCTAssertEqual(CommittedFileVersion.gitFolder(above: outside.deletingLastPathComponent()), nil)
    }
}
