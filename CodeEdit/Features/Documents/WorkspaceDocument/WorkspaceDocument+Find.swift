//
//  WorkspaceDocument+Find.swift
//  CodeEdit
//
//  Created by Tommy Ludwig on 02.01.24.
//

import Foundation

extension WorkspaceDocument.SearchState: @unchecked Sendable {}

extension WorkspaceDocument.SearchState {
    /// Creates a search term based on the given query and search mode.
    ///
    /// - Parameter query: The original user query string.
    ///
    /// - Returns: A modified search term according to the specified search mode.
    func getSearchTerm(_ query: String) -> String {
        let newQuery = stripSpecialCharacters(from: (caseSensitive ? query : query.lowercased()))
        guard let mode = selectedMode.third else {
            return newQuery
        }

        switch mode {
        case .Containing:
            return "*\(newQuery)*"
        case .StartingWith:
            return "\(newQuery)*"
        case .EndingWith:
            return "*\(newQuery)"
        default:
            return newQuery
        }
    }

    func stripSpecialCharacters(from string: String) -> String {
        let regex = try? NSRegularExpression(pattern: "[^a-zA-Z0-9]+", options: .caseInsensitive)
        return regex!.stringByReplacingMatches(
            in: string,
            options: [],
            range: NSRange(location: 0, length: string.utf16.count),
            withTemplate: "*"
        )
    }

    /// Generates a regular expression pattern based on the specified query and search mode.
    ///
    /// - Parameter query: The original user query string.
    ///
    /// - Returns: A string representing the regular expression pattern based on the selected search mode.
    ///
    /// - Note: This function is creating similar patterns to the
    /// ``WorkspaceDocument/SearchState-swift.class/getSearchTerm(_:)`` function,
    /// Except its using the word boundary anchor(\b) instead of the asterisk(\*).
    /// This is needed to highlight the search results correctly.
    func getRegexPattern(_ query: String) -> String {
        let newQuery = NSRegularExpression.escapedPattern(for: query.trimmingCharacters(in: .whitespacesAndNewlines))

        guard let mode = selectedMode.third else {
            return newQuery
        }

        switch mode {
        case .Containing:
            return "\(newQuery)"
        case .StartingWith:
            return "\\b\(newQuery)"
        case .EndingWith:
            return "\(newQuery)\\b"
        case .MatchingWord:
            return "\\b\(newQuery)\\b"
        default:
            return newQuery
        }
    }

    /// Searches the entire workspace for the given string, using the
    /// ``WorkspaceDocument/SearchState-swift.class/selectedMode`` modifiers
    /// to modify the search if needed.
    ///
    /// Files are read one batch at a time straight from disk (see ``WorkspaceSearchFiles``), so no index is kept
    /// in memory. Results are published while the search runs, and a newer search stops this one.
    ///
    /// This method will update
    /// ``WorkspaceDocument/SearchState-swift.class/searchResult``,
    /// ``WorkspaceDocument/SearchState-swift.class/searchResultsFileCount``
    /// and ``WorkspaceDocument/SearchState-swift.class/searchResultCount`` with any matched
    /// search results. See ``SearchResultModel`` and ``SearchResultMatchModel``
    /// for more information on search results and matches.
    ///
    /// - Parameter query: The search query to search for.
    func search(_ query: String) async {
        clearResults()

        let generation = await MainActor.run { () -> Int in
            self.searchQuery = query
            self.findNavigatorStatus = .searching
            self.searchGeneration += 1
            return self.searchGeneration
        }

        guard let root = workspace.fileURL else {
            await setStatus(.failed(errorMessage: "This workspace has no folder to search."))
            return
        }
        let caseSensitive = caseSensitive
        guard let regex = try? NSRegularExpression(
            pattern: getRegexPattern(query),
            options: caseSensitive ? [] : .caseInsensitive
        ) else {
            await setStatus(.failed(errorMessage: "Invalid regular expression."))
            return
        }

        let ignorePatterns = Settings[\.search].ignoreGlobPatterns.map(\.value)
        let (limitToExpandedFolders, searchFolder) = await MainActor.run { () -> (Bool, URL?) in
            self.isFolderIndexActive = true
            self.updateFolderIndex()
            return (self.searchesOnlyExpandedFolders, self.searchFolder)
        }

        let files: AnySequence<URL>
        if let searchFolder {
            files = AnySequence(await filesInSearchFolder(
                searchFolder, query: query, caseSensitive: caseSensitive, ignorePatterns: ignorePatterns
            ))
        } else if limitToExpandedFolders {
            files = AnySequence(await filesInExpandedFolders(
                root: root, query: query, caseSensitive: caseSensitive, ignorePatterns: ignorePatterns
            ))
        } else {
            files = AnySequence(WorkspaceSearchFiles(root: root, ignorePatterns: ignorePatterns))
        }
        guard let results = await searchFiles(files, regex: regex, generation: generation) else {
            return
        }
        await MainActor.run { self.publish(results, finished: true) }
    }

    /// Searches the files a few at a time, publishing partial results as it goes.
    /// - Returns: The results, or `nil` if a newer search started in the meantime.
    private func searchFiles<Files: Sequence>(
        _ files: Files,
        regex: NSRegularExpression,
        generation: Int
    ) async -> [SearchResultModel]? where Files.Element == URL {
        var results: [SearchResultModel] = []
        var matchCount = 0
        var batch: [URL] = []
        var lastPublish = Date()

        for url in files {
            batch.append(url)
            guard batch.count >= Self.searchBatchSize else { continue }

            let found = await searchBatch(batch, regex: regex)
            batch.removeAll(keepingCapacity: true)
            results += found
            matchCount += found.reduce(0) { $0 + $1.lineMatches.count }

            guard await isCurrentSearch(generation) else { return nil }
            if matchCount >= Self.maximumSearchMatches {
                break
            }
            if Date().timeIntervalSince(lastPublish) > 0.75 {
                lastPublish = Date()
                let snapshot = results
                await MainActor.run { self.publish(snapshot, finished: false) }
            }
        }

        results += await searchBatch(batch, regex: regex)
        return await isCurrentSearch(generation) ? results : nil
    }

    /// Reads and searches a batch of files concurrently.
    private func searchBatch(_ urls: [URL], regex: NSRegularExpression) async -> [SearchResultModel] {
        await withTaskGroup(of: SearchResultModel?.self) { group in
            for url in urls {
                group.addTask { self.searchFile(at: url, regex: regex) }
            }
            return await group.reduce(into: [SearchResultModel]()) { found, result in
                if let result { found.append(result) }
            }
        }
    }

    private func isCurrentSearch(_ generation: Int) async -> Bool {
        let current = await MainActor.run { self.searchGeneration == generation }
        return current && !Task.isCancelled
    }

    /// The number of files read concurrently. Each is at most ``WorkspaceSearchFiles/maximumFileSize``.
    private static var searchBatchSize: Int {
        max(2, min(8, ProcessInfo.processInfo.activeProcessorCount))
    }

    private static let maximumSearchMatches = 20_000
    private static let maximumMatchesPerFile = 1_000

    /// Searches one file, returning `nil` if it has no matches or isn't UTF-8 text.
    private func searchFile(at url: URL, regex: NSRegularExpression) -> SearchResultModel? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              !WorkspaceSearchFiles.looksBinary(data),
              let content = String(data: data, encoding: .utf8) else {
            return nil
        }

        var matches: [NSTextCheckingResult] = []
        let range = NSRange(location: 0, length: content.utf16.count)
        regex.enumerateMatches(in: content, range: range) { match, _, stop in
            if let match {
                matches.append(match)
            }
            if matches.count >= Self.maximumMatchesPerFile {
                stop.pointee = true
            }
        }
        guard !matches.isEmpty else { return nil }

        let file = CEWorkspaceFile(url: url)
        let lineMatches = matches.compactMap { match -> SearchResultMatchModel? in
            guard let matchRange = Range(match.range, in: content) else { return nil }
            return createMatchModel(
                from: matchRange,
                fileContent: content,
                file: file,
                matchWordLength: match.range.length
            )
        }
        return SearchResultModel(file: file, score: Float(lineMatches.count), lineMatches: lineMatches)
    }

    /// Shows search results, most matches first.
    @MainActor
    private func publish(_ results: [SearchResultModel], finished: Bool) {
        tempSearchResults = results
        setSearchResults()
        if !finished {
            findNavigatorStatus = .searching
        }
    }

    /// Appends a new search result to the temporary search results array on the main thread.
    ///
    /// - Parameters:
    ///   - newResult: The `SearchResultModel` to be appended to the temporary search results.
    @MainActor
    func appendNewResultsToTempResults(newResult: SearchResultModel) {
        self.tempSearchResults.append(newResult)
    }

    /// Sets the search results by updating various properties on the main thread.
    /// This function updates `findNavigatorStatus`, `searchResult`, `searchResultCount`, and `searchResultsFileCount`
    /// and sets the `tempSearchResults` to an empty array.
    /// - Important: Call this function when you are ready to
    /// display or use the final search results.
    @MainActor
    func setSearchResults() {
        self.searchResult = self.tempSearchResults.sorted {
            $0.score == $1.score ? $0.file.url.path < $1.file.url.path : $0.score > $1.score
        }
        self.searchResultsCount = self.tempSearchResults.map { $0.lineMatches.count }.reduce(0, +)
        self.searchResultsFileCount = self.tempSearchResults.count
        self.findNavigatorStatus = .found
        self.tempSearchResults = []
    }

    /// Creates a `SearchResultMatchModel` instance based on the provided parameters,
    /// representing a matching occurrence within a file.
    ///
    /// - Parameters:
    ///   - matchRange: The range of the matched substring within the entire file content.
    ///   - fileContent: The content of the file where the match was found.
    ///   - file: The `CEWorkspaceFile` object representing the file containing the match.
    ///   - matchWordLength: The length of the matched substring.
    ///
    /// - Returns: A `SearchResultMatchModel` instance representing the matching occurrence.
    ///
    /// This function is responsible for constructing a `SearchResultMatchModel`
    /// based on the provided parameters. It extracts the relevant portions of the file content,
    /// including the lines before and after the match, and combines them into a final line.
    /// The resulting model includes information about the match's range within the file,
    /// the file itself, the content of the line containing the match,
    /// and the range of the matched keyword within that line.
    private func createMatchModel(
        from matchRange: Range<String.Index>,
        fileContent: String,
        file: CEWorkspaceFile,
        matchWordLength: Int
    ) -> SearchResultMatchModel {
        let preLine = extractPreLine(from: matchRange, fileContent: fileContent)
        let keywordRange = extractKeywordRange(from: preLine, matchWordLength: matchWordLength)
        let postLine = extractPostLine(from: matchRange, fileContent: fileContent)

        let finalLine = preLine + postLine

        return SearchResultMatchModel(
            rangeWithinFile: matchRange,
            file: file,
            lineContent: finalLine,
            keywordRange: keywordRange
        )
    }

    /// Extracts the line preceding a matching occurrence within a file.
    ///
    /// - Parameters:
    ///   - matchRange: The range of the matched substring within the entire file content.
    ///   - fileContent: The content of the file where the match was found.
    ///
    /// - Returns: A string representing the line preceding the match.
    ///
    /// This function retrieves the line preceding a matching occurrence within the provided file content.
    /// It considers a context of up to 60 characters before the match and clips the result to the last
    /// occurrence of a newline character, ensuring that only the line containing the search term is displayed.
    /// The extracted line is then trimmed of leading and trailing whitespaces and
    /// newline characters before being returned.
    private func extractPreLine(from matchRange: Range<String.Index>, fileContent: String) -> String {
        let preRangeStart = fileContent.index(
            matchRange.lowerBound,
            offsetBy: -60,
            limitedBy: fileContent.startIndex
        ) ?? fileContent.startIndex

        let preRangeEnd = matchRange.upperBound
        let preRange = preRangeStart..<preRangeEnd

        let preLineWithNewLines = fileContent[preRange]
        // Clip the range of the preview to the last occurrence of a new line
        let lastNewLineIndexInPreLine = preLineWithNewLines.lastIndex(of: "\n") ?? preLineWithNewLines.startIndex
        let preLineWithNewLinesPrefix = preLineWithNewLines[lastNewLineIndexInPreLine...]

        return preLineWithNewLinesPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extracts the range of the search term within the line preceding a matching occurrence.
    ///
    /// - Parameters:
    ///   - preLine: The line preceding the matching occurrence within the file content.
    ///   - matchWordLength: The length of the search term.
    ///
    /// - Returns: A range representing the position of the search term within the `preLine`.
    ///
    /// This function calculates the range of the search term within
    /// the provided line preceding a matching occurrence.
    /// It considers the length of the search term to determine
    /// the lower and upper bounds of the keyword range within the line.
    private func extractKeywordRange(from preLine: String, matchWordLength: Int) -> Range<String.Index> {
        let keywordLowerBound = preLine.index(
            preLine.endIndex,
            offsetBy: -matchWordLength,
            limitedBy: preLine.startIndex
        ) ?? preLine.endIndex
        let keywordUpperBound = preLine.endIndex

        return keywordLowerBound..<keywordUpperBound
    }

    /// Extracts the line following a matching occurrence within a file.
    ///
    /// - Parameters:
    ///   - matchRange: The range of the matched substring within the entire file content.
    ///   - fileContent: The content of the file where the match was found.
    ///
    /// - Returns: A string representing the line following the match.
    ///
    /// This function retrieves the line following a matching occurrence within the provided file content.
    /// It considers a context of up to 60 characters after the match and clips the result to the first
    /// occurrence of a newline character, ensuring that only the relevant portion of the line is displayed.
    /// The extracted line is then converted to a string before being returned.
    private func extractPostLine(from matchRange: Range<String.Index>, fileContent: String) -> String {
        let postRangeStart = matchRange.upperBound
        let postRangeEnd = fileContent.index(
            matchRange.upperBound,
            offsetBy: 60,
            limitedBy: fileContent.endIndex
        ) ?? fileContent.endIndex

        let postRange = postRangeStart..<postRangeEnd
        let postLineWithNewLines = fileContent[postRange]

        let firstNewLineIndexInPostLine = postLineWithNewLines.firstIndex(of: "\n") ?? postLineWithNewLines.endIndex
        return String(postLineWithNewLines[..<firstNewLineIndexInPostLine])
    }

    /// Resets the search results along with counts for overall results and file-specific results.
    func clearResults() {
        DispatchQueue.main.async {
            self.searchResult.removeAll()
            self.searchResultsCount = 0
            self.searchResultsFileCount = 0
            self.findNavigatorStatus = .none
        }
    }
}
