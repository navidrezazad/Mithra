//
//  WorkspaceSearchFilesTests.swift
//  CodeEditTests
//
//  Created by Claude on 17/11/2026.
//

import XCTest
@testable import CodeEdit

final class WorkspaceSearchFilesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "WorkspaceSearchFilesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ path: String, _ contents: String = "hello") throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    private func searchablePaths(ignorePatterns: [String] = []) -> [String] {
        let base = WorkspaceSearchFiles.canonicalPath(of: root)
        return WorkspaceSearchFiles(root: root, ignorePatterns: ignorePatterns)
            .map { String($0.path.dropFirst(base.count + 1)) }
            .sorted()
    }

    func testGitignoreRules() throws {
        try write(".gitignore", "build/\n*.log\n!keep.log\n/rootonly.txt\ndocs/**/*.tmp\n")
        try write("sub/.gitignore", "*.md\n")
        for path in [
            "a.txt", "b.log", "keep.log", "rootonly.txt", "sub/rootonly.txt", "build/x.txt",
            "docs/a/b/c.tmp", "docs/a/keep.md", "sub/notes.md", "sub/inner/x.md", "sub/inner/y.txt"
        ] {
            try write(path)
        }

        XCTAssertEqual(
            searchablePaths(),
            ["a.txt", "docs/a/keep.md", "keep.log", "sub/inner/y.txt", "sub/rootonly.txt"]
        )
    }

    func testSettingsPatternsHiddenFilesAndExcludedFolders() throws {
        for path in ["keep.swift", "secret/x.txt", ".hidden/x.txt", "node_modules/x.js", "venv/lib.py"] {
            try write(path)
        }
        XCTAssertEqual(searchablePaths(ignorePatterns: ["secret/"]), ["keep.swift"])
    }

    func testLargeBinaryAndLinkedFilesAreSkipped() throws {
        try write("small.txt")
        try write("model.pt", "weights")
        try write("big.txt", String(repeating: "a", count: WorkspaceSearchFiles.maximumFileSize + 1))
        try FileManager.default.createSymbolicLink(
            at: root.appending(path: "link.txt"),
            withDestinationURL: root.appending(path: "small.txt")
        )
        XCTAssertEqual(searchablePaths(), ["small.txt"])
    }

    func testBinarySniffing() {
        XCTAssertTrue(WorkspaceSearchFiles.looksBinary(Data([0x50, 0x4B, 0x00, 0x01])))
        XCTAssertFalse(WorkspaceSearchFiles.looksBinary(Data("plain text".utf8)))
    }

    private struct GlobCase {
        let glob: String
        let path: String
        let matches: Bool
    }

    func testGlobTranslation() throws {
        let cases = [
            GlobCase(glob: "*.log", path: "x.log", matches: true),
            GlobCase(glob: "*.log", path: "dir/x.log", matches: false),
            GlobCase(glob: "**/a", path: "x/y/a", matches: true),
            GlobCase(glob: "**/a", path: "a", matches: true),
            GlobCase(glob: "a/**", path: "a/b/c", matches: true),
            GlobCase(glob: "a?c", path: "abc", matches: true),
            GlobCase(glob: "[!x]y", path: "zy", matches: true),
            GlobCase(glob: "[!x]y", path: "xy", matches: false)
        ]
        for testCase in cases {
            let regex = try NSRegularExpression(pattern: GitignoreRule.regularExpression(forGlob: testCase.glob))
            let range = NSRange(location: 0, length: (testCase.path as NSString).length)
            XCTAssertEqual(
                regex.firstMatch(in: testCase.path, range: range) != nil,
                testCase.matches,
                "\(testCase.glob) vs \(testCase.path)"
            )
        }
    }
}
