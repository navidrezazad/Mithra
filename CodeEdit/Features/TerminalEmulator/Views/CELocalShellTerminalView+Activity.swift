//
//  CELocalShellTerminalView+Activity.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import AppKit
import SwiftTerm

/// Reports what happens in the terminal to ``TerminalActivityMonitor``: commands starting and finishing, bells, and
/// notification requests.
extension CELocalShellTerminalView {
    /// Whether someone can see this terminal: it's on screen, in the key window of the active app.
    var isVisibleToUser: Bool {
        guard let window, window.isKeyWindow, NSApp.isActive, !isHiddenOrHasHiddenAncestor else {
            return false
        }
        return window.occlusionState.contains(.visible)
    }

    /// Listens for shell integration's command marks (OSC 133) and for notification requests (OSC 9 and OSC 777).
    func registerActivityHandlers() {
        terminal.registerOscHandler(code: 133) { [weak self] data in
            self?.handleShellIntegrationMark(Self.text(of: data))
        }
        terminal.registerOscHandler(code: 9) { [weak self] data in
            self?.handleNotificationRequest(Self.text(of: data))
        }
        terminal.registerOscHandler(code: 777) { [weak self] data in
            self?.handleNotifyCommand(Self.text(of: data))
        }
    }

    /// A sequence's text. Bytes that aren't UTF-8 become replacement characters, so the rest still counts.
    private static func text(of data: ArraySlice<UInt8>) -> String {
        // swiftlint:disable:next optional_data_string_conversion
        String(decoding: data, as: UTF8.self)
    }

    func reportActivity(_ activity: TerminalActivityMonitor.Activity) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.reportActivity(activity)
            }
            return
        }
        activityHandler?(activity)
    }

    func reportShownIfVisible() {
        if isVisibleToUser {
            reportActivity(.shown)
        }
    }

    /// `C` when a command starts, and `D;<exit status>` when it finishes.
    private func handleShellIntegrationMark(_ mark: String) {
        if mark == "C" {
            expectsCommandLine = true
            reportActivity(.commandStarted)
        } else if mark == "D" || mark.hasPrefix("D;") {
            expectsCommandLine = false
            let exitStatus = mark.split(separator: ";").dropFirst().first.flatMap { Int32($0) }
            reportActivity(.commandFinished(exitStatus: exitStatus))
        }
    }

    /// iTerm2's `OSC 9 ; message`. ConEmu sends OSC 9 with a number first (`9;4;…` reports progress), which isn't a
    /// notification.
    private func handleNotificationRequest(_ text: String) {
        let first = text.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        guard !text.isEmpty, first.isEmpty || !first.allSatisfy(\.isNumber) else {
            return
        }
        reportActivity(.notification(title: nil, body: text))
    }

    /// `OSC 777 ; notify ; title ; body`.
    private func handleNotifyCommand(_ text: String) {
        let parts = text.components(separatedBy: ";")
        guard parts.count >= 3, parts[0] == "notify" else {
            return
        }
        let body = parts[2...].joined(separator: ";")
        reportActivity(.notification(title: parts[1].isEmpty ? nil : parts[1], body: body))
    }
}
