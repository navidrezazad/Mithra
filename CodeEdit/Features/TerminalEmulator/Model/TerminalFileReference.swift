//
//  TerminalFileReference.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

/// A file mentioned in terminal output, such as `Sources/App.swift:42:7` printed by a compiler, a test runner,
/// `grep -n`, `git diff`, or a coding agent.
struct TerminalFileReference: Equatable {
    let path: String
    /// One-based, like the line numbers tools print.
    let line: Int?
    let column: Int?

    /// Characters that end a path in terminal output.
    private static let delimiters: Set<Character> = [
        " ", "\t", "\"", "'", "`", "<", ">", "(", ")", "[", "]", "{", "}", "|", ",", ";"
    ]

    /// The reference at `column` (zero-based) of a line of terminal output, if the text there looks like a path.
    static func find(in text: String, at column: Int) -> TerminalFileReference? {
        let characters = Array(text)
        guard column >= 0, column < characters.count, !delimiters.contains(characters[column]) else {
            return nil
        }
        var start = column
        var end = column + 1
        while start > 0, !delimiters.contains(characters[start - 1]) {
            start -= 1
        }
        while end < characters.count, !delimiters.contains(characters[end]) {
            end += 1
        }
        var token = String(characters[start..<end])
        // `--file=Sources/App.swift`
        if let equals = token.lastIndex(of: "="), token[token.index(after: equals)...].contains("/") {
            token = String(token[token.index(after: equals)...])
        }
        return parse(token)
    }

    /// Splits `path:line:column` (or GitHub's `path#L12`), dropping punctuation that ends a sentence.
    static func parse(_ token: String) -> TerminalFileReference? {
        var token = Substring(token)
        while let last = token.last, ".:".contains(last) {
            token = token.dropLast()
        }
        if token.hasPrefix("file://"), let url = URL(string: String(token)), url.isFileURL {
            token = Substring(url.path)
        }
        guard !token.isEmpty, !token.contains("://") else {
            return nil
        }

        if let hash = token.range(of: "#L", options: .backwards),
           let line = Int(token[hash.upperBound...].prefix { $0.isNumber }) {
            return TerminalFileReference(path: String(token[..<hash.lowerBound]), line: line, column: nil)
        }

        var numbers: [Int] = []
        var path = token
        while numbers.count < 2, let colon = path.lastIndex(of: ":"),
              let number = Int(path[path.index(after: colon)...]) {
            numbers.insert(number, at: 0)
            path = path[..<colon]
        }
        // Something like a file name: it has a folder or an extension.
        guard !path.isEmpty, path.contains("/") || path.contains(".") else {
            return nil
        }
        return TerminalFileReference(
            path: String(path),
            line: numbers.first,
            column: numbers.count > 1 ? numbers[1] : nil
        )
    }

    /// The file the reference points to, if it exists: an absolute path, or a path relative to one of `folders`.
    /// Paths from `git diff` (`a/…` and `b/…`) are found too.
    func resolve(relativeTo folders: [URL]) -> URL? {
        let expanded = (path as NSString).expandingTildeInPath
        let candidates: [String]
        if expanded.hasPrefix("/") {
            candidates = [expanded]
        } else {
            var relativePaths = [expanded]
            if expanded.hasPrefix("a/") || expanded.hasPrefix("b/") {
                relativePaths.append(String(expanded.dropFirst(2)))
            }
            candidates = folders.flatMap { folder in
                relativePaths.map { folder.appendingPathComponent($0).path }
            }
        }
        for candidate in candidates {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory), !isDirectory.boolValue {
                return URL(fileURLWithPath: candidate).standardizedFileURL
            }
        }
        return nil
    }

    /// Escapes a path the way Terminal does when a file is dropped on it.
    static func shellEscaped(_ path: String) -> String {
        guard !path.contains("\n") else {
            return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let special: Set<Character> = [
            " ", "\t", "!", "\"", "#", "$", "&", "'", "(", ")", "*", ",", ";", "<", "=", ">", "?", "[", "\\", "]",
            "^", "`", "{", "|", "}", "~"
        ]
        var escaped = ""
        for character in path {
            if special.contains(character) {
                escaped.append("\\")
            }
            escaped.append(character)
        }
        return escaped
    }
}
