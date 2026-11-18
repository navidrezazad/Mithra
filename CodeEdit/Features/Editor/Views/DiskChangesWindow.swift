//
//  DiskChangesWindow.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import AppKit
import SwiftUI

/// A line-by-line comparison of two versions of a text, with a few unchanged lines around each change.
struct TextDiff {
    enum Kind {
        case unchanged, added, removed
        /// Unchanged lines left out between changes.
        case skipped(Int)
    }

    struct Line: Identifiable {
        let id: Int
        let kind: Kind
        let text: String
        let oldNumber: Int?
        let newNumber: Int?
    }

    /// Texts with more lines than this aren't compared.
    static let maximumLineCount = 50_000

    let lines: [Line]
    let addedCount: Int
    let removedCount: Int

    /// `nil` if either text is too long to compare.
    init?(old: String, new: String, context: Int = 3) {
        let oldLines = old.components(separatedBy: "\n")
        let newLines = new.components(separatedBy: "\n")
        guard oldLines.count <= Self.maximumLineCount, newLines.count <= Self.maximumLineCount else { return nil }

        let changes = Self.changedOffsets(old: oldLines, new: newLines)
        let all = Self.alignedLines(old: oldLines, new: newLines, removed: changes.removed, inserted: changes.inserted)
        lines = Self.droppingUnchanged(all, context: context)
        addedCount = changes.inserted.count
        removedCount = changes.removed.count
    }

    private static func changedOffsets(old: [String], new: [String]) -> (removed: Set<Int>, inserted: Set<Int>) {
        var removed = Set<Int>()
        var inserted = Set<Int>()
        // The standard library's diff (another module adds a `difference(from:)` too).
        let changes: CollectionDifference<String> = new.difference(from: old)
        for change in changes {
            switch change {
            case let .remove(offset, _, _):
                removed.insert(offset)
            case let .insert(offset, _, _):
                inserted.insert(offset)
            }
        }
        return (removed, inserted)
    }

    /// Every line of both versions in order, with removals before insertions at the same place.
    private static func alignedLines(old: [String], new: [String], removed: Set<Int>, inserted: Set<Int>) -> [Line] {
        var lines: [Line] = []
        var oldIndex = 0
        var newIndex = 0
        while oldIndex < old.count || newIndex < new.count {
            let id = lines.count
            if oldIndex < old.count, removed.contains(oldIndex) || newIndex >= new.count {
                lines.append(Line(id: id, kind: .removed, text: old[oldIndex], oldNumber: oldIndex + 1, newNumber: nil))
                oldIndex += 1
            } else if newIndex < new.count, inserted.contains(newIndex) || oldIndex >= old.count {
                lines.append(Line(id: id, kind: .added, text: new[newIndex], oldNumber: nil, newNumber: newIndex + 1))
                newIndex += 1
            } else {
                lines.append(Line(
                    id: id, kind: .unchanged, text: old[oldIndex], oldNumber: oldIndex + 1, newNumber: newIndex + 1
                ))
                oldIndex += 1
                newIndex += 1
            }
        }
        return lines
    }

    /// Keeps `context` unchanged lines on each side of every change, and stands in for the rest.
    private static func droppingUnchanged(_ all: [Line], context: Int) -> [Line] {
        var keep = Set<Int>()
        for (index, line) in all.enumerated() {
            if case .unchanged = line.kind { continue }
            keep.formUnion(max(0, index - context)...min(all.count - 1, index + context))
        }

        var lines: [Line] = []
        var skipped = 0
        func addSkipped() {
            if skipped > 0 {
                lines.append(Line(id: lines.count, kind: .skipped(skipped), text: "", oldNumber: nil, newNumber: nil))
                skipped = 0
            }
        }
        for (index, line) in all.enumerated() {
            guard keep.contains(index) else {
                skipped += 1
                continue
            }
            addSkipped()
            lines.append(Line(
                id: lines.count, kind: line.kind, text: line.text, oldNumber: line.oldNumber, newNumber: line.newNumber
            ))
        }
        if !lines.isEmpty {
            addSkipped()
        }
        return lines
    }
}

/// Shows what changed in a file: in an open file when another app (a coding agent, for example) rewrote it, or in
/// any file since the last commit.
enum DiskChangesWindow {
    private static var windows: [String: NSWindow] = [:]

    @MainActor
    static func show(for document: CodeFileDocument) {
        guard let previous = document.contentBeforeExternalChange,
              let current = document.content?.string,
              let fileURL = document.fileURL else {
            NSSound.beep()
            return
        }
        let changed = document.externalChangeDate.map { "changed \($0.formatted(date: .omitted, time: .shortened))" }
        let key = "document-\(ObjectIdentifier(document).hashValue)"
        present(key: key, title: "Changes to \(fileURL.lastPathComponent)") { window in
            DiskChangesView(
                fileName: fileURL.lastPathComponent,
                previous: previous,
                current: current,
                note: changed,
                restore: DiskChangesView.Restore(
                    title: "Restore Previous Version",
                    help: "Write the version from before the change back to \(fileURL.lastPathComponent).",
                    action: { restore(previous, in: document, window: window) }
                ),
                close: { window.close() }
            )
        }
    }

    /// Shows what changed in the file since the last commit, as Git has it.
    @MainActor
    static func showChangesSinceCommit(of url: URL) {
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<(String, String), Error> in
                switch CommittedFileVersion.text(of: url) {
                case let .failure(error):
                    return .failure(error)
                case let .success(committed):
                    // A file the agent deleted shows all its lines as removed.
                    guard FileManager.default.fileExists(atPath: url.path) else { return .success((committed, "")) }
                    guard let current = try? String(contentsOf: url, encoding: .utf8) else {
                        return .failure(Failure.notText)
                    }
                    return .success((committed, current))
                }
            }.value
            switch result {
            case let .success((committed, current)):
                present(key: "commit-\(url.path)", title: "Changes to \(url.lastPathComponent)") { window in
                    DiskChangesView(
                        fileName: url.lastPathComponent,
                        previous: committed,
                        current: current,
                        note: "since the last commit",
                        restore: nil,
                        close: { window.close() }
                    )
                }
            case let .failure(error):
                let alert = NSAlert()
                alert.messageText = "Can't Show Changes to \(url.lastPathComponent)"
                alert.informativeText = describe(error, fileName: url.lastPathComponent)
                alert.runModal()
            }
        }
    }

    private enum Failure: Error {
        case notText
    }

    private static func describe(_ error: Error, fileName: String) -> String {
        switch error {
        case CommittedFileVersion.Failure.notInRepository:
            return "\(fileName) isn't in a Git repository, so there's no committed version to compare it with."
        case CommittedFileVersion.Failure.repositoryNotDownloaded:
            return "The repository's files are in iCloud and aren't downloaded, so Git can't read them quickly."
        case CommittedFileVersion.Failure.notCommitted:
            return "\(fileName) isn't in the last commit: it's new, or Git doesn't track it."
        case CommittedFileVersion.Failure.timedOut:
            return "Git took too long to read the last commit."
        case Failure.notText:
            return "\(fileName) isn't a text file."
        default:
            return "Git couldn't read the committed version."
        }
    }

    @MainActor
    private static func present<Content: View>(
        key: String,
        title: String,
        content: (NSWindow) -> Content
    ) {
        windows[key]?.close()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content(window))
        windows[key] = window
        var observer: NSObjectProtocol?
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                windows[key] = nil
                if let observer {
                    NotificationCenter.default.removeObserver(observer)
                }
            }
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    /// Writes the previous version back to the file. The open document then reloads it like any change on disk,
    /// so "Show Changes" afterwards shows (and can restore) the version that was replaced.
    @MainActor
    private static func restore(_ text: String, in document: CodeFileDocument, window: NSWindow) {
        guard !document.isDocumentEdited else {
            let alert = NSAlert()
            alert.messageText = "This file has unsaved changes"
            alert.informativeText = "Save or revert them before restoring the previous version."
            alert.beginSheetModal(for: window)
            return
        }
        guard let fileURL = document.fileURL else { return }
        do {
            try text.write(to: fileURL, atomically: true, encoding: .utf8)
            window.close()
        } catch {
            NSAlert(error: error).beginSheetModal(for: window)
        }
    }
}

private struct DiskChangesView: View {
    struct Restore {
        let title: String
        let help: String
        let action: () -> Void
    }

    let fileName: String
    let previous: String
    let current: String
    /// When or since what the file changed, after the counts.
    let note: String?
    let restore: Restore?
    let close: () -> Void

    @State private var diff: TextDiff?
    @State private var isComparing = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                summary
                Spacer()
                if let restore {
                    Button(restore.title, action: restore.action)
                        .help(restore.help)
                }
                Button("Close", action: close)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(10)
            Divider()
            content
        }
        .frame(minWidth: 480, minHeight: 280)
        .task {
            let previous = previous
            let current = current
            diff = await Task.detached(priority: .userInitiated) {
                TextDiff(old: previous, new: current)
            }.value
            isComparing = false
        }
    }

    @ViewBuilder private var summary: some View {
        if let diff {
            Text("\(diff.addedCount) lines added, \(diff.removedCount) removed")
                + Text(note.map { " · \($0)" } ?? "")
                .foregroundColor(.secondary)
        } else {
            Text(isComparing ? "Comparing…" : "")
        }
    }

    @ViewBuilder private var content: some View {
        if isComparing {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let diff, !diff.lines.isEmpty {
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(diff.lines) { line in
                        DiffLineView(line: line)
                    }
                }
                .padding(.vertical, 4)
            }
            .font(.system(size: 12, design: .monospaced))
        } else {
            CEContentUnavailableView(
                diff == nil ? "Too Large to Compare" : "No Changes",
                description: diff == nil ? "One of the versions has more than 50,000 lines." : nil,
                systemImage: "doc.text.magnifyingglass"
            )
        }
    }
}

private struct DiffLineView: View {
    let line: TextDiff.Line

    var body: some View {
        switch line.kind {
        case .skipped(let count):
            Text("⋯ \(count) unchanged line\(count == 1 ? "" : "s")")
                .foregroundStyle(.secondary)
                .padding(.vertical, 3)
                .padding(.leading, 98)
        case .unchanged, .added, .removed:
            HStack(spacing: 0) {
                number(line.oldNumber)
                number(line.newNumber)
                Text(marker)
                    .frame(width: 18)
                Text(line.text.isEmpty ? " " : line.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 1)
            .background(background)
        }
    }

    private var marker: String {
        switch line.kind {
        case .added: return "+"
        case .removed: return "−"
        default: return " "
        }
    }

    private var background: Color {
        switch line.kind {
        case .added: return Color.green.opacity(0.16)
        case .removed: return Color.red.opacity(0.16)
        default: return .clear
        }
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .foregroundStyle(.tertiary)
            .frame(width: 44, alignment: .trailing)
            .padding(.trailing, 6)
    }
}
