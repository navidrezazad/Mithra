//
//  TerminalOutputCapture.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

/// Keeps the output of the last command run in a terminal as plain text, from shell integration's command-start
/// mark (`OSC 133;C`) to its command-end mark (`OSC 133;D`).
///
/// Only the raw output of the running command is held (up to ``maximumBytes``), and only the text of the last
/// command is kept after it finishes.
struct TerminalOutputCapture {
    /// Output beyond this is left out; the start of it is kept.
    static let maximumBytes = 4 * 1024 * 1024

    private(set) var lastOutput: String?
    private(set) var lastOutputWasTruncated = false

    /// The running command's output so far, or `nil` between commands.
    private var captured: [UInt8]?
    private var isTruncated = false
    /// The end of the previous chunk, when it might be the start of a mark split across chunks.
    private var carry: [UInt8] = []

    private static let startMark = Array("\u{1B}]133;C".utf8)
    private static let endMark = Array("\u{1B}]133;D".utf8)

    private enum Mark {
        case start, end, partial, none
    }

    /// Takes the next chunk of bytes the shell wrote, before the terminal processes it.
    mutating func consume(_ chunk: ArraySlice<UInt8>) {
        guard captured != nil || !carry.isEmpty || chunk.contains(0x1B) else {
            return
        }
        let data = carry + chunk
        carry.removeAll(keepingCapacity: true)

        var segmentStart = 0
        var index = 0
        while let escape = data[index...].firstIndex(of: 0x1B) {
            switch Self.mark(in: data, at: escape) {
            case .partial:
                append(data[segmentStart..<escape])
                carry = Array(data[escape...])
                return
            case .start:
                captured = []
                isTruncated = false
                index = escape + Self.startMark.count
                segmentStart = index
            case .end:
                append(data[segmentStart..<escape])
                finish()
                index = escape + Self.endMark.count
                segmentStart = index
            case .none:
                index = escape + 1
            }
        }
        append(data[segmentStart...])
    }

    private static func mark(in data: [UInt8], at index: Int) -> Mark {
        let available = data.count - index
        for (mark, kind) in [(startMark, Mark.start), (endMark, Mark.end)] {
            let length = min(available, mark.count)
            guard data[index..<(index + length)].elementsEqual(mark[0..<length]) else { continue }
            return length == mark.count ? kind : .partial
        }
        return .none
    }

    private mutating func append(_ bytes: ArraySlice<UInt8>) {
        guard captured != nil, !bytes.isEmpty else { return }
        let room = Self.maximumBytes - (captured?.count ?? 0)
        if bytes.count > room {
            captured?.append(contentsOf: bytes.prefix(max(0, room)))
            isTruncated = true
        } else {
            captured?.append(contentsOf: bytes)
        }
    }

    private mutating func finish() {
        guard let captured else { return }
        lastOutput = Self.plainText(from: captured)
        lastOutputWasTruncated = isTruncated
        self.captured = nil
    }

    // MARK: - Plain text

    /// The text a terminal shows for output that only writes lines: escape sequences are dropped, and carriage
    /// returns, backspaces and line erasing (used by progress bars) are applied.
    static func plainText(from bytes: [UInt8]) -> String {
        var renderer = LineRenderer()
        let scalars = Array(String(decoding: bytes, as: UTF8.self).unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            switch scalar.value {
            case 0x1B:
                index = renderer.applyEscape(scalars, from: index)
            case 0x0D:
                renderer.cursor = 0
            case 0x0A:
                renderer.commitLine()
            case 0x08:
                renderer.cursor = max(0, renderer.cursor - 1)
            case 0x09:
                renderer.put(" ")
                while !renderer.cursor.isMultiple(of: 8) {
                    renderer.put(" ")
                }
            case 0x00..<0x20, 0x7F:
                break
            default:
                renderer.put(scalar)
            }
        }
        return renderer.finish()
    }

    private struct LineRenderer {
        var lines: [String] = []
        var line: [Unicode.Scalar] = []
        var cursor = 0

        mutating func put(_ scalar: Unicode.Scalar) {
            if cursor < line.count {
                line[cursor] = scalar
            } else {
                line.append(contentsOf: repeatElement(" ", count: cursor - line.count))
                line.append(scalar)
            }
            cursor += 1
        }

        mutating func commitLine() {
            var text = String(String.UnicodeScalarView(line))
            while text.last == " " {
                text.removeLast()
            }
            lines.append(text)
            line.removeAll(keepingCapacity: true)
            cursor = 0
        }

        /// Applies the escape sequence that starts after an ESC at `index`, returning the index after it.
        mutating func applyEscape(_ scalars: [Unicode.Scalar], from index: Int) -> Int {
            guard index < scalars.count else { return index }
            var index = index
            let kind = scalars[index]
            index += 1
            switch kind {
            case "[":
                // CSI: parameters, then a final character from @ to ~.
                var parameters = ""
                while index < scalars.count, !(0x40...0x7E).contains(scalars[index].value) {
                    parameters.unicodeScalars.append(scalars[index])
                    index += 1
                }
                guard index < scalars.count else { return index }
                applyControlSequence(scalars[index], parameters: parameters)
                return index + 1
            case "]":
                // OSC: up to BEL or ESC \.
                while index < scalars.count {
                    let value = scalars[index].value
                    index += 1
                    if value == 0x07 {
                        break
                    }
                    if value == 0x1B, index < scalars.count, scalars[index] == "\\" {
                        return index + 1
                    }
                }
                return index
            case "(", ")", "*", "+":
                return index + 1
            default:
                return index
            }
        }

        private mutating func applyControlSequence(_ final: Unicode.Scalar, parameters: String) {
            let count = max(1, Int(parameters) ?? 1)
            switch final {
            case "K":
                switch Int(parameters) ?? 0 {
                case 0:
                    if cursor < line.count {
                        line.removeSubrange(cursor...)
                    }
                case 1:
                    for column in 0..<min(cursor + 1, line.count) {
                        line[column] = " "
                    }
                default:
                    line.removeAll(keepingCapacity: true)
                }
            case "G":
                cursor = max(0, (Int(parameters) ?? 1) - 1)
            case "C":
                cursor += count
            case "D":
                cursor = max(0, cursor - count)
            default:
                break
            }
        }

        mutating func finish() -> String {
            if !line.isEmpty {
                commitLine()
            }
            while lines.first?.isEmpty == true {
                lines.removeFirst()
            }
            while lines.last?.isEmpty == true {
                lines.removeLast()
            }
            return lines.joined(separator: "\n")
        }
    }
}
