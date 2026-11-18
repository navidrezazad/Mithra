//
//  ProjectPickerView.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import SwiftUI

extension Notification.Name {
    /// Posted with a ``WorkspaceDocument`` as the object and a folder's URL under `"url"`: the Project navigator
    /// expands that top-level folder, collapses the others, and selects it.
    static let focusProjectFolder = Notification.Name("CodeEditFocusProjectFolder")
}

/// The workspace's top-level folders, for "Go to Project…".
final class ProjectPickerViewModel: ObservableObject {
    @Published var query = ""
    @Published var results: [URL]

    private let projects: [URL]
    private var filterTask: Task<Void, Never>?

    init(projects: [URL]) {
        self.projects = projects
        self.results = projects
    }

    func filter() {
        filterTask?.cancel()
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            results = projects
            return
        }
        let projects = projects
        filterTask = Task { @MainActor [weak self] in
            let ranked = await projects.fuzzySearch(query: query).map(\.item)
            guard !Task.isCancelled else { return }
            self?.results = ranked
        }
    }
}

struct ProjectPickerView: View {
    @ObservedObject var model: ProjectPickerViewModel
    let onSelect: (URL) -> Void
    let onClose: () -> Void

    var body: some View {
        SearchPanelView(
            title: "Go to Project",
            image: Image(systemName: "folder"),
            options: $model.results,
            text: $model.query,
            alwaysShowOptions: true,
            optionRowHeight: 28,
            content: { url in
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.secondary)
                    Text(url.lastPathComponent)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 8)
            },
            preview: nil as ((URL) -> EmptyView)?,
            onRowClick: { url in
                onSelect(url)
                onClose()
            },
            onClose: onClose
        )
        .onReceive(model.$query.debounce(for: 0.1, scheduler: DispatchQueue.main)) { _ in
            model.filter()
        }
    }
}
