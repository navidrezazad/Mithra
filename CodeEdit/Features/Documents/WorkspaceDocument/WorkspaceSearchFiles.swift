//
//  WorkspaceSearchFiles.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

/// The files a workspace search reads, listed on demand instead of being kept in an index.
///
/// Skips hidden files, dependency and build folders, files ignored by `.gitignore` or by the ignore patterns in
/// Search settings, binary formats, files larger than ``maximumFileSize``, symbolic links, and files that are only
/// stored in the cloud (reading those would download them).
struct WorkspaceSearchFiles: Sequence {
    /// Larger files are skipped. Source and notes are far smaller; data files and logs often aren't.
    static let maximumFileSize = 2 * 1024 * 1024

    static let excludedDirectoryNames: Set<String> = [
        "node_modules", "bower_components", "Pods", "DerivedData", "__pycache__", "venv",
        "site-packages", "dist-packages", "wandb", "mlruns"
    ]

    static let binaryExtensions: Set<String> = [
        // Images, audio and video
        "png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "heic", "heif", "webp", "ico", "icns", "psd", "ai",
        "sketch", "mp3", "wav", "m4a", "aac", "flac", "ogg", "opus", "aif", "aiff", "mp4", "mov", "m4v", "avi",
        "mkv", "webm",
        // Archives, installers and compiled code
        "zip", "gz", "tgz", "bz2", "xz", "zst", "7z", "rar", "tar", "dmg", "pkg", "iso", "jar", "war", "aar",
        "apk", "ipa", "exe", "dll", "so", "dylib", "a", "o", "obj", "lib", "class", "pyc", "pyo", "pyd", "wasm",
        "bin", "dat", "car", "nib",
        // Documents
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "numbers", "pages",
        // Models, arrays and data stores
        "pt", "pth", "ckpt", "safetensors", "onnx", "h5", "hdf5", "npz", "npy", "pkl", "pickle", "parquet",
        "feather", "arrow", "tfrecord", "mat", "sav", "joblib", "gguf", "mlmodel", "sqlite", "sqlite3", "db",
        "realm",
        // Fonts
        "ttf", "otf", "woff", "woff2", "eot"
    ]

    let root: URL
    let ignorePatterns: [String]
    /// When `false`, only the files directly inside `root` are listed.
    let includesSubfolders: Bool

    init(root: URL, ignorePatterns: [String] = [], includesSubfolders: Bool = true) {
        // The enumerator reports canonical paths (e.g. /private/tmp for /tmp), so start from the canonical root.
        // `URL.resolvingSymlinksInPath()` can't be used: it strips a leading /private again.
        self.root = URL(fileURLWithPath: Self.canonicalPath(of: root), isDirectory: true)
        self.ignorePatterns = ignorePatterns
        self.includesSubfolders = includesSubfolders
    }

    static func canonicalPath(of url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else {
            return url.standardizedFileURL.path
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    func makeIterator() -> Iterator {
        Iterator(root: root, ignorePatterns: ignorePatterns, includesSubfolders: includesSubfolders)
    }

    /// Text files don't contain NUL bytes in their first few kilobytes; most binary formats do.
    static func looksBinary(_ data: Data) -> Bool {
        data.prefix(8192).contains(0)
    }

    struct Iterator: IteratorProtocol {
        private let rootPath: String
        private let includesSubfolders: Bool
        private let enumerator: FileManager.DirectoryEnumerator?
        private var ignoreRules: [String: [GitignoreRule]] = [:]

        init(root: URL, ignorePatterns: [String], includesSubfolders: Bool) {
            rootPath = root.path
            self.includesSubfolders = includesSubfolders
            enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
            let settingsRules = ignorePatterns.compactMap(GitignoreRule.init(line:))
            ignoreRules[""] = settingsRules + GitignoreRule.rules(inDirectory: root)
        }

        mutating func next() -> URL? {
            guard let enumerator else { return nil }
            while let url = enumerator.nextObject() as? URL {
                var info = stat()
                guard lstat(url.path, &info) == 0 else { continue }

                // Reading or listing a dataless (cloud-only) item makes iCloud download it.
                let isDataless = info.st_flags & UInt32(SF_DATALESS) != 0
                let type = info.st_mode & S_IFMT
                let relativePath = Self.relativePath(of: url.path, in: rootPath)

                if type == S_IFDIR {
                    if !includesSubfolders
                        || isDataless
                        || WorkspaceSearchFiles.excludedDirectoryNames.contains(url.lastPathComponent)
                        || isIgnored(relativePath, isDirectory: true) {
                        enumerator.skipDescendants()
                        continue
                    }
                    let rules = GitignoreRule.rules(inDirectory: url)
                    if !rules.isEmpty {
                        ignoreRules[relativePath] = rules
                    }
                    continue
                }

                guard type == S_IFREG, !isDataless, Int(info.st_size) <= WorkspaceSearchFiles.maximumFileSize,
                      !WorkspaceSearchFiles.binaryExtensions.contains(url.pathExtension.lowercased()),
                      !isIgnored(relativePath, isDirectory: false) else {
                    continue
                }
                return url
            }
            return nil
        }

        /// Applies the rules of every `.gitignore` from the workspace root down to the item's folder. As in git,
        /// the last matching rule wins.
        private func isIgnored(_ relativePath: String, isDirectory: Bool) -> Bool {
            var ignored = false
            var directory = ""
            let components = relativePath.split(separator: "/")
            for depth in 0..<components.count {
                if let rules = ignoreRules[directory] {
                    let pathInDirectory = components[depth...].joined(separator: "/")
                    for rule in rules where rule.matches(pathInDirectory, isDirectory: isDirectory) {
                        ignored = !rule.isNegated
                    }
                }
                directory = directory.isEmpty ? String(components[depth]) : directory + "/" + components[depth]
            }
            return ignored
        }

        private static func relativePath(of path: String, in rootPath: String) -> String {
            guard path.hasPrefix(rootPath) else { return path }
            return String(path.dropFirst(rootPath.count).drop { $0 == "/" })
        }
    }
}

/// One pattern from a `.gitignore` file (or from the ignore patterns in Search settings).
struct GitignoreRule {
    let isNegated: Bool
    let isDirectoryOnly: Bool
    /// Patterns containing a slash match the path relative to their `.gitignore`; others match any file name.
    let matchesPath: Bool
    private let regex: NSRegularExpression

    init?(line: String) {
        var pattern = line
        while let last = pattern.last, last == " " || last == "\t" || last == "\r" {
            pattern.removeLast()
        }
        guard !pattern.isEmpty, !pattern.hasPrefix("#") else { return nil }

        isNegated = pattern.hasPrefix("!")
        if isNegated {
            pattern.removeFirst()
        } else if pattern.hasPrefix("\\#") || pattern.hasPrefix("\\!") {
            pattern.removeFirst()
        }

        isDirectoryOnly = pattern.hasSuffix("/")
        while pattern.hasSuffix("/") {
            pattern.removeLast()
        }
        matchesPath = pattern.contains("/")
        while pattern.hasPrefix("/") {
            pattern.removeFirst()
        }
        guard !pattern.isEmpty,
              let regex = try? NSRegularExpression(pattern: Self.regularExpression(forGlob: pattern)) else {
            return nil
        }
        self.regex = regex
    }

    /// Reads the `.gitignore` in a folder, if it's present and stored locally.
    static func rules(inDirectory directory: URL) -> [GitignoreRule] {
        let path = directory.appendingPathComponent(".gitignore").path
        var info = stat()
        guard lstat(path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0,
              info.st_size < 512 * 1024,
              let contents = try? String(contentsOfFile: path, encoding: .utf8) else {
            return []
        }
        return contents.split(whereSeparator: \.isNewline).compactMap { GitignoreRule(line: String($0)) }
    }

    func matches(_ relativePath: String, isDirectory: Bool) -> Bool {
        if isDirectoryOnly && !isDirectory {
            return false
        }
        let target = matchesPath ? relativePath : String(relativePath.split(separator: "/").last ?? "")
        let range = NSRange(location: 0, length: (target as NSString).length)
        return regex.firstMatch(in: target, range: range) != nil
    }

    /// Converts a gitignore glob to an anchored regular expression. `*` and `?` don't cross `/`; `**` does.
    static func regularExpression(forGlob glob: String) -> String {
        let characters = Array(glob)
        var result = "^"
        var index = 0
        while index < characters.count {
            let character = characters[index]
            switch character {
            case "*":
                if index + 1 < characters.count, characters[index + 1] == "*" {
                    if index + 2 < characters.count, characters[index + 2] == "/" {
                        result += "(?:.*/)?"
                        index += 3
                    } else {
                        result += ".*"
                        index += 2
                    }
                    continue
                }
                result += "[^/]*"
            case "?":
                result += "[^/]"
            case "[":
                if let close = characters[(index + 1)...].firstIndex(of: "]"), close > index + 1 {
                    var body = String(characters[(index + 1)..<close]).replacingOccurrences(of: "\\", with: "\\\\")
                    if body.hasPrefix("!") {
                        body = "^" + body.dropFirst()
                    }
                    result += "[" + body + "]"
                    index = close + 1
                    continue
                }
                result += "\\["
            case "\\" where index + 1 < characters.count:
                result += NSRegularExpression.escapedPattern(for: String(characters[index + 1]))
                index += 2
                continue
            default:
                result += NSRegularExpression.escapedPattern(for: String(character))
            }
            index += 1
        }
        return result + "$"
    }
}
