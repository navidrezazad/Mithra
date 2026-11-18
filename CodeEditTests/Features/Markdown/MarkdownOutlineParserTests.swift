//
//  MarkdownOutlineParserTests.swift
//  CodeEditTests
//
//  Created by Claude on 17/11/2026.
//

import XCTest
@testable import CodeEdit

final class MarkdownOutlineParserTests: XCTestCase {
    private func headings(_ text: String) -> [String] {
        MarkdownOutlineParser.headings(in: text).map { "\($0.line):\($0.level):\($0.title)" }
    }

    func testATXHeadingsAndClosingSequence() {
        XCTAssertEqual(headings("# One\n\n## Two ##\ntext\n### Three"), ["0:1:One", "2:2:Two", "4:3:Three"])
    }

    func testFrontMatterIsSkipped() {
        XCTAssertEqual(headings("---\ntitle: x\n# not a heading\n---\n# Real"), ["4:1:Real"])
    }

    func testFencedCodeIsSkipped() {
        XCTAssertEqual(headings("```\n# in code\n```\n~~~~\n## also code\n~~~\n~~~~\n# After"), ["7:1:After"])
    }

    func testSetextHeadings() {
        XCTAssertEqual(headings("Title\n=====\n\nSub *title*\nwraps\n-----"), ["0:1:Title", "3:2:Sub title wraps"])
    }

    func testRulesAndListsAreNotSetextHeadings() {
        XCTAssertEqual(headings("text\n\n---\n\n- item\n---"), [])
    }

    func testInlineMarkdownIsRemovedFromTitles() {
        XCTAssertEqual(headings("## [Link](url) and `code`"), ["0:2:Link and code"])
    }

    func testIndentedLinesAreNotHeadings() {
        XCTAssertEqual(headings("#no space\n    # indented code"), [])
    }

    func testWindowsLineEndings() {
        XCTAssertEqual(headings("# Win\r\nline\r\n## Two\r\n"), ["0:1:Win", "2:2:Two"])
    }
}
