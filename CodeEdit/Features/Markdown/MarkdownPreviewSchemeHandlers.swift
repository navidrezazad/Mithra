//
//  MarkdownPreviewSchemeHandlers.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation
import UniformTypeIdentifiers
import WebKit

/// URL schemes used by the Markdown preview page.
enum MarkdownPreviewScheme {
    /// Serves the preview page and its scripts and styles from the app bundle.
    static let app = "codeedit-md-app"

    /// Serves images and media referenced by the note being previewed.
    static let resource = "codeedit-md-resource"

    /// The preview page. Relative URLs in the page resolve against it.
    static let pageURL: URL = {
        var components = URLComponents()
        components.scheme = app
        components.host = "renderer"
        components.path = "/markdown-preview.html"
        return components.url ?? URL(fileURLWithPath: "/")
    }()
}

/// Serves the Markdown preview's own HTML, CSS and JavaScript from the app bundle.
///
/// Only files listed in ``MarkdownRendererAssets/servedFiles`` are served.
final class MarkdownAppSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              let data = MarkdownRendererAssets.data(named: url.lastPathComponent) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let response = URLResponse(
            url: url,
            mimeType: MarkdownRendererAssets.mimeType(named: url.lastPathComponent),
            expectedContentLength: data.count,
            textEncodingName: "utf-8"
        )
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) { }
}

/// Serves images and other media referenced by a note.
///
/// Requests are limited to media files inside the allowed folders (the note's folder and the workspace),
/// so a note can't read arbitrary files from disk through the preview.
final class MarkdownResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    private let fileQueue = DispatchQueue(
        label: "app.codeedit.markdown-preview.resource-handler",
        qos: .userInitiated
    )
    private let lock = NSLock()
    private var activeTasks = Set<ObjectIdentifier>()
    private var allowedRoots: [String] = []

    /// Sets the folders files may be served from.
    func setAllowedRoots(_ roots: [URL]) {
        let paths = roots.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        lock.withLock {
            allowedRoots = paths
        }
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask)
        lock.withLock {
            _ = activeTasks.insert(taskID)
        }

        guard let requestURL = urlSchemeTask.request.url, let fileURL = permittedFileURL(for: requestURL) else {
            fail(taskID: taskID, task: urlSchemeTask, with: URLError(.noPermissionsToReadFile))
            return
        }

        fileQueue.async { [weak self] in
            guard let self else { return }
            do {
                let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
                let response = URLResponse(
                    url: requestURL,
                    mimeType: UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType
                        ?? "application/octet-stream",
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                DispatchQueue.main.async {
                    self.complete(taskID: taskID, task: urlSchemeTask, response: response, data: data)
                }
            } catch {
                DispatchQueue.main.async {
                    self.fail(taskID: taskID, task: urlSchemeTask, with: error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        _ = lock.withLock {
            activeTasks.remove(ObjectIdentifier(urlSchemeTask))
        }
    }

    /// Returns the file for a request if it is a media file inside one of the allowed folders.
    func permittedFileURL(for url: URL) -> URL? {
        let path = url.path
        guard path.hasPrefix("/") else { return nil }

        let fileURL = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard let type = UTType(filenameExtension: fileURL.pathExtension),
              type.conforms(to: .image) || type.conforms(to: .audiovisualContent) else {
            return nil
        }

        let filePath = fileURL.path
        let roots = lock.withLock { allowedRoots }
        let isInsideRoot = roots.contains { root in
            let prefix = root.hasSuffix("/") ? root : root + "/"
            return filePath.hasPrefix(prefix)
        }
        return isInsideRoot ? fileURL : nil
    }

    private func complete(taskID: ObjectIdentifier, task: WKURLSchemeTask, response: URLResponse, data: Data) {
        let wasActive = lock.withLock { activeTasks.remove(taskID) != nil }
        guard wasActive else { return }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private func fail(taskID: ObjectIdentifier, task: WKURLSchemeTask, with error: Error) {
        let wasActive = lock.withLock { activeTasks.remove(taskID) != nil }
        guard wasActive else { return }
        task.didFailWithError(error)
    }
}
