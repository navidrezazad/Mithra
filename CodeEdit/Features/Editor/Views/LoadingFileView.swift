//
//  LoadingFileView.swift
//  CodeEdit
//
//  Created by Paul Ebose on 2024/5/9.
//

import SwiftUI

/// A placeholder view that shows a spinner and text.
///
/// It optionally receives a file name.
/// ```swift
/// LoadingFileView(filename)
/// LoadingFileView()
/// ```
struct LoadingFileView: View {

    /// Name of file that is about to open.
    private var filename = ""

    /// The file's location, used to show its iCloud download.
    private var url: URL?

    /// Tries to open the file again after a failed download.
    private var retry: (() -> Void)?

    @ObservedObject private var downloader = CloudFileDownloader.shared

    init(_ filename: String = "", url: URL? = nil, retry: (() -> Void)? = nil) {
        self.filename = filename
        self.url = url
        self.retry = retry
    }

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            switch url.flatMap({ downloader.states[$0.standardizedFileURL] }) {
            case let .failed(message):
                Image(systemName: "icloud.slash")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("Couldn't download \(filename) from iCloud")
                    .font(.headline)
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if let retry {
                    Button("Try Again", action: retry)
                }
            case let .downloading(since):
                ProgressView()
                Text("Downloading \(filename) from iCloud...")
                TimelineView(.periodic(from: since, by: 5)) { context in
                    if context.date.timeIntervalSince(since) > 15 {
                        Text("Large files and slow connections can take a while. You can close this tab and come back.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
            case nil:
                ProgressView()
                Text("Opening \(filename)...")
            }
            Spacer()
        }
        .padding()
    }
}
