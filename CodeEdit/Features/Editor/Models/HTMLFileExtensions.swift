//
//  HTMLFileExtensions.swift
//  CodeEdit
//
//  Created by Claude on 07/12/2026.
//

import Foundation

enum HTMLFileExtensions {
    static let supported: Set<String> = [
        "html",
        "htm",
        "xhtml"
    ]
}

extension URL {
    var isHTMLDocument: Bool {
        HTMLFileExtensions.supported.contains(pathExtension.lowercased())
    }

    /// Whether the file opens rendered: Markdown and HTML files have a preview, and can show their source and the
    /// preview side by side.
    var hasRenderedPreview: Bool {
        isMarkdownDocument || isHTMLDocument
    }
}
