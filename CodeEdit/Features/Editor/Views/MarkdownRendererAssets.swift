//
//  MarkdownRendererAssets.swift
//  CodeEdit
//
//  Created by Claude on 01/05/2026.
//

import Foundation

// Vendored from jsDelivr npm distributions so Markdown preview works offline.
// marked: MIT, DOMPurify: Apache-2.0/MPL-2.0, KaTeX: MIT.
// markdown-preview.* and markdown-highlight.js are part of CodeEditMD.
enum MarkdownRendererAssets {
    /// The files the preview page is allowed to load through ``MarkdownPreviewScheme/app``.
    static let servedFiles: Set<String> = [
        "markdown-preview.html",
        "markdown-preview.css",
        "markdown-preview.js",
        "markdown-highlight.js",
        "marked.min.js",
        "purify.min.js",
        "katex.min.js",
        "katex.min.css"
    ]

    /// Returns the contents of a served renderer file. Files are read on demand rather than kept in memory.
    static func data(named name: String) -> Data? {
        guard servedFiles.contains(name), let url = url(named: name) else {
            return nil
        }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    /// Returns the contents of a served renderer file as text, or an empty string if it is missing.
    static func string(named name: String) -> String {
        guard let data = data(named: name), let string = String(data: data, encoding: .utf8) else {
            assertionFailure("Missing Markdown renderer resource: \(name)")
            return ""
        }
        return string
    }

    static func mimeType(named name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "html":
            return "text/html"
        case "css":
            return "text/css"
        case "js":
            return "text/javascript"
        default:
            return "application/octet-stream"
        }
    }

    static func url(named name: String) -> URL? {
        let fileExtension = (name as NSString).pathExtension
        let baseName = (name as NSString).deletingPathExtension
        return bundledResourceURL(baseName, fileExtension: fileExtension)
            ?? sourceTreeResourceURL(baseName, fileExtension: fileExtension)
    }

    private static func bundledResourceURL(_ name: String, fileExtension: String) -> URL? {
        let bundle = Bundle.main
        let subdirectories = [
            nil,
            "MarkdownRenderer",
            "Resources/MarkdownRenderer",
            "Features/Editor/Resources/MarkdownRenderer"
        ]

        for subdirectory in subdirectories {
            if let url = bundle.url(forResource: name, withExtension: fileExtension, subdirectory: subdirectory) {
                return url
            }
        }

        return nil
    }

    private static func sourceTreeResourceURL(_ name: String, fileExtension: String) -> URL? {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Resources/MarkdownRenderer/\(name).\(fileExtension)")
            .standardizedFileURL

        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
