//
//  MarkdownPreviewController.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import AppKit
import Combine
import SwiftUI

/// Drives one Markdown preview: watches the document for edits, renders into a pooled
/// ``MarkdownPreviewPage``, and keeps the preview in step with the source editor.
@MainActor
final class MarkdownPreviewController: ObservableObject {
    /// The inputs a preview view hands to its controller.
    struct Configuration {
        let codeFile: CodeFileDocument
        let editorInstance: EditorInstance?
        let workspaceURL: URL?
        let isActive: Bool
        let syncsWithEditor: Bool
        let colorScheme: ColorScheme
        let insets: EdgeInsets
        let onRevealLine: @MainActor (Int) -> Void
        let onOpenURL: @MainActor (URL) -> Void
        /// Goes back (`false`) or forward (`true`) in the editor's history, from the mouse's back and forward buttons.
        var onNavigateHistory: (@MainActor (Bool) -> Void)?
    }

    private static let largeDocumentLength = 1_000_000
    private static let hugeDocumentLength = 5_000_000

    private weak var codeFile: CodeFileDocument?
    private weak var editorInstance: EditorInstance?
    private var workspaceURL: URL?
    private var page: MarkdownPreviewPage?

    private var observedStorage: NSTextStorage?
    private var storageObservation: NotificationObservation?
    private var editorCancellables = Set<AnyCancellable>()
    private var refreshWorkItem: DispatchWorkItem?

    /// Incremented for every text change; compared instead of the text itself.
    private var contentVersion = 0
    private var renderedVersion: Int?

    private var isActive = true
    private var syncsWithEditor = false
    private var colorScheme = "light"
    private var insets = EdgeInsets()
    private var lastSyncedLine: Double?

    private var onRevealLine: (@MainActor (Int) -> Void)?
    private var onOpenURL: (@MainActor (URL) -> Void)?
    private var onNavigateHistory: (@MainActor (Bool) -> Void)?

    /// A stable identifier for the previewed document, used by the page to keep per-document state.
    var documentID: String? {
        guard let codeFile else { return nil }
        return codeFile.fileURL?.standardizedFileURL.path ?? "untitled-\(ObjectIdentifier(codeFile).hashValue)"
    }

    func apply(_ configuration: Configuration) {
        onRevealLine = configuration.onRevealLine
        onOpenURL = configuration.onOpenURL
        onNavigateHistory = configuration.onNavigateHistory
        workspaceURL = configuration.workspaceURL

        if codeFile !== configuration.codeFile || observedStorage !== configuration.codeFile.content {
            codeFile = configuration.codeFile
            contentVersion += 1
            observeText(of: configuration.codeFile)
        }

        if editorInstance !== configuration.editorInstance {
            editorInstance = configuration.editorInstance
            observeEditor()
        }

        if syncsWithEditor != configuration.syncsWithEditor {
            syncsWithEditor = configuration.syncsWithEditor
            lastSyncedLine = nil
        }

        let scheme = configuration.colorScheme == .dark ? "dark" : "light"
        if scheme != colorScheme || configuration.insets != insets {
            colorScheme = scheme
            insets = configuration.insets
            applyAppearance()
        }

        if configuration.isActive != isActive {
            isActive = configuration.isActive
            if !isActive {
                refreshWorkItem?.cancel()
                refreshWorkItem = nil
            }
        }

        renderIfNeeded()
        syncToEditor()
    }

    // MARK: - Page

    func attach(_ page: MarkdownPreviewPage) {
        self.page = page
        page.delegate = self
        // The page may last have shown a different document. The renderer only rebuilds blocks that differ.
        renderedVersion = nil
        lastSyncedLine = nil
        applyAppearance()
        renderIfNeeded()
        syncToEditor()
    }

    func detach() -> MarkdownPreviewPage? {
        refreshWorkItem?.cancel()
        refreshWorkItem = nil
        let detached = page
        detached?.delegate = nil
        page = nil
        return detached
    }

    /// Renders the current text if the preview is visible and the page hasn't rendered this version yet.
    func renderIfNeeded(force: Bool = false) {
        refreshWorkItem?.cancel()
        refreshWorkItem = nil

        guard isActive, let page, let codeFile else { return }
        if codeFile.content !== observedStorage {
            // The document replaced its text storage, for example after reverting to the saved file.
            contentVersion += 1
            observeText(of: codeFile)
        }
        guard force || renderedVersion != contentVersion else { return }

        let folderURL = codeFile.fileURL?.deletingLastPathComponent()
        page.setAllowedResourceRoots([folderURL, workspaceURL].compactMap { $0 })
        page.documentID = documentID

        var payload: [String: Any] = [
            "version": contentVersion,
            "markdown": codeFile.content?.string ?? "",
            "colorScheme": colorScheme,
            "useResourceScheme": true
        ]
        payload["docId"] = documentID
        payload["baseURL"] = folderURL?.absoluteString
        page.call("CodeEditPreview.render(payload);", arguments: ["payload": payload])
        renderedVersion = contentVersion
    }

    // MARK: - Observation

    private func observeText(of codeFile: CodeFileDocument) {
        storageObservation = nil
        observedStorage = codeFile.content
        guard let storage = codeFile.content else { return }

        // Observing the text storage directly keeps working when the source editor isn't on screen.
        // `queue: nil` delivers synchronously, while `editedMask` still describes the edit.
        storageObservation = NotificationObservation(NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification,
            object: storage,
            queue: nil
        ) { [weak self] notification in
            let changedCharacters = (notification.object as? NSTextStorage)?
                .editedMask.contains(.editedCharacters) ?? false
            guard changedCharacters else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.textDidChange() }
            } else {
                DispatchQueue.main.async { self?.textDidChange() }
            }
        })
    }

    private func textDidChange() {
        contentVersion += 1
        guard isActive else { return }

        refreshWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.renderIfNeeded() }
        }
        refreshWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + refreshDelay, execute: workItem)
    }

    private var refreshDelay: DispatchTimeInterval {
        let length = codeFile?.content?.length ?? 0
        if length >= Self.hugeDocumentLength {
            return .milliseconds(1_000)
        }
        if length >= Self.largeDocumentLength {
            return .milliseconds(400)
        }
        return .milliseconds(120)
    }

    private func observeEditor() {
        editorCancellables.removeAll()
        guard let editorInstance else { return }

        editorInstance.$scrollPosition
            .throttle(for: .milliseconds(16), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.syncToEditor() }
            .store(in: &editorCancellables)

        editorInstance.revealLineSubject
            .sink { [weak self] line in
                guard let self else { return }
                self.scrollPreview(toLine: Double(line))
                // Before the first render the scroll would be lost, so it's applied again after it.
                if self.renderedVersion != nil {
                    self.editorInstance?.pendingPreviewLine = nil
                }
            }
            .store(in: &editorCancellables)
    }

    // MARK: - Scrolling and appearance

    /// Scrolls the preview so the source line at the top of the editor is at the top of the preview.
    private func syncToEditor() {
        guard syncsWithEditor, isActive, page != nil,
              let line = editorInstance?.rangeTranslator.topVisibleLine() else {
            return
        }
        if let lastSyncedLine, abs(lastSyncedLine - line) < 0.01 {
            return
        }
        scrollPreview(toLine: line)
    }

    private func scrollPreview(toLine line: Double) {
        lastSyncedLine = line
        page?.call("CodeEditPreview.syncToLine(line);", arguments: ["line": line])
    }

    private func applyAppearance() {
        page?.call(
            "CodeEditPreview.setColorScheme(scheme); CodeEditPreview.setInsets(insets);",
            arguments: [
                "scheme": colorScheme,
                "insets": ["top": Double(insets.top), "bottom": Double(insets.bottom)]
            ]
        )
    }
}

extension MarkdownPreviewController: MarkdownPreviewPageDelegate {
    func previewPageDidBecomeReady(_ page: MarkdownPreviewPage) {
        // A new page, or one that reloaded after WebKit ended its content process.
        renderedVersion = nil
        lastSyncedLine = nil
        applyAppearance()
        renderIfNeeded()
        syncToEditor()
    }

    func previewPage(_ page: MarkdownPreviewPage, didRender version: Int?) {
        if let line = editorInstance?.pendingPreviewLine {
            editorInstance?.pendingPreviewLine = nil
            scrollPreview(toLine: Double(line))
        }
    }

    /// Ticks or unticks a task box (`- [ ]`) clicked in the preview, by editing the note.
    func previewPage(_ page: MarkdownPreviewPage, didRequestToggleTaskAt line: Int, lineCount: Int, index: Int) {
        guard let storage = codeFile?.content,
              let toggle = MarkdownTaskList.toggle(
                in: storage.string as NSString,
                firstLine: line,
                lineCount: lineCount,
                index: index
              ) else {
            NSSound.beep()
            return
        }
        // Same length, so selections and undo history in an open source editor stay valid.
        storage.replaceCharacters(in: toggle.range, with: toggle.replacement)
        codeFile?.updateChangeCount(.changeDone)
    }

    func previewPage(_ page: MarkdownPreviewPage, didRequestHistory forward: Bool) {
        onNavigateHistory?(forward)
    }

    func previewPage(_ page: MarkdownPreviewPage, didRequestRevealOf line: Int) {
        onRevealLine?(line)
    }

    func previewPage(_ page: MarkdownPreviewPage, didRequestOpen url: URL) {
        onOpenURL?(url)
    }
}

/// Removes a block-based notification observer when released.
final class NotificationObservation {
    private let token: NSObjectProtocol

    init(_ token: NSObjectProtocol) {
        self.token = token
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}
