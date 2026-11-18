//
//  MarkdownTableFormatter.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

/// Aligns the columns of Markdown (GitHub) tables, and finds the cells to move between with Tab.
enum MarkdownTableFormatter {
    enum Alignment: Equatable {
        case none, left, center, right
    }

    struct Table: Equatable {
        /// The table's lines in the text, without the newline after the last one.
        let range: NSRange
        /// Indentation of the table's first line, kept for every line.
        let indent: String
        /// Cell text of each row, trimmed. Row 1 is the delimiter row (`| --- |`).
        var rows: [[String]]
        var alignments: [Alignment]

        var columnCount: Int {
            max(alignments.count, rows.map(\.count).max() ?? 0)
        }
    }

    struct Cell: Equatable {
        let row: Int
        let column: Int
    }

    // MARK: - Finding tables

    /// The table that contains `location`, if any: consecutive lines with pipes, whose second line is a delimiter
    /// row.
    static func table(in text: NSString, at location: Int) -> Table? {
        let location = min(max(0, location), text.length)
        let current = text.lineRange(for: NSRange(location: location, length: 0))
        guard isTableLine(text.substring(with: current)) else { return nil }

        var first = current
        while first.location > 0 {
            let previous = text.lineRange(for: NSRange(location: first.location - 1, length: 0))
            guard isTableLine(text.substring(with: previous)) else { break }
            first = previous
        }
        var last = current
        while NSMaxRange(last) < text.length {
            let next = text.lineRange(for: NSRange(location: NSMaxRange(last), length: 0))
            guard isTableLine(text.substring(with: next)) else { break }
            last = next
        }

        var range = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        var body = text.substring(with: range)
        while body.hasSuffix("\n") || body.hasSuffix("\r") {
            body.removeLast()
            range.length -= 1
        }
        let lines = body.components(separatedBy: "\n").map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        }
        guard lines.count >= 2, let alignments = delimiterAlignments(lines[1]) else { return nil }

        let indent = String(lines[0].prefix { $0 == " " || $0 == "\t" })
        return Table(range: range, indent: indent, rows: lines.map(cells), alignments: alignments)
    }

    private static func isTableLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.contains("|")
    }

    /// The cells of a row, split at pipes that aren't escaped, without the outer pipes.
    static func cells(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var isEscaped = false
        for character in line {
            if isEscaped {
                current.append(character)
                isEscaped = false
            } else if character == "\\" {
                current.append(character)
                isEscaped = true
            } else if character == "|" {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        cells.append(current)

        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|"), !cells.isEmpty {
            cells.removeFirst()
        }
        if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|"), !cells.isEmpty {
            cells.removeLast()
        }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The column alignments of a delimiter row like `| :--- | :---: | ---: |`, or `nil` if it isn't one.
    static func delimiterAlignments(_ line: String) -> [Alignment]? {
        let cells = cells(line)
        guard !cells.isEmpty else { return nil }
        var alignments: [Alignment] = []
        for cell in cells {
            let dashes = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): alignments.append(.center)
            case (true, false): alignments.append(.left)
            case (false, true): alignments.append(.right)
            case (false, false): alignments.append(.none)
            }
        }
        return alignments
    }

    // MARK: - Formatting

    /// The table's text with its columns aligned, and the range of each cell's text in it.
    static func format(_ table: Table) -> (text: String, cellRanges: [[NSRange]]) {
        let columns = table.columnCount
        var widths = Array(repeating: 3, count: columns)
        for (index, row) in table.rows.enumerated() where index != 1 {
            for (column, cell) in row.enumerated() {
                widths[column] = max(widths[column], displayWidth(cell))
            }
        }

        var lines: [String] = []
        var cellRanges: [[NSRange]] = []
        var offset = 0
        for (index, row) in table.rows.enumerated() {
            var line = table.indent + "|"
            var ranges: [NSRange] = []
            for column in 0..<columns {
                let alignment = column < table.alignments.count ? table.alignments[column] : .none
                let content = index == 1
                    ? delimiter(width: widths[column], alignment: alignment)
                    : (column < row.count ? row[column] : "")
                let padded = index == 1 ? content : pad(content, to: widths[column], alignment: alignment)
                let leading = index == 1 ? 0 : leadingPadding(content, to: widths[column], alignment: alignment)
                let cellStart = offset + (line as NSString).length + 1 + leading
                ranges.append(NSRange(location: cellStart, length: (content as NSString).length))
                line += " " + padded + " |"
            }
            lines.append(line)
            cellRanges.append(ranges)
            offset += (line as NSString).length + 1
        }
        return (lines.joined(separator: "\n"), cellRanges)
    }

    private static func delimiter(width: Int, alignment: Alignment) -> String {
        switch alignment {
        case .none: return String(repeating: "-", count: width)
        case .left: return ":" + String(repeating: "-", count: width - 1)
        case .right: return String(repeating: "-", count: width - 1) + ":"
        case .center: return ":" + String(repeating: "-", count: width - 2) + ":"
        }
    }

    private static func leadingPadding(_ text: String, to width: Int, alignment: Alignment) -> Int {
        let space = max(0, width - displayWidth(text))
        switch alignment {
        case .right: return space
        case .center: return space / 2
        case .none, .left: return 0
        }
    }

    private static func pad(_ text: String, to width: Int, alignment: Alignment) -> String {
        let space = max(0, width - displayWidth(text))
        let leading = leadingPadding(text, to: width, alignment: alignment)
        return String(repeating: " ", count: leading) + text + String(repeating: " ", count: space - leading)
    }

    /// Columns the text takes in a monospaced font: East Asian wide characters and emoji take two.
    static func displayWidth(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { width, scalar in
            switch scalar.value {
            case 0x0300...0x036F, 0x200B...0x200F, 0xFE00...0xFE0F:
                return width
            case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F,
                 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD:
                return width + 2
            default:
                return width + 1
            }
        }
    }

    // MARK: - Moving between cells

    /// The cell that contains `location` (in the table's original text).
    static func cell(at location: Int, in table: Table, text: NSString) -> Cell {
        let length = max(0, min(location, NSMaxRange(table.range)) - table.range.location)
        let lines = text.substring(with: NSRange(location: table.range.location, length: length))
            .components(separatedBy: "\n")
        let row = lines.count - 1
        let lineBefore = lines.last ?? ""
        var pipes = 0
        var isEscaped = false
        for character in lineBefore {
            if isEscaped {
                isEscaped = false
            } else if character == "\\" {
                isEscaped = true
            } else if character == "|" {
                pipes += 1
            }
        }
        let startsWithPipe = lineBefore.trimmingCharacters(in: .whitespaces).hasPrefix("|")
        let column = max(0, pipes - (startsWithPipe ? 1 : 0))
        return Cell(row: min(row, table.rows.count - 1), column: min(column, table.columnCount - 1))
    }

    /// The cell Tab (or Shift-Tab) moves to, skipping the delimiter row. `nil` going forward from the last cell,
    /// where a new row is added.
    static func neighbor(of cell: Cell, in table: Table, backwards: Bool) -> Cell? {
        let columns = table.columnCount
        if backwards {
            if cell.column > 0 {
                return Cell(row: cell.row, column: cell.column - 1)
            }
            let row = cell.row - 1 == 1 ? 0 : cell.row - 1
            return row >= 0 ? Cell(row: row, column: columns - 1) : Cell(row: 0, column: 0)
        }
        if cell.column + 1 < columns {
            return Cell(row: cell.row == 1 ? 2 : cell.row, column: cell.column + 1)
        }
        let row = cell.row + 1 == 1 ? 2 : cell.row + 1
        return row < table.rows.count ? Cell(row: row, column: 0) : nil
    }
}
