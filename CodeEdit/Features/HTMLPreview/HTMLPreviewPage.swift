//
//  HTMLPreviewPage.swift
//  CodeEdit
//
//  Created by Claude on 07/12/2026.
//

import AppKit
import WebKit

/// A web view that shows an HTML file as a browser would, from the file on disk: the images, styles, scripts and
/// pages it links to load from the folders around it.
///
/// The page reloads when the file, or a file next to it that it may use (styles, scripts, images, fonts), changes on
/// disk, so saving the source, its autosave, or an agent editing the file updates the preview.
///
/// Each preview tab keeps its page while other tabs are shown (see ``EditorInstance/htmlPreviewPage``), so a slide
/// deck stays on its slide, and the page goes away with its tab.
@MainActor
final class HTMLPreviewPage: NSObject {
    /// Changes to files with these extensions in the HTML file's folder, or a folder inside it, reload the page.
    nonisolated static let resourceExtensions: Set<String> = [
        "html", "htm", "xhtml", "css", "js", "mjs", "json", "svg", "png", "jpg", "jpeg", "gif", "webp", "avif", "ico",
        "woff", "woff2", "ttf", "otf", "mp4", "webm", "mov", "mp3", "m4a", "wav"
    ]
    /// How long the page waits for more changes before it reloads: editors and agents often write several files at
    /// once.
    static let reloadDelay: TimeInterval = 0.3

    let webView: WKWebView

    /// The HTML file shown.
    private(set) var fileURL: URL?
    /// The folder the page may read files from.
    private var readAccessFolder: URL?
    private var watcher: DirectoryEventStream?
    private var pendingReload: DispatchWorkItem?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        // Slide decks go full screen, like reveal.js with its F key.
        configuration.preferences.isElementFullscreenEnabled = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsMagnification = true
        // Inspect Element in the page's menu, for working on its HTML and CSS.
        webView.isInspectable = true
    }

    /// Shows the file. The page may read the files in `folder`, which holds the file: the workspace, or the file's
    /// own folder.
    func show(_ fileURL: URL, readAccess folder: URL) {
        guard fileURL != self.fileURL || folder != readAccessFolder else { return }
        self.fileURL = fileURL
        readAccessFolder = folder
        webView.loadFileURL(fileURL, allowingReadAccessTo: folder)
        watchFolder(of: fileURL)
    }

    /// Loads the page again, with its styles, scripts and images read again from disk. If a link in the preview
    /// went to another page, that page is the one loaded again.
    func reload() {
        pendingReload?.cancel()
        pendingReload = nil
        if webView.url == nil, let fileURL, let readAccessFolder {
            webView.loadFileURL(fileURL, allowingReadAccessTo: readAccessFolder)
        } else {
            webView.reloadFromOrigin()
        }
    }

    // MARK: - Following changes

    private func watchFolder(of fileURL: URL) {
        let htmlPath = Self.realPath(fileURL)
        let folderPath = Self.realPath(fileURL.deletingLastPathComponent())
        watcher = DirectoryEventStream(directory: folderPath) { [weak self] events in
            let affectsPage = events.contains { event in
                Self.affectsPage(changedPath: event.path, htmlPath: htmlPath, folderPath: folderPath)
            }
            guard affectsPage else { return }
            Task { @MainActor [weak self] in
                self?.scheduleReload()
            }
        }
    }

    /// The file's real path, as file system events name it. (`resolvingSymlinksInPath()` takes `/private` off paths
    /// like `/private/var/folders`, and events keep it.)
    nonisolated static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Whether a changed file may change the page: the HTML file itself, or a file pages use in its folder or a
    /// folder inside it, outside hidden folders and `node_modules`.
    nonisolated static func affectsPage(changedPath: String, htmlPath: String, folderPath: String) -> Bool {
        if changedPath == htmlPath {
            return true
        }
        guard changedPath.hasPrefix(folderPath + "/") else { return false }
        let folders = changedPath.dropFirst(folderPath.count + 1).split(separator: "/").dropLast()
        if folders.contains(where: { $0.hasPrefix(".") || $0 == "node_modules" }) {
            return false
        }
        return resourceExtensions.contains((changedPath as NSString).pathExtension.lowercased())
    }

    private func scheduleReload() {
        pendingReload?.cancel()
        let reload = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.reload()
            }
        }
        pendingReload = reload
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reloadDelay, execute: reload)
    }

    // MARK: - Links

    /// Whether a link opens in another app: websites in the browser, email links in the mail app.
    nonisolated static func opensOutside(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto", "tel": return true
        default: return false
        }
    }

    /// Opens the file in the default web browser, to present a deck there.
    static func openInBrowser(_ fileURL: URL) {
        let workspace = NSWorkspace.shared
        // The app that opens websites. Opening the file itself could open it in an editor (Mithra included).
        guard let website = URL(string: "https://example.com"),
              let browser = workspace.urlForApplication(toOpen: website) else {
            workspace.open(fileURL)
            return
        }
        workspace.open([fileURL], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
    }
}

extension HTMLPreviewPage: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        // A clicked link to a website opens in the browser. The page's own files and frames load here, and so does
        // a link to another page on disk, like the next deck.
        if navigationAction.navigationType == .linkActivated, navigationAction.targetFrame?.isMainFrame != false,
           Self.opensOutside(url) {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // WebKit can end the content process under memory pressure.
        reload()
    }
}

extension HTMLPreviewPage: WKUIDelegate {
    /// A link that opens a new window (`target="_blank"`): a website opens in the browser, a file on disk here.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            if url.isFileURL, let readAccessFolder {
                webView.loadFileURL(url, allowingReadAccessTo: readAccessFolder)
            } else if Self.opensOutside(url) {
                NSWorkspace.shared.open(url)
            }
        }
        return nil
    }
}
