//
//  ProjectNavigatorViewController+FolderState.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import AppKit

/// Keeps search and memory in step with which folders are expanded: search indexes the expanded top-level folders,
/// and folders that stay collapsed have their items forgotten.
extension ProjectNavigatorViewController {
    /// Tells search which top-level folders are expanded, once expanding and collapsing settle. Filtering expands
    /// every folder and clearing the filter collapses and re-expands them, so nothing is reported while a filter is
    /// active, and a folder that collapses and re-expands within the delay isn't indexed again.
    func scheduleExpandedFoldersReport() {
        expandedFoldersReport?.cancel()
        let report = DispatchWorkItem { [weak self] in
            self?.reportExpandedFolders()
        }
        expandedFoldersReport = report
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: report)
    }

    /// Forgets the items of a folder once it has stayed collapsed for a while (they're listed again when it's
    /// expanded), so browsing a large workspace doesn't keep every folder it ever showed in memory.
    func scheduleUnload(of folder: CEWorkspaceFile) {
        pendingFolderUnloads.removeValue(forKey: folder.id)?.cancel()
        let unload = DispatchWorkItem { [weak self, weak folder] in
            guard let self, let folder else { return }
            self.pendingFolderUnloads[folder.id] = nil
            self.unloadCollapsedFolder(folder)
        }
        pendingFolderUnloads[folder.id] = unload
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.collapsedFolderUnloadDelay, execute: unload)
    }

    func observeProjectFocusRequests() {
        focusProjectObserver = NotificationCenter.default.addObserver(
            forName: .focusProjectFolder,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let workspace = notification.object as? WorkspaceDocument,
                  workspace === self.workspace,
                  let url = notification.userInfo?["url"] as? URL else {
                return
            }
            MainActor.assumeIsolated {
                self.focusProject(url)
            }
        }
    }

    /// Expands one top-level folder, collapses the others, and selects it at the top of the navigator.
    func focusProject(_ url: URL) {
        guard let root = content.first, let fileManager = workspace?.workspaceFileManager else { return }
        if !outlineView.isItemExpanded(root) {
            outlineView.expandItem(root)
        }
        let target = url.standardizedFileURL
        let children = fileManager.childrenOfFile(root) ?? []
        for child in children where child.isFolder && child.url.standardizedFileURL != target {
            if outlineView.isItemExpanded(child) {
                outlineView.collapseItem(child)
            }
        }
        guard let project = children.first(where: { $0.url.standardizedFileURL == target }) else { return }
        outlineView.expandItem(project)
        let row = outlineView.row(forItem: project)
        guard row >= 0 else { return }
        outlineView.selectRowIndexes([row], byExtendingSelection: false)
        outlineView.scroll(NSPoint(x: 0, y: outlineView.rect(ofRow: row).minY))
        view.window?.makeFirstResponder(outlineView)
    }

    func cancelUnload(of folder: CEWorkspaceFile) {
        pendingFolderUnloads.removeValue(forKey: folder.id)?.cancel()
    }

    private func unloadCollapsedFolder(_ folder: CEWorkspaceFile) {
        guard let workspace,
              workspace.navigatorFilter.isEmpty,
              !workspace.sourceControlFilter,
              !outlineView.isItemExpanded(folder),
              let fileManager = workspace.workspaceFileManager else {
            return
        }

        // Open, selected and just-created files stay loaded, and so do the folders that contain them.
        var kept = Set(workspace.editorManager?.editorLayout.gatherOpenFiles().map(\.id) ?? [])
        for row in outlineView.selectedRowIndexes {
            if let item = outlineView.item(atRow: row) as? CEWorkspaceFile {
                kept.insert(item.id)
            }
        }
        if let highlighted = workspace.listenerModel.highlightedFileItem {
            kept.insert(highlighted.id)
        }
        guard fileManager.unloadChildren(of: folder, keeping: kept) else { return }

        let prefix = folder.id + "/"
        expandedItems = expandedItems.filter { !$0.id.hasPrefix(prefix) }
        filteredContentChildren = filteredContentChildren.filter {
            $0.key.id != folder.id && !$0.key.id.hasPrefix(prefix)
        }
        // Makes the outline view drop the items too. A collapsed folder isn't listed again until it's expanded.
        outlineView.reloadItem(folder, reloadChildren: true)
    }

    private func reportExpandedFolders() {
        guard let workspace,
              workspace.navigatorFilter.isEmpty,
              !workspace.sourceControlFilter,
              let searchState = workspace.searchState,
              let root = content.first else {
            return
        }

        var folders: [URL] = []
        if outlineView.isItemExpanded(root) {
            for child in workspace.workspaceFileManager?.childrenOfFile(root) ?? []
            where child.isFolder && outlineView.isItemExpanded(child) {
                folders.append(child.resolvedURL)
            }
        }
        searchState.setExpandedProjectFolders(folders)
    }
}
