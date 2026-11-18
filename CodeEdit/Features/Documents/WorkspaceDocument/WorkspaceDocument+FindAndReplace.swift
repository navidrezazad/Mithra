//
//  WorkspaceDocument+FindAndReplace.swift
//  CodeEdit
//
//  Created by Tommy Ludwig on 02.01.24.
//

import Foundation
import AppKit

extension WorkspaceDocument.SearchState {
    /// Performs a search and replace operation in a collection of files based on the provided query.
    ///
    /// Walks the same files as a search (see ``WorkspaceSearchFiles``) and only rewrites files that contain a
    /// match, so unrelated files keep their modification dates.
    ///
    /// - Parameters:
    ///   - query: The search query to look for in the files.
    ///   - replacingTerm: The term to replace the matched query with.
    func findAndReplace(query: String, replacingTerm: String) async throws {
        await setStatus(.replacing)
        guard let root = workspace.fileURL,
              let regex = try? NSRegularExpression(
                pattern: getRegexPattern(query),
                options: caseSensitive ? [] : .caseInsensitive
              ) else {
            await setStatus(.failed(errorMessage: "Invalid regular expression."))
            return
        }

        var errorCount: Int = 0, updatedFilesCount: Int = 0
        // Replacing covers the same folders as searching, reading every file in them rather than using the index.
        let scope = await filesInSearchScope(
            root: root,
            ignorePatterns: Settings[\.search].ignoreGlobPatterns.map(\.value)
        )

        for files in scope {
            for fileURL in files where Self.fileContainsMatch(fileURL, regex: regex) {
                do {
                    try await replaceOccurrencesInFile(fileURL: fileURL, query: query, replacingTerm: replacingTerm)
                    updatedFilesCount += 1
                } catch {
                    errorCount += 1
                }
            }
        }

        // Display the replacing results to the user
        if updatedFilesCount == 0 && errorCount == 0 {
            // No results where found
            await setStatus(.failed(errorMessage: "No files in the workspace matched: \(query)"))
        } else if updatedFilesCount == 0 && errorCount > 0 {
            // All files failed to updated
            await setStatus(
                .failed(
                    errorMessage: "All files failed to update. (\(errorCount)) " +
                    "errors occurred. Check logs for more information"
                )
            )
        } else if updatedFilesCount > 0 && errorCount > 0 {
            // Some files updated successfully, some failed
            await setStatus(
                .failed(
                    errorMessage: "\(updatedFilesCount) successfully updated, " +
                    "\(errorCount) errors occurred. Please check logs for more information."
                )
            )
        } else {
            // Each files updated successfully
            await setStatus(.replaced(updatedFiles: updatedFilesCount))
        }
    }

    /// Whether a UTF-8 text file contains at least one match.
    private static func fileContainsMatch(_ url: URL, regex: NSRegularExpression) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              !WorkspaceSearchFiles.looksBinary(data),
              let content = String(data: data, encoding: .utf8) else {
            return false
        }
        return regex.firstMatch(in: content, range: NSRange(location: 0, length: content.utf16.count)) != nil
    }

    /// Replaces occurrences of a specified query with a given replacement term in the content of a file.
    ///
    /// - Parameters:
    ///     - fileURL: The URL of the file to be processed.
    ///     - query:  The string to be searched for and replaced.
    ///     - replacingTerm: The string to replace occurrences of the query.
    ///     - options: The options for the search and replace operation.
    ///             You can use options such as regular expression or case-insensitivity.
    ///
    /// The function performs the replacement in memory and then writes the modified content back to the file
    func replaceOccurrencesInFile(
        fileURL: URL,
        query: String,
        replacingTerm: String
    ) async throws {
        let fileContent = try String(contentsOf: fileURL, encoding: .utf8)
        let updatedContent = fileContent.replacingOccurrences(
            of: query,
            with: replacingTerm,
            options: self.replaceOptions
        )

        try updatedContent.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    /// Replaces a specified range of text within a file with a new string.
    ///
    /// - Parameters:
    ///   - file: The URL of the file to be modified.
    ///   - searchTerm: The string to be replaced within the specified range.
    ///   - replacingTerm: The string to replace the specified searchTerm.
    ///   - keywordRange: The range within which the replacement should occur.
    ///
    /// - Note: This function  can be utilised for two specific use cases:
    ///         1. To replace a particular occurrence of a string within a file,
    ///         provide the range of the keyword to be replaced.
    ///         2. To replace all occurrences of the string within the file,
    ///         pass the start and end index covering the entire range.
    func replaceRange(
        file: URL,
        searchTerm: String,
        replacingTerm: String,
        keywordRange: Range<String.Index>
    ) {
        guard let fileContent = try? String(contentsOf: file, encoding: .utf8) else {
            let alert = NSAlert()
            alert.messageText = "Error"
            alert.informativeText = "An error occurred while reading file contents of: \(file)"
            alert.alertStyle = .critical
            alert.addButton(withTitle: "OK")
            alert.runModal()

            return
        }

        var replaceOptions = NSString.CompareOptions()
        if selectedMode.second == .RegularExpression {
            replaceOptions = [.regularExpression]
        }
        if !caseSensitive {
            replaceOptions = [.caseInsensitive]
        }

        let updatedContent = fileContent.replacingOccurrences(
            of: searchTerm,
            with: replacingTerm,
            options: replaceOptions,
            range: keywordRange
        )

        do {
            try updatedContent.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Error"
            alert.informativeText = "An error occurred while writing to: \(error.localizedDescription)"
            alert.alertStyle = .critical
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    func setStatus(_ status: FindNavigatorStatus) async {
        await MainActor.run {
            self.findNavigatorStatus = status
        }
    }
}
