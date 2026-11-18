//
//  WorkspaceDocument+SearchState.swift
//  CodeEdit
//
//  Created by Tom Ludwig on 16.01.24.
//

import Combine
import Foundation

extension WorkspaceDocument {
    final class SearchState: ObservableObject {
        enum IndexStatus: Equatable {
            case none
            case indexing(progress: Double)
            case done
        }

        enum FindNavigatorStatus: Equatable {
            case none
            case searching
            case replacing
            case found
            case replaced(updatedFiles: Int)
            case failed(errorMessage: String)
        }

        @Published var searchResult: [SearchResultModel] = []
        @Published var searchResultsFileCount: Int = 0
        @Published var searchResultsCount: Int = 0
        /// Stores the user's input, shown when no files are found, and persists across navigation items.
        @Published var searchQuery: String = ""
        @Published var replaceText: String = ""

        @Published var indexStatus: IndexStatus = .none

        @Published var findNavigatorStatus: FindNavigatorStatus = .none

        @Published var shouldFocusSearchField: Bool = false

        unowned var workspace: WorkspaceDocument
        var tempSearchResults = [SearchResultModel]()
        var caseSensitive: Bool = false
        /// Only built when ``addProjectToIndex()`` is called. Searches read files directly
        /// (see ``WorkspaceSearchFiles``), so opening a workspace no longer reads every file into memory.
        var indexer: SearchIndexer?
        /// Incremented for each search, so a search that's still running stops when a newer one starts.
        var searchGeneration = 0
        /// Full-text index of the project folders that are expanded in the Project navigator.
        let folderIndex = ExpandedFolderSearchIndex()
        /// The top-level folders that are expanded in the Project navigator, in path order.
        @Published var expandedProjectFolders: [URL] = []
        /// Set by "Find in Folder…": searches cover only this folder until it's cleared.
        @Published var searchFolder: URL?
        /// Indexing progress of each folder that searches are limited to.
        var folderIndexProgress: [URL: Double] = [:]
        /// Orders updates to ``folderIndex``, whose tasks may otherwise run out of order.
        var folderIndexRevision = 0
        /// Expanded folders are only indexed once search is used: the Find navigator was opened or a search ran.
        /// Until then, expanding folders (or restoring them at launch) costs nothing.
        var isFolderIndexActive = false
        /// Keeps the index in step with Settings › Search › "Only search expanded folders".
        private var searchScopeObserver: AnyCancellable?
        var selectedMode: [SearchModeModel] = [
            .Find,
            .Text,
            .Containing
        ]

        init(_ workspace: WorkspaceDocument) {
            self.workspace = workspace
            let folderIndex = folderIndex
            Task {
                await folderIndex.setProgressHandler { [weak self] folder, progress in
                    Task { @MainActor in
                        self?.folderIndexProgressDidChange(folder, progress)
                    }
                }
            }
            searchScopeObserver = Settings.shared.$preferences
                .map(\.search.searchesOnlyExpandedFolders)
                .removeDuplicates()
                .dropFirst()
                .sink { [weak self] _ in
                    // `$preferences` publishes before the new value is stored, so update once it is.
                    Task { @MainActor in
                        self?.updateFolderIndex()
                    }
                }
        }

        deinit {
            // Stops indexing for the closed workspace and frees the index.
            let folderIndex = folderIndex
            Task {
                await folderIndex.close()
            }
        }

        /// Represents the compare options to be used for find and replace.
        ///
        /// The `replaceOptions` property is a lazy, computed property that dynamically calculates
        /// the compare options based on the values of `selectedMode` and `ignoreCase`. It is used
        /// for controlling string replacement behavior for the find and replace functions.
        ///
        /// - Note: This property is implemented as a lazy property in the main class body because
        /// extensions cannot contain stored properties directly.
        lazy var replaceOptions: NSString.CompareOptions = {
            var options: NSString.CompareOptions = []

            if selectedMode.second == .RegularExpression {
                options.insert(.regularExpression)
            }

            if !caseSensitive {
                options.insert(.caseInsensitive)
            }

            return options
        }()
    }
}
