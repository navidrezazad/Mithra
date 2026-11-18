//
//  CloudFileDownloaderTests.swift
//  CodeEditTests
//
//  Created by Claude on 17/11/2026.
//

import XCTest
@testable import CodeEdit

final class CloudFileDownloaderTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "CloudFileDownloaderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testLocalFilesAreNotCloudOnly() throws {
        let file = folder.appending(path: "local.md")
        try "# Local".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertFalse(file.isCloudOnly)
        XCTAssertFalse(folder.isCloudOnly)
    }

    func testLocalFileCompletesImmediately() throws {
        let file = folder.appending(path: "local.md")
        try "# Local".write(to: file, atomically: true, encoding: .utf8)

        var result: Bool?
        CloudFileDownloader.shared.download(file) { result = $0 }

        XCTAssertEqual(result, true)
        XCTAssertNil(CloudFileDownloader.shared.state(for: file))
    }

    func testEmptyFolderDetection() throws {
        let empty = folder.appending(path: "empty", directoryHint: .isDirectory)
        let hiddenOnly = folder.appending(path: "hidden-only", directoryHint: .isDirectory)
        let full = folder.appending(path: "full", directoryHint: .isDirectory)
        for directory in [empty, hiddenOnly, full] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try "".write(to: hiddenOnly.appending(path: ".DS_Store"), atomically: true, encoding: .utf8)
        try "x".write(to: full.appending(path: "note.md"), atomically: true, encoding: .utf8)

        XCTAssertTrue(CEWorkspaceFile(url: empty).isEmptyFolder)
        XCTAssertFalse(CEWorkspaceFile(url: hiddenOnly).isEmptyFolder)
        XCTAssertFalse(CEWorkspaceFile(url: full).isEmptyFolder)
    }
}
