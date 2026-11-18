//
//  CELocalShellTerminalView+Interaction.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import AppKit
import SwiftTerm

/// Dropping files on the terminal types their paths, ⌘-clicking a file mentioned in the output opens it, and the
/// context menu copies the last command's output.
extension CELocalShellTerminalView {
    /// Whether the program running in the terminal receives mouse events.
    var isMouseReportingActive: Bool {
        allowMouseReporting && terminal.mouseMode != .off
    }

    // MARK: - Dropping files

    static func droppedFileURLs(_ info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    /// Types the paths, escaped for the shell and followed by a space, as if they were pasted. That's what Terminal
    /// does when files are dropped on it, and lets a coding agent's prompt receive them as a paste.
    func insertPaths(of urls: [URL]) {
        sendPaste(urls.map { TerminalFileReference.shellEscaped($0.path) }.joined(separator: " ") + " ")
    }

    // MARK: - ⌘-clicking file references

    /// Opens the file mentioned where the user ⌘-clicked, if any. Returns whether the click should go no further.
    func openFileReference(at event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command),
              let openFileHandler,
              let (reference, url) = fileReference(at: convert(event.locationInWindow, from: nil)) else {
            return false
        }
        openFileHandler(url, reference.line)
        // A program that reads the mouse already got the press, so it gets the release too.
        return !isMouseReportingActive
    }

    /// The file reference under a point in the view, and the file it names.
    func fileReference(at point: NSPoint) -> (TerminalFileReference, URL)? {
        guard bounds.contains(point) else { return nil }
        let cell = cellSize
        let row = Int((bounds.height - point.y) / cell.height)
        let column = Int(point.x / cell.width)
        guard let line = terminal.getLine(row: row),
              let reference = TerminalFileReference.find(in: line.translateToString(), at: column),
              let url = reference.resolve(relativeTo: [reportedDirectory, startDirectory].compactMap { $0 }) else {
            return nil
        }
        return (reference, url)
    }

    /// The size of a character cell, measured the way SwiftTerm measures it.
    var cellSize: CGSize {
        let height = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        let width = font.advancement(forGlyph: font.glyph(withName: "W")).width
        return CGSize(width: max(1, width), height: max(1, height))
    }

    // MARK: - Context menu

    func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let copy = NSMenuItem(title: "Copy", action: #selector(copySelection(_:)), keyEquivalent: "")
        copy.isEnabled = !(getSelection() ?? "").isEmpty
        let paste = NSMenuItem(title: "Paste", action: #selector(pasteClipboard(_:)), keyEquivalent: "")
        let copyOutput = NSMenuItem(title: "Copy Last Output", action: #selector(copyLastOutput(_:)), keyEquivalent: "")
        copyOutput.isEnabled = outputCapture.lastOutput != nil
        copyOutput.toolTip = "The output of the last command that finished. Needs shell integration."
        for item in [copy, paste, copyOutput] {
            item.target = self
        }
        menu.items = [copy, paste, .separator(), copyOutput]
        return menu
    }

    @objc
    func copySelection(_ sender: Any?) {
        copy(self)
    }

    @objc
    func pasteClipboard(_ sender: Any?) {
        paste(self)
    }

    /// Copies the output of the last command that finished.
    @objc
    func copyLastOutput(_ sender: Any?) {
        guard let output = outputCapture.lastOutput else {
            NSSound.beep()
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(output, forType: .string)
    }
}

/// Opens files mentioned in terminal output.
enum TerminalFileOpener {
    /// Opens the file in the workspace that has the terminal when the file is in that workspace, and otherwise the
    /// way CodeEdit opens any file. `line` is one-based.
    @MainActor
    static func open(_ url: URL, line: Int?, fromTerminal terminalID: UUID) {
        let workspaces = CodeEditDocumentController.shared.documents.compactMap { $0 as? WorkspaceDocument }
        let owner = workspaces.first { workspace in
            workspace.utilityAreaModel?.terminals.contains { $0.id == terminalID } ?? false
        }
        if let owner, let editorManager = owner.editorManager,
           let file = owner.workspaceFileManager?.getFile(url.path, createIfNotFound: true) {
            editorManager.openTab(item: file)
            reveal(line, of: url, in: [owner])
            return
        }
        CodeEditDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        DispatchQueue.main.async {
            let workspaces = CodeEditDocumentController.shared.documents.compactMap { $0 as? WorkspaceDocument }
            reveal(line, of: url, in: workspaces)
        }
    }

    @MainActor
    private static func reveal(_ line: Int?, of url: URL, in workspaces: [WorkspaceDocument]) {
        guard let line, line > 0 else { return }
        for workspace in workspaces {
            if let tab = workspace.editorManager?.activeEditor.selectedTab,
               tab.file.url.standardizedFileURL == url.standardizedFileURL {
                tab.revealLine(line - 1)
                return
            }
        }
    }
}
