//
//  OpenQuicklyViewModel.swift
//  CodeEditModules/QuickOpen
//
//  Created by Marco Carnevali on 05/04/22.
//

import Combine
import Foundation
import CollectionConcurrencyKit

final class OpenQuicklyViewModel: ObservableObject {
    @Published var query: String = ""
    @Published var searchResults: [SearchResult] = []

    let fileURL: URL
    var runningTask: Task<Void, Never>?
    /// The files open in the workspace's tabs. They're matched first, without searching.
    private let openFiles: () -> [URL]
    /// Files recently shown in the workspace, most recent first. They're listed before anything is typed, and
    /// matched first, like open files.
    private let recentFiles: () -> [URL]
    /// Whether Spotlight indexes this workspace, checked the first time a search finds nothing. When it doesn't,
    /// searches walk the workspace instead.
    private var spotlightIndexesWorkspace: Bool?

    init(fileURL: URL, openFiles: @escaping () -> [URL] = { [] }, recentFiles: @escaping () -> [URL] = { [] }) {
        self.fileURL = fileURL
        self.openFiles = openFiles
        self.recentFiles = recentFiles
    }

    /// This is used to populate the ``OpenQuicklyListItemView`` view which shows the search results to the user.
    ///
    /// ``OpenQuicklyPreviewView`` also uses this to load the `fileUrl` for preview.
    struct SearchResult: Identifiable, Hashable {
        var id: String { fileURL.id }
        let fileURL: URL
        let matchedCharacters: [NSRange]

        // This custom Hashable implementation prevents the highlighted
        // selection from flickering when searching in 'Open Quickly'.
        //
        // See https://github.com/CodeEditApp/CodeEdit/pull/1790#issuecomment-2206832901
        // for flickering visuals.
        //
        // Before commit 0e28b382f59184b7ebe5a7c3295afa3655b7d4e7, only the fileURL
        // was retrieved from the search results and it worked as expected.
        //
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.fileURL == rhs.fileURL }
        func hash(into hasher: inout Hasher) { hasher.combine(fileURL) }
    }

    /// Finds files whose names match the query: open files at once, then files found by Spotlight, which already
    /// indexes the workspace. The workspace isn't walked, and nothing is kept between searches.
    func fetchResults() {
        runningTask?.cancel()
        let query = self.query.trimmingCharacters(in: .whitespaces)
        let recentFiles = self.recentFiles()
        guard !query.isEmpty else {
            searchResults = recentFiles.prefix(Self.shownRecentFilesLimit).map {
                SearchResult(fileURL: $0, matchedCharacters: [])
            }
            return
        }

        let root = fileURL.standardizedFileURL
        var seen = Set<String>()
        let openFiles = (recentFiles + self.openFiles()).filter { seen.insert($0.standardizedFileURL.path).inserted }
        let spotlightIndexesWorkspace = spotlightIndexesWorkspace
        runningTask = Task.detached(priority: .userInitiated) { [weak self] in
            let openResults = await Self.rank(openFiles, query: query)
            if !openResults.isEmpty {
                await self?.publish(openResults, for: query)
            }

            var found = await Self.findFiles(named: query, in: root)
            if found.isEmpty, !Task.isCancelled {
                var isIndexed = spotlightIndexesWorkspace
                if isIndexed == nil {
                    isIndexed = await Self.spotlightIndexes(root)
                    await MainActor.run { self?.spotlightIndexesWorkspace = isIndexed }
                }
                if isIndexed == false {
                    found = Self.walk(root, matching: query)
                }
            }
            guard !Task.isCancelled else { return }

            let openPaths = Set(openFiles.map(\.path))
            let otherResults = await Self.rank(found.filter { !openPaths.contains($0.path) }, query: query)
            await self?.publish(openResults + otherResults, for: query)
        }
    }

    @MainActor
    private func publish(_ results: [SearchResult], for query: String) {
        guard self.query.trimmingCharacters(in: .whitespaces) == query else { return }
        searchResults = results
    }
}

// MARK: - Finding files

extension OpenQuicklyViewModel {
    /// Spotlight searches stop after this many files.
    private static let spotlightLimit = 5_000
    private static let shownResultsLimit = 200
    private static let shownRecentFilesLimit = 30
    /// Walks (only used when Spotlight doesn't index the workspace) stop after this many items.
    private static let walkLimit = 200_000

    /// Ranks files by how well their names match, best first.
    private static func rank(_ urls: [URL], query: String) async -> [SearchResult] {
        await urls.fuzzySearch(query: query).prefix(shownResultsLimit).map {
            SearchResult(fileURL: $0.item, matchedCharacters: $0.result.matchedParts)
        }
    }

    /// Asks Spotlight for files in the workspace whose names contain the query or, if few do, whose names contain
    /// its characters in order. Files in hidden, dependency and build folders are left out.
    private static func findFiles(named query: String, in root: URL) async -> [URL] {
        let contained = await spotlightPaths(SpotlightFileSearch.containsPattern(for: query), in: root)
        var urls = listedFiles(contained, in: root)
        guard urls.count < 50, query.count > 2, !Task.isCancelled else {
            return urls
        }
        let known = Set(urls.map(\.path))
        let pattern = SpotlightFileSearch.subsequencePattern(for: query)
        urls += listedFiles(await spotlightPaths(pattern, in: root), in: root).filter { !known.contains($0.path) }
        return urls
    }

    private static func spotlightPaths(_ pattern: String, in root: URL) async -> [String] {
        let holder = SpotlightSearchHolder()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                holder.start(SpotlightFileSearch(namePattern: pattern, in: root, limit: spotlightLimit) { paths in
                    continuation.resume(returning: paths)
                })
            }
        } onCancel: {
            holder.cancel()
        }
    }

    /// The files Open Quickly lists: those in the workspace that aren't inside a hidden, dependency or build folder.
    ///
    /// Spotlight reports real paths, so for a workspace opened through a symbolic link (such as /tmp, which is
    /// /private/tmp) paths are given back under the workspace's own path, the one its files are known by.
    static func listedFiles(_ paths: [String], in root: URL) -> [URL] {
        func withSlash(_ path: String) -> String { path.hasSuffix("/") ? path : path + "/" }
        let rootPath = withSlash(root.path)
        let realRootPath = withSlash(WorkspaceSearchFiles.canonicalPath(of: root))
        return paths.compactMap { path in
            let relativePath: Substring
            if path.hasPrefix(rootPath) {
                relativePath = path.dropFirst(rootPath.count)
            } else if path.hasPrefix(realRootPath) {
                relativePath = path.dropFirst(realRootPath.count)
            } else {
                return nil
            }
            let isHidden = relativePath.split(separator: "/").dropLast().contains {
                $0.hasPrefix(".") || WorkspaceSearchFiles.excludedDirectoryNames.contains(String($0))
            }
            return isHidden ? nil : URL(fileURLWithPath: rootPath + relativePath)
        }
    }

    /// Whether Spotlight indexes the workspace: looks for a file that's known to be in it.
    private static func spotlightIndexes(_ root: URL) async -> Bool {
        guard let sample = sampleFile(in: root) else {
            return true
        }
        let paths = await spotlightPaths(SpotlightFileSearch.exactPattern(for: sample.lastPathComponent), in: root)
        return !paths.isEmpty
    }

    /// A file stored locally at the top of the workspace, or one folder down.
    private static func sampleFile(in root: URL) -> URL? {
        func localItems(in folder: URL) -> [(url: URL, isFolder: Bool)] {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles
            )) ?? []
            return urls.compactMap { url in
                var info = stat()
                guard lstat(url.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
                let type = info.st_mode & S_IFMT
                return type == S_IFREG || type == S_IFDIR ? (url, type == S_IFDIR) : nil
            }
        }

        let topItems = localItems(in: root)
        if let file = topItems.first(where: { !$0.isFolder }) {
            return file.url
        }
        for folder in topItems.filter(\.isFolder).prefix(20) {
            if let file = localItems(in: folder.url).first(where: { !$0.isFolder }) {
                return file.url
            }
        }
        return nil
    }

    /// Only used when Spotlight doesn't index the workspace: walks it, skipping hidden, dependency and cloud-only
    /// folders, and stops after ``walkLimit`` items.
    private static func walk(_ root: URL, matching query: String) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }
        let wanted = Array(query.lowercased().filter { !$0.isWhitespace })
        var matches: [URL] = []
        var visited = 0
        while visited < walkLimit, !(visited.isMultiple(of: 1_000) && Task.isCancelled) {
            guard let url = autoreleasepool(invoking: { enumerator.nextObject() as? URL }) else { break }
            visited += 1
            var info = stat()
            guard lstat(url.path, &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFDIR {
                if info.st_flags & UInt32(SF_DATALESS) != 0
                    || WorkspaceSearchFiles.excludedDirectoryNames.contains(url.lastPathComponent) {
                    enumerator.skipDescendants()
                }
            } else if containsInOrder(wanted, url.lastPathComponent.lowercased()) {
                matches.append(url)
            }
        }
        return matches
    }

    private static func containsInOrder(_ characters: [Character], _ name: String) -> Bool {
        var remaining = characters[...]
        for character in name where character == remaining.first {
            remaining = remaining.dropFirst()
        }
        return remaining.isEmpty
    }
}

/// Lets a task's cancellation stop a Spotlight search, even one that hasn't been started yet.
private final class SpotlightSearchHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var search: SpotlightFileSearch?
    private var isCancelled = false

    func start(_ newSearch: SpotlightFileSearch) {
        lock.lock()
        search = newSearch
        let wasCancelled = isCancelled
        lock.unlock()
        if wasCancelled {
            newSearch.cancel()
        } else {
            newSearch.start()
        }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let current = search
        lock.unlock()
        current?.cancel()
    }
}
