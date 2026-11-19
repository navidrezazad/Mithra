//
//  AgentTerminalActions.swift
//  CodeEdit
//
//  Created by Claude on 18/11/2026.
//

import AppKit

/// Sending code and files to the agent in a terminal, and starting agents in terminals.
@MainActor
enum AgentTerminalActions {
    /// Selections longer than this (in UTF-16 units) are sent as a reference to their lines: the agent reads the
    /// file itself.
    nonisolated static let maximumSelectionLength = 100_000

    /// The terminal that gets what's sent.
    struct Target {
        let id: UUID
        let view: CELocalShellTerminalView
        let utilityArea: UtilityAreaViewModel
    }

    // MARK: - Sending to the terminal

    /// The terminal shown in the terminal tab, or the newest one.
    static func target(in workspace: WorkspaceDocument) -> Target? {
        guard let utilityArea = workspace.utilityAreaModel else { return nil }
        let terminal = utilityArea.terminals.first { utilityArea.selectedTerminals.contains($0.id) }
            ?? utilityArea.terminals.last
        guard let terminal, let session = TerminalSessionManager.shared.ensureSession(terminal.id),
              session.isRunning else {
            return nil
        }
        return Target(id: terminal.id, view: session.view, utilityArea: utilityArea)
    }

    /// Pastes the editor's selection into the terminal: the file's path and lines, then the code in a fenced block.
    /// With nothing selected, it's the path and the cursor's line.
    static func sendSelection(of tab: EditorInstance, in workspace: WorkspaceDocument) {
        guard let target = target(in: workspace) else {
            showNoTerminalAlert()
            return
        }
        let text = (tab.file.fileDocument?.content?.string ?? "") as NSString
        let range = tab.presentation == .markdownPreview
            ? NSRange(location: NSNotFound, length: 0)
            : tab.cursorPositions.first?.range ?? NSRange(location: NSNotFound, length: 0)
        target.view.sendPaste(selectionMessage(
            fileURL: tab.file.url,
            text: text,
            range: range,
            allowsCode: target.view.terminal.bracketedPasteMode
        ))
        show(target)
    }

    /// Pastes the files' paths into the terminal.
    static func sendPaths(_ urls: [URL], in workspace: WorkspaceDocument) {
        guard !urls.isEmpty else { return }
        guard let target = target(in: workspace) else {
            showNoTerminalAlert()
            return
        }
        target.view.insertPaths(of: urls)
        show(target)
    }

    /// What's pasted for a selection. The code is left out when the terminal's program can't take a paste of
    /// several lines safely (`allowsCode` is `false`), or when it's long.
    nonisolated static func selectionMessage(
        fileURL: URL,
        text: NSString,
        range: NSRange,
        allowsCode: Bool
    ) -> String {
        let path = TerminalFileReference.shellEscaped(fileURL.path)
        guard range.location != NSNotFound else { return path + " " }
        let location = min(max(range.location, 0), text.length)
        let length = min(max(range.length, 0), text.length - location)
        let firstLine = lineNumber(at: location, in: text)
        guard length > 0 else { return "\(path):\(firstLine) " }

        // The last selected character's line: a selection that ends with a newline ends on the line before.
        let lastLine = lineNumber(at: location + length - 1, in: text)
        let reference = firstLine == lastLine ? "\(path):\(firstLine)" : "\(path):\(firstLine)-\(lastLine)"
        guard allowsCode, length <= maximumSelectionLength else { return reference + " " }

        var code = text.substring(with: NSRange(location: location, length: length))
        if !code.hasSuffix("\n") {
            code += "\n"
        }
        let fence = String(repeating: "`", count: max(3, longestBacktickRun(in: code) + 1))
        let language = fileURL.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        return "\(reference)\n\(fence)\(language)\n\(code)\(fence)\n"
    }

    /// The one-based line of the character at `index`.
    nonisolated static func lineNumber(at index: Int, in text: NSString) -> Int {
        var line = 1
        var position = 0
        let end = min(index, text.length)
        while position < end {
            let newline = text.range(
                of: "\n",
                options: .literal,
                range: NSRange(location: position, length: end - position)
            )
            guard newline.location != NSNotFound else { break }
            line += 1
            position = newline.location + 1
        }
        return line
    }

    private nonisolated static func longestBacktickRun(in text: String) -> Int {
        var longest = 0
        var current = 0
        for character in text {
            current = character == "`" ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }

    private static func showNoTerminalAlert() {
        let alert = NSAlert()
        alert.messageText = "No Terminal"
        alert.informativeText = "Open a terminal and start an agent in it, then send this again."
        alert.runModal()
    }

    /// Shows the terminal tab with the terminal, and puts the keyboard focus in it.
    private static func show(_ target: Target) {
        reveal(target.id, in: target.utilityArea)
        // The terminal comes on screen when the tab is drawn again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            target.view.window?.makeFirstResponder(target.view)
        }
    }

    private static func reveal(_ terminalID: UUID, in utilityArea: UtilityAreaViewModel) {
        utilityArea.selectedTab = .terminal
        if !utilityArea.selectedTerminals.contains(terminalID) {
            utilityArea.selectedTerminals = [terminalID]
        }
        if utilityArea.isCollapsed {
            utilityArea.togglePanel()
        }
    }

    // MARK: - Starting agents

    /// Opens a terminal in the folder and starts a new chat with the agent in it.
    static func startChat(with tool: AgentChat.Tool, in folder: URL, workspace: WorkspaceDocument) {
        guard let utilityArea = workspace.utilityAreaModel else { return }
        let terminalID = openTerminal(
            in: folder,
            titled: "\(tool.assistantName) · \(folder.lastPathComponent)",
            running: tool.command,
            utilityArea: utilityArea
        )
        AgentChatStore.shared.noteStarted(tool, in: folder, terminalID: terminalID)
        reveal(terminalID, in: utilityArea)
    }

    /// Opens a terminal in the chat's folder and continues the chat in it. A chat that already runs in a terminal
    /// here shows that terminal instead.
    static func resume(_ chat: AgentChat, workspace: WorkspaceDocument) {
        if let terminalID = chat.terminalID {
            TerminalActivityMonitor.show(terminalID)
            return
        }
        guard let utilityArea = workspace.utilityAreaModel else { return }
        let folder = chat.folder.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            ?? workspace.fileURL
        let terminalID = openTerminal(
            in: folder,
            titled: chat.displayName,
            running: chat.resumeCommand,
            utilityArea: utilityArea
        )
        AgentChatStore.shared.noteResumed(chat, in: terminalID)
        reveal(terminalID, in: utilityArea)
    }

    /// Names a terminal in whichever window has it, as renaming its tab does. Returns whether it found it.
    @discardableResult
    static func nameTerminal(_ terminalID: UUID, _ name: String) -> Bool {
        guard let place = locate(terminalID) else { return false }
        if place.terminal.title != name || !place.terminal.customTitle {
            place.utilityArea.setTitle(name, of: place.terminal)
            place.utilityArea.scheduleRestorationStateSave(place.workspace)
        }
        return true
    }

    /// Ends a chat's session by closing the terminal it runs in, as the terminal's close button does. The chat is
    /// saved, so it can be resumed. Asks first while the agent works, and for a terminal of your own (not one
    /// CodeEdit opened for the chat), whose shell closes too.
    static func closeSession(of chat: AgentChat) {
        guard let terminalID = chat.terminalID, let place = locate(terminalID) else { return }
        let (utilityArea, terminal) = (place.utilityArea, place.terminal)
        let isOpenedForChat = AgentChatStore.shared.isTerminalOpenedForChat(terminalID) ?? false
        if chat.activity == .working || !isOpenedForChat {
            let alert = NSAlert()
            alert.messageText = chat.activity == .working
                ? "\(chat.tool.assistantName) is still working in “\(chat.displayName)”"
                : "Close the terminal “\(terminal.title)”?"
            alert.informativeText = isOpenedForChat
                ? "Closing its terminal stops it. The chat is saved, so you can resume it later."
                : "\(chat.tool.name) runs in this terminal, and closing it ends the terminal's shell too. The chat is "
                    + "saved, so you can resume it later."
            alert.addButton(withTitle: "Close Session")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        AgentChatStore.shared.forgetTerminal(terminalID)
        utilityArea.removeTerminals([terminalID])
        utilityArea.scheduleRestorationStateSave(place.workspace)
    }

    /// Where a terminal is: its window, and the utility area with its tab.
    private struct TerminalPlace {
        let workspace: WorkspaceDocument
        let utilityArea: UtilityAreaViewModel
        let terminal: UtilityAreaTerminal
    }

    private static func locate(_ terminalID: UUID) -> TerminalPlace? {
        for case let workspace as WorkspaceDocument in CodeEditDocumentController.shared.documents {
            if let utilityArea = workspace.utilityAreaModel,
               let terminal = utilityArea.terminals.first(where: { $0.id == terminalID }) {
                return TerminalPlace(workspace: workspace, utilityArea: utilityArea, terminal: terminal)
            }
        }
        return nil
    }

    /// Shows the Agents tab with only the chats that ran in the folder.
    static func showChats(in folder: URL, workspace: WorkspaceDocument) {
        guard let utilityArea = workspace.utilityAreaModel else { return }
        utilityArea.agentChatsFolder = folder
        utilityArea.selectedTab = .agents
        if utilityArea.isCollapsed {
            utilityArea.togglePanel()
        }
    }

    private static func openTerminal(
        in folder: URL?,
        titled title: String,
        running command: String,
        utilityArea: UtilityAreaViewModel
    ) -> UUID {
        utilityArea.addTerminal(rootURL: folder)
        guard let terminal = utilityArea.terminals.last else { return UUID() }
        utilityArea.setTitle(title, of: terminal)
        // Typed ahead: the shell reads it once it has started.
        TerminalSessionManager.shared.sendInput(Array((command + "\r").utf8)[...], to: terminal.id)
        return terminal.id
    }
}
