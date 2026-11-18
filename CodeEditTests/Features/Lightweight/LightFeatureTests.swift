//
//  LightFeatureTests.swift
//  CodeEditTests
//
//  Created by Claude on 17/11/2026.
//

import XCTest
@testable import CodeEdit

/// Tests for terminal file references and output capture, Markdown tables, task boxes and heading links, the
/// line diff behind "Show Changes Made on Disk…", and recent files.
final class LightFeatureTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "LightFeatureTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let sources = folder.appending(path: "Sources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try "struct App {}".write(to: folder.appending(path: "Sources/App.swift"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Terminal file references

    func testFindsFileReferencesInOutput() {
        let line = "error: Sources/App.swift:42:7: missing return (see `Docs/notes.md#L3`)."
        let reference = TerminalFileReference.find(in: line, at: 12)
        XCTAssertEqual(reference, TerminalFileReference(path: "Sources/App.swift", line: 42, column: 7))
        XCTAssertEqual(
            TerminalFileReference.find(in: line, at: 55),
            TerminalFileReference(path: "Docs/notes.md", line: 3, column: nil)
        )
        XCTAssertNil(TerminalFileReference.find(in: line, at: 5), "A word without a folder or extension")
        XCTAssertNil(TerminalFileReference.find(in: "open https://example.com/a.html", at: 10))
        XCTAssertEqual(
            TerminalFileReference.find(in: "--file=Sources/App.swift", at: 3),
            TerminalFileReference(path: "Sources/App.swift", line: nil, column: nil)
        )
    }

    func testResolvesRelativeAndGitDiffPaths() throws {
        let expected = folder.appending(path: "Sources/App.swift").standardizedFileURL
        let relative = try XCTUnwrap(TerminalFileReference.parse("Sources/App.swift:3"))
        XCTAssertEqual(relative.resolve(relativeTo: [folder])?.path, expected.path)
        let fromDiff = try XCTUnwrap(TerminalFileReference.parse("b/Sources/App.swift"))
        XCTAssertEqual(fromDiff.resolve(relativeTo: [folder])?.path, expected.path)
        let missing = try XCTUnwrap(TerminalFileReference.parse("Sources/Missing.swift"))
        XCTAssertNil(missing.resolve(relativeTo: [folder]))
        let folderReference = try XCTUnwrap(TerminalFileReference.parse("Sources/"))
        XCTAssertNil(folderReference.resolve(relativeTo: [folder]), "Folders aren't opened")
    }

    func testDroppedPathsAreEscapedLikeTerminal() {
        XCTAssertEqual(TerminalFileReference.shellEscaped("/Users/me/notes.md"), "/Users/me/notes.md")
        XCTAssertEqual(
            TerminalFileReference.shellEscaped("/Users/me/Mobile Documents/it's (1).md"),
            "/Users/me/Mobile\\ Documents/it\\'s\\ \\(1\\).md"
        )
        XCTAssertEqual(TerminalFileReference.shellEscaped("/tmp/a\nb"), "'/tmp/a\nb'")
    }

    @MainActor
    func testCommandClickFindsTheFileUnderThePointer() throws {
        let view = CELocalShellTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        view.startDirectory = folder
        view.feed(text: "ok\r\nsee Sources/App.swift:12 for details\r\n")
        let cell = view.cellSize
        // Row 1, column 8 is inside the path.
        let point = NSPoint(x: cell.width * 8.5, y: view.bounds.height - cell.height * 1.5)
        let (reference, url) = try XCTUnwrap(view.fileReference(at: point))
        XCTAssertEqual(reference.line, 12)
        XCTAssertEqual(url.lastPathComponent, "App.swift")
        XCTAssertNil(view.fileReference(at: NSPoint(x: cell.width * 0.5, y: view.bounds.height - cell.height * 0.5)))
    }

    // MARK: - Terminal output capture

    func testCapturesTheLastCommandsOutput() {
        var capture = TerminalOutputCapture()
        let output = "\u{1B}]133;C\u{07}building\r\nprogress 10%\rprogress 100%\r\n\u{1B}[32mdone\u{1B}[0m\r\n"
            + "\u{1B}]133;D;0\u{07}prompt $ "
        let bytes = Array(output.utf8)
        // Delivered in small pieces, so marks are split across chunks.
        for start in stride(from: 0, to: bytes.count, by: 5) {
            capture.consume(bytes[start..<min(start + 5, bytes.count)])
        }
        XCTAssertEqual(capture.lastOutput, "building\nprogress 100%\ndone")
        XCTAssertFalse(capture.lastOutputWasTruncated)

        capture.consume(Array("\u{1B}]133;C\u{07}second\r\n\u{1B}]133;D;1\u{07}".utf8)[...])
        XCTAssertEqual(capture.lastOutput, "second")
    }

    func testOutputWithoutShellIntegrationIsNotCaptured() {
        var capture = TerminalOutputCapture()
        capture.consume(Array("plain output\r\n\u{1B}[1mbold\u{1B}[0m\r\n".utf8)[...])
        XCTAssertNil(capture.lastOutput)
    }

    @MainActor
    func testTerminalViewKeepsLastOutput() {
        let view = CELocalShellTerminalView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        view.dataReceived(slice: Array("\u{1B}]133;C\u{07}hello\r\n\u{1B}]133;D;0\u{07}".utf8)[...])
        XCTAssertEqual(view.outputCapture.lastOutput, "hello")
    }

    // MARK: - Markdown tables

    func testFormatsTablesAndMovesBetweenCells() throws {
        let note = "Intro\n\n| Name | Score |\n|:--|--:|\n| alpha | 1 |\n| 日本 | 22 |\n\nAfter"
        let text = note as NSString
        let location = text.range(of: "alpha").location
        let table = try XCTUnwrap(MarkdownTableFormatter.table(in: text, at: location))
        XCTAssertEqual(table.alignments, [.left, .right])
        XCTAssertEqual(table.rows.count, 4)

        let formatted = MarkdownTableFormatter.format(table)
        XCTAssertEqual(formatted.text, """
        | Name  | Score |
        | :---- | ----: |
        | alpha |     1 |
        | 日本  |    22 |
        """)
        let nameCell = formatted.cellRanges[2][0]
        XCTAssertEqual((formatted.text as NSString).substring(with: nameCell), "alpha")

        let cell = MarkdownTableFormatter.cell(at: location, in: table, text: text)
        XCTAssertEqual(cell, .init(row: 2, column: 0))
        XCTAssertEqual(MarkdownTableFormatter.neighbor(of: cell, in: table, backwards: false), .init(row: 2, column: 1))
        XCTAssertEqual(
            MarkdownTableFormatter.neighbor(of: .init(row: 0, column: 1), in: table, backwards: false),
            .init(row: 2, column: 0),
            "Tab skips the delimiter row"
        )
        XCTAssertNil(MarkdownTableFormatter.neighbor(of: .init(row: 3, column: 1), in: table, backwards: false))
        XCTAssertEqual(
            MarkdownTableFormatter.neighbor(of: .init(row: 2, column: 0), in: table, backwards: true),
            .init(row: 0, column: 1)
        )
        XCTAssertNil(MarkdownTableFormatter.table(in: text, at: 2), "Not in a table")
    }

    func testEscapedPipesStayInTheirCell() {
        XCTAssertEqual(MarkdownTableFormatter.cells("| a \\| b | c |"), ["a \\| b", "c"])
        XCTAssertNil(MarkdownTableFormatter.delimiterAlignments("| a | b |"))
    }

    // MARK: - Task boxes and heading links

    func testTogglesTheClickedTaskBox() throws {
        let note = "# Plan\n\n- [ ] first\n- [x] second\n  - [ ] nested\n> - [ ] quoted\n" as NSString
        let second = try XCTUnwrap(MarkdownTaskList.toggle(in: note, firstLine: 2, lineCount: 3, index: 1))
        XCTAssertEqual(note.substring(with: second.range), "[x]")
        XCTAssertEqual(second.replacement, "[ ]")
        let nested = try XCTUnwrap(MarkdownTaskList.toggle(in: note, firstLine: 2, lineCount: 3, index: 2))
        XCTAssertEqual(nested.replacement, "[x]")
        XCTAssertNotNil(MarkdownTaskList.toggle(in: note, firstLine: 5, lineCount: 1, index: 0), "In a quote")
        XCTAssertNil(MarkdownTaskList.toggle(in: note, firstLine: 2, lineCount: 3, index: 3))
    }

    func testHeadingLinksUseThePreviewsIDs() {
        let note = """
        # Results & Discussion
        text
        ## Results & Discussion
        ```
        # not a heading
        ```
        Setext Title
        ============
        ### [Linked](https://example.com) *step* 2
        """
        XCTAssertEqual(MarkdownHeadingAnchors.slug("Results & Discussion"), "results--discussion")
        XCTAssertEqual(MarkdownHeadingAnchors.line(forFragment: "results--discussion", in: note), 0)
        XCTAssertEqual(MarkdownHeadingAnchors.line(forFragment: "results--discussion-1", in: note), 2)
        XCTAssertEqual(MarkdownHeadingAnchors.line(forFragment: "setext-title", in: note), 6)
        XCTAssertEqual(MarkdownHeadingAnchors.line(forFragment: "linked-step-2", in: note), 8)
        XCTAssertNil(MarkdownHeadingAnchors.line(forFragment: "not-a-heading", in: note))
        XCTAssertEqual(MarkdownHeadingAnchors.line(forFragment: "L4", in: note), 3)
    }

    // MARK: - Show Changes Made on Disk

    func testLineDiffKeepsContextAroundChanges() throws {
        let old = (1...20).map { "line \($0)" }.joined(separator: "\n")
        var newLines = (1...20).map { "line \($0)" }
        newLines[9] = "line ten"
        newLines.append("line 21")
        let diff = try XCTUnwrap(TextDiff(old: old, new: newLines.joined(separator: "\n"), context: 2))
        XCTAssertEqual(diff.addedCount, 2)
        XCTAssertEqual(diff.removedCount, 1)

        let kinds = diff.lines.map { line -> String in
            switch line.kind {
            case .unchanged: return "="
            case .added: return "+"
            case .removed: return "-"
            case .skipped(let count): return "…\(count)"
            }
        }
        XCTAssertEqual(kinds, ["…7", "=", "=", "-", "+", "=", "=", "…6", "=", "=", "+"])
        XCTAssertEqual(diff.lines.first { if case .removed = $0.kind { return true }; return false }?.oldNumber, 10)

        let same = try XCTUnwrap(TextDiff(old: old, new: old))
        XCTAssertTrue(same.lines.isEmpty)
    }

    // MARK: - Recent files

    @MainActor
    func testRecentFilesAreMostRecentFirstAndCapped() throws {
        let workspace = try WorkspaceDocument(for: folder, withContentsOf: folder, ofType: "")
        let app = folder.appending(path: "Sources/App.swift")
        let other = folder.appending(path: "other.md")
        try "x".write(to: other, atomically: true, encoding: .utf8)

        workspace.noteRecentFile(app)
        workspace.noteRecentFile(other)
        workspace.noteRecentFile(app)
        XCTAssertEqual(workspace.recentFileURLs.map(\.lastPathComponent), ["App.swift", "other.md"])

        for index in 0..<40 {
            workspace.noteRecentFile(folder.appending(path: "gone-\(index).md"))
        }
        XCTAssertEqual(workspace.recentFileURLs.count, WorkspaceDocument.maximumRecentFiles)
        XCTAssertTrue(workspace.existingRecentFiles.isEmpty, "Files that no longer exist aren't listed")
    }
}
