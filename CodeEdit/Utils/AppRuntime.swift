//
//  AppRuntime.swift
//  CodeEdit
//
//  Created by Claude on 01/05/2026.
//

import Foundation

enum AppRuntime {
    static var applicationName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "CodeEdit"
    }

    /// The name the app's own files are kept under: its folder in Application Support, and its keychain items. This
    /// fork kept the name CodeEditV2 for them when it was renamed Mithra, so settings, themes, editor state, chat
    /// names and saved passwords carry over.
    static var storageName: String {
        isCodeEditV2Fork ? "CodeEditV2" : applicationName
    }

    static var applicationSupportURL: URL {
        FileManager.default
            .homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support", directoryHint: .isDirectory)
            .appending(path: storageName, directoryHint: .isDirectory)
    }

    static var sharedDefaultsSuiteName: String {
        "\(Bundle.main.bundleIdentifier ?? "app.codeedit.CodeEdit").shared"
    }

    static var keychainPrefix: String {
        "\(storageName)_"
    }

    /// This fork (named CodeEditV2, now Mithra): it doesn't update itself from CodeEdit's releases.
    static var isCodeEditV2Fork: Bool {
        ["CodeEditV2", "Mithra"].contains(applicationName) || Bundle.main.bundleIdentifier == "app.codeedit.CodeEditV2"
    }
}
