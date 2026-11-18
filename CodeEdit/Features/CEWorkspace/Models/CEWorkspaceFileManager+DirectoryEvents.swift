//
//  CEWorkspaceFileManager+DirectoryEvents.swift
//  CodeEdit
//
//  Created by Axel Martinez on 5/8/24.
//

import Foundation

/// This extension handles the file system events triggered by changes in the root folder.
extension CEWorkspaceFileManager {
    /// Called by `fsEventStream` when an event occurs.
    ///
    /// Called on a background queue. Bursts of changes (builds, training runs, iCloud syncing) can bring thousands of
    /// events, so they're reduced here to the folders whose contents changed and to what git needs to know, and only
    /// that summary is handled on the main thread.
    /// - Parameter events: An array of events that occurred.
    func fileSystemEventReceived(events: [DirectoryEventStream.Event]) {
        let summary = FileSystemEventSummary(events: events, workspacePath: folderUrl.relativePath)
        guard summary.hasChanges else {
            return
        }

        DispatchQueue.main.async {
            var files: Set<CEWorkspaceFile> = []
            // Only folders the navigator has loaded need updating; the others are read when they're expanded.
            for folderPath in summary.changedFolders {
                guard let folder = self.flattenedFileItems[folderPath] else {
                    continue
                }
                do {
                    try self.rebuildFiles(fromItem: folder)
                } catch {
                    self.logger.error("Failed to rebuild files in \(folderPath, privacy: .sensitive)")
                }
                files.insert(folder)
            }
            if !files.isEmpty {
                self.notifyObservers(updatedItems: files)
            }

            if Settings.shared.preferences.sourceControl.general.sourceControlIsEnabled &&
                Settings.shared.preferences.sourceControl.general.refreshStatusLocally {
                self.handleGitEvents(summary)
            }
        }
    }

    func handleGitEvents(_ summary: FileSystemEventSummary) {
        // Files changed or were staged: refresh `git status`, coalescing bursts.
        if summary.workingTreeChanged || summary.gitIndexChanged {
            sourceControlManager?.scheduleStatusRefresh()
        }

        if summary.gitStashChanged {
            Task {
                try await self.sourceControlManager?.refreshStashEntries()
            }
        }

        if summary.gitBranchesChanged {
            Task {
                await self.sourceControlManager?.refreshBranches()
            }
        }

        if summary.gitHeadChanged {
            Task {
                await self.sourceControlManager?.refreshCurrentBranch()
            }
        }

        if summary.gitConfigChanged {
            Task {
                try await self.sourceControlManager?.refreshRemotes()
            }
        }

        // The .git folder was added or removed: check whether this is a repository now.
        if summary.gitFolderChanged {
            Task {
                try await self.sourceControlManager?.validate()
            }
        }
    }

    /// Creates or deletes children of the ``CEWorkspaceFile`` so that they are accurate with the file system,
    /// instead of creating an entirely new ``CEWorkspaceFile``. Can optionally run a deep rebuild.
    ///
    /// This method will return immediately if the given file item is not a directory.
    /// This will also only rebuild *already cached* directories.
    /// - Parameters:
    ///   - fileItem: The ``CEWorkspaceFile``  to correct the children of
    ///   - deep: Set to `true` if this should perform the rebuild recursively.
    func rebuildFiles(fromItem fileItem: CEWorkspaceFile, deep: Bool = false) throws {
        // Do not index directories that are not already loaded, or that iCloud has moved back to the cloud.
        guard childrenMap[fileItem.id] != nil, !fileItem.resolvedURL.isCloudOnly else { return }

        // get the actual directory children
        let directoryContentsUrls = try fileManager.contentsOfDirectory(
            at: fileItem.resolvedURL,
            includingPropertiesForKeys: nil
        )

        // test for deleted children, and remove them from the index
        // Folders may or may not have slash at the end, this will normalize check
        let directoryContentsUrlsRelativePaths = directoryContentsUrls.map({ $0.relativePath })
        for (idx, oldURL) in (childrenMap[fileItem.id] ?? []).map({ URL(filePath: $0) }).enumerated().reversed()
        where !directoryContentsUrlsRelativePaths.contains(oldURL.relativePath) {
            flattenedFileItems.removeValue(forKey: oldURL.relativePath)
            childrenMap[fileItem.id]?.remove(at: idx)
        }

        // test for new children, and index them
        for newContent in directoryContentsUrls {
            // if the child has already been indexed, continue to the next item.
            guard !ignoredFilesAndFolders.contains(newContent.lastPathComponent) &&
                    !(childrenMap[fileItem.id]?.contains(newContent.relativePath) ?? true) else { continue }

            if fileManager.fileExists(atPath: newContent.path) {
                let newFileItem = createChild(newContent, forParent: fileItem)
                flattenedFileItems[newFileItem.id] = newFileItem
                childrenMap[fileItem.id]?.append(newFileItem.id)
            }
        }

        childrenMap[fileItem.id] = childrenMap[fileItem.id]?
            .map { URL(filePath: $0) }
            .sortItems(foldersOnTop: true)
            .map { $0.relativePath }

        if deep && childrenMap[fileItem.id] != nil {
            for child in (childrenMap[fileItem.id] ?? []).compactMap({ flattenedFileItems[$0] }) {
                try rebuildFiles(fromItem: child)
            }
        }
    }

    /// Notify observers that an update occurred in the watched files.
    func notifyObservers(updatedItems: Set<CEWorkspaceFile>) {
        observers.allObjects.reversed().forEach { delegate in
            guard let delegate = delegate as? CEWorkspaceFileManagerObserver else {
                observers.remove(delegate)
                return
            }
            delegate.fileManagerUpdated(updatedItems: updatedItems)
        }
    }

    /// Add an observer for file system events.
    /// - Parameter observer: The observer to add.
    func addObserver(_ observer: CEWorkspaceFileManagerObserver) {
        observers.add(observer as AnyObject)
    }

    /// Remove an observer for file system events.
    /// - Parameter observer: The observer to remove.
    func removeObserver(_ observer: CEWorkspaceFileManagerObserver) {
        observers.remove(observer as AnyObject)
    }
}

/// What a batch of file system events changed, worked out off the main thread.
struct FileSystemEventSummary {
    /// Folders whose list of items changed because something in them was created, removed or renamed.
    private(set) var changedFolders: Set<String> = []
    /// Something changed outside `.git` and outside dependency and build folders, so `git status` may differ.
    private(set) var workingTreeChanged = false
    private(set) var gitFolderChanged = false
    private(set) var gitIndexChanged = false
    private(set) var gitStashChanged = false
    private(set) var gitBranchesChanged = false
    private(set) var gitHeadChanged = false
    private(set) var gitConfigChanged = false

    var hasChanges: Bool {
        !changedFolders.isEmpty || workingTreeChanged || gitFolderChanged || gitIndexChanged || gitStashChanged
            || gitBranchesChanged || gitHeadChanged || gitConfigChanged
    }

    /// - Parameter workspacePath: The workspace folder's path, without a trailing slash.
    init(events: [DirectoryEventStream.Event], workspacePath: String) {
        let gitPath = workspacePath + "/.git"
        for event in events {
            let path = event.path
            switch event.eventType {
            case .itemCreated, .itemCloned, .itemRemoved, .itemRenamed:
                changedFolders.insert((path as NSString).deletingLastPathComponent)
            case .changeInDirectory, .rootChanged, .itemChangedOwner, .itemModified:
                break
            }

            if path == gitPath {
                gitFolderChanged = true
                workingTreeChanged = true
            } else if path.hasPrefix(gitPath + "/") {
                noteGitChange(String(path.dropFirst(gitPath.count + 1)))
            } else if !path.contains("/.git/") && !Self.isInDependencyOrBuildFolder(path) {
                workingTreeChanged = true
            }
        }
    }

    private mutating func noteGitChange(_ pathInGitFolder: String) {
        if pathInGitFolder == "index" {
            gitIndexChanged = true
        } else if pathInGitFolder == "refs/stash" {
            gitStashChanged = true
        } else if pathInGitFolder.hasPrefix("refs/heads") {
            gitBranchesChanged = true
        } else if pathInGitFolder.hasPrefix("HEAD") {
            gitHeadChanged = true
        } else if pathInGitFolder == "config" {
            gitConfigChanged = true
        }
    }

    /// Folders like `node_modules` and virtual environments are nearly always ignored by git, and tools write to
    /// them in bursts, so changes in them don't trigger a `git status`.
    private static func isInDependencyOrBuildFolder(_ path: String) -> Bool {
        path.split(separator: "/").contains { WorkspaceSearchFiles.excludedDirectoryNames.contains(String($0)) }
    }
}
