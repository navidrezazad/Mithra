//
//  EditorMarkdownPresentationTests.swift
//  CodeEditTests
//
//  Created by Claude on 17/11/2026.
//

import XCTest
@testable import CodeEdit

final class EditorMarkdownPresentationTests: XCTestCase {
    private let note = CEWorkspaceFile(url: URL(fileURLWithPath: "/tmp/EditorMarkdownPresentationTests/note.md"))
    private let code = CEWorkspaceFile(url: URL(fileURLWithPath: "/tmp/EditorMarkdownPresentationTests/main.swift"))

    func testMarkdownOpensAsOnePreviewTab() {
        let editor = Editor()
        editor.openTab(file: note)
        editor.openTab(file: code)
        editor.openTab(file: note)

        XCTAssertEqual(editor.tabs.map(\.presentation), [.markdownPreview, .source])
        XCTAssertEqual(editor.selectedTab?.file, note)
    }

    func testReopeningAMarkdownFileSelectsItsExistingTab() {
        let editor = Editor()
        editor.openTab(file: note)
        editor.setMarkdownPresentation(.split)
        editor.openTab(file: code)
        editor.openTab(file: note)

        XCTAssertEqual(editor.tabs.map(\.presentation), [.split, .source])
        XCTAssertEqual(editor.selectedTab?.presentation, .split)
    }

    func testPresentationChangesInPlace() throws {
        let editor = Editor()
        editor.openTab(file: code)
        editor.openTab(file: note)
        let index = try XCTUnwrap(editor.tabs.firstIndex { $0.file == note })

        editor.setMarkdownPresentation(.split)
        XCTAssertEqual(editor.tabs.count, 2)
        XCTAssertEqual(editor.tabs[index].presentation, .split)
        XCTAssertEqual(editor.selectedTab?.presentation, .split)

        editor.setMarkdownPresentation(.source)
        XCTAssertEqual(editor.tabs[index].presentation, .source)
        XCTAssertEqual(editor.selectedTab?.presentation, .source)
    }

    func testSeparateTabsPutTheSourceBeforeThePreview() {
        let editor = Editor()
        editor.openTab(file: note)
        editor.openMarkdownPairForSelectedFile()

        XCTAssertEqual(editor.tabs.map(\.presentation), [.source, .markdownPreview])
        XCTAssertEqual(editor.selectedTab?.presentation, .markdownPreview)
    }

    func testSeparateTabsReplaceTheSideBySideTab() {
        let editor = Editor()
        editor.openTab(file: note)
        editor.setMarkdownPresentation(.split)
        editor.openMarkdownPairForSelectedFile()

        XCTAssertEqual(editor.tabs.map(\.presentation), [.source, .markdownPreview])
        XCTAssertEqual(editor.selectedTab?.presentation, .markdownPreview)
    }

    func testRestorationKeepsPresentations() throws {
        let editor = Editor()
        editor.openTab(file: note)
        editor.openTab(file: code)
        editor.setSelectedTab(editor.tabs.first)
        editor.setMarkdownPresentation(.split)

        let data = try JSONEncoder().encode(editor)
        let restored = try JSONDecoder().decode(Editor.self, from: data)

        XCTAssertEqual(restored.id, editor.id)
        XCTAssertEqual(restored.tabs.map(\.presentation), [.split, .source])
        XCTAssertEqual(restored.selectedTab?.presentation, .split)
    }

    func testStateFromOlderBuildsOpensMarkdownInThePreview() throws {
        let id = UUID()
        let legacy: [String: Any] = [
            "tabs": [note.url.absoluteString, note.url.absoluteString, code.url.absoluteString],
            "selectedTab": note.url.absoluteString,
            "id": id.uuidString
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let restored = try JSONDecoder().decode(Editor.self, from: data)

        XCTAssertEqual(restored.tabs.map(\.presentation), [.markdownPreview, .source])
        XCTAssertEqual(restored.selectedTab?.presentation, .markdownPreview)
    }

    func testUnknownSavedPresentationFallsBackToTheDefault() throws {
        let saved: [String: Any] = [
            "tabs": [note.url.absoluteString, code.url.absoluteString],
            "tabPresentations": ["somethingNew", "source"],
            "id": UUID().uuidString
        ]
        let restored = try JSONDecoder().decode(Editor.self, from: JSONSerialization.data(withJSONObject: saved))

        XCTAssertEqual(restored.tabs.map(\.presentation), [.markdownPreview, .source])
    }
}
