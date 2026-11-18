//
//  MarkdownPreviewExporter.swift
//  CodeEdit
//
//  Created by Codex on 01/05/2026.
//

import AppKit
import UniformTypeIdentifiers
import WebKit

/// Exports a Markdown document as a self-contained HTML file or a PDF, or prints it.
enum MarkdownPreviewExporter {
    static func exportHTML(markdown: String, sourceURL: URL?) {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.html]
        savePanel.canCreateDirectories = true
        savePanel.nameFieldStringValue = defaultName(for: sourceURL, fileExtension: "html")

        guard savePanel.runModal() == .OK, let destinationURL = savePanel.url else {
            return
        }

        do {
            try standaloneHTML(markdown: markdown, sourceURL: sourceURL)
                .write(to: destinationURL, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @MainActor
    static func exportPDF(markdown: String, sourceURL: URL?, window: NSWindow?) {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.pdf]
        savePanel.canCreateDirectories = true
        savePanel.nameFieldStringValue = defaultName(for: sourceURL, fileExtension: "pdf")

        guard savePanel.runModal() == .OK, let destinationURL = savePanel.url else {
            return
        }

        MarkdownPrintJob.start(markdown: markdown, sourceURL: sourceURL, destination: destinationURL, window: window)
    }

    @MainActor
    static func print(markdown: String, sourceURL: URL?, window: NSWindow?) {
        MarkdownPrintJob.start(markdown: markdown, sourceURL: sourceURL, destination: nil, window: window)
    }

    /// A single HTML file that renders the document without the app. KaTeX and the highlighter are
    /// only included when the document has math or code.
    static func standaloneHTML(markdown: String, sourceURL: URL?) -> String {
        let needsMath = ["$", "\\(", "\\[", "\\begin{"].contains { markdown.contains($0) }
        let needsCode = markdown.contains("```") || markdown.contains("~~~")

        var payload: [String: Any] = [
            "docId": "export",
            "markdown": markdown,
            "colorScheme": "light",
            "useResourceScheme": false
        ]
        payload["baseURL"] = sourceURL?.deletingLastPathComponent().absoluteString
        // JSONSerialization escapes "/", so "</script>" in the document can't end the script early.
        let payloadJSON = (try? JSONSerialization.data(withJSONObject: payload))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

        var styles = [MarkdownRendererAssets.string(named: "markdown-preview.css")]
        var scripts = [
            "window.CodeEditPreviewSettings = { standalone: true };",
            MarkdownRendererAssets.string(named: "marked.min.js"),
            MarkdownRendererAssets.string(named: "purify.min.js")
        ]
        if needsMath {
            styles.append(MarkdownRendererAssets.string(named: "katex.min.css"))
            scripts.append(MarkdownRendererAssets.string(named: "katex.min.js"))
        }
        if needsCode {
            scripts.append(MarkdownRendererAssets.string(named: "markdown-highlight.js"))
        }
        scripts.append(MarkdownRendererAssets.string(named: "markdown-preview.js"))
        scripts.append("CodeEditPreview.render(\(payloadJSON));")

        let title = sourceURL?.deletingPathExtension().lastPathComponent ?? "Markdown Preview"
        return """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <meta http-equiv="Content-Security-Policy" content="\(exportContentSecurityPolicy)">
          <title>\(escapeHTML(title))</title>
        \(styles.map { "<style>\n\($0)\n</style>" }.joined(separator: "\n"))
        </head>
        <body>
          <div id="renderer-status" class="renderer-status" hidden></div>
          <article id="content" class="markdown-body"></article>
        \(scripts.map { "<script>\n\(inlineScript($0))\n</script>" }.joined(separator: "\n"))
        </body>
        </html>
        """
    }

    static func defaultName(for sourceURL: URL?, fileExtension: String) -> String {
        guard let sourceURL else {
            return "Markdown Preview.\(fileExtension)"
        }
        return sourceURL.deletingPathExtension().lastPathComponent + "." + fileExtension
    }

    private static let exportContentSecurityPolicy = [
        "default-src 'none'",
        "img-src file: data:",
        "media-src file: data:",
        "style-src 'unsafe-inline'",
        "script-src 'unsafe-inline'",
        "font-src data:",
        "connect-src 'none'",
        "frame-src 'none'",
        "object-src 'none'",
        "base-uri 'none'",
        "form-action 'none'"
    ].joined(separator: "; ")

    private static func inlineScript(_ source: String) -> String {
        source.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// Renders a document off screen with the preview renderer, then prints it or saves it as a PDF.
@MainActor
final class MarkdownPrintJob: NSObject {
    private static var activeJobs: [MarkdownPrintJob] = []
    private static let timeout: TimeInterval = 20

    private let page = MarkdownPreviewPage()
    private let hostWindow: NSWindow
    private let markdown: String
    private let sourceURL: URL?
    private let destination: URL?
    private weak var parentWindow: NSWindow?
    private var didStartPrinting = false

    static func start(markdown: String, sourceURL: URL?, destination: URL?, window: NSWindow?) {
        let job = MarkdownPrintJob(markdown: markdown, sourceURL: sourceURL, destination: destination, window: window)
        activeJobs.append(job)
        job.begin()
    }

    private init(markdown: String, sourceURL: URL?, destination: URL?, window: NSWindow?) {
        self.markdown = markdown
        self.sourceURL = sourceURL
        self.destination = destination
        self.parentWindow = window
        // Letter width at 72 dpi minus margins; the print operation paginates the content.
        hostWindow = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 540, height: 720),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        super.init()
    }

    private func begin() {
        page.delegate = self
        if let contentView = hostWindow.contentView {
            page.webView.frame = contentView.bounds
            page.webView.autoresizingMask = [.width, .height]
            contentView.addSubview(page.webView)
        }

        let folderURL = sourceURL?.deletingLastPathComponent()
        page.setAllowedResourceRoots([folderURL].compactMap { $0 })
        var payload: [String: Any] = [
            "docId": "print",
            "version": 1,
            "markdown": markdown,
            "colorScheme": "light",
            "useResourceScheme": true
        ]
        payload["baseURL"] = folderURL?.absoluteString
        page.call("CodeEditPreview.render(payload);", arguments: ["payload": payload])

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeout) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.didStartPrinting else { return }
                self.finish(success: false, message: "The Markdown preview took too long to render.")
            }
        }
    }

    /// KaTeX and the highlighter load after the first render. Wait until math and code are finished.
    private func waitForAssets(attempt: Int = 0) {
        let script = """
            !document.querySelector('.math-pending')
              && !document.querySelector("pre > code[class*='language-']:not([data-highlighted])")
            """
        page.webView.evaluateJavaScript(script) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, !self.didStartPrinting else { return }
                if (result as? Bool) == true || attempt >= 30 {
                    self.runPrintOperation()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                        MainActor.assumeIsolated { self?.waitForAssets(attempt: attempt + 1) }
                    }
                }
            }
        }
    }

    private func runPrintOperation() {
        didStartPrinting = true

        let printInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        printInfo.topMargin = 36
        printInfo.bottomMargin = 36
        printInfo.leftMargin = 36
        printInfo.rightMargin = 36
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        if let destination {
            printInfo.jobDisposition = .save
            printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL.rawValue] = destination
        }

        let operation = page.webView.printOperation(with: printInfo)
        operation.jobTitle = sourceURL?.deletingPathExtension().lastPathComponent ?? "Markdown Preview"
        operation.showsPrintPanel = destination == nil
        operation.showsProgressPanel = destination == nil
        operation.view?.frame = page.webView.bounds

        if let window = parentWindow ?? (destination == nil ? nil : hostWindow) {
            operation.runModal(
                for: window,
                delegate: self,
                didRun: #selector(printOperationDidRun(_:success:contextInfo:)),
                contextInfo: nil
            )
        } else {
            finish(success: operation.run(), message: nil)
        }
    }

    /// AppKit can call this on the print operation's own thread; cleanup must happen on the main thread.
    @objc
    nonisolated private func printOperationDidRun(
        _ operation: NSPrintOperation,
        success: Bool,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.finish(success: success, message: nil)
            }
        }
    }

    private func finish(success: Bool, message: String?) {
        guard let index = Self.activeJobs.firstIndex(where: { $0 === self }) else { return }
        Self.activeJobs.remove(at: index)
        page.invalidate()
        hostWindow.close()

        if !success, let message {
            let alert = NSAlert()
            alert.messageText = destination == nil ? "Couldn't print the preview" : "Couldn't export the PDF"
            alert.informativeText = message
            alert.runModal()
        }
    }
}

extension MarkdownPrintJob: MarkdownPreviewPageDelegate {
    func previewPageDidBecomeReady(_ page: MarkdownPreviewPage) { }

    func previewPage(_ page: MarkdownPreviewPage, didRender version: Int?) {
        waitForAssets()
    }

    func previewPage(_ page: MarkdownPreviewPage, didRequestRevealOf line: Int) { }

    func previewPage(_ page: MarkdownPreviewPage, didRequestOpen url: URL) { }
}
