//
//  RemoteAccessAndTerminalAlertTests.swift
//  CodeEditTests
//
//  Created by Claude on 17/11/2026.
//

import Network
import XCTest
@testable import CodeEdit

/// Tests that go through the real code paths: the remote bridge over a TCP connection, the terminal's escape
/// sequence handling, and Open Quickly end to end.
final class RemoteAccessAndTerminalAlertTests: XCTestCase {
    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await condition()
    }

    // MARK: - Remote bridge

    @MainActor
    func testRemoteAccessIsOffByDefaultAndLocksAfterWrongPasscodes() async throws {
        XCTAssertFalse(SettingsData.GeneralSettings().isRemoteAccessEnabled)

        // The installed app writes the same endpoint file; it's put back afterwards.
        let endpointFile = URL(fileURLWithPath: "/tmp/codeeditv2-remote-endpoint.txt")
        let savedEndpoint = try? Data(contentsOf: endpointFile)
        let previousSetting = Settings[\.general].isRemoteAccessEnabled
        let bridge = TerminalRemoteBridge.shared
        bridge.followSettings()

        Settings[\.general].isRemoteAccessEnabled = true
        let isListening = await waitUntil { bridge.listeningPort != 0 }
        XCTAssertTrue(isListening)

        let client = LineClient(port: bridge.listeningPort)
        try await client.connect()
        let hello = try await client.receive(type: "hello")
        XCTAssertEqual(hello["authenticated"] as? Bool, false)

        for attempt in 1...5 {
            try await client.send(["type": "authenticate", "token": "wrong-\(attempt)"])
            let reply = try await client.receive(type: "error")
            XCTAssertEqual(reply["message"] as? String, "Invalid passcode.")
        }
        // From the fifth wrong passcode on, sign-in is locked, even with the right passcode.
        try await client.send(["type": "authenticate", "token": TerminalRemoteBridge.currentPasscode()])
        let locked = try await client.receive(type: "error")
        XCTAssertTrue((locked["message"] as? String ?? "").hasPrefix("Too many wrong passcodes"))

        // Turning remote access off closes the port.
        Settings[\.general].isRemoteAccessEnabled = false
        let stopped = await waitUntil { bridge.listeningPort == 0 }
        XCTAssertTrue(stopped)

        Settings[\.general].isRemoteAccessEnabled = previousSetting
        if let savedEndpoint {
            try? savedEndpoint.write(to: endpointFile)
        }
    }

    // MARK: - Terminal escape sequences

    @MainActor
    func testTerminalReportsCommandsAndNotificationRequests() {
        let view = CELocalShellTerminalView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        var activities: [String] = []
        view.activityHandler = { activity in
            switch activity {
            case .commandStarted:
                activities.append("started")
            case let .commandLine(line, _):
                activities.append("command \(line)")
            case .commandFinished(let exitStatus):
                activities.append("finished \(exitStatus.map(String.init) ?? "?")")
            case let .notification(title, body):
                activities.append("notify \(title ?? "-"): \(body)")
            case .bell:
                activities.append("bell")
            case .shown:
                break
            }
        }

        // Shell integration names the terminal after the command line right after the command starts; later titles
        // are the program's own.
        let output = "\u{1B}]133;C\u{07}" + "\u{1B}]0;make build\u{07}" + "building...\r\n"
            + "\u{1B}]0;Building 50%\u{07}" + "\u{1B}]133;D;2\u{07}"
            + "\u{1B}]9;Build finished\u{07}"
            + "\u{1B}]9;4;1;50\u{07}" // ConEmu progress, not a notification
            + "\u{1B}]777;notify;Agent;Needs approval\u{07}"
        view.feed(byteArray: Array(output.utf8)[...])

        XCTAssertEqual(activities, [
            "started",
            "command make build",
            "finished 2",
            "notify -: Build finished",
            "notify Agent: Needs approval"
        ])
    }

    // MARK: - Open Quickly

    @MainActor
    func testOpenQuicklyFindsFilesAndSkipsHiddenAndDependencyFolders() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "OpenQuicklyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["README.md", "docs/notes-readme.txt", ".hidden/README.md", "node_modules/pkg/README.md"] {
            let url = root.appending(path: path)
            let folder = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "x".write(to: url, atomically: true, encoding: .utf8)
        }

        let model = OpenQuicklyViewModel(fileURL: root)
        model.query = "readme"
        model.fetchResults()
        let found = await waitUntil(20) { model.searchResults.count >= 2 }
        XCTAssertTrue(found)

        let rootPath = ExpandedFolderSearchIndex.canonicalFolder(root).path
        let names = model.searchResults.map { result in
            let path = ExpandedFolderSearchIndex.canonicalFolder(result.fileURL).path
            return path.replacingOccurrences(of: rootPath + "/", with: "")
        }
        XCTAssertEqual(Set(names), ["README.md", "docs/notes-readme.txt"])
    }
}

/// A newline-delimited JSON client for the remote bridge.
private final class LineClient {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "RemoteAccessAndTerminalAlertTests.LineClient")
    private var buffer = Data()

    init(port: UInt16) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? 0, using: .tcp)
    }

    deinit {
        connection.cancel()
    }

    func connect() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var didResume = false
            connection.stateUpdateHandler = { state in
                guard !didResume else { return }
                switch state {
                case .ready:
                    didResume = true
                    continuation.resume()
                case .failed(let error), .waiting(let error):
                    didResume = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ message: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: message) + Data([0x0A])
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    /// The next message of the given type, skipping others.
    func receive(type: String) async throws -> [String: Any] {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[..<newline]
                buffer.removeSubrange(...newline)
                if let message = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                   message["type"] as? String == type {
                    return message
                }
                continue
            }
            buffer += try await receiveChunk()
        }
    }

    private func receiveChunk() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error ?? NWError.posix(isComplete ? .ECONNRESET : .EIO))
                }
            }
        }
    }
}
