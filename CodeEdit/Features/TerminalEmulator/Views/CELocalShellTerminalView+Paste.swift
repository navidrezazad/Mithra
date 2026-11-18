//
//  CELocalShellTerminalView+Paste.swift
//  CodeEdit
//
//  Created by Claude on 18/11/2026.
//

import AppKit
import SwiftTerm

/// Pasting into the terminal (⌘V, or Paste in the context menu).
///
/// Text is pasted between bracketed-paste marks when the program in the terminal asked for them, as other terminals
/// do: shells then don't run pasted lines one by one, and coding agents take the text as one paste. Files copied in
/// Finder paste as their paths. An image, such as a screenshot copied with ⌃⇧⌘4, is saved as a PNG file and its path
/// is pasted, which Claude Code and Codex attach as an image. (⌃V still goes to the program, for agents that read
/// the clipboard themselves.)
extension CELocalShellTerminalView {
    static let pasteStart = "\u{1B}[200~"
    static let pasteEnd = "\u{1B}[201~"

    /// Pastes what's on the pasteboard: files as their paths, text as text, and an image as the path of a PNG file
    /// it's saved to.
    func paste(from pasteboard: NSPasteboard) {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        if !files.isEmpty {
            insertPaths(of: files)
        } else if let text = pasteboard.string(forType: .string) {
            sendPaste(text)
        } else if let image = TerminalPastedImages.save(from: pasteboard) {
            insertPaths(of: [image])
        } else {
            NSSound.beep()
        }
    }

    /// Sends text to the program as a paste.
    func sendPaste(_ text: String) {
        guard !text.isEmpty else { return }
        guard terminal.bracketedPasteMode else {
            send(txt: text)
            return
        }
        // Pasted text can't end the paste early, or what follows the mark would run as if it were typed.
        let body = text
            .replacingOccurrences(of: Self.pasteStart, with: "")
            .replacingOccurrences(of: Self.pasteEnd, with: "")
        send(txt: Self.pasteStart + body + Self.pasteEnd)
    }
}

/// Images pasted into terminals, saved as PNG files in CodeEdit's caches folder for a week.
enum TerminalPastedImages {
    static let keepDuration: TimeInterval = 7 * 24 * 3_600

    /// `~/Library/Caches/<bundle>/pasted-images`. The name has no spaces, so the paths paste unescaped.
    static func defaultFolder() throws -> URL {
        try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: Bundle.main.bundleIdentifier ?? "CodeEdit", directoryHint: .isDirectory)
            .appending(path: "pasted-images", directoryHint: .isDirectory)
    }

    /// Saves the image on the pasteboard as a PNG file and returns the file, or `nil` if there's no image.
    static func save(from pasteboard: NSPasteboard, in folder: URL? = nil, now: Date = Date()) -> URL? {
        guard let data = pngData(from: pasteboard) else { return nil }
        do {
            let folder = try folder ?? defaultFolder()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            removeOldImages(in: folder, now: now)
            let url = newFileURL(in: folder, date: now)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// The image on the pasteboard as PNG data. Screenshots are already PNG; other images are converted.
    static func pngData(from pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            return png
        }
        guard NSImage.canInit(with: pasteboard),
              let image = NSImage(pasteboard: pasteboard),
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return bitmap.representation(using: .png, properties: [:])
    }

    /// `pasted-2026-11-18-091530.png`, with `-2`, `-3`, … added when images are pasted in the same second.
    private static func newFileURL(in folder: URL, date: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = "pasted-\(formatter.string(from: date))"
        var url = folder.appending(path: base + ".png")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(base)-\(number).png")
            number += 1
        }
        return url
    }

    private static func removeOldImages(in folder: URL, now: Date) {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        for file in files where file.pathExtension == "png" {
            let modified = (try? file.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? now
            if now.timeIntervalSince(modified) > keepDuration {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
