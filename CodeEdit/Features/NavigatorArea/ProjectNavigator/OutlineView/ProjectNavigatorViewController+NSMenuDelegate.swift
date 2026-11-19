//
//  ProjectNavigatorViewController+NSMenuDelegate.swift
//  CodeEdit
//
//  Created by Dscyre Scotti on 6/23/23.
//

import SwiftUI

// MARK: - NSMenuDelegate
extension ProjectNavigatorViewController: NSMenuDelegate {

    /// Once a menu gets requested by a `right click` setup the menu
    ///
    /// A right click outside the rows shows a short menu for the workspace's folder: a terminal or an agent chat in it.
    /// - Parameter menu: The menu that got requested
    func menuNeedsUpdate(_ menu: NSMenu) {
        let row = outlineView.clickedRow
        guard let menu = menu as? ProjectNavigatorMenu else { return }

        menu.workspace = workspace
        menu.isForWorkspaceFolder = row == -1
        if row == -1 {
            menu.item = workspace?.workspaceFileManager?.workspaceItem
        } else {
            if let item = outlineView.item(atRow: row) as? CEWorkspaceFile {
                menu.item = item
            } else {
                menu.item = nil
            }
        }
        menu.update()
    }
}
