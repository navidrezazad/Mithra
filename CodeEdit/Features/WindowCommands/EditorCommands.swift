//
//  EditorCommands.swift
//  CodeEdit
//
//  Created by Bogdan Belogurov on 21/05/2025.
//

import SwiftUI
import CodeEditKit

struct EditorCommands: Commands {

    @UpdatingWindowController var windowController: CodeEditWindowController?
    private var editor: Editor? {
        windowController?.workspace?.editorManager?.activeEditor
    }

    private var selectedMarkdownTab: Editor.Tab? {
        guard let tab = editor?.selectedTab, tab.file.url.isMarkdownDocument else {
            return nil
        }

        return tab
    }

    /// The selected tab, when its file has a rendered preview (Markdown or HTML).
    private var selectedPreviewableTab: Editor.Tab? {
        guard let tab = editor?.selectedTab, tab.file.url.hasRenderedPreview else {
            return nil
        }

        return tab
    }

    var body: some Commands {
        CommandMenu("Editor") {
            Menu("Structure") {
                Button("Move line up") {
                    editor?.selectedTab?.rangeTranslator.moveLinesUp()
                }
                .keyboardShortcut("[", modifiers: [.command, .option])

                Button("Move line down") {
                    editor?.selectedTab?.rangeTranslator.moveLinesDown()
                }
                .keyboardShortcut("]", modifiers: [.command, .option])
            }

            Menu("Preview") {
                Button("Show Source") {
                    editor?.setMarkdownPresentation(.source)
                }
                .keyboardShortcut("1", modifiers: [.control, .command])
                .disabled(selectedPreviewableTab == nil || selectedPreviewableTab?.presentation == .source)

                Button("Show Source and Preview Side by Side") {
                    editor?.setMarkdownPresentation(.split)
                }
                .keyboardShortcut("2", modifiers: [.control, .command])
                .disabled(selectedPreviewableTab == nil || selectedPreviewableTab?.presentation == .split)

                Button("Show Preview") {
                    editor?.setMarkdownPresentation(.markdownPreview)
                }
                .keyboardShortcut("3", modifiers: [.control, .command])
                .disabled(selectedPreviewableTab == nil || selectedPreviewableTab?.presentation == .markdownPreview)

                Divider()

                Button("Open Source and Preview Tabs") {
                    editor?.openMarkdownPairForSelectedFile()
                }
                .disabled(selectedPreviewableTab == nil)

                Button("Close Source and Preview Tabs") {
                    editor?.closeMarkdownPairForSelectedFile()
                }
                .disabled(selectedPreviewableTab == nil)

                Divider()

                Button("Open in Browser") {
                    if let url = editor?.selectedTab?.file.url {
                        HTMLPreviewPage.openInBrowser(url)
                    }
                }
                .disabled(editor?.selectedTab?.file.url.isHTMLDocument != true)
            }

            Menu("Markdown") {
                Button("Export Preview as HTML...") {
                    exportSelectedMarkdown()
                }
                .disabled(selectedMarkdownTab == nil)

                Button("Export Preview as PDF...") {
                    exportSelectedMarkdownAsPDF()
                }
                .disabled(selectedMarkdownTab == nil)

                Button("Print Preview...") {
                    printSelectedMarkdown()
                }
                .disabled(selectedMarkdownTab == nil)

                Divider()

                Button("Format Table") {
                    editor?.selectedTab?.markdownEditing.formatTableAtCursor()
                }
                .disabled(selectedMarkdownTab == nil || selectedMarkdownTab?.presentation == .markdownPreview)
            }

            Divider()

            Button("Send Selection to Terminal") {
                if let tab = editor?.selectedTab, let workspace = windowController?.workspace {
                    AgentTerminalActions.sendSelection(of: tab, in: workspace)
                }
            }
            .keyboardShortcut(.return, modifiers: [.option, .command])
            .disabled(editor?.selectedTab == nil)
            .help("Paste the selected code, with its file and lines, into the terminal for the agent in it.")

            Button("Show Changes Made on Disk…") {
                if let document = editor?.selectedTab?.file.fileDocument {
                    DiskChangesWindow.show(for: document)
                }
            }
            .disabled(editor?.selectedTab?.file.fileDocument?.contentBeforeExternalChange == nil)
        }
    }

    private var selectedMarkdownText: String? {
        guard let tab = selectedMarkdownTab else {
            return nil
        }

        return tab.file.fileDocument?.content?.string
            ?? (try? String(contentsOf: tab.file.url, encoding: .utf8))
            ?? ""
    }

    private func exportSelectedMarkdown() {
        guard let tab = selectedMarkdownTab, let markdown = selectedMarkdownText else {
            return
        }

        MarkdownPreviewExporter.exportHTML(markdown: markdown, sourceURL: tab.file.url)
    }

    private func exportSelectedMarkdownAsPDF() {
        guard let tab = selectedMarkdownTab, let markdown = selectedMarkdownText else {
            return
        }

        MarkdownPreviewExporter.exportPDF(markdown: markdown, sourceURL: tab.file.url, window: windowController?.window)
    }

    private func printSelectedMarkdown() {
        guard let tab = selectedMarkdownTab, let markdown = selectedMarkdownText else {
            return
        }

        MarkdownPreviewExporter.print(markdown: markdown, sourceURL: tab.file.url, window: windowController?.window)
    }
}
