//
//  HTMLPreviewView.swift
//  CodeEdit
//
//  Created by Claude on 07/12/2026.
//

import SwiftUI

/// Shows an HTML file rendered, as a browser would show it (see ``HTMLPreviewPage``).
struct HTMLPreviewView: View {
    let editorInstance: EditorInstance

    @EnvironmentObject private var editor: Editor

    @Environment(\.edgeInsets)
    private var edgeInsets

    var body: some View {
        HTMLPreviewWebView(
            page: editorInstance.htmlPreviewPage,
            fileURL: editorInstance.file.url,
            readAccessFolder: readAccessFolder
        )
        // A page lays itself out in its own window, so it sits below the tab bar and above the status bar instead
        // of scrolling under them.
        .padding(.top, edgeInsets.top - 1.74)
        .padding(.bottom, StatusBarView.height + 1.26)
        .frame(minWidth: 200, maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The folder the page may read files from: the workspace, so a page can use files in the folders above its own,
    /// or the file's own folder when it's outside the workspace.
    private var readAccessFolder: URL {
        let fileURL = editorInstance.file.url.standardizedFileURL
        let folder = fileURL.deletingLastPathComponent()
        guard let workspace = editor.workspace?.fileURL?.standardizedFileURL else { return folder }
        let workspacePath = workspace.path.hasSuffix("/") ? workspace.path : workspace.path + "/"
        return fileURL.path.hasPrefix(workspacePath) ? workspace : folder
    }
}

/// Shows an HTML file's source and its preview side by side in one tab. The preview reloads when the source is saved,
/// which autosave does a moment after you stop typing.
struct HTMLSplitView: View {
    let editorInstance: EditorInstance
    let codeFile: CodeFileDocument

    var body: some View {
        HSplitView {
            CodeFileView(editorInstance: editorInstance, codeFile: codeFile)
                .frame(minWidth: 200, idealWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
            HTMLPreviewView(editorInstance: editorInstance)
                .frame(minWidth: 200, idealWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct HTMLPreviewWebView: NSViewRepresentable {
    let page: HTMLPreviewPage
    let fileURL: URL
    let readAccessFolder: URL

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        attach(to: container)
    }

    static func dismantleNSView(_ container: NSView, coordinator: ()) {
        // The page stays with its tab, for when the tab is shown again.
        container.subviews.forEach { $0.removeFromSuperview() }
    }

    private func attach(to container: NSView) {
        if page.webView.superview !== container {
            page.webView.removeFromSuperview()
            page.webView.frame = container.bounds
            page.webView.autoresizingMask = [.width, .height]
            container.addSubview(page.webView)
        }
        page.show(fileURL, readAccess: readAccessFolder)
    }
}
