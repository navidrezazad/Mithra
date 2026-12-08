//
//  HTMLPreviewTests.swift
//  CodeEditTests
//
//  Created by Claude on 07/12/2026.
//

import XCTest
@testable import CodeEdit

final class HTMLPreviewTests: XCTestCase {
    private let slides = CEWorkspaceFile(url: URL(fileURLWithPath: "/tmp/HTMLPreviewTests/slides.html"))
    private let code = CEWorkspaceFile(url: URL(fileURLWithPath: "/tmp/HTMLPreviewTests/main.swift"))

    // MARK: - Opening

    func testHTMLFilesHaveARenderedPreview() {
        for name in ["slides.html", "INDEX.HTM", "page.xhtml"] {
            XCTAssertTrue(URL(fileURLWithPath: "/tmp/\(name)").isHTMLDocument, name)
            XCTAssertTrue(URL(fileURLWithPath: "/tmp/\(name)").hasRenderedPreview, name)
        }
        XCTAssertTrue(URL(fileURLWithPath: "/tmp/note.md").hasRenderedPreview)
        XCTAssertFalse(URL(fileURLWithPath: "/tmp/style.css").hasRenderedPreview)
        XCTAssertFalse(URL(fileURLWithPath: "/tmp/note.md").isHTMLDocument)

        XCTAssertEqual(EditorInstance.Presentation.defaultPresentation(for: slides.url), .markdownPreview)
        XCTAssertEqual(EditorInstance.Presentation.defaultPresentation(for: code.url), .source)
    }

    func testHTMLOpensAsOnePreviewTab() {
        let editor = Editor()
        editor.openTab(file: slides, asTemporary: true)
        editor.openTab(file: code)
        editor.openTab(file: slides)

        XCTAssertEqual(editor.tabs.map(\.presentation), [.markdownPreview, .source])
        XCTAssertEqual(editor.selectedTab?.file, slides)
    }

    func testHTMLShowsItsSourceAndBothSideBySide() throws {
        let editor = Editor()
        editor.openTab(file: slides)
        let index = try XCTUnwrap(editor.tabs.firstIndex { $0.file == slides })

        editor.setMarkdownPresentation(.split)
        XCTAssertEqual(editor.tabs[index].presentation, .split)
        editor.setMarkdownPresentation(.source)
        XCTAssertEqual(editor.tabs[index].presentation, .source)

        editor.openMarkdownPairForSelectedFile()
        XCTAssertEqual(editor.tabs.map(\.presentation), [.source, .markdownPreview])
    }

    // MARK: - Following changes

    func testChangesThatReloadThePage() {
        let folder = "/Decks/Talk"
        let html = "\(folder)/slides.html"
        func affects(_ path: String) -> Bool {
            HTMLPreviewPage.affectsPage(changedPath: path, htmlPath: html, folderPath: folder)
        }
        XCTAssertTrue(affects(html))
        XCTAssertTrue(affects("\(folder)/theme.css"))
        XCTAssertTrue(affects("\(folder)/images/chart.PNG"))
        XCTAssertTrue(affects("\(folder)/js/reveal.js"))
        XCTAssertFalse(affects("\(folder)/notes.txt"), "Not a file pages use")
        XCTAssertFalse(affects("\(folder)/.git/index.json"), "Inside a hidden folder")
        XCTAssertFalse(affects("\(folder)/node_modules/reveal.js/dist/reveal.js"))
        XCTAssertFalse(affects("/Decks/Other/theme.css"), "Outside the page's folder")
        XCTAssertFalse(affects("/Decks/Talk2/theme.css"))
    }

    func testWebsiteLinksOpenOutside() throws {
        XCTAssertTrue(HTMLPreviewPage.opensOutside(try XCTUnwrap(URL(string: "https://revealjs.com"))))
        XCTAssertTrue(HTMLPreviewPage.opensOutside(try XCTUnwrap(URL(string: "mailto:me@example.com"))))
        XCTAssertFalse(HTMLPreviewPage.opensOutside(URL(fileURLWithPath: "/Decks/next.html")))
        XCTAssertFalse(HTMLPreviewPage.opensOutside(try XCTUnwrap(URL(string: "about:blank"))))
    }

    /// Loads a page with a stylesheet next to it, then changes both files on disk: the page reloads by itself, with
    /// the new stylesheet.
    @MainActor
    func testPageLoadsItsFilesAndReloadsWhenTheyChange() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "HTMLPreviewTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let html = folder.appending(path: "slides.html")
        let css = folder.appending(path: "theme.css")
        func writePage(title: String) throws {
            let page = "<html><head><title>\(title)</title><link rel=\"stylesheet\" href=\"theme.css\"></head>"
                + "<body>Slide</body></html>"
            try page.write(to: html, atomically: true, encoding: .utf8)
        }
        try writePage(title: "One")
        try "body { color: rgb(1, 2, 3); }".write(to: css, atomically: true, encoding: .utf8)

        let page = HTMLPreviewPage()
        page.show(html, readAccess: folder)
        let webView = page.webView
        func bodyColor() async -> String? {
            try? await webView.evaluateJavaScript("getComputedStyle(document.body).color") as? String
        }

        try await waitUntil("the page loads with its stylesheet") {
            webView.title == "One"
        }
        try await waitUntil("the stylesheet applies") { await bodyColor() == "rgb(1, 2, 3)" }

        // File system events start a moment after the watcher.
        try await Task.sleep(for: .milliseconds(500))
        try writePage(title: "Two")
        try await waitUntil("the page reloads after the HTML changes") { webView.title == "Two" }

        try "body { color: rgb(4, 5, 6); }".write(to: css, atomically: true, encoding: .utf8)
        try await waitUntil("the page reloads after the stylesheet changes") { await bodyColor() == "rgb(4, 5, 6)" }
    }

    @MainActor
    private func waitUntil(
        _ description: String,
        timeout: TimeInterval = 10,
        _ condition: @MainActor () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Timed out waiting until \(description)")
    }
}
