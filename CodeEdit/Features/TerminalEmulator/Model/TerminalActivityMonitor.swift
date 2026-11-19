//
//  TerminalActivityMonitor.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import AppKit
import SwiftUI

/// Alerts about terminals nobody is looking at.
///
/// A terminal alerts when a command that ran for a while finishes (from shell integration's marks), and when a program
/// rings the bell or asks for a notification (OSC 9 or OSC 777, which tools such as coding agents can send when they
/// need input). The alert badges the terminal's tab until the terminal is shown, and posts a notification, which macOS
/// shows while CodeEdit is in the background. Nothing alerts while the terminal is on screen in the active window.
///
/// Used on the main thread only.
final class TerminalActivityMonitor: ObservableObject {
    enum Activity {
        case commandStarted
        /// The command line of the command that started, and the folder it started in.
        case commandLine(String, folder: URL?)
        case commandFinished(exitStatus: Int32?)
        case bell
        case notification(title: String?, body: String)
        /// The terminal was shown, so its badge can go.
        case shown
    }

    static let shared = TerminalActivityMonitor()

    /// Commands that finish sooner than this don't alert.
    static let minimumCommandDuration: TimeInterval = 10
    /// Bells and notification requests from one terminal alert at most this often.
    static let minimumAlertInterval: TimeInterval = 30

    /// Terminals with an alert that hasn't been seen yet.
    @Published private(set) var needsAttention: Set<UUID> = []

    private var commandStarts: [UUID: Date] = [:]
    private var lastAlerts: [UUID: Date] = [:]
    /// Terminals whose shell reported a command starting (shell integration).
    private var terminalsReportingCommands: Set<UUID> = []
    /// How many commands each terminal's shell reported starting, so something a command started can tell whether a
    /// later command has started since.
    private var commandNumbers: [UUID: Int] = [:]

    /// The number of the last command that started in the terminal, or `nil` if its shell doesn't report commands.
    func commandNumber(_ terminalID: UUID) -> Int? {
        commandNumbers[terminalID]
    }

    /// Whether a command runs in the terminal, or `nil` if its shell doesn't report commands.
    func isRunningCommand(_ terminalID: UUID) -> Bool? {
        terminalsReportingCommands.contains(terminalID) ? commandStarts[terminalID] != nil : nil
    }

    /// Records activity in a terminal.
    /// - Parameters:
    ///   - title: The terminal's title, for the notification.
    ///   - isVisible: Whether the terminal is on screen in the active window right now.
    ///   - now: The current time (for tests).
    func record(_ activity: Activity, in terminalID: UUID, title: String, isVisible: Bool, now: Date = Date()) {
        dispatchPrecondition(condition: .onQueue(.main))
        switch activity {
        case .commandStarted:
            commandStarts[terminalID] = now
            terminalsReportingCommands.insert(terminalID)
            commandNumbers[terminalID, default: 0] += 1
        case let .commandLine(line, folder):
            noteCommandLine(line, folder: folder, in: terminalID, now: now)
        case .commandFinished(let exitStatus):
            guard let start = commandStarts.removeValue(forKey: terminalID),
                  now.timeIntervalSince(start) >= Self.minimumCommandDuration else {
                return
            }
            let failed = exitStatus.map { $0 != 0 } ?? false
            let outcome = failed ? "Failed with exit status \(exitStatus ?? 0)" : "Finished"
            let body = "\(outcome) after \(Self.describe(now.timeIntervalSince(start)))."
            alert(terminalID, title: title, body: body, failed: failed, isVisible: isVisible, now: now)
        case .bell:
            guard isPastRateLimit(terminalID, now: now) else { return }
            let body = "Needs your attention."
            alert(terminalID, title: title, body: body, failed: false, isVisible: isVisible, now: now)
        case let .notification(notificationTitle, body):
            guard isPastRateLimit(terminalID, now: now) else { return }
            let alertTitle = notificationTitle ?? title
            alert(terminalID, title: alertTitle, body: body, failed: false, isVisible: isVisible, now: now)
        case .shown:
            if needsAttention.contains(terminalID) {
                needsAttention.remove(terminalID)
            }
        }
    }

    /// A coding agent's chat that starts in the terminal is found, and the terminal is named after it.
    private func noteCommandLine(_ line: String, folder: URL?, in terminalID: UUID, now: Date) {
        guard let command = AgentCommand.parse(line) else { return }
        MainActor.assumeIsolated {
            AgentChatStore.shared.noteCommand(command, in: terminalID, folder: folder, at: now)
        }
    }

    /// Forgets a terminal that was closed.
    func forget(_ terminalID: UUID) {
        commandStarts[terminalID] = nil
        lastAlerts[terminalID] = nil
        terminalsReportingCommands.remove(terminalID)
        commandNumbers[terminalID] = nil
        if needsAttention.contains(terminalID) {
            needsAttention.remove(terminalID)
        }
    }

    private func isPastRateLimit(_ terminalID: UUID, now: Date) -> Bool {
        guard let last = lastAlerts[terminalID] else { return true }
        return now.timeIntervalSince(last) >= Self.minimumAlertInterval
    }

    // swiftlint:disable:next function_parameter_count
    private func alert(_ terminalID: UUID, title: String, body: String, failed: Bool, isVisible: Bool, now: Date) {
        guard !isVisible, Settings[\.terminal].alertsForBackgroundTerminals else { return }
        lastAlerts[terminalID] = now
        needsAttention.insert(terminalID)
        NotificationManager.shared.post(
            iconSymbol: failed ? "xmark.octagon" : "terminal",
            iconColor: failed ? Color(.systemRed) : Color(.systemBlue),
            title: title,
            description: body,
            actionButtonTitle: "Show",
            action: { Self.show(terminalID) }
        )
    }

    /// Brings up the window and the terminal tab that show the terminal.
    static func show(_ terminalID: UUID) {
        for case let workspace as WorkspaceDocument in CodeEditDocumentController.shared.documents {
            guard let utilityArea = workspace.utilityAreaModel,
                  utilityArea.terminals.contains(where: { $0.id == terminalID }) else {
                continue
            }
            utilityArea.selectedTab = .terminal
            utilityArea.selectedTerminals = [terminalID]
            if utilityArea.isCollapsed {
                utilityArea.togglePanel()
            }
            workspace.showWindows()
            NSApp.activate(ignoringOtherApps: true)
            return
        }
    }

    /// "45 s", "2 min 13 s", or "1 hr 5 min".
    static func describe(_ duration: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = duration >= 3600 ? [.hour, .minute] : [.minute, .second]
        return formatter.string(from: duration) ?? "\(Int(duration)) s"
    }
}
