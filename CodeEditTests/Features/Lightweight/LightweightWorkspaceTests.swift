//
//  LightweightWorkspaceTests.swift
//  CodeEditTests
//
//  Created by Claude on 17/11/2026.
//

import XCTest
@testable import CodeEdit

/// Tests for the parts that keep large workspaces light: file system event summaries, forgetting collapsed folders,
/// Open Quickly's Spotlight patterns and filtering, and terminal alerts.
final class LightweightWorkspaceTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "LightweightWorkspaceTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - File system events

    func testEventSummaryReducesBurstsToFoldersAndGitFlags() {
        let workspace = "/work"
        let events: [DirectoryEventStream.Event] = (0..<1_000).map {
            .init(path: "/work/logs/run-\($0).txt", eventType: .itemCreated)
        } + [
            .init(path: "/work/src/main.swift", eventType: .itemModified),
            .init(path: "/work/.git/index", eventType: .itemModified),
            .init(path: "/work/.git/HEAD.lock", eventType: .itemCreated),
            .init(path: "/work/.git/refs/heads/main", eventType: .itemModified)
        ]
        let summary = FileSystemEventSummary(events: events, workspacePath: workspace)
        // A thousand new files in one folder are one folder to update.
        XCTAssertEqual(summary.changedFolders, ["/work/logs", "/work/.git"])
        XCTAssertTrue(summary.workingTreeChanged)
        XCTAssertTrue(summary.gitIndexChanged)
        XCTAssertTrue(summary.gitHeadChanged)
        XCTAssertTrue(summary.gitBranchesChanged)
        XCTAssertFalse(summary.gitStashChanged)
        XCTAssertFalse(summary.gitFolderChanged)
    }

    func testEventSummaryIgnoresDependencyFoldersForGit() {
        let summary = FileSystemEventSummary(
            events: [
                .init(path: "/work/app/node_modules/pkg/index.js", eventType: .itemModified),
                .init(path: "/work/research/venv/lib/site.py", eventType: .itemModified),
                .init(path: "/work/nested/.git/index", eventType: .itemModified)
            ],
            workspacePath: "/work"
        )
        XCTAssertFalse(summary.workingTreeChanged)
        XCTAssertFalse(summary.gitIndexChanged, "Only the workspace's own repository counts")
        XCTAssertFalse(summary.hasChanges)
    }

    // MARK: - Forgetting collapsed folders

    func testUnloadingCollapsedFolderForgetsItsItems() throws {
        let folder = root.appending(path: "Project", directoryHint: .isDirectory)
        let sourcesFolder = folder.appending(path: "Sources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourcesFolder, withIntermediateDirectories: true)
        try "a".write(to: folder.appending(path: "Sources/a.swift"), atomically: true, encoding: .utf8)
        try "b".write(to: folder.appending(path: "b.md"), atomically: true, encoding: .utf8)

        let fileManager = CEWorkspaceFileManager(
            folderUrl: root,
            ignoredFilesAndFolders: [],
            sourceControlManager: nil
        )
        let project = try XCTUnwrap(fileManager.getFile(folder.path))
        let sources = try XCTUnwrap(fileManager.childrenOfFile(project)?.first { $0.name == "Sources" })
        XCTAssertEqual(fileManager.childrenOfFile(sources)?.map(\.name), ["a.swift"])
        let itemsBefore = fileManager.flattenedFileItems.count

        // A kept file inside keeps the folder loaded.
        XCTAssertFalse(fileManager.unloadChildren(of: project, keeping: [folder.appending(path: "b.md").path]))
        XCTAssertEqual(fileManager.flattenedFileItems.count, itemsBefore)

        XCTAssertTrue(fileManager.unloadChildren(of: project, keeping: []))
        XCTAssertEqual(fileManager.flattenedFileItems.count, itemsBefore - 3)
        XCTAssertNil(fileManager.childrenMap[project.id])
        XCTAssertNil(fileManager.flattenedFileItems[sources.id])

        // Expanding again lists it again.
        XCTAssertEqual(fileManager.childrenOfFile(project)?.map(\.name).sorted(), ["Sources", "b.md"])

        // The workspace root is never forgotten.
        XCTAssertFalse(fileManager.unloadChildren(of: fileManager.workspaceItem, keeping: []))
    }

    // MARK: - Open Quickly

    func testSpotlightPatterns() {
        XCTAssertEqual(SpotlightFileSearch.containsPattern(for: "read me"), "*read me*")
        XCTAssertEqual(SpotlightFileSearch.subsequencePattern(for: "tr mb"), "*t*r*m*b*")
        XCTAssertEqual(SpotlightFileSearch.containsPattern(for: "a*b?c\\"), "*a\\*b\\?c\\\\*")
        XCTAssertEqual(SpotlightFileSearch.exactPattern(for: "notes?.md"), "notes\\?.md")
    }

    func testOpenQuicklyLeavesOutHiddenAndDependencyFolders() {
        let workspace = URL(fileURLWithPath: "/Users/me/Projects", isDirectory: true)
        let listed = OpenQuicklyViewModel.listedFiles([
            "/Users/me/Projects/app/README.md",
            "/Users/me/Projects/app/.env",
            "/Users/me/Projects/app/.git/HEAD",
            "/Users/me/Projects/app/node_modules/pkg/README.md",
            "/Users/me/Projects/ml/venv/lib/python3.12/site-packages/numpy/README.txt",
            "/Users/me/Elsewhere/README.md"
        ], in: workspace)
        XCTAssertEqual(listed.map(\.path), ["/Users/me/Projects/app/README.md", "/Users/me/Projects/app/.env"])

        // Real paths from Spotlight come back under the path the workspace was opened with.
        let linked = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let mapped = OpenQuicklyViewModel.listedFiles(["/private/tmp/notes/todo.md"], in: linked)
        XCTAssertEqual(mapped.map(\.path), ["/tmp/notes/todo.md"])
    }

    // MARK: - Terminal alerts

    func testTerminalAlertsOnlyForLongCommandsInBackgroundTerminals() {
        let previousSetting = Settings[\.terminal].alertsForBackgroundTerminals
        defer { Settings[\.terminal].alertsForBackgroundTerminals = previousSetting }
        Settings[\.terminal].alertsForBackgroundTerminals = true

        let monitor = TerminalActivityMonitor()
        let terminal = UUID()
        let start = Date()

        // A quick command doesn't alert.
        monitor.record(.commandStarted, in: terminal, title: "zsh", isVisible: false, now: start)
        monitor.record(
            .commandFinished(exitStatus: 0), in: terminal, title: "zsh", isVisible: false,
            now: start.addingTimeInterval(3)
        )
        XCTAssertFalse(monitor.needsAttention.contains(terminal))

        // A long one in a terminal someone is looking at doesn't either.
        monitor.record(.commandStarted, in: terminal, title: "zsh", isVisible: true, now: start)
        monitor.record(
            .commandFinished(exitStatus: 0), in: terminal, title: "zsh", isVisible: true,
            now: start.addingTimeInterval(60)
        )
        XCTAssertFalse(monitor.needsAttention.contains(terminal))

        // A long one in the background does, until the terminal is shown.
        monitor.record(.commandStarted, in: terminal, title: "zsh", isVisible: false, now: start)
        monitor.record(
            .commandFinished(exitStatus: 1), in: terminal, title: "zsh", isVisible: false,
            now: start.addingTimeInterval(60)
        )
        XCTAssertTrue(monitor.needsAttention.contains(terminal))
        monitor.record(.shown, in: terminal, title: "zsh", isVisible: true)
        XCTAssertFalse(monitor.needsAttention.contains(terminal))
    }

    func testTerminalsReportWhetherACommandRuns() {
        let monitor = TerminalActivityMonitor()
        let terminal = UUID()
        XCTAssertNil(monitor.isRunningCommand(terminal), "Without shell integration, it isn't known")
        monitor.record(.commandFinished(exitStatus: 0), in: terminal, title: "zsh", isVisible: true)
        XCTAssertNil(monitor.isRunningCommand(terminal), "A prompt's mark alone says nothing")
        XCTAssertNil(monitor.commandNumber(terminal))
        monitor.record(.commandStarted, in: terminal, title: "zsh", isVisible: true)
        XCTAssertEqual(monitor.isRunningCommand(terminal), true)
        XCTAssertEqual(monitor.commandNumber(terminal), 1)
        monitor.record(.commandFinished(exitStatus: 0), in: terminal, title: "zsh", isVisible: true)
        XCTAssertEqual(monitor.isRunningCommand(terminal), false)
        monitor.record(.commandStarted, in: terminal, title: "zsh", isVisible: true)
        XCTAssertEqual(monitor.commandNumber(terminal), 2, "Each command has its own number")
        monitor.forget(terminal)
        XCTAssertNil(monitor.isRunningCommand(terminal))
        XCTAssertNil(monitor.commandNumber(terminal))
    }

    func testTerminalBellsAreRateLimitedAndRespectTheSetting() {
        let previousSetting = Settings[\.terminal].alertsForBackgroundTerminals
        defer { Settings[\.terminal].alertsForBackgroundTerminals = previousSetting }
        Settings[\.terminal].alertsForBackgroundTerminals = true

        let monitor = TerminalActivityMonitor()
        let terminal = UUID()
        let start = Date()

        monitor.record(.bell, in: terminal, title: "claude", isVisible: false, now: start)
        XCTAssertTrue(monitor.needsAttention.contains(terminal))
        monitor.record(.shown, in: terminal, title: "claude", isVisible: true)

        // Another bell within the limit doesn't alert again; one after it does.
        monitor.record(.bell, in: terminal, title: "claude", isVisible: false, now: start.addingTimeInterval(5))
        XCTAssertFalse(monitor.needsAttention.contains(terminal))
        monitor.record(
            .notification(title: nil, body: "Waiting for approval"), in: terminal, title: "claude", isVisible: false,
            now: start.addingTimeInterval(TerminalActivityMonitor.minimumAlertInterval)
        )
        XCTAssertTrue(monitor.needsAttention.contains(terminal))
        monitor.forget(terminal)
        XCTAssertFalse(monitor.needsAttention.contains(terminal))

        Settings[\.terminal].alertsForBackgroundTerminals = false
        monitor.record(.bell, in: terminal, title: "claude", isVisible: false, now: start.addingTimeInterval(600))
        XCTAssertFalse(monitor.needsAttention.contains(terminal))
    }

    func testDurationDescriptions() {
        XCTAssertFalse(TerminalActivityMonitor.describe(45).isEmpty)
        XCTAssertNotEqual(TerminalActivityMonitor.describe(133), TerminalActivityMonitor.describe(45))
    }
}
