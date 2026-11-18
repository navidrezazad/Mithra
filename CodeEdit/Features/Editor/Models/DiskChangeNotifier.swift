//
//  DiskChangeNotifier.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import AppKit
import SwiftUI

/// Says so when another app (a coding agent, for example) changes the file you're looking at, with a button that
/// shows what changed. Files that aren't on screen reload quietly; their changes are still in "Show Changes Made on
/// Disk…" in the Editor menu and the tab's menu.
final class DiskChangeNotifier {
    static let shared = DiskChangeNotifier()

    /// A file that keeps changing (an agent rewriting it, for example) is mentioned at most this often.
    private static let minimumInterval: TimeInterval = 60

    private var observer: NSObjectProtocol?
    private var lastNotices: [ObjectIdentifier: Date] = [:]

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: CodeFileDocument.didChangeOnDiskNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let document = notification.object as? CodeFileDocument else { return }
            MainActor.assumeIsolated {
                self?.documentDidChangeOnDisk(document)
            }
        }
    }

    @MainActor
    private func documentDidChangeOnDisk(_ document: CodeFileDocument) {
        guard document.contentBeforeExternalChange != nil,
              NSApp.isActive,
              isShownInKeyWindow(document),
              let name = document.fileURL?.lastPathComponent else {
            return
        }
        let key = ObjectIdentifier(document)
        if let last = lastNotices[key], Date().timeIntervalSince(last) < Self.minimumInterval {
            return
        }
        lastNotices[key] = Date()

        NotificationManager.shared.post(
            iconSymbol: "doc.badge.arrow.up",
            iconColor: Color(.systemOrange),
            title: "\(name) changed on disk",
            description: "Another app changed the file, and it was reloaded.",
            actionButtonTitle: "Show Changes",
            action: { [weak document] in
                guard let document else { return }
                MainActor.assumeIsolated {
                    DiskChangesWindow.show(for: document)
                }
            }
        )
    }

    @MainActor
    private func isShownInKeyWindow(_ document: CodeFileDocument) -> Bool {
        guard let workspace = NSApp.keyWindow?.windowController?.document as? WorkspaceDocument else {
            return false
        }
        return workspace.editorManager?.activeEditor.selectedTab?.file.fileDocument === document
    }
}
