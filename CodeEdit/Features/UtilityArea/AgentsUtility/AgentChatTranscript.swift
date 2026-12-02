//
//  AgentChatTranscript.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

struct AgentChatMessage: Identifiable, Sendable {
    enum Role: Sendable {
        case user, assistant
    }

    let id: Int
    let role: Role
    let text: String
    let date: Date?
}

/// Reads the messages of a chat: what you wrote and what the agent answered, without tool calls, tool output, or
/// the context the tools add on their own.
enum AgentChatTranscript {
    /// The end of the file read for the latest messages.
    static let recentLength = 512 * 1024
    /// The end of the file read for "Open Transcript", and the most text the transcript holds.
    static let transcriptLength = 24 * 1024 * 1024
    static let maximumTranscriptText = 3 * 1024 * 1024
    /// The latest steps of an Antigravity conversation read for its latest messages.
    static let recentAgySteps = 200

    // MARK: - Messages

    /// A message from a line of a Claude Code transcript.
    static func message(fromClaude object: [String: Any]) -> (role: AgentChatMessage.Role, text: String)? {
        guard let type = object["type"] as? String, type == "user" || type == "assistant",
              object["isSidechain"] as? Bool != true,
              object["isMeta"] as? Bool != true,
              let message = object["message"] as? [String: Any] else {
            return nil
        }
        let text: String
        if let content = message["content"] as? String {
            text = content
        } else if let items = message["content"] as? [[String: Any]] {
            // Only text: tool calls and their results are left out.
            text = items.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n\n")
        } else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, type == "assistant" || !isAddedByTool(trimmed) else { return nil }
        return (type == "user" ? .user : .assistant, trimmed)
    }

    /// A message from a line of a Codex session.
    static func message(fromCodex object: [String: Any]) -> (role: AgentChatMessage.Role, text: String)? {
        guard object["type"] as? String == "response_item",
              let payload = object["payload"] as? [String: Any],
              payload["type"] as? String == "message",
              let role = payload["role"] as? String, role == "user" || role == "assistant",
              let items = payload["content"] as? [[String: Any]] else {
            return nil
        }
        let texts = items.compactMap { item -> String? in
            guard let type = item["type"] as? String, type == "input_text" || type == "output_text",
                  let text = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty, role == "assistant" || !isAddedByTool(text) else {
                return nil
            }
            return text
        }
        guard !texts.isEmpty else { return nil }
        return (role == "user" ? .user : .assistant, texts.joined(separator: "\n\n"))
    }

    /// The slash command a user line ran, like `/init`, for a chat that has no other prompt.
    static func commandName(fromClaude object: [String: Any]) -> String? {
        guard object["type"] as? String == "user",
              let content = (object["message"] as? [String: Any])?["content"] as? String,
              let start = content.range(of: "<command-name>"),
              let end = content.range(of: "</command-name>", range: start.upperBound..<content.endIndex) else {
            return nil
        }
        let name = content[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// Older Codex sessions record messages as events instead.
    private static func eventMessage(fromCodex object: [String: Any]) -> (role: AgentChatMessage.Role, text: String)? {
        guard object["type"] as? String == "event_msg", let payload = object["payload"] as? [String: Any],
              let text = (payload["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }
        switch payload["type"] as? String {
        case "user_message": return isAddedByTool(text) ? nil : (.user, text)
        case "agent_message": return (.assistant, text)
        default: return nil
        }
    }

    /// Text the tools put in the user's turn themselves: command output, reminders, environment and instructions.
    private static func isAddedByTool(_ text: String) -> Bool {
        text.hasPrefix("<") || text.hasPrefix("[Request interrupted") || text.hasPrefix("Caveat: ")
            || text.hasPrefix("# AGENTS.md")
    }

    /// The messages in lines of a Claude Code or Codex file. Antigravity's are read from its database (see
    /// ``AgyConversation/messages(in:lastSteps:)``).
    static func messages(in lines: [Data], tool: AgentChat.Tool) -> [AgentChatMessage] {
        var messages: [AgentChatMessage] = []
        var events: [AgentChatMessage] = []
        for line in lines {
            guard let object = JSONLines.object(line) else { continue }
            let date = AgentChatDates.date(object["timestamp"])
            let found: (role: AgentChatMessage.Role, text: String)?
            switch tool {
            case .claude: found = Self.message(fromClaude: object)
            case .codex: found = Self.message(fromCodex: object)
            case .agy: found = nil
            }
            if let found {
                messages.append(AgentChatMessage(id: messages.count, role: found.role, text: found.text, date: date))
            } else if tool == .codex, let event = eventMessage(fromCodex: object) {
                events.append(AgentChatMessage(id: events.count, role: event.role, text: event.text, date: date))
            }
        }
        return messages.isEmpty ? events : messages
    }

    /// The last messages of a chat, each cut to a few lines.
    static func recentMessages(of chat: AgentChat, count: Int = 6, maximumLength: Int = 600) -> [AgentChatMessage] {
        let messages = chat.tool == .agy
            ? AgyConversation.messages(in: chat.fileURL, lastSteps: recentAgySteps)
            : Self.messages(in: JSONLines.tail(of: chat.fileURL, length: recentLength).lines, tool: chat.tool)
        return messages.suffix(count).map { message in
            let text = message.text.count > maximumLength
                ? String(message.text.prefix(maximumLength)) + "…"
                : message.text
            return AgentChatMessage(id: message.id, role: message.role, text: text, date: message.date)
        }
    }

    /// A short title from a prompt: its first line.
    static func title(from text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let title = line.drop { $0 == "#" || $0 == " " }
        return title.count > 100 ? String(title.prefix(100)) + "…" : String(title)
    }

    // MARK: - Transcript

    /// Writes the chat as a Markdown note in the caches folder and returns its URL. Long chats keep their most
    /// recent part.
    static func writeMarkdown(for chat: AgentChat) throws -> URL {
        let all: [AgentChatMessage]
        let isWholeFile: Bool
        if chat.tool == .agy {
            all = AgyConversation.messages(in: chat.fileURL)
            isWholeFile = true
        } else {
            let (lines, isWhole) = JSONLines.tail(of: chat.fileURL, length: transcriptLength)
            all = Self.messages(in: lines, tool: chat.tool)
            isWholeFile = isWhole
        }
        var total = 0
        var first = all.count
        while first > 0, total + all[first - 1].text.utf8.count <= maximumTranscriptText {
            first -= 1
            total += all[first].text.utf8.count
        }
        let isComplete = isWholeFile && first == 0
        let kept = Array(all[first...])

        let folder = try FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        .appending(path: Bundle.main.bundleIdentifier ?? "CodeEdit", directoryHint: .isDirectory)
        .appending(path: "Agent Transcripts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = chat.fileURL.deletingPathExtension().lastPathComponent
        let url = folder.appending(path: "\(chat.tool.rawValue)-\(name).md")
        let text = markdown(for: chat, messages: kept, isComplete: isComplete)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static func markdown(for chat: AgentChat, messages: [AgentChatMessage], isComplete: Bool) -> String {
        var details = [chat.tool.name]
        if let folder = chat.folder {
            details.append("`\((folder.path as NSString).abbreviatingWithTildeInPath)`")
        }
        if let branch = chat.gitBranch {
            details.append("branch `\(branch)`")
        }
        if let started = chat.started {
            details.append("started \(started.formatted(date: .abbreviated, time: .shortened))")
        }

        var text = "# \(chat.displayName)\n\n\(details.joined(separator: " · "))\n\n"
        if !isComplete {
            text += "> Only the most recent part of this chat is shown.\n\n"
        }
        for message in messages {
            let speaker = message.role == .user ? "You" : chat.tool.assistantName
            let time = message.date.map { " · " + $0.formatted(date: .omitted, time: .shortened) } ?? ""
            text += "---\n\n**\(speaker)**\(time)\n\n\(message.text)\n\n"
        }
        return text
    }
}
