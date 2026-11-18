//
//  ExpandedFolderSearchTests.swift
//  CodeEditTests
//
//  Created by Claude on 17/11/2026.
//

import XCTest
@testable import CodeEdit

final class ExpandedFolderSearchTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "ExpandedFolderSearchTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try write("top.txt", "a needle at the top level")
        try write("A/a.txt", "a needle in folder A")
        try write("A/nested/deep.txt", "no match here")
        try write("B/b.txt", "a needle in folder B")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ path: String, _ text: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func waitUntil(_ timeout: TimeInterval = 20, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await condition()
    }

    /// SplitMix64, so the random tests are the same on every run.
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    // MARK: - Trigram filters

    func testQueryTrigrams() {
        XCTAssertTrue(TrigramFilter.trigrams(in: "ab", caseSensitive: false).isEmpty)
        XCTAssertTrue(TrigramFilter.trigrams(in: "a b c", caseSensitive: false).isEmpty)
        XCTAssertEqual(TrigramFilter.trigrams(in: "needle", caseSensitive: false).count, 4)
        XCTAssertEqual(
            Set(TrigramFilter.trigrams(in: "NeedLE", caseSensitive: false)),
            Set(TrigramFilter.trigrams(in: "needle", caseSensitive: true))
        )
        // Ignoring case, a letter whose case can differ outside ASCII can't be looked up; letters without case can.
        XCTAssertTrue(TrigramFilter.trigrams(in: "Éta", caseSensitive: false).isEmpty)
        XCTAssertEqual(TrigramFilter.trigrams(in: "Éta", caseSensitive: true).count, 2)
        XCTAssertFalse(TrigramFilter.trigrams(in: "سلام", caseSensitive: false).isEmpty)
    }

    func testFilterNeverRulesOutTextTheFileContains() {
        var random = SeededGenerator(state: 42)
        let pieces = [
            "func ", "let ", "Search", "generation", "_id", "(x)", "->", " ", "\n", "\t", "42", "{", "}", ".",
            "سلام", "\u{200C}", "دنیا", "café", "Ärger", "ß", "İ", "日本語", "😀"
        ]
        var text = ""
        for _ in 0..<4_000 {
            text += pieces.randomElement(using: &random) ?? ""
        }
        var scratch = TrigramFilter.Scratch()
        let filter = Array(text.utf8).withUnsafeBytes { TrigramFilter(utf8: $0, scratch: &scratch) }

        let characters = Array(text)
        for _ in 0..<3_000 {
            let start = Int.random(in: 0..<(characters.count - 1), using: &random)
            let length = Int.random(in: 1...min(24, characters.count - start), using: &random)
            let piece = String(characters[start..<(start + length)])
            // A search that ignores case also matches the text with its ASCII letters in another case.
            let recased = String(piece.map { character -> Character in
                guard character.isASCII, Bool.random(using: &random) else { return character }
                return Character(character.uppercased())
            })
            XCTAssertTrue(filter.mayContain(allOf: TrigramFilter.trigrams(in: piece, caseSensitive: true)), piece)
            XCTAssertTrue(filter.mayContain(allOf: TrigramFilter.trigrams(in: recased, caseSensitive: false)), recased)
        }

        XCTAssertFalse(filter.mayContain(allOf: TrigramFilter.trigrams(in: "qqqzzzxxx", caseSensitive: false)))
    }

    // MARK: - Index

    func testIndexesExpandedFoldersAndDropsCollapsedOnes() async throws {
        let index = ExpandedFolderSearchIndex()
        let folderA = root.appending(path: "A", directoryHint: .isDirectory)
        // "needle" followed by a byte that isn't valid UTF-8: searches skip the file, so it's never a candidate.
        try Data("needle".utf8 + [0xE9]).write(to: root.appending(path: "A/latin1.txt"))
        await index.setFolders([folderA], ignorePatterns: [], revision: 1)

        let ready = await waitUntil { await index.state(of: folderA) == .ready }
        XCTAssertTrue(ready)
        let needle = TrigramFilter.trigrams(in: "needle", caseSensitive: false)
        let found = await index.lookUp(needle, in: folderA)
        let lookup = try XCTUnwrap(found)
        XCTAssertEqual(lookup.candidates.map { URL(fileURLWithPath: $0).lastPathComponent }, ["a.txt"])
        XCTAssertEqual(
            Set(lookup.stamps.keys.map { URL(fileURLWithPath: $0).lastPathComponent }),
            ["a.txt", "deep.txt", "latin1.txt"]
        )

        // Changed files are picked up by refresh.
        let deep = ExpandedFolderSearchIndex.canonicalFolder(folderA).appending(path: "nested/deep.txt").path
        try write("A/nested/deep.txt", "now there is a needle")
        await index.refresh(changed: [deep], removed: [], in: folderA)
        let refreshed = await index.lookUp(needle, in: folderA)
        XCTAssertEqual(refreshed?.candidates.count, 2)

        // A stale revision is ignored; collapsing removes the folder.
        await index.setFolders([], ignorePatterns: [], revision: 0)
        let stillIndexed = await index.state(of: folderA)
        XCTAssertEqual(stillIndexed, .ready)
        await index.setFolders([], ignorePatterns: [], revision: 2)
        let removedState = await index.state(of: folderA)
        let removedLookup = await index.lookUp(needle, in: folderA)
        XCTAssertNil(removedState)
        XCTAssertNil(removedLookup)

        // A closed index stays empty.
        await index.setFolders([folderA], ignorePatterns: [], revision: 3)
        await index.close()
        await index.setFolders([folderA], ignorePatterns: [], revision: 4)
        let closedState = await index.state(of: folderA)
        XCTAssertNil(closedState)
    }

    // MARK: - Search scope

    @MainActor
    func testSearchFollowsExpandedFolders() async throws {
        let previousSetting = Settings[\.search].searchesOnlyExpandedFolders
        defer { Settings[\.search].searchesOnlyExpandedFolders = previousSetting }
        Settings[\.search].searchesOnlyExpandedFolders = true

        let workspace = try WorkspaceDocument(for: root, withContentsOf: root, ofType: "")
        let state = try XCTUnwrap(workspace.searchState)
        let folderA = root.appending(path: "A", directoryHint: .isDirectory)

        func foundFiles(for query: String) async -> [String] {
            await state.search(query)
            _ = await waitUntil { state.findNavigatorStatus == .found }
            return state.searchResult.map { $0.file.url.lastPathComponent }.sorted()
        }

        // Nothing expanded: only top-level files.
        let topOnly = await foundFiles(for: "needle")
        XCTAssertEqual(topOnly, ["top.txt"])

        // Expanding A indexes it and adds it to searches; B stays out.
        state.setExpandedProjectFolders([folderA])
        let indexed = await waitUntil { await state.folderIndex.state(of: folderA) == .ready }
        XCTAssertTrue(indexed)
        let withA = await foundFiles(for: "NEEDLE")
        XCTAssertEqual(withA, ["a.txt", "top.txt"])

        // Collapsing A removes it again.
        state.setExpandedProjectFolders([])
        let afterCollapse = await foundFiles(for: "needle")
        XCTAssertEqual(afterCollapse, ["top.txt"])

        // With the setting off, the whole workspace is searched.
        Settings[\.search].searchesOnlyExpandedFolders = false
        let everything = await foundFiles(for: "needle")
        XCTAssertEqual(everything, ["a.txt", "b.txt", "top.txt"])
    }

    @MainActor
    func testIndexingWaitsForSearchAndFindInFolder() async throws {
        let previousSetting = Settings[\.search].searchesOnlyExpandedFolders
        defer { Settings[\.search].searchesOnlyExpandedFolders = previousSetting }
        Settings[\.search].searchesOnlyExpandedFolders = true

        let workspace = try WorkspaceDocument(for: root, withContentsOf: root, ofType: "")
        let state = try XCTUnwrap(workspace.searchState)
        let folderA = root.appending(path: "A", directoryHint: .isDirectory)

        func foundFiles(for query: String) async -> [String] {
            await state.search(query)
            _ = await waitUntil { state.findNavigatorStatus == .found }
            return state.searchResult.map { $0.file.url.lastPathComponent }.sorted()
        }

        // Expanding a folder doesn't index it until search is used.
        state.setExpandedProjectFolders([folderA])
        try await Task.sleep(nanoseconds: 300_000_000)
        let beforeUse = await state.folderIndex.state(of: folderA)
        XCTAssertNil(beforeUse)
        state.activateFolderIndex()
        let indexed = await waitUntil { await state.folderIndex.state(of: folderA) == .ready }
        XCTAssertTrue(indexed)

        // "Find in Folder…" searches only that folder, even one that isn't expanded.
        state.searchFolder = root.appending(path: "B", directoryHint: .isDirectory)
        let inB = await foundFiles(for: "needle")
        XCTAssertEqual(inB, ["b.txt"])

        // In a subfolder of an indexed folder, the index is used, and changed files are still read.
        try write("A/nested/deep.txt", "a needle deep down")
        state.searchFolder = root.appending(path: "A/nested", directoryHint: .isDirectory)
        let inNested = await foundFiles(for: "needle")
        XCTAssertEqual(inNested, ["deep.txt"])

        // Clearing it goes back to the expanded folders.
        state.searchFolder = nil
        let expanded = await foundFiles(for: "needle")
        XCTAssertEqual(expanded, ["a.txt", "deep.txt", "top.txt"])
    }
}
