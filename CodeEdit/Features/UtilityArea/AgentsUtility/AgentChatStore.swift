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

    /// A terminal that runs an agent started or resumed from CodeEdit.
    private struct AgentTerminal {
        let tool: AgentChat.Tool
        let folder: URL?
        let since: Date
        /// The chat's ``AgentChat/aliasKey``. A new chat's is found once the agent writes its file.
        var chatKey: String?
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

    // MARK: - Agents in terminals

    /// Notes that a terminal resumes a chat, so the chat shows its terminal and what the agent does.
    func noteResumed(_ chat: AgentChat, in terminalID: UUID) {
        agentTerminals[terminalID] = AgentTerminal(
            tool: chat.tool,
            folder: chat.folder,
            since: Date(),
            chatKey: chat.aliasKey
        )
        applyLocalState()
    }

    /// Notes that a terminal starts a new chat in a folder. It's matched with the chat's file once the agent writes
    /// it.
    func noteStarted(_ tool: AgentChat.Tool, in folder: URL, terminalID: UUID, at date: Date = Date()) {
        agentTerminals[terminalID] = AgentTerminal(tool: tool, folder: folder, since: date)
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
            isRunningCommand: monitor.isRunningCommand(id)
        )
    }

    /// Forgets terminals that closed or whose agent quit, and matches new chats with their files.
    private func updateAgentTerminals(now: Date) {
        agentTerminals = agentTerminals.filter { id, terminal in
            guard let state = terminalState(id), state.isRunningCommand != false else { return false }
            return terminal.chatKey != nil || now.timeIntervalSince(terminal.since) < Self.newChatTimeout
        }
        var claimed = Set(agentTerminals.values.compactMap(\.chatKey))
        for (id, terminal) in agentTerminals.sorted(by: { $0.value.since < $1.value.since })
        where terminal.chatKey == nil {
            guard let folder = terminal.folder.map(Self.comparablePath) else { continue }
            let match = scannedChats
                .filter { chat in
                    chat.tool == terminal.tool && chat.kind == .chat && !claimed.contains(chat.aliasKey)
                        && chat.folder.map(Self.comparablePath) == folder
                        && (chat.started ?? chat.lastActive) >= terminal.since.addingTimeInterval(-10)
                }
                .min { ($0.started ?? $0.lastActive) < ($1.started ?? $1.lastActive) }
            if let match {
                agentTerminals[id]?.chatKey = match.aliasKey
                claimed.insert(match.aliasKey)
            }
        }
    }

    private static func comparablePath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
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
    }
}
