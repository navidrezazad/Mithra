//
//  EditorInstance.swift
//  CodeEdit
//
//  Created by Khan Winter on 1/4/24.
//

import Foundation
import AppKit
import Combine
import CodeEditTextView
import CodeEditSourceEditor

/// A single instance of an editor in a group with a published ``EditorInstance/cursorPositions`` variable to publish
/// the user's current location in a file.
class EditorInstance: ObservableObject, Hashable, Identifiable {
    enum Presentation: String, Codable {
        case source
        /// The rendered file: a Markdown preview, or an HTML page (the name is older than HTML previews, and is kept
        /// because restored tabs are saved with it).
        case markdownPreview
        /// The source and its live preview side by side.
        case split

        /// How a file opens by default: Markdown and HTML files open in the rendered preview.
        /// The source, or both side by side, is a menu command (or, for Markdown, a double-click) away.
        static func defaultPresentation(for url: URL) -> Presentation {
            url.hasRenderedPreview ? .markdownPreview : .source
        }
    }

    /// The file presented in this editor instance.
    let file: CEWorkspaceFile

    /// How the file is presented in this editor instance.
    let presentation: Presentation

    var id: String {
        "\(file.id)::\(presentation.rawValue)"
    }

    var title: String {
        switch presentation {
        case .source, .split:
            file.name
        case .markdownPreview:
            "\(file.name) Preview"
        }
    }

    /// A publisher for the user's current location in a file.
    @Published var cursorPositions: [CursorPosition]
    @Published var scrollPosition: CGPoint?

    @Published var findText: String?
    var findTextSubject: PassthroughSubject<String?, Never>

    @Published var replaceText: String?
    var replaceTextSubject: PassthroughSubject<String?, Never>

    var rangeTranslator: RangeTranslator = RangeTranslator()

    /// Markdown editing features for the source editor (pasting and dropping images).
    lazy var markdownEditing = MarkdownEditingCoordinator(editorInstance: self)

    /// The rendered page of an HTML file, kept while other tabs are shown so a slide deck stays on its slide.
    @MainActor lazy var htmlPreviewPage = HTMLPreviewPage()

    /// Publishes zero-based lines that should be revealed, so previews can scroll to them.
    let revealLineSubject = PassthroughSubject<Int, Never>()

    private var cancellables: Set<AnyCancellable> = []

    // MARK: - Init

    init(
        workspace: WorkspaceDocument?,
        file: CEWorkspaceFile,
        presentation: Presentation = .source,
        cursorPositions: [CursorPosition]? = nil
    ) {
        self.file = file
        self.presentation = presentation
        let url = file.url
        let editorState = EditorStateRestoration.shared?.restorationState(for: url)

        findText = workspace?.searchState?.searchQuery
        findTextSubject = PassthroughSubject()
        replaceText = workspace?.searchState?.replaceText
        replaceTextSubject = PassthroughSubject()

        self.cursorPositions = (
            cursorPositions ?? editorState?.editorCursorPositions ?? [CursorPosition(line: 1, column: 1)]
        )
        self.scrollPosition = editorState?.scrollPosition

        // Setup listeners

        Publishers.CombineLatest(
            $cursorPositions.removeDuplicates(),
            $scrollPosition
                .debounce(for: .seconds(0.1), scheduler: RunLoop.main) // This can trigger *very* often
                .removeDuplicates()
        )
        .sink { (cursorPositions, scrollPosition) in
            EditorStateRestoration.shared?.updateRestorationState(
                for: url,
                data: .init(cursorPositions: cursorPositions, scrollPosition: scrollPosition ?? .zero)
            )
        }
        .store(in: &cancellables)

        listenToFindText(workspace: workspace)
        listenToReplaceText(workspace: workspace)
    }

    /// A line a Markdown preview should scroll to once it has rendered, for a preview that doesn't exist yet when
    /// ``revealLine(_:)`` is called (a note just opened from a link to one of its headings, for example).
    var pendingPreviewLine: Int?

    /// Moves the cursor to a zero-based line and scrolls it to the top of the editor and of any preview.
    func revealLine(_ line: Int) {
        pendingPreviewLine = line
        rangeTranslator.revealLine(line)
        revealLineSubject.send(line)
    }

    // MARK: - Find/Replace Listeners

    func listenToFindText(workspace: WorkspaceDocument?) {
        workspace?.searchState?.$searchQuery
            .receive(on: RunLoop.main)
            .sink { [weak self] newQuery in
                if self?.findText != newQuery {
                    self?.findText = newQuery
                }
            }
            .store(in: &cancellables)
        findTextSubject
            .receive(on: RunLoop.main)
            .sink { [weak workspace, weak self] newFindText in
                if let newFindText, workspace?.searchState?.searchQuery != newFindText {
                    workspace?.searchState?.searchQuery = newFindText
                }
                self?.findText = workspace?.searchState?.searchQuery
            }
            .store(in: &cancellables)
    }

    func listenToReplaceText(workspace: WorkspaceDocument?) {
        workspace?.searchState?.$replaceText
            .receive(on: RunLoop.main)
            .sink { [weak self] newText in
                if self?.replaceText != newText {
                    self?.replaceText = newText
                }
            }
            .store(in: &cancellables)
        replaceTextSubject
            .receive(on: RunLoop.main)
            .sink { [weak workspace, weak self] newReplaceText in
                if let newReplaceText, workspace?.searchState?.replaceText != newReplaceText {
                    workspace?.searchState?.replaceText = newReplaceText
                }
                self?.replaceText = workspace?.searchState?.replaceText
            }
            .store(in: &cancellables)
    }

    // MARK: - Hashable, Equatable

    func hash(into hasher: inout Hasher) {
        hasher.combine(file)
        hasher.combine(presentation)
    }

    static func == (lhs: EditorInstance, rhs: EditorInstance) -> Bool {
        lhs.file == rhs.file && lhs.presentation == rhs.presentation
    }

    // MARK: - RangeTranslator

    /// Translates ranges (eg: from a cursor position) to other information like the number of lines in a range.
    class RangeTranslator: TextViewCoordinator {
        private weak var textViewController: TextViewController?

        /// A zero-based line to reveal as soon as the editor appears.
        var pendingRevealLine: Int?

        init() { }

        func prepareCoordinator(controller: TextViewController) {
            self.textViewController = controller
        }

        func controllerDidAppear(controller: TextViewController) {
            if controller.isEditable && controller.isSelectable {
                controller.view.window?.makeFirstResponder(controller.textView)
            }
            if let line = pendingRevealLine {
                pendingRevealLine = nil
                DispatchQueue.main.async { [weak self] in
                    self?.revealLine(line)
                }
            }
        }

        /// The zero-based source line at the top of the visible area, with the fraction of that line scrolled
        /// past. Returns `nil` if the editor isn't on screen.
        func topVisibleLine() -> Double? {
            guard let controller = textViewController,
                  let textView = controller.textView,
                  let scrollView = controller.scrollView else {
                return nil
            }
            let visibleTop = scrollView.contentView.bounds.origin.y + scrollView.contentInsets.top
            guard visibleTop > 1 else { return 0 }
            guard let position = textView.layoutManager.textLineForPosition(visibleTop) else { return nil }
            let fraction = position.height > 0 ? (visibleTop - position.yPos) / position.height : 0
            return Double(position.index) + Double(min(max(fraction, 0), 1))
        }

        /// Moves the cursor to the start of a zero-based line and scrolls that line to the top of the editor.
        func revealLine(_ line: Int) {
            guard let controller = textViewController,
                  let textView = controller.textView,
                  let scrollView = controller.scrollView,
                  let layoutManager = textView.layoutManager else {
                return
            }
            let lineCount = layoutManager.lineCount
            guard lineCount > 0,
                  let position = layoutManager.textLineForIndex(min(max(line, 0), lineCount - 1)) else {
                return
            }

            controller.setCursorPositions(
                [CursorPosition(range: NSRange(location: position.range.location, length: 0))],
                scrollToVisible: false
            )
            let origin = NSPoint(
                x: scrollView.contentView.bounds.origin.x,
                y: max(position.yPos - 8, 0) - scrollView.contentInsets.top
            )
            scrollView.contentView.scroll(to: origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        func destroy() {
            self.textViewController = nil
        }

        /// Returns the lines contained in the given range.
        /// - Parameter range: The range to use.
        /// - Returns: The number of lines contained by the given range. Or `0` if the text view could not be found,
        ///            or lines could not be found for the given range.
        func linesInRange(_ range: NSRange) -> Int {
            guard let controller = textViewController,
                  let scrollView = controller.view as? NSScrollView,
                  let textView = scrollView.documentView as? TextView,
                  // Find the lines at the beginning and end of the range
                  let startTextLine = textView.layoutManager.textLineForOffset(range.location),
                  let endTextLine = textView.layoutManager.textLineForOffset(range.upperBound) else {
                return 0
            }
            return (endTextLine.index - startTextLine.index) + 1
        }

        func moveLinesUp() {
            guard let controller = textViewController else { return }
            controller.moveLinesUp()
        }

        func moveLinesDown() {
            guard let controller = textViewController else { return }
            controller.moveLinesDown()
        }
    }
}
