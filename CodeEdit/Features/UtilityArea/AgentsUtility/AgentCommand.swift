//
//  AgentCommand.swift
//  CodeEdit
//
//  Created by Claude on 18/11/2026.
//

import Foundation

/// A command that starts a coding agent's chat, read from the command line a terminal's shell reports when the
/// command starts (shell integration names the terminal after it).
enum AgentCommand: Equatable, Sendable {
    /// A new chat: `claude`, or `codex`, maybe with a first prompt.
    case start(AgentChat.Tool)
    /// A chat by its ID: `claude --resume <id>`, `codex resume <id>`.
    case resume(AgentChat.Tool, sessionID: String)
    /// An earlier chat chosen by the tool or in its picker: `claude --continue`, `claude --resume`, `codex resume`.
    case resumeChosen(AgentChat.Tool)

    var tool: AgentChat.Tool {
        switch self {
        case let .start(tool), let .resume(tool, _), let .resumeChosen(tool): return tool
        }
    }

    /// Claude Code's commands that don't open a chat.
    private static let claudeSubcommands: Set<String> = [
        "mcp", "config", "doctor", "update", "install", "migrate-installer", "setup-token", "plugin", "plugins"
    ]
    /// Codex's commands that don't open a chat in the terminal.
    private static let codexSubcommands: Set<String> = [
        "exec", "e", "login", "logout", "mcp", "mcp-server", "app-server", "apply", "a", "completion", "sandbox",
        "debug", "proto", "cloud", "features", "help", "generate-ts"
    ]

    /// The agent command a command line runs, or `nil` if it doesn't open a chat. The agent can come after other
    /// commands, as in `cd app && claude`.
    static func parse(_ commandLine: String) -> AgentCommand? {
        for command in commandLine.components(separatedBy: CharacterSet(charactersIn: ";|&")) {
            if let agentCommand = parseCommand(command) {
                return agentCommand
            }
        }
        return nil
    }

    private static func parseCommand(_ command: String) -> AgentCommand? {
        var words = command.split(whereSeparator: \.isWhitespace).map(String.init)
        // Variables set for the command: `DEBUG=1 claude`.
        while let first = words.first, first.contains("="), !first.hasPrefix("-") {
            words.removeFirst()
        }
        guard let program = words.first.map({ ($0 as NSString).lastPathComponent }),
              let tool = AgentChat.Tool(rawValue: program) else {
            return nil
        }
        let arguments = Array(words.dropFirst())
        return tool == .claude ? claude(arguments) : codex(arguments)
    }

    private static func claude(_ arguments: [String]) -> AgentCommand? {
        if arguments.contains("-p") || arguments.contains("--print") {
            return nil
        }
        if let first = arguments.first, claudeSubcommands.contains(first) {
            return nil
        }
        for (index, argument) in arguments.enumerated() {
            if argument.hasPrefix("--resume=") {
                return session(String(argument.dropFirst("--resume=".count)), of: .claude)
            }
            if argument == "--resume" || argument == "-r" {
                let next = index + 1 < arguments.count ? arguments[index + 1] : ""
                return session(next, of: .claude)
            }
        }
        if arguments.contains("--continue") || arguments.contains("-c") {
            return .resumeChosen(.claude)
        }
        return .start(.claude)
    }

    private static func codex(_ arguments: [String]) -> AgentCommand? {
        guard let first = arguments.first else { return .start(.codex) }
        if first == "resume" {
            let rest = arguments.dropFirst()
            if let id = rest.first(where: { !$0.hasPrefix("-") }) {
                return session(id, of: .codex)
            }
            return .resumeChosen(.codex)
        }
        return codexSubcommands.contains(first) ? nil : .start(.codex)
    }

    /// A chat by its ID when the argument is one (IDs are UUIDs), and otherwise the one chosen in the tool.
    private static func session(_ argument: String, of tool: AgentChat.Tool) -> AgentCommand {
        let id = argument.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        return UUID(uuidString: id) != nil ? .resume(tool, sessionID: id.lowercased()) : .resumeChosen(tool)
    }
}
