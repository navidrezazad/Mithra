//
//  FindNavigatorView.swift
//  CodeEdit
//
//  Created by Ziyuan Zhao on 2022/3/20.
//

import SwiftUI

struct FindNavigatorView: View {
    @EnvironmentObject private var workspace: WorkspaceDocument

    private var state: WorkspaceDocument.SearchState {
        workspace.searchState ?? .init(workspace)
    }

    @State private var foundFilesCount: Int = 0
    @State private var searchResultCount: Int = 0
    @State private var findNavigatorStatus: WorkspaceDocument.SearchState.FindNavigatorStatus = .none
    @State private var findResultMessage: String?

    var body: some View {
        VStack {
            VStack {
                FindNavigatorForm(state: state)
                FindNavigatorScopeLabel(state: state)
                FindNavigatorIndexBar(state: state)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)

            Divider()

            if findNavigatorStatus == .found {
                HStack(alignment: .center) {
                    Text("\(self.searchResultCount) results in \(self.foundFilesCount) files")
                        .font(.system(size: 10))
                }

                Divider()
            }

            switch self.findNavigatorStatus {
            case .none:
                Spacer()
            case .searching:
                if self.searchResultCount > 0 {
                    // Results appear while a large search is still running.
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Searching... \(self.searchResultCount) results in \(self.foundFilesCount) files so far")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Divider()
                    FindNavigatorResultList()
                } else {
                    VStack {
                        ProgressView()
                            .padding()

                        Text("Searching")
                            .foregroundStyle(.tertiary)
                            .font(.title3)
                    }
                    .frame(maxHeight: .infinity)
                }
            case .replacing:
                VStack {
                    ProgressView()
                        .padding()

                    Text("Replacing")
                        .foregroundStyle(.tertiary)
                        .font(.title3)
                }
                .frame(maxHeight: .infinity)
            case .found:
                if self.searchResultCount == 0 {
                    CEContentUnavailableView(
                        "No Results",
                        description: "No Results for \"\(state.searchQuery)\" in Project",
                        systemImage: "exclamationmark.magnifyingglass"
                    )
                } else {
                    FindNavigatorResultList()
                }
            case .replaced(let updatedFiles):
                CEContentUnavailableView(
                    "Replaced",
                    description: "Successfully replaced terms across \(updatedFiles) files",
                    systemImage: "checkmark.circle.fill"
                )
            case .failed(let errorMessage):
                CEContentUnavailableView(
                    "An Error Occurred",
                    description: "\(errorMessage)",
                    systemImage: "xmark.octagon.fill"
                )
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            FindNavigatorToolbarBottom()
        }
        .onReceive(state.$searchResult, perform: { value in
            self.foundFilesCount = value.count
        })
        .onReceive(state.$searchResultsCount, perform: { value in
            self.searchResultCount = value
        })
        .onReceive(state.$findNavigatorStatus, perform: { value in
            self.findNavigatorStatus = value
        })
        .onAppear {
            // Expanded folders are indexed from the first time search is used, not when the workspace opens.
            state.activateFolderIndex()
        }
    }
}

/// Says which folders a search covers: one folder after "Find in Folder…", or the folders expanded in the Project
/// navigator when searches are limited to them.
struct FindNavigatorScopeLabel: View {
    @ObservedObject var state: WorkspaceDocument.SearchState

    @AppSettings(\.search.searchesOnlyExpandedFolders)
    private var searchesOnlyExpandedFolders

    var body: some View {
        if let folder = state.searchFolder {
            HStack(spacing: 4) {
                Text("Searching in \(displayPath(of: folder))")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Button {
                    state.searchFolder = nil
                    let query = state.searchQuery
                    if !query.isEmpty {
                        Task { await state.search(query) }
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(searchesOnlyExpandedFolders ? "Search the expanded folders again" : "Search the whole workspace")
            }
        } else if searchesOnlyExpandedFolders {
            Text(description)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("To search the whole workspace, turn off \"Only search expanded folders\" in Settings > Search.")
        }
    }

    /// The folder's path in the workspace, or its name if it's outside it.
    private func displayPath(of folder: URL) -> String {
        let path = folder.standardizedFileURL.path
        guard let root = state.workspace.fileURL?.standardizedFileURL.path, path.hasPrefix(root + "/") else {
            return folder.lastPathComponent
        }
        return String(path.dropFirst(root.count + 1))
    }

    private var description: String {
        let names = state.expandedProjectFolders.map(\.lastPathComponent)
        switch names.count {
        case 0:
            return "Searching top-level files only. Expand a folder in the Project navigator to search it."
        case 1...3:
            return "Searching expanded folders: " + names.joined(separator: ", ")
        default:
            return "Searching \(names.count) expanded folders: " + names.prefix(3).joined(separator: ", ") + "..."
        }
    }
}
