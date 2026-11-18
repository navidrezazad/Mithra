//
//  WorkspaceDocument+ExpandedFolders.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

/// Searches can follow the Project navigator: project folders are indexed while they're expanded, and only expanded
/// folders (plus the files at the top level of the workspace) are searched. Folders that aren't expanded are never
/// read. Settings › Search › "Only search expanded folders" turns this off to search the whole workspace.
extension WorkspaceDocument.SearchState {
    var searchesOnlyExpandedFolders: Bool {
        Settings[\.search].searchesOnlyExpandedFolders
    }

    /// Called by the Project navigator with the top-level folders that are currently expanded.
    @MainActor
    func setExpandedProjectFolders(_ folders: [URL]) {
        let folders = Array(Set(folders.map(ExpandedFolderSearchIndex.canonicalFolder))).sorted { $0.path < $1.path }
        guard folders != expandedProjectFolders else { return }
        expandedProjectFolders = folders
        updateFolderIndex()
    }

    /// Starts indexing expanded folders, from the first time search is used.
    @MainActor
    func activateFolderIndex() {
        guard !isFolderIndexActive else {
            return
        }
        isFolderIndexActive = true
        updateFolderIndex()
    }

    /// Starts indexing newly expanded folders and drops collapsed ones. Nothing is indexed before search is first
    /// used, or when searches cover the whole workspace.
    @MainActor
    func updateFolderIndex() {
        let wanted = searchesOnlyExpandedFolders && isFolderIndexActive ? Set(expandedProjectFolders) : []
        folderIndexProgress = folderIndexProgress.filter { wanted.contains($0.key) }
        for folder in wanted where folderIndexProgress[folder] == nil {
            folderIndexProgress[folder] = 0
        }
        publishIndexStatus()

        folderIndexRevision += 1
        let revision = folderIndexRevision
        let ignorePatterns = Settings[\.search].ignoreGlobPatterns.map(\.value)
        let folderIndex = folderIndex
        Task {
            await folderIndex.setFolders(wanted, ignorePatterns: ignorePatterns, revision: revision)
        }
    }

    @MainActor
    func folderIndexProgressDidChange(_ folder: URL, _ progress: Double) {
        guard folderIndexProgress[folder] != nil else { return }
        folderIndexProgress[folder] = progress
        publishIndexStatus()
    }

    @MainActor
    private func publishIndexStatus() {
        let progress = Array(folderIndexProgress.values)
        if progress.contains(where: { $0 < 1 }) {
            indexStatus = .indexing(progress: progress.reduce(0, +) / Double(progress.count))
        } else if case .indexing = indexStatus {
            indexStatus = .done
        }
    }

    /// The files a search limited to expanded folders reads: the files at the top level of the workspace and the
    /// files of each expanded folder (see ``searchableFiles(in:indexedFolders:trigrams:ignorePatterns:)``).
    ///
    /// - Parameter caseSensitive: Must match the search, so that no file a case-insensitive search matches is left
    ///   out.
    func filesInExpandedFolders(
        root: URL,
        query: String,
        caseSensitive: Bool,
        ignorePatterns: [String]
    ) async -> [URL] {
        let folders = await MainActor.run { expandedProjectFolders }
        var files = Array(WorkspaceSearchFiles(root: root, ignorePatterns: ignorePatterns, includesSubfolders: false))
        let trigrams = TrigramFilter.trigrams(in: query, caseSensitive: caseSensitive)
        for folder in folders {
            files += await searchableFiles(
                in: folder,
                indexedFolders: folders,
                trigrams: trigrams,
                ignorePatterns: ignorePatterns
            )
        }
        return files
    }

    /// The files a search limited to one folder ("Find in Folder…") reads. Uses the index when the folder is in an
    /// expanded folder.
    func filesInSearchFolder(
        _ folder: URL,
        query: String,
        caseSensitive: Bool,
        ignorePatterns: [String]
    ) async -> [URL] {
        let indexedFolders = await MainActor.run { expandedProjectFolders }
        return await searchableFiles(
            in: ExpandedFolderSearchIndex.canonicalFolder(folder),
            indexedFolders: indexedFolders,
            trigrams: TrigramFilter.trigrams(in: query, caseSensitive: caseSensitive),
            ignorePatterns: ignorePatterns
        )
    }

    /// The files of `folder` (and its subfolders) that a search reads. When the folder is in an indexed folder, those
    /// are the indexed files that may contain the query plus every file added or changed since it was indexed.
    /// Otherwise, and for queries too short to look up, it's every file.
    private func searchableFiles(
        in folder: URL,
        indexedFolders: [URL],
        trigrams: [UInt32],
        ignorePatterns: [String]
    ) async -> [URL] {
        let folderFiles = WorkspaceSearchFiles(root: folder, ignorePatterns: ignorePatterns)
        let folderPath = folder.path
        let indexedFolder = indexedFolders.first { folderPath == $0.path || folderPath.hasPrefix($0.path + "/") }
        guard !trigrams.isEmpty,
              let indexedFolder,
              let lookup = await folderIndex.lookUp(trigrams, in: indexedFolder) else {
            return Array(folderFiles)
        }

        var files: [URL] = []
        var changed: [String] = []
        var present = Set<String>()
        for url in folderFiles {
            let path = url.path
            present.insert(path)
            if let stamp = lookup.stamps[path], stamp == ExpandedFolderSearchIndex.FileStamp(path: path) {
                if lookup.candidates.contains(path) {
                    files.append(url)
                }
            } else {
                files.append(url)
                changed.append(path)
            }
        }

        // Only a walk of the whole indexed folder lists files the way indexing does (a subfolder's walk doesn't apply
        // the .gitignore files above it), so only such a walk updates the index.
        if folderPath == indexedFolder.path {
            let removed = lookup.stamps.keys.filter { !present.contains($0) }
            if !changed.isEmpty || !removed.isEmpty {
                let folderIndex = folderIndex
                Task {
                    await folderIndex.refresh(changed: changed, removed: removed, in: indexedFolder)
                }
            }
        }
        return files
    }

    /// Every file a search or replace covers, without using the index.
    func filesInSearchScope(root: URL, ignorePatterns: [String]) async -> [WorkspaceSearchFiles] {
        let (folders, searchFolder) = await MainActor.run { (expandedProjectFolders, self.searchFolder) }
        if let searchFolder {
            return [WorkspaceSearchFiles(root: searchFolder, ignorePatterns: ignorePatterns)]
        }
        guard searchesOnlyExpandedFolders else {
            return [WorkspaceSearchFiles(root: root, ignorePatterns: ignorePatterns)]
        }
        return [WorkspaceSearchFiles(root: root, ignorePatterns: ignorePatterns, includesSubfolders: false)]
            + folders.map { WorkspaceSearchFiles(root: $0, ignorePatterns: ignorePatterns) }
    }
}
