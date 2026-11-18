//
//  MarkdownOutline.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import AppKit
import Combine
import SwiftUI

/// A heading in a Markdown document.
struct MarkdownHeading: Identifiable, Equatable {
    /// The zero-based source line the heading starts on.
    let line: Int
    let level: Int
    let title: String

    var id: Int { line }
}

/// Finds the headings in Markdown text without building a full syntax tree.
///
/// Handles ATX (`## Title`) and setext (underlined) headings, and skips YAML front matter and fenced code.
enum MarkdownOutlineParser {
    static func headings(in text: String) -> [MarkdownHeading] {
        // "\r\n" is a single Character in Swift, so split on any newline character like the editor does.
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var scanner = Scanner()
        for index in firstContentLine(of: lines)..<lines.count {
            scanner.scan(trimmedLineEnding(lines[index]), at: index)
        }
        return scanner.headings
    }

    /// Skips YAML front matter (`---` … `---`) at the start of the document.
    private static func firstContentLine(of lines: [Substring]) -> Int {
        guard lines.first.map(trimmedLineEnding) == "---" else { return 0 }
        var index = 1
        while index < lines.count, !["---", "..."].contains(trimmedLineEnding(lines[index])) {
            index += 1
        }
        return min(index + 1, lines.count)
    }

    /// Reads a document line by line, tracking fenced code and the paragraph a setext underline applies to.
    private struct Scanner {
        private(set) var headings: [MarkdownHeading] = []
        private var fence: (marker: Character, length: Int)?
        private var paragraph: (line: Int, text: [Substring])?

        mutating func scan(_ line: Substring, at index: Int) {
            let indentation = line.prefix { $0 == " " }.count
            let content = line.dropFirst(min(indentation, 3))

            if let open = fence {
                closeFence(open, ifMatchedBy: content)
            } else if indentation >= 4 {
                // Indented code, or a lazy continuation of the current paragraph.
                paragraph?.text.append(content)
            } else if !openFence(content) {
                scanBlockLine(content, at: index)
            }
        }

        private mutating func scanBlockLine(_ content: Substring, at index: Int) {
            if let heading = MarkdownOutlineParser.atxHeading(content, line: index) {
                headings.append(heading)
                paragraph = nil
            } else if let current = paragraph, let level = MarkdownOutlineParser.setextLevel(content) {
                let title = MarkdownOutlineParser.cleanTitle(current.text.joined(separator: " "))
                if !title.isEmpty {
                    headings.append(MarkdownHeading(line: current.line, level: level, title: title))
                }
                paragraph = nil
            } else if content.allSatisfy(\.isWhitespace) || MarkdownOutlineParser.startsOtherBlock(content) {
                paragraph = nil
            } else if paragraph == nil {
                paragraph = (index, [content])
            } else {
                paragraph?.text.append(content)
            }
        }

        private mutating func closeFence(_ open: (marker: Character, length: Int), ifMatchedBy content: Substring) {
            let run = content.prefix { $0 == open.marker }
            if run.count >= open.length && content.dropFirst(run.count).allSatisfy(\.isWhitespace) {
                fence = nil
            }
        }

        /// Starts a fenced code block if the line opens one.
        private mutating func openFence(_ content: Substring) -> Bool {
            guard let marker = content.first, marker == "`" || marker == "~" else { return false }
            let run = content.prefix { $0 == marker }
            guard run.count >= 3 else { return false }
            fence = (marker, run.count)
            paragraph = nil
            return true
        }
    }

    private static func trimmedLineEnding(_ line: Substring) -> Substring {
        line.last == "\r" ? line.dropLast() : line
    }

    private static func atxHeading(_ content: Substring, line: Int) -> MarkdownHeading? {
        let hashes = content.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = content.dropFirst(hashes.count)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }

        var title = rest.trimmingCharacters(in: .whitespaces)
        // Remove an optional closing sequence: "## Title ##".
        if let closing = title.range(of: #"\s+#+$"#, options: .regularExpression) {
            title.removeSubrange(closing)
        } else if title.allSatisfy({ $0 == "#" }) {
            title = ""
        }
        return MarkdownHeading(line: line, level: hashes.count, title: cleanTitle(title))
    }

    private static func setextLevel(_ content: Substring) -> Int? {
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        guard let marker = trimmed.first, marker == "=" || marker == "-",
              trimmed.allSatisfy({ $0 == marker }) else {
            return nil
        }
        return marker == "=" ? 1 : 2
    }

    /// Lines that start a block a setext underline can't apply to.
    private static func startsOtherBlock(_ content: Substring) -> Bool {
        guard let first = content.first else { return false }
        if first == ">" || first == "|" || first == "<" {
            return true
        }
        if ["-", "*", "+"].contains(first), content.dropFirst().first.map({ $0 == " " || $0 == "\t" }) ?? true {
            return true
        }
        let digits = content.prefix(while: \.isNumber)
        if !digits.isEmpty, digits.count <= 9 {
            let marker = content.dropFirst(digits.count).first
            return marker == "." || marker == ")"
        }
        return false
    }

    /// Strips inline Markdown so the outline shows plain titles.
    private static func cleanTitle(_ title: String) -> String {
        var text = title.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[*_`~]+"#, with: "", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespaces)
    }
}

/// Tracks the headings of the Markdown file selected in the active editor.
@MainActor
final class MarkdownOutlineModel: ObservableObject {
    @Published private(set) var headings: [MarkdownHeading] = []
    @Published private(set) var isShowingMarkdown = false

    private weak var editorManager: EditorManager?
    private weak var tab: EditorInstance?
    private var selectionCancellable: AnyCancellable?
    private var documentCancellable: AnyCancellable?
    private var storageObservation: NotificationObservation?
    private weak var observedDocument: CodeFileDocument?
    private var parseWorkItem: DispatchWorkItem?
    private var parseGeneration = 0

    func bind(to editorManager: EditorManager?) {
        guard let editorManager, editorManager !== self.editorManager else { return }
        self.editorManager = editorManager
        selectionCancellable = editorManager.$activeEditor
            .map { $0.$selectedTab }
            .switchToLatest()
            .receive(on: RunLoop.main)
            .sink { [weak self] tab in self?.select(tab) }
    }

    /// Moves the editor (and any preview) to the heading.
    func reveal(_ heading: MarkdownHeading) {
        tab?.revealLine(heading.line)
    }

    private func select(_ tab: EditorInstance?) {
        self.tab = tab
        documentCancellable = nil
        storageObservation = nil
        observedDocument = nil

        guard let tab, tab.file.url.isMarkdownDocument else {
            isShowingMarkdown = false
            headings = []
            return
        }

        isShowingMarkdown = true
        observe(tab.file.fileDocument)
        documentCancellable = tab.file.fileDocumentPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] document in self?.observe(document) }
    }

    private func observe(_ document: CodeFileDocument?) {
        guard document !== observedDocument || storageObservation == nil else { return }
        observedDocument = document
        storageObservation = nil
        guard let document, let storage = document.content else {
            headings = []
            return
        }

        storageObservation = NotificationObservation(NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification,
            object: storage,
            queue: nil
        ) { [weak self] notification in
            let changedCharacters = (notification.object as? NSTextStorage)?
                .editedMask.contains(.editedCharacters) ?? false
            guard changedCharacters else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.scheduleParse(delay: 0.3) }
            }
        })
        scheduleParse(delay: 0)
    }

    private func scheduleParse(delay: TimeInterval) {
        parseWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.parse() }
        }
        parseWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func parse() {
        guard let text = observedDocument?.content?.string else {
            headings = []
            return
        }
        parseGeneration += 1
        let generation = parseGeneration
        // Parse off the main thread; the detached task only captures the text.
        Task { [weak self] in
            let headings = await Task.detached(priority: .utility) {
                MarkdownOutlineParser.headings(in: text)
            }.value
            guard let self, self.parseGeneration == generation, self.headings != headings else { return }
            self.headings = headings
        }
    }
}

/// Navigator tab listing the headings of the selected Markdown file. Click a heading to jump to it.
struct MarkdownOutlineView: View {
    @EnvironmentObject private var workspace: WorkspaceDocument
    @StateObject private var model = MarkdownOutlineModel()

    var body: some View {
        Group {
            if !model.isShowingMarkdown {
                CEContentUnavailableView(
                    "No Markdown File",
                    description: "Select a Markdown file to see its headings.",
                    systemImage: "list.bullet.indent"
                )
            } else if model.headings.isEmpty {
                CEContentUnavailableView("No Headings", systemImage: "list.bullet.indent")
            } else {
                List(model.headings) { heading in
                    Button {
                        model.reveal(heading)
                    } label: {
                        Text(heading.title)
                            .font(heading.level == 1 ? .body.weight(.semibold) : .body)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.leading, CGFloat(heading.level - 1) * 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(heading.title)
                }
                .listStyle(.sidebar)
            }
        }
        .onAppear {
            model.bind(to: workspace.editorManager)
        }
    }
}
