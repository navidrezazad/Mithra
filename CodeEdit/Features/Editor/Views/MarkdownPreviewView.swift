//
//  MarkdownPreviewView.swift
//  CodeEdit
//
//  Created by Claude on 01/05/2026.
//

import AppKit
import SwiftUI

/// Shows a rendered preview of a Markdown document.
///
/// The web view comes from ``MarkdownPreviewPagePool``, so switching between tabs reuses an already loaded
/// renderer instead of starting a new one. When `syncsWithEditor` is set, the preview follows the scroll
/// position of the tab's source editor.
struct MarkdownPreviewView: View {
    @ObservedObject private var codeFile: CodeFileDocument
    private let editorInstance: EditorInstance?
    private let isActive: Bool
    private let syncsWithEditor: Bool

    @EnvironmentObject private var editor: Editor
    @EnvironmentObject private var editorManager: EditorManager

    @Environment(\.colorScheme)
    private var colorScheme

    @Environment(\.edgeInsets)
    private var edgeInsets

    @StateObject private var controller = MarkdownPreviewController()

    init(
        codeFile: CodeFileDocument,
        editorInstance: EditorInstance? = nil,
        isActive: Bool = true,
        syncsWithEditor: Bool = false
    ) {
        self.codeFile = codeFile
        self.editorInstance = editorInstance
        self.isActive = isActive
        self.syncsWithEditor = syncsWithEditor
    }

    var body: some View {
        MarkdownPreviewWebView(
            controller: controller,
            configuration: MarkdownPreviewController.Configuration(
                codeFile: codeFile,
                editorInstance: editorInstance,
                workspaceURL: editor.workspace?.fileURL,
                isActive: isActive,
                syncsWithEditor: syncsWithEditor,
                colorScheme: colorScheme,
                insets: edgeInsets,
                onRevealLine: revealLine,
                onOpenURL: openURL,
                onNavigateHistory: { forward in
                    if forward {
                        editor.goForwardInHistory()
                    } else {
                        editor.goBackInHistory()
                    }
                }
            )
        )
        .frame(minWidth: 200, maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Double-clicking the preview moves the source cursor to that line, showing the source if needed.
    private func revealLine(_ line: Int) {
        guard let editorInstance else { return }
        if editorInstance.presentation == .markdownPreview {
            editor.setMarkdownPresentation(.split, for: editorInstance, revealing: line)
        } else {
            editorInstance.revealLine(line)
        }
    }

    /// Opens a clicked link to a local file: text files in a tab, anything else in its default app.
    private func openURL(_ url: URL) {
        // Drop any `#fragment`; `path` is already percent-decoded.
        let fileURL = URL(fileURLWithPath: url.path)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            NSSound.beep()
            return
        }

        let contentType = (try? fileURL.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        let isText = contentType?.conforms(to: .text) ?? false
        guard isText else {
            NSWorkspace.shared.open(fileURL)
            return
        }

        let path = fileURL.path(percentEncoded: false)
        let file = editor.workspace?.workspaceFileManager?.getFile(path, createIfNotFound: true)
            ?? CEWorkspaceFile(url: fileURL)
        editorManager.activeEditor = editor
        editor.openTab(file: file)

        // A link to a heading (`notes.md#results`) or a line (`#L12`) scrolls the opened note there.
        if let fragment = url.fragment, !fragment.isEmpty,
           let text = file.fileDocument?.content?.string ?? Self.smallLocalText(at: fileURL),
           let line = MarkdownHeadingAnchors.line(forFragment: fragment, in: text) {
            editor.selectedTab?.revealLine(line)
        }
    }

    /// The text of a local file of up to 5 MB; `nil` for one that's only in iCloud (reading it would download it).
    private static func smallLocalText(at url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0,
              info.st_size <= 5 * 1024 * 1024 else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

private struct MarkdownPreviewWebView: NSViewRepresentable {
    let controller: MarkdownPreviewController
    let configuration: MarkdownPreviewController.Configuration

    func makeCoordinator() -> MarkdownPreviewController {
        controller
    }

    func makeNSView(context: Context) -> MarkdownPreviewContainerView {
        let container = MarkdownPreviewContainerView()
        controller.apply(configuration)
        let page = MarkdownPreviewPagePool.shared.checkout(preferring: controller.documentID)
        container.attach(page)
        controller.attach(page)
        return container
    }

    func updateNSView(_ container: MarkdownPreviewContainerView, context: Context) {
        controller.apply(configuration)
    }

    static func dismantleNSView(_ container: MarkdownPreviewContainerView, coordinator: MarkdownPreviewController) {
        _ = coordinator.detach()
        if let page = container.detach() {
            MarkdownPreviewPagePool.shared.checkin(page)
        }
    }
}
