//
//  CELocalShellTerminalView.swift
//  CodeEdit
//
//  Created by Khan Winter on 8/7/24.
//

import AppKit
import SwiftTerm
import Foundation

/// # Dev Note (please read)
///
/// This entire file is a nearly 1:1 copy of SwiftTerm's `LocalProcessTerminalView`. The exception being the use of
/// `CETerminalView` over `TerminalView`. This change was made to fix the terminal clearing when the view was given a
/// frame of `0`. This enables terminals to keep running in the background, and allows them to be removed and added
/// back into the hierarchy for use in the utility area.
///
/// # 07/15/25
/// This has now been updated so that it differs from `LocalProcessTerminalView` in enough important ways that it
/// should not be removed in the future even if SwiftTerm has a change in behavior.

protocol CELocalShellTerminalViewDelegate: AnyObject {
    /// This method is invoked to notify that the terminal has been resized to the specified number of columns and rows
    /// the user interface code might try to adjust the containing scroll view, or if it is a top level window, the
    /// window itself
    /// - Parameter source: the sending instance
    /// - Parameter newCols: the new number of columns that should be shown
    /// - Parameter newRow: the new number of rows that should be shown
    func sizeChanged(source: CETerminalView, newCols: Int, newRows: Int)

    /// This method is invoked when the title of the terminal window should be updated to the provided title
    /// - Parameter source: the sending instance
    /// - Parameter title: the desired title
    func setTerminalTitle(source: CETerminalView, title: String)

    /// Invoked when the OSC command 7 for "current directory has changed" command is sent
    /// - Parameter source: the sending instance
    /// - Parameter directory: the new working directory
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?)

    /// This method will be invoked when the child process started by `startProcess` has terminated.
    /// - Parameter source: the local process that terminated
    /// - Parameter exitCode: the exit code returned by the process, or nil if this was an error caused during
    ///                       the IO reading/writing
    func processTerminated(source: TerminalView, exitCode: Int32?)
}

// MARK: - CELocalShellTerminalView

class CELocalShellTerminalView: CETerminalView, TerminalViewDelegate, LocalProcessDelegate {
    var process: LocalProcess!
    private var lastReportedTerminalColumns: Int?
    private var lastReportedTerminalRows: Int?

    override public init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    /// The `processDelegate` is used to deliver messages and information relevant to the execution of the terminal.
    public weak var processDelegate: CELocalShellTerminalViewDelegate?

    weak var sessionDelegate: CELocalShellTerminalViewSessionDelegate?

    /// Receives commands finishing, bells and notification requests (see ``TerminalActivityMonitor``).
    var activityHandler: ((TerminalActivityMonitor.Activity) -> Void)?
    /// Opens a file mentioned in the output, at a one-based line, when it's ⌘-clicked.
    var openFileHandler: ((URL, Int?) -> Void)?
    /// The output of the last command, for "Copy Last Output".
    var outputCapture = TerminalOutputCapture()
    /// The folder the shell started in, and the one it last reported (OSC 7), for resolving relative paths.
    var startDirectory: URL?
    var reportedDirectory: URL?
    /// Set when a command starts: shell integration then names the terminal after the command line.
    var expectsCommandLine = false
    private var windowObservers: [NSObjectProtocol] = []
    private var fileClickMonitor: Any?

    deinit {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        if let fileClickMonitor {
            NSEvent.removeMonitor(fileClickMonitor)
        }
    }

    func setup() {
        // Every open terminal keeps its scrollback in memory, so the amount is a setting (default 5,000 lines).
        let scrollback = max(Settings[\.terminal].scrollbackLines, 100)
        terminal = Terminal(delegate: self, options: TerminalOptions(scrollback: scrollback))
        terminalDelegate = self
        registerActivityHandlers()
        registerForDraggedTypes([.fileURL])
        process = LocalProcess(delegate: self)
    }

    /// A terminal that comes on screen, or whose window becomes key, has been seen, so its badge can go.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        if let fileClickMonitor {
            NSEvent.removeMonitor(fileClickMonitor)
            self.fileClickMonitor = nil
        }
        guard let window else { return }
        // SwiftTerm's mouse handling can't be overridden, so ⌘-clicks on file paths are caught here.
        fileClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let self, event.window === self.window, self.openFileReference(at: event) else {
                return event
            }
            return nil
        }
        windowObservers = [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in
                self?.reportShownIfVisible()
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.reportShownIfVisible()
        }
    }

    public func bell(source: TerminalView) {
        NSSound.beep()
        reportActivity(.bell)
    }

    // MARK: - Dropping files, pasting and the context menu (see CELocalShellTerminalView+Interaction.swift)

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.droppedFileURLs(sender).isEmpty ? [] : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.droppedFileURLs(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.droppedFileURLs(sender)
        guard !urls.isEmpty else { return false }
        insertPaths(of: urls)
        window?.makeFirstResponder(self)
        return true
    }

    /// ⌘V. Files paste as their paths, and an image as the path of a PNG file (see CELocalShellTerminalView+Paste).
    override func paste(_ sender: Any) {
        paste(from: .general)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        // Programs that use the mouse get the right-click instead.
        if isMouseReportingActive {
            return super.menu(for: event)
        }
        return makeContextMenu()
    }

    /// Launches a child process inside a pseudo-terminal.
    /// - Parameters:
    ///     - workspaceURL: The URL of the workspace to start at.
    ///     - shell: The shell to use, leave as `nil` to
    public func startProcess(
        workspaceURL url: URL?,
        shell: Shell? = nil,
        environment: [String] = [],
        interactive: Bool = true
    ) {
        lastReportedTerminalColumns = nil
        lastReportedTerminalRows = nil
        startDirectory = url
        reportedDirectory = nil
        let terminalSettings = Settings.shared.preferences.terminal

        var terminalEnvironment: [String] = Terminal.getEnvironmentVariables()
        terminalEnvironment.append("TERM_PROGRAM=CodeEditApp_Terminal")

        guard let (shell, shellPath) = getShell(shell, userSetting: terminalSettings.shell) else {
            return
        }

        processDelegate?.setTerminalTitle(source: self, title: shell.rawValue)

        do {
            let shellArgs: [String]
            if terminalSettings.useShellIntegration {
                shellArgs = try ShellIntegration.setUpIntegration(
                    for: shell,
                    environment: &terminalEnvironment,
                    useLogin: terminalSettings.useLoginShell,
                    interactive: interactive
                )
            } else {
                shellArgs = []
            }

            terminalEnvironment.append(contentsOf: environment)

            process.startProcess(
                executable: shellPath,
                args: shellArgs,
                environment: terminalEnvironment,
                execName: shell.rawValue,
                currentDirectory: url?.absolutePath
            )
        } catch {
            terminal.feed(text: "Failed to start a terminal session: \(error.localizedDescription)")
        }
    }

    /// Returns a string of a shell path to use
    func getShell(_ shellType: Shell?, userSetting: SettingsData.TerminalShell) -> (Shell, String)? {
        if let shellType {
            return (shellType, shellType.defaultPath)
        }
        switch userSetting {
        case .system:
            let defaultShell = Shell.autoDetectDefaultShell()
            guard let type = Shell(rawValue: NSString(string: defaultShell).lastPathComponent) else { return nil }
            return (type, defaultShell)
        case .bash:
            return (.bash, "/bin/bash")
        case .zsh:
            return (.zsh, "/bin/zsh")
        }
    }

    // MARK: - TerminalViewDelegate

    /// This method is invoked to notify the client of the new columsn and rows that have been set by the UI
    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard process.running, newCols > 0, newRows > 0 else {
            return
        }

        if lastReportedTerminalColumns == newCols, lastReportedTerminalRows == newRows {
            return
        }

        // Resize the pseudo-terminal on the same turn that SwiftTerm reflows its own buffer.
        // `processSizeChange` (in SwiftTerm) already called `terminal.resize(...)` synchronously
        // before this delegate fires, so the child process must learn the new size immediately.
        // Deferring the SIGWINCH leaves the emulator's buffer and the child disagreeing about the
        // row count; a bottom-anchored TUI (e.g. Claude Code) then paints its footer against the
        // stale size and it lands outside the visible viewport until a full repaint.
        applyTerminalResize(columns: newCols, rows: newRows)
    }

    override func terminalSizeDidChange(columns: Int, rows: Int, frame: CGRect) {
        applyTerminalResize(columns: columns, rows: rows, pixelSize: frame.size)
    }

    func resizeFromRemote(columns: Int, rows: Int) {
        guard process.running, columns > 0, rows > 0 else {
            return
        }

        let terminal = getTerminal()
        guard terminal.cols != columns || terminal.rows != rows else {
            return
        }

        terminal.resize(cols: columns, rows: rows)
        applyTerminalResize(columns: terminal.cols, rows: terminal.rows)
    }

    private func applyTerminalResize(columns: Int, rows: Int, pixelSize: CGSize? = nil) {
        guard process.running, columns > 0, rows > 0 else {
            return
        }
        guard lastReportedTerminalColumns != columns || lastReportedTerminalRows != rows else {
            return
        }

        lastReportedTerminalColumns = columns
        lastReportedTerminalRows = rows

        var size = getWindowSize(columns: columns, rows: rows, pixelSize: pixelSize)
        _ = PseudoTerminalHelpers.setWinSize(masterPtyDescriptor: process.childfd, windowSize: &size)

        processDelegate?.sizeChanged(source: self, newCols: columns, newRows: rows)
    }

    public func clipboardCopy(source: TerminalView, content: Data) {
        if let str = String(bytes: content, encoding: .utf8) {
            let pasteBoard = NSPasteboard.general
            pasteBoard.clearContents()
            pasteBoard.writeObjects([str as NSString])
        }
    }

    public func rangeChanged(source: TerminalView, startY: Int, endY: Int) { }

    /// Invoke this method to notify the processDelegate of the new title for the terminal window
    public func setTerminalTitle(source: TerminalView, title: String) {
        // Right after a command starts, the title is the command line (see the shell integration scripts).
        if expectsCommandLine {
            expectsCommandLine = false
            reportActivity(.commandLine(title, folder: reportedDirectory ?? startDirectory))
        }
        processDelegate?.setTerminalTitle(source: self, title: title)
    }

    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        if let directory {
            reportedDirectory = URL(string: directory).flatMap { $0.isFileURL ? $0 : nil }
                ?? URL(fileURLWithPath: directory, isDirectory: true)
        }
        processDelegate?.hostCurrentDirectoryUpdate(source: source, directory: directory)
    }

    /// Passes data from the terminal to the shell.
    /// Eg, the user types characters, this forwards the data to the shell.
    public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        noteInteractiveInput(data)
        process.send(data: data)
        sessionDelegate?.terminalView(self, didSendInput: data)
    }

    public func scrolled(source: TerminalView, position: Double) {
        updateScrollbackReadingState(position: position)
    }

    // MARK: - LocalProcessDelegate

    /// Implements the LocalProcessDelegate method.
    public func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        processDelegate?.processTerminated(source: self, exitCode: exitCode)
    }

    /// Implements the LocalProcessDelegate.dataReceived method
    ///
    /// Passes data from the shell to the terminal.
    public func dataReceived(slice: ArraySlice<UInt8>) {
        outputCapture.consume(slice)
        sessionDelegate?.terminalView(self, didReceiveOutput: slice)
        preserveScrollPositionIfNeeded {
            feed(byteArray: slice)
        }
        guaranteeInteractiveOutputDisplay()
        sessionDelegate?.terminalViewDidRenderOutput(self)
    }

    /// Implements the LocalProcessDelegate.getWindowSize method
    public func getWindowSize() -> winsize {
        getWindowSize(columns: getTerminal().cols, rows: getTerminal().rows)
    }

    private func getWindowSize(columns: Int, rows: Int, pixelSize: CGSize? = nil) -> winsize {
        let size = pixelSize ?? frame.size
        return winsize(
            ws_row: UInt16(rows),
            ws_col: UInt16(columns),
            ws_xpixel: UInt16(size.width),
            ws_ypixel: UInt16(size.height)
        )
    }
}
