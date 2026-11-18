//
//  SearchSettingsView.swift
//  CodeEdit
//
//  Created by Esteban on 12/10/23.
//

import SwiftUI

struct SearchSettingsView: View {
    @AppSettings(\.search.searchesOnlyExpandedFolders)
    var searchesOnlyExpandedFolders

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Only search expanded folders", isOn: $searchesOnlyExpandedFolders)
            } footer: {
                Text(
                    "Searches look in the folders you expand in the Project navigator, plus the files at the top " +
                    "level of the workspace. Expanded folders are indexed in the background; folders you don't " +
                    "expand are never read. Turn this off to search the whole workspace."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Section {
                ExcludedGlobPatternList()
            } header: {
                Text("Exclude")
                Text(
                    "Add glob patterns to exclude matching files and folders from searches and open quickly. " +
                    "This will inherit glob patterns from the Exclude from Project setting."
                )
            }
        }
    }
}

struct ExcludedGlobPatternList: View {
    @ObservedObject private var model: SearchSettingsModel = .shared

    var body: some View {
        GlobPatternList(
            patterns: $model.ignoreGlobPatterns,
            selection: $model.selection,
            addPattern: model.addPattern,
            removePatterns: model.removePatterns,
            emptyMessage: "No excluded glob patterns"
        )
    }
}
