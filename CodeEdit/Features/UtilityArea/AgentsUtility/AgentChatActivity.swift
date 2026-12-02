//
//  AgentChatActivity.swift
//  CodeEdit
//
//  Created by Claude on 18/11/2026.
//

import Foundation

/// Whether an agent is working in a chat, or waits for you.
///
/// The end of a chat's file says whether the agent was in the middle of its turn: Claude Code's last message is a
/// prompt, a tool call or a tool's result until the agent ends its turn, and Codex marks the start and end of each
/// turn. Antigravity's index says whether each conversation runs. When the chat runs in a terminal here, the terminal
/// says more: whether it asked for attention (a bell or a notification nobody saw), and whether the agent still runs
/// in it.
enum AgentChatActivity {
    /// The end of the file read for the turn state.
    static let tailLength = 256 * 1024
    /// Turn states are read for chats written to in this time.
    static let turnStateWindow: TimeInterval = 6 * 3_600
    /// A chat whose file wasn't written to for this long isn't shown as working anymore: its agent may have quit, or
    /// may wait for you to allow a tool.
    static let workingTimeout: TimeInterval = 10 * 60
    /// How long a chat that finished its turn is shown as waiting for you, when it doesn't run in a terminal here.
    static let waitingTimeout: TimeInterval = 10 * 60

    /// What a terminal that runs the chat says.
    struct TerminalState: Equatable {
        /// The terminal rang the bell or sent a notification that nobody has seen.
        var needsAttention = false
        /// Whether a command (the agent) runs in the terminal, when shell integration reports commands.
        var isRunningCommand: Bool?
        /// The number of the last command that started in the terminal, when shell integration reports commands.
        var commandNumber: Int?
    }

    static func activity(
        of chat: AgentChat,
        terminal: TerminalState?,
        now: Date = Date()
    ) -> AgentChat.Activity? {
        guard chat.kind != .automatic, !chat.isArchived else { return nil }
        let isRecent = now.timeIntervalSince(chat.lastActive) <= workingTimeout
        if let terminal, terminal.isRunningCommand != false {
            if terminal.needsAttention {
                return .waitingForYou
            }
            switch chat.turnState {
            case .inProgress:
                // A turn that stopped writing while the agent still runs is most likely waiting for an answer.
                if isRecent { return .working }
                return terminal.isRunningCommand == true ? .waitingForYou : nil
            case .finished:
                return .waitingForYou
            case nil:
                return terminal.isRunningCommand == true ? .waitingForYou : nil
            }
        }
        switch chat.turnState {
        case .inProgress:
            return isRecent ? .working : nil
        case .finished:
            return now.timeIntervalSince(chat.lastActive) <= waitingTimeout ? .waitingForYou : nil
        case nil:
            return nil
        }
    }

    // MARK: - Turn state

    /// Whether the agent was in the middle of its turn, from the last messages or turn marks in the file.
    /// Antigravity's comes from its index instead (see ``agyTurnState(status:)``).
    static func turnState(of url: URL, tool: AgentChat.Tool) -> AgentChat.TurnState? {
        guard tool != .agy else { return nil }
        let lines = JSONLines.tail(of: url, length: tailLength).lines
        let codexMarks = [Data("\"task_".utf8), Data("turn_aborted".utf8)]
        for line in lines.reversed() {
            // Codex writes many other lines in a turn, so only the lines with its marks are read.
            if tool == .codex, !codexMarks.contains(where: { line.range(of: $0) != nil }) {
                continue
            }
            guard let object = JSONLines.object(line) else { continue }
            if let state = tool == .claude ? claudeTurnState(object) : codexTurnState(object) {
                return state
            }
        }
        return nil
    }

    /// What a line of a Claude Code transcript says about the turn, or `nil` for lines that aren't messages.
    static func claudeTurnState(_ object: [String: Any]) -> AgentChat.TurnState? {
        guard let type = object["type"] as? String, type == "user" || type == "assistant",
              object["isSidechain"] as? Bool != true,
              let message = object["message"] as? [String: Any] else {
            return nil
        }
        if type == "assistant" {
            return object["isApiErrorMessage"] as? Bool == true ? .finished : assistantTurnState(message)
        }
        if object["isMeta"] as? Bool == true {
            return nil
        }
        if object["isCompactSummary"] as? Bool == true {
            return .finished
        }
        let items = message["content"] as? [[String: Any]] ?? []
        if items.contains(where: { $0["type"] as? String == "tool_result" }) {
            return .inProgress
        }
        let text = (message["content"] as? String)
            ?? items.first { $0["type"] as? String == "text" }?["text"] as? String
            ?? ""
        // Stopping the agent, and commands such as /model that don't start a turn.
        if text.hasPrefix("[Request interrupted") || text.contains("<local-command-stdout>")
            || text.hasPrefix("<command-name>") || text.hasPrefix("<local-command") {
            return .finished
        }
        return .inProgress
    }

    private static func assistantTurnState(_ message: [String: Any]) -> AgentChat.TurnState {
        switch message["stop_reason"] as? String {
        case "end_turn", "stop_sequence", "max_tokens", "refusal": return .finished
        // A tool call, or a message still being written.
        default: return .inProgress
        }
    }

    /// What Antigravity's index says about a conversation: whether it runs, or is idle.
    static func agyTurnState(status: String) -> AgentChat.TurnState? {
        switch status {
        case "CASCADE_RUN_STATUS_RUNNING", "CASCADE_RUN_STATUS_BUSY", "CASCADE_RUN_STATUS_CANCELING": return .inProgress
        case "CASCADE_RUN_STATUS_IDLE": return .finished
        default: return nil
        }
    }

    /// What a line of a Codex session says about the turn, or `nil` for lines that aren't turn marks.
    static func codexTurnState(_ object: [String: Any]) -> AgentChat.TurnState? {
        guard object["type"] as? String == "event_msg", let payload = object["payload"] as? [String: Any] else {
            return nil
        }
        switch payload["type"] as? String {
        case "task_started": return .inProgress
        case "task_complete", "turn_aborted": return .finished
        default: return nil
        }
    }
}
