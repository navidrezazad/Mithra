//
//  CodeEditWindowController+ProjectPicker.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import AppKit
import SwiftUI

/// "Go to Project…": picks one of the workspace's top-level folders and shows it in the Project navigator. Since
/// searches cover the expanded folders, this also narrows them to that project.
extension CodeEditWindowController {
    @IBAction func openProjectPicker(_ sender: Any?) {
        guard let workspace, let fileManager = workspace.workspaceFileManager else { return }
        if let projectPickerPanel, projectPickerPanel.isVisible {
            projectPickerPanel.close()
            return
        }

        let projects = (fileManager.childrenOfFile(fileManager.workspaceItem) ?? [])
            .filter(\.isFolder)
            .map(\.url)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !projects.isEmpty else {
            NSSound.beep()
            return
        }

        let panel = SearchPanel()
        let model = ProjectPickerViewModel(projects: projects)
        let view = ProjectPickerView(model: model) { [weak self] url in
            self?.focusProject(url)
        } onClose: { [weak panel] in
            panel?.close()
        }
        panel.contentView = NSHostingView(rootView: SettingsInjector { view })
        window?.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(self)
        projectPickerPanel = panel
    }

    private func focusProject(_ url: URL) {
        if navigatorCollapsed {
            toggleFirstPanel()
        }
        if let navigatorViewModel = navigatorSidebarViewModel,
           let projectTab = navigatorViewModel.tabItems.first(where: { $0 == .project }) {
            navigatorViewModel.setNavigatorTab(tab: projectTab)
        }
        DispatchQueue.main.async { [weak self] in
            NotificationCenter.default.post(name: .focusProjectFolder, object: self?.workspace, userInfo: ["url": url])
        }
    }
}
