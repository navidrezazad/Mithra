//
//  MarkdownImageImporterTests.swift
//  CodeEditTests
//
//  Created by Claude on 17/11/2026.
//

import AppKit
import XCTest
@testable import CodeEdit

final class MarkdownImageImporterTests: XCTestCase {
    private var folder: URL!
    private var note: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "MarkdownImageImporterTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        note = folder.appending(path: "note.md")
        try "# Note".write(to: note, atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func pngData() throws -> Data {
        let image = NSImage(size: NSSize(width: 2, height: 2))
        image.lockFocus()
        NSColor.red.drawSwatch(in: NSRect(x: 0, y: 0, width: 2, height: 2))
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        return try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
    }

    func testLinksArePercentEncoded() {
        XCTAssertEqual(
            MarkdownImageImporter.imageLink(alt: "My [plot]", relativePath: "assets/my plot (1).png"),
            "![My plot](assets/my%20plot%20%281%29.png)"
        )
    }

    func testPastedImageIsSavedInAssetsWithUniqueNames() throws {
        let data = try pngData()
        let first = try MarkdownImageImporter.markdown(forImageData: data, noteURL: note)
        let second = try MarkdownImageImporter.markdown(forImageData: data, noteURL: note)

        XCTAssertTrue(first.hasPrefix("![](assets/pasted-image-"))
        XCTAssertNotEqual(first, second)
        let saved = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "assets").path)
        XCTAssertEqual(saved.count, 2)
    }

    func testImageInsideNoteFolderIsLinkedInPlace() throws {
        let image = folder.appending(path: "figures/plot.png")
        try FileManager.default.createDirectory(
            at: image.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try pngData().write(to: image)

        XCTAssertEqual(
            try MarkdownImageImporter.markdown(forImageFile: image, noteURL: note),
            "![plot](figures/plot.png)"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "assets").path))
    }

    func testImageOutsideNoteFolderIsCopied() throws {
        let outside = FileManager.default.temporaryDirectory.appending(path: "outside-\(UUID().uuidString).png")
        try pngData().write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }

        let link = try MarkdownImageImporter.markdown(forImageFile: outside, noteURL: note)
        let name = outside.lastPathComponent
        XCTAssertEqual(link, "![\(outside.deletingPathExtension().lastPathComponent)](assets/\(name))")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "assets/\(name)").path))
    }

    func testOnlyImageFilesCount() {
        XCTAssertTrue(MarkdownImageImporter.isImageFile(URL(fileURLWithPath: "/tmp/a.PNG")))
        XCTAssertFalse(MarkdownImageImporter.isImageFile(URL(fileURLWithPath: "/tmp/a.pdf")))
    }
}
