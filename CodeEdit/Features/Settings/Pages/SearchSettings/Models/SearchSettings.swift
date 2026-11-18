//
//  SearchSettings.swift
//  CodeEdit
//
//  Created by Esteban on 12/10/23.
//

import Foundation

extension SettingsData {
    struct SearchSettings: Codable, Hashable, SearchableSettingsPage {

        /// The search keys
        var searchKeys: [String] {
            [
                "Ignore Glob Patterns",
                "Ignore Patterns",
                "Only search expanded folders"
            ]
            .map { NSLocalizedString($0, comment: "") }
        }

        /// List of Glob Patterns that determine which files or directories to ignore
        var ignoreGlobPatterns: [GlobPattern] = .init()

        /// If `true`, searches only look in the top-level folders that are expanded in the Project navigator (and
        /// the files at the top level of the workspace), and those folders are indexed while they're expanded.
        var searchesOnlyExpandedFolders: Bool = true

        /// Default initializer
        init() {}

        /// Explicit decoder init for setting default values when key is not present in `JSON`
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)

            self.ignoreGlobPatterns = try container.decodeIfPresent(
                [GlobPattern].self,
                forKey: .ignoreGlobPatterns
            ) ?? []
            self.searchesOnlyExpandedFolders = try container.decodeIfPresent(
                Bool.self,
                forKey: .searchesOnlyExpandedFolders
            ) ?? true
        }
    }
}
