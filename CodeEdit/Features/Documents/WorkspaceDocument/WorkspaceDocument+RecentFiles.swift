//
//  WorkspaceDocument+RecentFiles.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

/// The files recently shown in a workspace, which Open Quickly lists before anything is typed.
extension WorkspaceDocument {
    static let maximumRecentFiles = 30

    /// Records that a file was shown in an editor. The list is saved with the workspace's state.
    func noteRecentFile(_ url: URL) {
        let url = url.standardizedFileURL
        recentFileURLs.removeAll { $0 == url }
        recentFileURLs.insert(url, at: 0)
        if recentFileURLs.count > Self.maximumRecentFiles {
            recentFileURLs.removeLast(recentFileURLs.count - Self.maximumRecentFiles)
        }
        addToWorkspaceState(key: .recentFiles, value: recentFileURLs.map(\.path))
    }

    /// The recent files that still exist, most recent first.
    var existingRecentFiles: [URL] {
        recentFileURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}
