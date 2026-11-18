//
//  OpenQuicklyPreviewView.swift
//  CodeEditModules/QuickOpen
//
//  Created by Pavel Kasila on 20.03.22.
//

import SwiftUI

struct OpenQuicklyPreviewView: View {

    private let queue = DispatchQueue(label: "app.codeedit.CodeEdit.quickOpen.preview")
    private let item: CEWorkspaceFile

    @StateObject var editorInstance: EditorInstance
    @StateObject var document: CodeFileDocument

    @StateObject var undoRegistration: UndoManagerRegistration = UndoManagerRegistration()

    private struct UnavailableReason {
        let title: String
        let description: String
        let systemImage: String
    }

    /// Why the file isn't previewed, if it isn't.
    private let unavailableReason: UnavailableReason?

    /// Files larger than this aren't read just to preview them.
    private static let maximumPreviewSize = 5 * 1024 * 1024

    init(item: CEWorkspaceFile) {
        self.item = item
        // The preview is read on the main thread: reading a file that's only in iCloud would wait for the download
        // and freeze the app, and a huge file would be read in full just to show its first lines.
        var info = stat()
        if lstat(item.url.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) != 0 {
            unavailableReason = UnavailableReason(
                title: "Not Downloaded",
                description: "This file is stored in iCloud. Open it to download it.",
                systemImage: "icloud"
            )
        } else if Int(info.st_size) > Self.maximumPreviewSize {
            unavailableReason = UnavailableReason(
                title: "Too Large to Preview",
                description: "Open the file to see its contents.",
                systemImage: "doc"
            )
        } else {
            unavailableReason = nil
        }
        let doc = unavailableReason != nil ? nil : try? CodeFileDocument(
            for: item.url,
            withContentsOf: item.url,
            ofType: item.contentType?.identifier ?? "public.source-code"
        )
        self._editorInstance = .init(wrappedValue: EditorInstance(workspace: nil, file: item))
        self._document = .init(wrappedValue: doc ?? .init())
    }

    var body: some View {
        if let unavailableReason {
            CEContentUnavailableView(
                unavailableReason.title,
                description: unavailableReason.description,
                systemImage: unavailableReason.systemImage
            )
        } else if let utType = document.utType, utType.conforms(to: .text) {
            CodeFileView(editorInstance: editorInstance, codeFile: document, isEditable: false)
                .environmentObject(undoRegistration)
        } else {
            NonTextFileView(fileDocument: document)
        }
    }
}
