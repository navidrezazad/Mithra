//
//  MarkdownNoteNavigation.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

/// Task boxes (`- [ ]`) that can be ticked in the preview.
enum MarkdownTaskList {
    private static let taskPattern = try? NSRegularExpression(
        pattern: #"^[ \t]*(?:>[ \t]?)*[ \t]*(?:[-*+]|\d+[.)])[ \t]+(\[[ xX]\])"#
    )

    /// The `index`th task box in lines `firstLine..<firstLine + lineCount` (zero-based), and the text that toggles
    /// it: `[ ]` becomes `[x]`, and `[x]` becomes `[ ]`.
    static func toggle(
        in text: NSString,
        firstLine: Int,
        lineCount: Int,
        index: Int
    ) -> (range: NSRange, replacement: String)? {
        guard let taskPattern, firstLine >= 0, lineCount > 0, index >= 0 else { return nil }
        var lineNumber = 0
        var location = 0
        var found = 0
        while location < text.length, lineNumber < firstLine + lineCount {
            let lineRange = text.lineRange(for: NSRange(location: location, length: 0))
            if lineNumber >= firstLine,
               let match = taskPattern.firstMatch(in: text as String, range: lineRange) {
                if found == index {
                    let box = match.range(at: 1)
                    let isChecked = text.substring(with: box) != "[ ]"
                    return (box, isChecked ? "[ ]" : "[x]")
                }
                found += 1
            }
            location = NSMaxRange(lineRange)
            lineNumber += 1
        }
        return nil
    }
}

/// Finds the heading a link's `#fragment` points to, using the same IDs as the preview: GitHub-style slugs, with
/// `-1`, `-2`, … added to repeats.
enum MarkdownHeadingAnchors {
    /// The zero-based line `fragment` names in `text`: a heading's ID, or a line like `L42`.
    static func line(forFragment fragment: String, in text: String) -> Int? {
        let fragment = fragment.removingPercentEncoding ?? fragment
        if fragment.hasPrefix("L"), let number = Int(fragment.dropFirst().prefix { $0.isNumber }), number > 0 {
            return number - 1
        }
        let wanted = fragment.lowercased()
        var counts: [String: Int] = [:]
        for (line, heading) in headings(in: text) {
            let slug = self.slug(heading).isEmpty ? "section" : self.slug(heading)
            let occurrences = counts[slug, default: 0]
            counts[slug] = occurrences + 1
            if (occurrences == 0 ? slug : "\(slug)-\(occurrences)") == wanted {
                return line
            }
        }
        return nil
    }

    /// The preview's `slugify`: lowercase, without punctuation, with each space replaced by a hyphen.
    static func slug(_ heading: String) -> String {
        var slug = ""
        for scalar in heading.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().unicodeScalars {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber:
                slug.unicodeScalars.append(scalar)
            default:
                if scalar.properties.isWhitespace {
                    slug.append("-")
                } else if scalar == "_" || scalar == "-" {
                    slug.unicodeScalars.append(scalar)
                }
            }
        }
        return slug
    }

    /// The headings outside code blocks, with the text the preview shows for them.
    static func headings(in text: String) -> [(line: Int, text: String)] {
        var result: [(line: Int, text: String)] = []
        var fence: Substring?
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (number, line) in lines.enumerated() {
            let trimmed = line.drop { $0 == " " }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = trimmed.prefix(3)
                if fence == nil {
                    fence = marker
                } else if fence == marker {
                    fence = nil
                }
                continue
            }
            guard fence == nil else { continue }

            if let heading = atxHeading(line) {
                result.append((number, heading))
            } else if number + 1 < lines.count, !trimmed.isEmpty, isSetextUnderline(lines[number + 1]) {
                result.append((number, displayText(String(trimmed))))
            }
        }
        return result
    }

    private static func atxHeading(_ line: Substring) -> String? {
        let indent = line.prefix { $0 == " " }
        guard indent.count <= 3 else { return nil }
        let rest = line.dropFirst(indent.count)
        let hashes = rest.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count) else { return nil }
        let afterHashes = rest.dropFirst(hashes.count)
        guard afterHashes.isEmpty || afterHashes.first == " " || afterHashes.first == "\t" else { return nil }
        var title = afterHashes.trimmingCharacters(in: .whitespaces)
        // A closing sequence of #s isn't part of the heading.
        if let closing = title.range(of: #"\s+#+$"#, options: .regularExpression) {
            title.removeSubrange(closing)
        } else if title.allSatisfy({ $0 == "#" }) {
            title = ""
        }
        return displayText(title)
    }

    private static func isSetextUnderline(_ line: Substring) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        return trimmed.allSatisfy { $0 == "=" } || (trimmed.count >= 2 && trimmed.allSatisfy { $0 == "-" })
    }

    /// Heading text as it reads in the preview: links show their text, and HTML tags don't show.
    private static func displayText(_ markdown: String) -> String {
        markdown
            .replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    }
}
