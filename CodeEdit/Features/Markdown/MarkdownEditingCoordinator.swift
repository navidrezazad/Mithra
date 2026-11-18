//
//  MarkdownEditingCoordinator.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import AppKit
import CodeEditSourceEditor
import CodeEditTextView
import UniformTypeIdentifiers

/// Adds Markdown editing features to a source editor:
/// - Pasting an image with ⌘V saves it next to the note and inserts a link to it instead of pasting nothing.
/// - In a table, Tab and Shift-Tab align its columns and move to the next or previous cell (Tab in the last cell
///   adds a row).
final class MarkdownEditingCoordinator: TextViewCoordinator {
    weak var editorInstance: EditorInstance?
    private weak var controller: TextViewController?
    private var keyMonitor: Any?

    init(editorInstance: EditorInstance) {
        self.editorInstance = editorInstance
    }

    deinit {
        removeKeyMonitor()
    }

    func prepareCoordinator(controller: TextViewController) {
        self.controller = controller
        installKeyMonitor()
    }

    func destroy() {
        removeKeyMonitor()
        controller = nil
    }

    /// Copies or saves the images next to the note and inserts links to them at the cursor.
    func insertImages(files: [URL], data: [Data]) {
        guard let noteURL = editorInstance?.file.url else { return }
        do {
            var links = try files.map { try MarkdownImageImporter.markdown(forImageFile: $0, noteURL: noteURL) }
            links += try data.map { try MarkdownImageImporter.markdown(forImageData: $0, noteURL: noteURL) }
            if !links.isEmpty {
                insert(links.joined(separator: "\n"))
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func insert(_ text: String) {
        guard let textView = controller?.textView else { return }
        var ranges = textView.selectionManager.textSelections.map(\.range)
        if ranges.isEmpty {
            ranges = [NSRange(location: textView.textStorage.length, length: 0)]
        }
        textView.replaceCharacters(in: ranges, with: text)
    }

    // MARK: - Key handling

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if self.isPasteIntoThisEditor(event), MarkdownImageImporter.pasteboardHasImage(.general) {
                self.pasteImage()
                return nil
            }
            if let backwards = self.tabDirection(of: event), self.moveToTableCell(backwards: backwards) {
                return nil
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }

    // MARK: - Tables

    /// Aligns the columns of the table at the cursor (Editor › Markdown › Format Table).
    func formatTableAtCursor() {
        guard let textView = controller?.textView,
              let location = textView.selectionManager.textSelections.first?.range.location else {
            NSSound.beep()
            return
        }
        let text = textView.textStorage.string as NSString
        guard let table = MarkdownTableFormatter.table(in: text, at: location) else {
            NSSound.beep()
            return
        }
        apply(table, selecting: MarkdownTableFormatter.cell(at: location, in: table, text: text))
    }

    /// `false` for Tab, `true` for Shift-Tab, typed in this editor; `nil` for anything else.
    private func tabDirection(of event: NSEvent) -> Bool? {
        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard event.keyCode == 48, modifiers.isEmpty || modifiers == .shift,
              let textView = controller?.textView,
              textView.isEditable,
              let window = textView.window,
              window === event.window,
              window.firstResponder === textView else {
            return nil
        }
        return modifiers == .shift
    }

    /// Moves to the next (or previous) cell of the table at the cursor, aligning the table. Returns `false`, doing
    /// nothing, outside a table, so Tab works as usual there.
    private func moveToTableCell(backwards: Bool) -> Bool {
        guard let textView = controller?.textView,
              textView.selectionManager.textSelections.count == 1,
              let location = textView.selectionManager.textSelections.first?.range.location else {
            return false
        }
        let text = textView.textStorage.string as NSString
        guard var table = MarkdownTableFormatter.table(in: text, at: location) else { return false }

        let cell = MarkdownTableFormatter.cell(at: location, in: table, text: text)
        var target = MarkdownTableFormatter.neighbor(of: cell, in: table, backwards: backwards)
        if target == nil {
            table.rows.append(Array(repeating: "", count: table.columnCount))
            target = MarkdownTableFormatter.Cell(row: table.rows.count - 1, column: 0)
        }
        apply(table, selecting: target)
        return true
    }

    /// Replaces the table with its aligned text (unless it already is aligned) and selects a cell's text.
    private func apply(_ table: MarkdownTableFormatter.Table, selecting cell: MarkdownTableFormatter.Cell?) {
        guard let textView = controller?.textView else { return }
        let formatted = MarkdownTableFormatter.format(table)
        if formatted.text != (textView.textStorage.string as NSString).substring(with: table.range) {
            textView.replaceCharacters(in: [table.range], with: formatted.text)
        }
        guard let cell, cell.row < formatted.cellRanges.count,
              cell.column < formatted.cellRanges[cell.row].count else {
            return
        }
        let range = formatted.cellRanges[cell.row][cell.column]
        textView.selectionManager.setSelectedRange(
            NSRange(location: table.range.location + range.location, length: range.length)
        )
    }

    // MARK: - Paste

    private func isPasteIntoThisEditor(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard modifiers == .command,
              event.charactersIgnoringModifiers?.lowercased() == "v",
              let textView = controller?.textView,
              textView.isEditable,
              let window = textView.window else {
            return false
        }
        return window === event.window && window.firstResponder === textView
    }

    private func pasteImage() {
        guard let noteURL = editorInstance?.file.url else { return }
        do {
            if let markdown = try MarkdownImageImporter.markdown(from: .general, noteURL: noteURL) {
                insert(markdown)
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

/// Saves pasted and dropped images next to a note and builds Markdown links to them.
///
/// New images go into an `assets` folder beside the note. Image files that already live in the note's folder are
/// linked where they are instead of being copied.
enum MarkdownImageImporter {
    static let assetsFolderName = "assets"

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "svg", "avif"
    ]

    static func isImageFile(_ url: URL) -> Bool {
        url.isFileURL && imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// Whether ⌘V should paste an image rather than text.
    ///
    /// Text copied together with an image rendition (spreadsheet cells, styled text) still pastes as text.
    static func pasteboardHasImage(_ pasteboard: NSPasteboard) -> Bool {
        let files = fileURLs(on: pasteboard)
        if !files.isEmpty {
            return files.allSatisfy(isImageFile)
        }
        guard pasteboard.availableType(from: [.png, .tiff]) != nil else {
            return false
        }
        guard let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return true
        }
        // "Copy Image" in a browser puts the image's address on the pasteboard as text.
        let isSingleWebAddress = !text.contains(where: \.isWhitespace)
            && (text.hasPrefix("http://") || text.hasPrefix("https://"))
        return isSingleWebAddress
    }

    /// Saves the image on the pasteboard and returns a link to it, or `nil` if there's no image.
    static func markdown(from pasteboard: NSPasteboard, noteURL: URL) throws -> String? {
        let files = fileURLs(on: pasteboard)
        if !files.isEmpty, files.allSatisfy(isImageFile) {
            return try files.map { try markdown(forImageFile: $0, noteURL: noteURL) }.joined(separator: "\n")
        }
        if let png = pasteboard.data(forType: .png) {
            return try markdown(forImageData: png, noteURL: noteURL)
        }
        if let tiff = pasteboard.data(forType: .tiff), let png = pngData(from: tiff) {
            return try markdown(forImageData: png, noteURL: noteURL)
        }
        return nil
    }

    static func markdown(forImageFile url: URL, noteURL: URL) throws -> String {
        let noteFolder = noteURL.deletingLastPathComponent().standardizedFileURL
        let source = url.standardizedFileURL
        let alt = source.deletingPathExtension().lastPathComponent

        if source.path.hasPrefix(noteFolder.path + "/") {
            return imageLink(alt: alt, relativePath: String(source.path.dropFirst(noteFolder.path.count + 1)))
        }

        let folder = try assetsFolder(for: noteURL)
        let name = uniqueFileName(in: folder, base: alt, fileExtension: source.pathExtension)
        try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent(name))
        return imageLink(alt: alt, relativePath: assetsFolderName + "/" + name)
    }

    static func markdown(forImageData data: Data, noteURL: URL) throws -> String {
        let folder = try assetsFolder(for: noteURL)
        let png = pngData(from: data) ?? data
        let name = uniqueFileName(in: folder, base: "pasted-image-" + timestamp(), fileExtension: "png")
        try png.write(to: folder.appendingPathComponent(name), options: .atomic)
        return imageLink(alt: "", relativePath: assetsFolderName + "/" + name)
    }

    static func imageLink(alt: String, relativePath: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "()")
        let path = relativePath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
        let cleanAlt = alt.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
        return "![\(cleanAlt)](\(path))"
    }

    /// Loads the file URLs and image data from dropped items, calling `completion` on the main queue.
    static func loadDroppedItems(_ providers: [NSItemProvider], completion: @escaping ([URL], [Data]) -> Void) {
        let group = DispatchGroup()
        let results = DroppedItems()

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        results.append(url)
                    } else if let url = item as? URL {
                        results.append(url)
                    }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                group.enter()
                _ = provider.loadObject(ofClass: NSImage.self) { object, _ in
                    defer { group.leave() }
                    if let tiff = (object as? NSImage)?.tiffRepresentation, let png = pngData(from: tiff) {
                        results.append(png)
                    }
                }
            }
        }

        group.notify(queue: .main) {
            completion(results.urls, results.images)
        }
    }

    // MARK: - Helpers

    private static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
    }

    private static func pngData(from data: Data) -> Data? {
        NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    }

    private static func assetsFolder(for noteURL: URL) throws -> URL {
        let folder = noteURL.deletingLastPathComponent().appendingPathComponent(assetsFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func uniqueFileName(in folder: URL, base: String, fileExtension: String) -> String {
        let suffix = fileExtension.isEmpty ? "" : "." + fileExtension
        var name = base + suffix
        var counter = 1
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            name = "\(base)-\(counter)\(suffix)"
            counter += 1
        }
        return name
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

/// Collects results from item provider callbacks, which can arrive on any thread.
private final class DroppedItems: @unchecked Sendable {
    private let lock = NSLock()
    private var storedURLs: [URL] = []
    private var storedImages: [Data] = []

    var urls: [URL] { lock.withLock { storedURLs } }
    var images: [Data] { lock.withLock { storedImages } }

    func append(_ url: URL) {
        lock.withLock { storedURLs.append(url) }
    }

    func append(_ image: Data) {
        lock.withLock { storedImages.append(image) }
    }
}
