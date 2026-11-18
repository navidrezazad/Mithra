//
//  SpotlightFileSearch.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

/// Finds files by name with Spotlight, so Open Quickly never has to walk the workspace.
///
/// macOS already keeps these files in its Spotlight index, including files that are only stored in iCloud, so a
/// search takes a fraction of a second and nothing is kept in memory between searches.
final class SpotlightFileSearch {
    private let metadataQuery = NSMetadataQuery()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let limit: Int
    private var observers: [NSObjectProtocol] = []
    private var completion: (([String]) -> Void)?

    /// - Parameters:
    ///   - namePattern: A Spotlight `LIKE` pattern for file names, such as `*read*` (see ``containsPattern(for:)``).
    ///   - folder: Only files in this folder and its subfolders are found.
    ///   - limit: The search stops once it has found this many files.
    ///   - completion: Called exactly once, on a background queue, with the paths of the files found, or with no
    ///     paths if the search is cancelled.
    init(namePattern: String, in folder: URL, limit: Int, completion: @escaping ([String]) -> Void) {
        self.limit = limit
        self.completion = completion
        metadataQuery.searchScopes = [folder]
        metadataQuery.predicate = NSPredicate(
            format: "%K LIKE[cd] %@ AND %K != %@",
            NSMetadataItemFSNameKey,
            namePattern,
            NSMetadataItemContentTypeKey,
            "public.folder"
        )
        metadataQuery.operationQueue = queue

        observers = [
            observe(.NSMetadataQueryDidFinishGathering) { search in
                search.finish()
            },
            observe(.NSMetadataQueryGatheringProgress) { search in
                if search.metadataQuery.resultCount >= search.limit {
                    search.finish()
                }
            }
        ]
    }

    private func observe(
        _ name: Notification.Name,
        _ handler: @escaping (SpotlightFileSearch) -> Void
    ) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: metadataQuery, queue: queue) { [weak self] _ in
            if let self {
                handler(self)
            }
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// A pattern matching names that contain the query as typed (ignoring case and diacritics).
    static func containsPattern(for query: String) -> String {
        "*" + escaped(Array(query)).joined() + "*"
    }

    /// A pattern matching names that contain the query's characters in order, so "trmbrd" finds
    /// "TerminalRemoteBridge.swift". Spaces in the query are ignored.
    static func subsequencePattern(for query: String) -> String {
        "*" + escaped(query.filter { !$0.isWhitespace }.map { $0 }).joined(separator: "*") + "*"
    }

    /// A pattern matching exactly this name.
    static func exactPattern(for name: String) -> String {
        escaped(Array(name)).joined()
    }

    /// Escapes Spotlight's wildcard characters, so they match literally.
    private static func escaped(_ characters: [Character]) -> [String] {
        characters.map { "*?\\".contains($0) ? "\\" + String($0) : String($0) }
    }

    func start() {
        queue.addOperation { [self] in
            if completion != nil, !metadataQuery.start() {
                finish()
            }
        }
    }

    func cancel() {
        queue.addOperation { [self] in
            guard let completion else { return }
            self.completion = nil
            metadataQuery.stop()
            completion([])
        }
    }

    private func finish() {
        guard let completion else { return }
        self.completion = nil
        metadataQuery.disableUpdates()
        let count = min(metadataQuery.resultCount, limit)
        var paths: [String] = []
        paths.reserveCapacity(count)
        for index in 0..<count {
            if let item = metadataQuery.result(at: index) as? NSMetadataItem,
               let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                paths.append(path)
            }
        }
        metadataQuery.stop()
        completion(paths)
    }
}
