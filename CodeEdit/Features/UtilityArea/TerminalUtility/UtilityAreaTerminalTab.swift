//
//  UtilityAreaTerminalTab.swift
//  CodeEdit
//
//  Created by Austin Condiff on 5/26/23.
//

import SwiftUI

struct UtilityAreaTerminalTab: View {
    @ObservedObject var terminal: UtilityAreaTerminal

    var removeTerminals: (_ ids: Set<UUID>) -> Void

    var isSelected: Bool

    var selectedIDs: Set<UUID>

    @FocusState private var isFocused: Bool

    @ObservedObject private var activity = TerminalActivityMonitor.shared

    var body: some View {
        let terminalTitle = Binding<String>(
            get: {
                self.terminal.title
            }, set: {
                if $0.trimmingCharacters(in: .whitespaces) == "" && !isFocused {
                    self.terminal.title = self.terminal.terminalTitle
                    self.terminal.customTitle = false
                } else {
                    self.terminal.title = $0
                    self.terminal.customTitle = true
                }
            }
        )

        Label {
            if #available(macOS 14, *) {
                // Fix the icon misplacement issue introduced since macOS 14
                TextField("Name", text: terminalTitle)
                    .focused($isFocused)
            } else {
                // A padding is needed for macOS 13
                TextField("Name", text: terminalTitle)
                    .focused($isFocused)
                    .padding(.leading, -8)
            }
        } icon: {
            Image(systemName: "terminal")
                .overlay(alignment: .topTrailing) {
                    // Something happened while the terminal wasn't being looked at (see TerminalActivityMonitor).
                    if activity.needsAttention.contains(terminal.id) {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .offset(x: 3, y: -2)
                            .help("Finished a command or needs attention")
                    }
                }
        }
        .contextMenu {
            Button("Rename...") {
                isFocused = true
            }

            Button("Copy Last Output") {
                TerminalSessionManager.shared.copyLastCommandOutput(of: terminal.id)
            }
            .disabled(TerminalSessionManager.shared.lastCommandOutput(of: terminal.id) == nil)

            if selectedIDs.contains(terminal.id) && selectedIDs.count > 1 {
                Button("Kill Terminals") {
                    removeTerminals(selectedIDs)
                }
            } else {
                Button("Kill Terminal") {
                    removeTerminals([terminal.id])
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(terminalTitle.wrappedValue)
        .accessibilityIdentifier("terminalTab")
    }
}
