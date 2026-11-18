//
//  ExpandedFolderSearchIndex.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

/// A compact index of the text in the project folders that are expanded in the Project navigator.
///
/// A folder is indexed in the background when it's expanded and dropped from the index, freeing its memory, as soon
/// as it's collapsed, so folders that are never opened cost nothing. Each text file is stored as a
/// ``TrigramFilter``, about a byte for each distinct three-character sequence in it, a small fraction of the size
/// of the text. The index only narrows a search down to the files that may contain the query: every match is still
/// confirmed by reading the file, and files that changed since they were indexed are read too.
actor ExpandedFolderSearchIndex {
    enum FolderState: Equatable {
        case indexing
        case ready
        /// The folder has more files or text than the index holds, so searches read its files directly.
        case tooLarge
    }

    /// Identifies a version of a file without reading it.
    struct FileStamp: Equatable, Sendable {
        let seconds: Int
        let nanoseconds: Int
        let size: Int

        /// Returns `nil` if the file doesn't exist or is only stored in the cloud (reading it would download it).
        init?(path: String) {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            seconds = Int(info.st_mtimespec.tv_sec)
            nanoseconds = Int(info.st_mtimespec.tv_nsec)
            size = Int(info.st_size)
        }
    }

    /// What a search needs from an indexed folder.
    struct Lookup: Sendable {
        /// The version of each file that was indexed, including files that aren't UTF-8 text.
        let stamps: [String: FileStamp]
        /// The indexed files that may contain the query.
        let candidates: Set<String>
    }

    /// Limits that bound the index's memory use. A folder that would go over is searched by reading its files.
    static let maximumIndexBytes = 32 * 1024 * 1024
    static let maximumIndexedFiles = 50_000

    private struct Folder {
        var state: FolderState
        let generation: Int
        /// Files that aren't UTF-8 text have a stamp but no filter: no search can match them, so they're only read
        /// again once they change.
        var stamps: [String: FileStamp] = [:]
        var filters: [String: TrigramFilter] = [:]
    }

    private enum FileContents {
        case text(TrigramFilter)
        case notText
        case unreadable
    }

    private var folders: [URL: Folder] = [:]
    /// The memory all filters take.
    private var indexBytes = 0
    private var fileCount = 0
    private var generation = 0
    private var appliedRevision = -1
    private var progressHandler: (@Sendable (URL, Double) -> Void)?

    /// The key used for a folder: its canonical path, matching the paths ``WorkspaceSearchFiles`` reports.
    static func canonicalFolder(_ url: URL) -> URL {
        URL(fileURLWithPath: WorkspaceSearchFiles.canonicalPath(of: url), isDirectory: true)
    }

    func setProgressHandler(_ handler: @escaping @Sendable (URL, Double) -> Void) {
        progressHandler = handler
    }

    func state(of folder: URL) -> FolderState? {
        folders[Self.canonicalFolder(folder)]?.state
    }

    /// Indexes the given folders in the background and removes every other folder from the index. Calls with a
    /// revision older than one already applied are ignored.
    func setFolders(_ wanted: Set<URL>, ignorePatterns: [String], revision: Int) {
        guard revision > appliedRevision else { return }
        appliedRevision = revision
        let wanted = Set(wanted.map(Self.canonicalFolder))
        for folder in Array(folders.keys) where !wanted.contains(folder) {
            removeFolder(folder)
        }
        for folder in wanted where folders[folder] == nil {
            generation += 1
            let folderGeneration = generation
            folders[folder] = Folder(state: .indexing, generation: folderGeneration)
            Task {
                await indexFolder(folder, generation: folderGeneration, ignorePatterns: ignorePatterns)
            }
        }
    }

    /// Stops indexing and frees the index, for a workspace that's closing. Later calls to
    /// ``setFolders(_:ignorePatterns:revision:)`` are ignored.
    func close() {
        appliedRevision = .max
        folders = [:]
        indexBytes = 0
        fileCount = 0
    }

    /// The files of a folder that may contain all of `trigrams` (see ``TrigramFilter/trigrams(in:caseSensitive:)``),
    /// or `nil` if the folder isn't fully indexed.
    func lookUp(_ trigrams: [UInt32], in folder: URL) -> Lookup? {
        guard let entry = folders[Self.canonicalFolder(folder)], entry.state == .ready else { return nil }
        var candidates = Set<String>()
        for (path, filter) in entry.filters where filter.mayContain(allOf: trigrams) {
            candidates.insert(path)
        }
        return Lookup(stamps: entry.stamps, candidates: candidates)
    }

    /// Re-indexes files that changed since they were indexed, adds new ones, and drops deleted ones.
    func refresh(changed: [String], removed: [String], in folder: URL) {
        let folder = Self.canonicalFolder(folder)
        guard folders[folder]?.state == .ready else { return }
        removed.forEach { remove($0, from: folder) }
        var scratch = TrigramFilter.Scratch()
        for path in changed {
            guard update(path, in: folder, scratch: &scratch) else {
                markTooLarge(folder)
                return
            }
        }
    }

    // MARK: - Private

    private func indexFolder(_ folder: URL, generation folderGeneration: Int, ignorePatterns: [String]) async {
        guard isCurrent(folder, folderGeneration) else { return }
        report(folder, 0)
        guard let paths = await listFiles(in: folder, generation: folderGeneration, ignorePatterns: ignorePatterns)
        else { return }

        var scratch = TrigramFilter.Scratch()
        var reportedProgress = 0.0
        for (offset, path) in paths.enumerated() {
            if offset.isMultiple(of: 50) {
                await Task.yield()
                guard isCurrent(folder, folderGeneration) else { return }
                let progress = Double(offset) / Double(paths.count)
                if progress - reportedProgress >= 0.01 {
                    reportedProgress = progress
                    report(folder, progress)
                }
            }
            guard update(path, in: folder, scratch: &scratch) else {
                markTooLarge(folder)
                return
            }
        }

        guard isCurrent(folder, folderGeneration) else { return }
        folders[folder]?.state = .ready
        report(folder, 1)
    }

    /// Whether the folder is still wanted, and hasn't been collapsed and expanded again since indexing started.
    private func isCurrent(_ folder: URL, _ folderGeneration: Int) -> Bool {
        folders[folder]?.generation == folderGeneration
    }

    /// Lists the files to index, reading only metadata, so that progress can be reported while they're read.
    /// Returns `nil` if indexing should stop: the folder was collapsed, or it's too big and is now marked so.
    private func listFiles(
        in folder: URL,
        generation folderGeneration: Int,
        ignorePatterns: [String]
    ) async -> [String]? {
        var paths: [String] = []
        for url in WorkspaceSearchFiles(root: folder, ignorePatterns: ignorePatterns) {
            paths.append(url.path)
            if paths.count > Self.maximumIndexedFiles {
                markTooLarge(folder)
                return nil
            }
            if paths.count.isMultiple(of: 2_000) {
                await Task.yield()
                guard isCurrent(folder, folderGeneration) else { return nil }
            }
        }
        return paths
    }

    /// Brings one file of a folder up to date. Returns `false` if that would go over the index's limits.
    private func update(_ path: String, in folder: URL, scratch: inout TrigramFilter.Scratch) -> Bool {
        guard folders[folder] != nil else { return true }
        guard let stamp = FileStamp(path: path) else {
            remove(path, from: folder) // Deleted, or moved back to the cloud.
            return true
        }
        let previousStamp = folders[folder]?.stamps[path]
        guard stamp != previousStamp else { return true } // Already up to date.

        let filter: TrigramFilter?
        switch Self.read(atPath: path, scratch: &scratch) {
        case .text(let textFilter):
            filter = textFilter
        case .notText:
            filter = nil
        case .unreadable:
            remove(path, from: folder) // Not recorded, so the next search reads it again.
            return true
        }

        let addedBytes = (filter?.byteCount ?? 0) - (folders[folder]?.filters[path]?.byteCount ?? 0)
        let addedFiles = previousStamp == nil ? 1 : 0
        guard indexBytes + addedBytes <= Self.maximumIndexBytes,
              fileCount + addedFiles <= Self.maximumIndexedFiles else {
            return false
        }
        folders[folder]?.stamps[path] = stamp
        folders[folder]?.filters[path] = filter
        indexBytes += addedBytes
        fileCount += addedFiles
        return true
    }

    /// Reads a file the way searches do (see `WorkspaceDocument.SearchState.searchFile(at:regex:)`): only UTF-8
    /// text that doesn't look binary can match.
    private static func read(atPath path: String, scratch: inout TrigramFilter.Scratch) -> FileContents {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else {
            return .unreadable
        }
        guard !WorkspaceSearchFiles.looksBinary(data), String(data: data, encoding: .utf8) != nil else {
            return .notText
        }
        return .text(data.withUnsafeBytes { TrigramFilter(utf8: $0, scratch: &scratch) })
    }

    private func remove(_ path: String, from folder: URL) {
        guard folders[folder]?.stamps.removeValue(forKey: path) != nil else { return }
        fileCount -= 1
        indexBytes -= folders[folder]?.filters.removeValue(forKey: path)?.byteCount ?? 0
    }

    private func removeFolder(_ folder: URL) {
        guard let removed = folders.removeValue(forKey: folder) else { return }
        fileCount -= removed.stamps.count
        indexBytes -= removed.filters.values.reduce(0) { $0 + $1.byteCount }
    }

    /// Drops what was indexed for the folder; searches read it directly instead.
    private func markTooLarge(_ folder: URL) {
        guard let folderGeneration = folders[folder]?.generation else { return }
        removeFolder(folder)
        folders[folder] = Folder(state: .tooLarge, generation: folderGeneration)
        report(folder, 1)
    }

    private func report(_ folder: URL, _ progress: Double) {
        progressHandler?(folder, progress)
    }
}
