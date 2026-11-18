//
//  MarkdownSplitView.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import SwiftUI
import UniformTypeIdentifiers

/// Shows a Markdown file's source and its live preview side by side in one tab.
///
/// The preview follows the editor's scroll position, and double-clicking the preview moves the cursor to that
/// line of the source.
struct MarkdownSplitView: View {
    @ObservedObject var editorInstance: EditorInstance
    @ObservedObject var codeFile: CodeFileDocument
    let isActive: Bool

    var body: some View {
        HSplitView {
            MarkdownSourceEditorView(editorInstance: editorInstance, codeFile: codeFile)
                .frame(minWidth: 200, idealWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
            MarkdownPreviewView(
                codeFile: codeFile,
                editorInstance: editorInstance,
                isActive: isActive,
                syncsWithEditor: true
            )
            .frame(minWidth: 200, idealWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The source editor for Markdown files. Pasting or dropping an image saves it next to the note and inserts a
/// link to it.
struct MarkdownSourceEditorView: View {
    @ObservedObject var editorInstance: EditorInstance
    @ObservedObject var codeFile: CodeFileDocument

    @EnvironmentObject private var editor: Editor
    @EnvironmentObject private var editorManager: EditorManager

    var body: some View {
        CodeFileView(
            editorInstance: editorInstance,
            codeFile: codeFile,
            textViewCoordinators: [editorInstance.markdownEditing]
        )
        .onDrop(
            of: [.fileURL, .image],
            delegate: MarkdownDropDelegate(editing: editorInstance.markdownEditing, openFiles: openFiles)
        )
    }

    /// Dropped files that aren't images open in tabs, like drops anywhere else in the editor.
    private func openFiles(_ urls: [URL]) {
        editorManager.activeEditor = editor
        for url in urls {
            let file = editor.workspace?.workspaceFileManager?.getFile(
                url.path(percentEncoded: false),
                createIfNotFound: true
            ) ?? CEWorkspaceFile(url: url)
            editor.openTab(file: file)
        }
    }
}

/// Inserts dropped images into the note, and hands every other dropped file to `openFiles`.
struct MarkdownDropDelegate: DropDelegate {
    let editing: MarkdownEditingCoordinator
    let openFiles: @MainActor ([URL]) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL, .image])
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        let providers = info.itemProviders(for: [.fileURL, .image])
        MarkdownImageImporter.loadDroppedItems(providers) { fileURLs, imageData in
            let imageFiles = fileURLs.filter(MarkdownImageImporter.isImageFile)
            let otherFiles = fileURLs.filter { !MarkdownImageImporter.isImageFile($0) }
            editing.insertImages(files: imageFiles, data: imageData)
            if !otherFiles.isEmpty {
                MainActor.assumeIsolated {
                    openFiles(otherFiles)
                }
            }
        }
        return true
    }
}
