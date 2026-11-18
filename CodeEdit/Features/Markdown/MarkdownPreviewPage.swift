//
//  MarkdownPreviewPage.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import AppKit
import WebKit

/// Receives events from a ``MarkdownPreviewPage``.
@MainActor
protocol MarkdownPreviewPageDelegate: AnyObject {
    /// The page finished loading its renderer and accepts render calls.
    func previewPageDidBecomeReady(_ page: MarkdownPreviewPage)

    /// The page finished rendering the given content version.
    func previewPage(_ page: MarkdownPreviewPage, didRender version: Int?)

    /// The user double-clicked the preview; `line` is the zero-based source line under the pointer.
    func previewPage(_ page: MarkdownPreviewPage, didRequestRevealOf line: Int)

    /// The user clicked a link to a local file.
    func previewPage(_ page: MarkdownPreviewPage, didRequestOpen url: URL)
    /// A task box was clicked: the `index`th one in lines `line..<line + lineCount` (zero-based).
    func previewPage(_ page: MarkdownPreviewPage, didRequestToggleTaskAt line: Int, lineCount: Int, index: Int)
    /// The mouse's back (`false`) or forward (`true`) button was pressed.
    func previewPage(_ page: MarkdownPreviewPage, didRequestHistory forward: Bool)
}

extension MarkdownPreviewPageDelegate {
    func previewPage(_ page: MarkdownPreviewPage, didRequestToggleTaskAt line: Int, lineCount: Int, index: Int) { }
    func previewPage(_ page: MarkdownPreviewPage, didRequestHistory forward: Bool) { }
}

/// A web view with the Markdown preview page loaded.
///
/// A page needs its own WebKit content process and has to load the renderer, so pages are kept by
/// ``MarkdownPreviewPagePool`` and handed from one preview to the next instead of being rebuilt each time a
/// preview appears.
@MainActor
final class MarkdownPreviewPage: NSObject {
    static let messageHandlerName = "codeeditPreview"

    let webView: WKWebView
    weak var delegate: MarkdownPreviewPageDelegate?

    /// The document the page rendered last. The pool prefers handing a page back to the same document.
    var documentID: String?

    private(set) var isReady = false
    private let resourceHandler: MarkdownResourceSchemeHandler
    private var queuedCalls: [(body: String, arguments: [String: Any])] = []

    override init() {
        let resourceHandler = MarkdownResourceSchemeHandler()
        let configuration = WKWebViewConfiguration()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(MarkdownAppSchemeHandler(), forURLScheme: MarkdownPreviewScheme.app)
        configuration.setURLSchemeHandler(resourceHandler, forURLScheme: MarkdownPreviewScheme.resource)

        self.resourceHandler = resourceHandler
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        configuration.userContentController.add(
            WeakScriptMessageHandler(self),
            name: Self.messageHandlerName
        )
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        #if DEBUG
        if #available(macOS 13.3, *) {
            webView.isInspectable = true
        }
        #endif
        loadPage()
    }

    /// Sets the folders the page may load images and media from.
    func setAllowedResourceRoots(_ roots: [URL]) {
        resourceHandler.setAllowedRoots(roots)
    }

    /// Calls a function body in the page, queueing it until the renderer is ready.
    func call(_ body: String, arguments: [String: Any] = [:]) {
        guard isReady else {
            queuedCalls.append((body, arguments))
            return
        }
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page, completionHandler: nil)
    }

    /// Releases the web view's content process. The page can't be used afterwards.
    func invalidate() {
        delegate = nil
        queuedCalls.removeAll()
        isReady = false
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageHandlerName)
        webView.removeFromSuperview()
    }

    private func loadPage() {
        isReady = false
        webView.load(URLRequest(url: MarkdownPreviewScheme.pageURL))
    }

    private func pageBecameReady() {
        isReady = true
        let calls = queuedCalls
        queuedCalls.removeAll()
        for call in calls {
            webView.callAsyncJavaScript(
                call.body,
                arguments: call.arguments,
                in: nil,
                in: .page,
                completionHandler: nil
            )
        }
        delegate?.previewPageDidBecomeReady(self)
    }
}

extension MarkdownPreviewPage: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else {
            return
        }

        switch type {
        case "ready":
            pageBecameReady()
        case "copy", "toggleTask", "navigateHistory":
            handleInteraction(type, body: body)
        case "rendered":
            delegate?.previewPage(self, didRender: body["version"] as? Int)
        case "reveal":
            if let line = body["line"] as? Int {
                delegate?.previewPage(self, didRequestRevealOf: line)
            }
        default:
            break
        }
    }
}

extension MarkdownPreviewPage {
    /// Copy buttons, task boxes, and the mouse's back and forward buttons.
    private func handleInteraction(_ type: String, body: [String: Any]) {
        switch type {
        case "copy":
            if let text = body["text"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        case "toggleTask":
            if let line = body["line"] as? Int, let lineCount = body["lineCount"] as? Int,
               let index = body["index"] as? Int {
                delegate?.previewPage(self, didRequestToggleTaskAt: line, lineCount: lineCount, index: index)
            }
        default:
            delegate?.previewPage(self, didRequestHistory: (body["direction"] as? String) == "forward")
        }
    }
}

extension MarkdownPreviewPage: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }

        if navigationAction.navigationType == .linkActivated {
            switch url.scheme?.lowercased() {
            case "http", "https", "mailto":
                NSWorkspace.shared.open(url)
            case "file":
                delegate?.previewPage(self, didRequestOpen: url)
            default:
                break
            }
            decisionHandler(.cancel)
            return
        }

        // Only the preview page itself may load in the main frame.
        let isPreviewPage = url.scheme == MarkdownPreviewScheme.app
        decisionHandler(isPreviewPage || navigationAction.targetFrame?.isMainFrame == false ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // WebKit can end the content process under memory pressure. Reload, and re-render once ready.
        loadPage()
    }
}

/// Forwards script messages without retaining the receiver; `WKUserContentController` retains its handlers.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// Keeps preview pages alive between previews so switching tabs doesn't rebuild the web view.
///
/// At most one idle page is kept. It is released after a few minutes without a preview, or right away
/// when the system reports memory pressure, which also ends its WebKit content process.
@MainActor
final class MarkdownPreviewPagePool {
    static let shared = MarkdownPreviewPagePool()

    private let maximumIdlePages = 1
    private let idleLifetime: TimeInterval = 5 * 60
    private var idlePages: [MarkdownPreviewPage] = []
    private var idleExpiry: DispatchWorkItem?
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    private init() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.releaseIdlePages()
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    /// Returns an idle page, preferring one that last showed `documentID`, or creates a new page.
    func checkout(preferring documentID: String?) -> MarkdownPreviewPage {
        let index = idlePages.lastIndex { $0.documentID == documentID && documentID != nil }
            ?? idlePages.indices.last
        guard let index else {
            return MarkdownPreviewPage()
        }

        let page = idlePages.remove(at: index)
        if idlePages.isEmpty {
            idleExpiry?.cancel()
            idleExpiry = nil
        }
        return page
    }

    /// Takes a page back after its preview disappears.
    func checkin(_ page: MarkdownPreviewPage) {
        page.delegate = nil
        page.webView.removeFromSuperview()
        idlePages.append(page)
        while idlePages.count > maximumIdlePages {
            idlePages.removeFirst().invalidate()
        }
        scheduleExpiry()
    }

    func releaseIdlePages() {
        idleExpiry?.cancel()
        idleExpiry = nil
        idlePages.forEach { $0.invalidate() }
        idlePages.removeAll()
    }

    private func scheduleExpiry() {
        idleExpiry?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.releaseIdlePages()
            }
        }
        idleExpiry = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + idleLifetime, execute: workItem)
    }
}

/// Hosts a pooled page's web view inside a SwiftUI view.
final class MarkdownPreviewContainerView: NSView {
    private(set) var page: MarkdownPreviewPage?

    @MainActor
    func attach(_ page: MarkdownPreviewPage) {
        self.page = page
        page.webView.frame = bounds
        page.webView.autoresizingMask = [.width, .height]
        addSubview(page.webView)
    }

    @MainActor
    func detach() -> MarkdownPreviewPage? {
        let detached = page
        detached?.webView.removeFromSuperview()
        page = nil
        return detached
    }
}
