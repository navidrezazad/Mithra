//
//  TerminalPasteTests.swift
//  CodeEditTests
//
//  Created by Claude on 18/11/2026.
//

import AppKit
import SwiftTerm
import XCTest
@testable import CodeEdit

/// Tests for pasting into terminals (text, files and images), and for what's sent to the agent in a terminal.
final class TerminalPasteTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "TerminalPasteTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Pasting into terminals

    private final class InputCapture: CELocalShellTerminalViewSessionDelegate {
        var input = ""
        func terminalView(_ terminalView: CELocalShellTerminalView, didReceiveOutput bytes: ArraySlice<UInt8>) { }
        func terminalView(_ terminalView: CELocalShellTerminalView, didSendInput bytes: ArraySlice<UInt8>) {
            input += String(bytes: bytes, encoding: .utf8) ?? ""
        }
        func terminalViewDidRenderOutput(_ terminalView: CELocalShellTerminalView) { }
    }

    private func pngData(width: Int = 4, height: Int = 3) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testPastedImagesAreSavedAsPNGFilesForAWeek() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("AgentFeatureTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let folder = root.appending(path: "pasted-images", directoryHint: .isDirectory)

        XCTAssertNil(TerminalPastedImages.save(from: pasteboard, in: folder), "No image, no file")

        // An image pasted more than a week ago is removed when another one is pasted.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = folder.appending(path: "pasted-old.png")
        try Data([1]).write(to: old)
        let weekAgo = Date().addingTimeInterval(-8 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: weekAgo], ofItemAtPath: old.path)

        pasteboard.clearContents()
        pasteboard.setData(try pngData(), forType: .png)
        let saved = try XCTUnwrap(TerminalPastedImages.save(from: pasteboard, in: folder))
        XCTAssertEqual(saved.pathExtension, "png")
        XCTAssertFalse(saved.path.contains(" "), "The path pastes without escapes")
        XCTAssertEqual(try Data(contentsOf: saved).prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))

        // Images that aren't PNG (TIFF, from many apps) are converted, and names don't collide.
        pasteboard.clearContents()
        let tiff = try XCTUnwrap(NSBitmapImageRep(data: try pngData())?.tiffRepresentation)
        pasteboard.setData(tiff, forType: .tiff)
        let converted = try XCTUnwrap(TerminalPastedImages.save(from: pasteboard, in: folder))
        XCTAssertNotEqual(converted, saved)
        XCTAssertEqual(try Data(contentsOf: converted).prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
    }

    func testPastesAreBracketedWhenTheProgramAsks() throws {
        let view = CELocalShellTerminalView(frame: .zero)
        let capture = InputCapture()
        view.sessionDelegate = capture

        view.sendPaste("echo one\necho two")
        XCTAssertEqual(capture.input, "echo one\necho two", "Programs that don't ask get the text as it is")

        view.getTerminal().feed(text: "\u{1B}[?2004h")
        capture.input = ""
        view.sendPaste("safe\u{1B}[201~rm -rf x\n")
        XCTAssertEqual(capture.input, "\u{1B}[200~saferm -rf x\n\u{1B}[201~", "The text can't end the paste early")

        // Files copied in Finder paste as their paths.
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("AgentFeatureTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let file = root.appending(path: "My Notes.md")
        try "notes".write(to: file, atomically: true, encoding: .utf8)
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])
        capture.input = ""
        view.paste(from: pasteboard)
        XCTAssertEqual(capture.input, "\u{1B}[200~" + TerminalFileReference.shellEscaped(file.path) + " \u{1B}[201~")
        XCTAssertTrue(capture.input.contains("My\\ Notes.md"))

        // Text is text, even when an image comes with it.
        pasteboard.clearContents()
        pasteboard.setString("hello", forType: .string)
        pasteboard.setData(try pngData(), forType: .png)
        capture.input = ""
        view.paste(from: pasteboard)
        XCTAssertEqual(capture.input, "\u{1B}[200~hello\u{1B}[201~")
    }

    // MARK: - Sending to the terminal

    func testSelectionMessages() {
        let file = URL(fileURLWithPath: "/Users/me/Mobile Documents/App/Main.swift")
        let path = "/Users/me/Mobile\\ Documents/App/Main.swift"
        let text = "let a = 1\nlet b = 2\nlet c = \"```\"\n" as NSString
        func message(_ location: Int, _ length: Int, allowsCode: Bool = true) -> String {
            AgentTerminalActions.selectionMessage(
                fileURL: file, text: text, range: NSRange(location: location, length: length), allowsCode: allowsCode
            )
        }
        XCTAssertEqual(message(12, 0), "\(path):2 ", "Nothing selected: the cursor's line")
        XCTAssertEqual(message(0, 9), "\(path):1\n```swift\nlet a = 1\n```\n")
        XCTAssertEqual(message(0, 20), "\(path):1-2\n```swift\nlet a = 1\nlet b = 2\n```\n", "The newline ends line 2")
        XCTAssertEqual(message(20, 15), "\(path):3\n````swift\nlet c = \"```\"\n````\n", "A longer fence")
        XCTAssertEqual(message(0, 20, allowsCode: false), "\(path):1-2 ", "Only the reference")
        XCTAssertEqual(
            AgentTerminalActions.selectionMessage(
                fileURL: file, text: text, range: NSRange(location: NSNotFound, length: 0), allowsCode: true
            ),
            "\(path) "
        )
        XCTAssertEqual(AgentTerminalActions.lineNumber(at: text.length, in: text), 4)
    }
}
