//
//  AgentChatStore.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import AppKit

/// The agent chats shown in the Agents tab. Nothing is read until the tab is first shown.
@MainActor
final class AgentChatStore: ObservableObject {
    static let shared = AgentChatStore()

    /// The list is scanned again when the tab is shown after this long.
    static let staleInterval: TimeInterval = 30
    /// How often the list is scanned again while the tab is on screen, so it follows the agents.
    static let liveInterval: TimeInterval = 10

    @Published private(set) var chats: [AgentChat] = []
    /// Whether a scan you asked for runs. Scans while the tab is on screen don't show.
    @Published private(set) var isScanning = false
    /// Project folders opened in the Agents tab. Folders start collapsed; this keeps the ones opened while the app
    /// runs, so switching tabs doesn't close them.
    @Published var expandedGroupIDs: Set<String> = []
    private(set) var lastScan: Date?

    /// Your names for chats, by ``AgentChat/aliasKey``. They're kept in CodeEdit's own files; the tools' files
    /// aren't changed.
    @Published private(set) var names: [String: String] = [:]
    /// Chats you pinned, marked as done, or hid, by ``AgentChat/aliasKey``.
    @Published private(set) var marks: [String: AgentChat.Mark] = [:]

    nonisolated static var defaultNamesURL: URL {
        AppRuntime.applicationSupportURL.appending(path: "agent-chat-names.json")
    }

    /// A terminal that runs an agent: started or resumed from CodeEdit, or a command shell integration reported.
    private struct AgentTerminal {
        let tool: AgentChat.Tool
        let folder: URL?
        let since: Date
        /// Whether the chat is a new one, rather than one chosen in the tool (`claude --continue`).
        var isNewChat = true
        /// The chat's ``AgentChat/aliasKey``. It's found once the agent writes the chat's file, unless the command
        /// named the chat.
        var chatKey: String?
        /// The name the terminal got from the chat, so it follows when the chat's name changes.
        var appliedName: String?
        /// Whether CodeEdit typed the agent's command in the terminal, and the shell hasn't reported it yet.
        var awaitsItsCommand = false
        /// Whether CodeEdit opened the terminal for the chat, so closing the chat's session closes the terminal.
        var isOpenedForChat = false
        /// The number of the command that runs the agent (see ``TerminalActivityMonitor/commandNumber(_:)``). Once
        /// another command starts, the agent no longer runs in the terminal.
        var commandNumber: Int?

        var needsName: Bool {
            chatKey == nil || appliedName == nil
        }
    }

    /// New chats wait this long to be matched with their file.
    static let newChatTimeout: TimeInterval = 30 * 60

    private let scanner: AgentChatScanner
    private let namesURL: URL
    private var isScanInFlight = false
    /// The chats as scanned, before your names, marks, and their terminals are added.
    private var scannedChats: [AgentChat] = []
    private var agentTerminals: [UUID: AgentTerminal] = [:]
    /// Gives a terminal's state, so tests don't need real terminals.
    var terminalState: @MainActor (UUID) -> AgentChatActivity.TerminalState? = AgentChatStore.liveTerminalState
    /// Names a terminal after its chat, wherever it is. Returns whether it found the terminal.
    var nameTerminal: @MainActor (UUID, String) -> Bool = { AgentTerminalActions.nameTerminal($0, $1) }
    /// Scans the files now and then, after an agent starts in a terminal, until its chat is found and named.
    private var followUp: Task<Void, Never>?
    private var followsUntil = Date.distantPast
    /// How long scans go on after an agent starts, for names the tools give chats after the first exchange.
    static let followUpDuration: TimeInterval = 3 * 60

    init(scanner: AgentChatScanner = AgentChatScanner(), namesURL: URL = AgentChatStore.defaultNamesURL) {
        self.scanner = scanner
        self.namesURL = namesURL
        (names, marks) = Self.loadLocalState(from: namesURL)
    }

    // MARK: - Your names and marks

    /// Gives a chat your own name. An empty name, or the chat's original one, goes back to the original.
    func rename(_ chat: AgentChat, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        names[chat.aliasKey] = name.isEmpty || name == chat.title ? nil : name
        applyLocalState()
        saveLocalState()
    }

    /// Pins the chat, marks it as done, or hides it; `nil` takes the mark away.
    func setMark(_ mark: AgentChat.Mark?, for chat: AgentChat) {
        marks[chat.aliasKey] = mark
        applyLocalState()
        saveLocalState()
    }

    private static func loadLocalState(from url: URL) -> (names: [String: String], marks: [String: AgentChat.Mark]) {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([:], [:])
        }
        let names = object["names"] as? [String: String] ?? [:]
        let marks = (object["marks"] as? [String: String] ?? [:]).compactMapValues(AgentChat.Mark.init(rawValue:))
        return (names, marks)
    }

    private func saveLocalState() {
        do {
            try FileManager.default.createDirectory(
                at: namesURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let object: [String: Any] = ["version": 2, "names": names, "marks": marks.mapValues(\.rawValue)]
            let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: namesURL, options: .atomic)
        } catch {
            NSSound.beep()
        }
    }

    // MARK: - Scanning

    func refreshIfStale() {
        if let lastScan, Date().timeIntervalSince(lastScan) < Self.staleInterval {
            return
        }
        refresh()
    }

    /// Scans the tools' files again. A quiet scan, while the tab is on screen, doesn't show that it runs.
    func refresh(quietly: Bool = false) {
        guard !isScanInFlight else { return }
        isScanInFlight = true
        if !quietly {
            isScanning = true
        }
        let scanner = scanner
        Task {
            scannedChats = await scanner.scan()
            applyLocalState()
            lastScan = Date()
            isScanInFlight = false
            isScanning = false
        }
    }

    /// Adds your names and marks, the chats' terminals and what their agents do.
    private func applyLocalState(now: Date = Date()) {
        updateAgentTerminals(now: now)
        var terminalsByChat: [String: UUID] = [:]
        for (id, terminal) in agentTerminals {
            if let key = terminal.chatKey {
                terminalsByChat[key] = id
            }
        }
        let updated = scannedChats.map { scanned in
            var chat = scanned
            chat.alias = names[chat.aliasKey]
            chat.mark = marks[chat.aliasKey]
            chat.terminalID = chat.canResume ? terminalsByChat[chat.aliasKey] : nil
            chat.activity = AgentChatActivity.activity(
                of: chat,
                terminal: chat.terminalID.flatMap(terminalState),
                now: now
            )
            return chat
        }
        // Scans while the tab is on screen often find nothing new, and then the list isn't drawn again.
        if updated != chats {
            chats = updated
        }
        nameTerminalsAfterTheirChats()
    }
}

// MARK: - Agents in terminals

extension AgentChatStore {
    /// Notes that a terminal resumes a chat, so the chat shows its terminal and what the agent does. The terminal
    /// is named after the chat.
    func noteResumed(_ chat: AgentChat, in terminalID: UUID) {
        agentTerminals[terminalID] = AgentTerminal(
            tool: chat.tool,
            folder: chat.folder,
            since: Date(),
            chatKey: chat.aliasKey,
            appliedName: chat.displayName,
            awaitsItsCommand: true,
            isOpenedForChat: true
        )
        applyLocalState()
    }

    /// Notes that a terminal starts a new chat in a folder. It's matched with the chat's file once the agent writes
    /// it, and the terminal is then named after the chat.
    func noteStarted(_ tool: AgentChat.Tool, in folder: URL, terminalID: UUID, at date: Date = Date()) {
        agentTerminals[terminalID] = AgentTerminal(
            tool: tool,
            folder: folder,
            since: date,
            awaitsItsCommand: true,
            isOpenedForChat: true
        )
        follow()
    }

    /// Notes an agent command a terminal's shell reported, such as `claude --resume <id>` typed in it.
    func noteCommand(_ command: AgentCommand, in terminalID: UUID, folder: URL?, at date: Date = Date()) {
        // The command CodeEdit typed in a terminal it opened for a chat.
        let commandNumber = terminalState(terminalID)?.commandNumber
        if let known = agentTerminals[terminalID], known.awaitsItsCommand, known.tool == command.tool {
            agentTerminals[terminalID]?.awaitsItsCommand = false
            agentTerminals[terminalID]?.commandNumber = commandNumber
            return
        }
        var terminal = AgentTerminal(tool: command.tool, folder: folder, since: date, commandNumber: commandNumber)
        switch command {
        case .start:
            break
        case let .resume(tool, sessionID):
            terminal.chatKey = "\(tool.rawValue):\(sessionID)"
        case .resumeChosen:
            terminal.isNewChat = false
        }
        agentTerminals[terminalID] = terminal
        follow()
        applyLocalState()
    }

    /// Gives the chat that runs in the terminal the terminal's new name, so both keep the same name. An empty name
    /// goes back to the chat's original one.
    func terminalWasRenamed(_ terminalID: UUID, to name: String) {
        guard let terminal = agentTerminals[terminalID], let key = terminal.chatKey,
              let chat = chats.first(where: { $0.aliasKey == key }) else {
            return
        }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != terminal.appliedName else { return }
        names[key] = name.isEmpty || name == chat.title ? nil : name
        agentTerminals[terminalID]?.appliedName = name.isEmpty ? nil : name
        applyLocalState()
        saveLocalState()
    }

    /// A terminal whose chat wasn't found and named yet, for as long as new chats wait for their files.
    private var hasTerminalToName: Bool {
        agentTerminals.values.contains { $0.needsName && Date().timeIntervalSince($0.since) < Self.newChatTimeout }
    }

    /// Scans quietly for a few minutes, and for as long as a terminal's chat isn't found, so the terminal gets the
    /// chat's name without the Agents tab on screen.
    private func follow() {
        followsUntil = Date().addingTimeInterval(Self.followUpDuration)
        guard followUp == nil else { return }
        followUp = Task {
            var delay: TimeInterval = 2
            while !Task.isCancelled, Date() < followsUntil || hasTerminalToName {
                try? await Task.sleep(for: .seconds(delay))
                refresh(quietly: true)
                delay = Self.liveInterval
            }
            followUp = nil
        }
    }

    /// Updates what the chats do from their terminals, without reading any files: after a terminal asks for
    /// attention, or it's seen.
    func updateActivity() {
        applyLocalState()
    }

    private static func liveTerminalState(_ id: UUID) -> AgentChatActivity.TerminalState? {
        guard let session = TerminalSessionManager.shared.getSession(id), session.isRunning else { return nil }
        let monitor = TerminalActivityMonitor.shared
        return AgentChatActivity.TerminalState(
            needsAttention: monitor.needsAttention.contains(id),
            isRunningCommand: monitor.isRunningCommand(id),
            commandNumber: monitor.commandNumber(id)
        )
    }

    /// Whether CodeEdit opened the terminal for the chat that runs in it (Resume, or New Chat Here), rather than you
    /// starting the agent in a terminal of your own. `nil` if no chat runs in the terminal.
    func isTerminalOpenedForChat(_ terminalID: UUID) -> Bool? {
        agentTerminals[terminalID]?.isOpenedForChat
    }

    /// Forgets the agent in a terminal that's being closed.
    func forgetTerminal(_ terminalID: UUID) {
        agentTerminals[terminalID] = nil
        applyLocalState()
    }

    /// Forgets terminals that closed or whose agent quit, and matches new chats with their files.
    private func updateAgentTerminals(now: Date) {
        agentTerminals = agentTerminals.filter { id, terminal in
            guard let state = terminalState(id), state.isRunningCommand != false else { return false }
            // Another command started after the agent's, so the agent quit.
            if let agentCommand = terminal.commandNumber, let latest = state.commandNumber, latest != agentCommand {
                return false
            }
            return terminal.chatKey != nil || now.timeIntervalSince(terminal.since) < Self.newChatTimeout
        }
        var claimed = Set(agentTerminals.values.compactMap(\.chatKey))
        for (id, terminal) in agentTerminals.sorted(by: { $0.value.since < $1.value.since })
        where terminal.chatKey == nil {
            if let match = chat(startedIn: terminal, except: claimed) {
                agentTerminals[id]?.chatKey = match.aliasKey
                claimed.insert(match.aliasKey)
            }
        }
    }

    /// The chat an agent started in a terminal: a new one that started after the command, or one chosen in the tool
    /// that was written to after it. Chats in the terminal's folder come before ones in folders inside it (from
    /// `cd app && claude`).
    private func chat(startedIn terminal: AgentTerminal, except claimed: Set<String>) -> AgentChat? {
        guard let folder = terminal.folder.map(Self.comparablePath) else { return nil }
        let since = terminal.since.addingTimeInterval(-10)
        let candidates = scannedChats.filter { chat in
            guard chat.tool == terminal.tool, chat.kind == .chat, !claimed.contains(chat.aliasKey),
                  let chatFolder = chat.folder.map(Self.comparablePath),
                  chatFolder == folder || chatFolder.hasPrefix(folder + "/") else {
                return false
            }
            return terminal.isNewChat ? (chat.started ?? chat.lastActive) >= since : chat.lastActive >= since
        }
        func isExact(_ chat: AgentChat) -> Bool {
            chat.folder.map(Self.comparablePath) == folder
        }
        let preferred = candidates.contains(where: isExact) ? candidates.filter(isExact) : candidates
        return terminal.isNewChat
            ? preferred.min { ($0.started ?? $0.lastActive) < ($1.started ?? $1.lastActive) }
            : preferred.max { $0.lastActive < $1.lastActive }
    }

    private static func comparablePath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Gives each terminal that runs a chat the chat's name, again whenever the chat's name changes.
    private func nameTerminalsAfterTheirChats() {
        for (id, terminal) in agentTerminals {
            guard let key = terminal.chatKey, let chat = chats.first(where: { $0.aliasKey == key }),
                  terminal.appliedName != chat.displayName else {
                continue
            }
            if nameTerminal(id, chat.displayName) {
                agentTerminals[id]?.appliedName = chat.displayName
            }
        }
    }
}
