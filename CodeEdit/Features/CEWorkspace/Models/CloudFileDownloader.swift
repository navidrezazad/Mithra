//
//  CloudFileDownloader.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Combine
import Foundation

extension URL {
    /// Whether the item is only stored in the cloud (iCloud Drive or another file provider), so reading it, or
    /// listing it for a folder, would first download it. Checking doesn't download anything.
    var isCloudOnly: Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }
}

/// Downloads cloud-only files in the background.
///
/// macOS makes any read of a cloud-only file wait until the file is downloaded. Opening such a file on the main
/// thread froze the whole app, so files are downloaded here first and opened once they're stored locally.
///
/// All methods must be called on the main thread.
final class CloudFileDownloader: ObservableObject {
    enum State: Equatable {
        case downloading(since: Date)
        case failed(message: String)
    }

    static let shared = CloudFileDownloader()

    /// The state of every file that is downloading or failed to download, keyed by standardized file URL.
    @Published private(set) var states: [URL: State] = [:]

    private var completions: [URL: [(Bool) -> Void]] = [:]
    private var pollTimer: Timer?

    private init() { }

    func state(for url: URL) -> State? {
        states[url.standardizedFileURL]
    }

    /// Calls `completion` on the main thread with `true` once the file is stored locally, or `false` if it
    /// couldn't be downloaded. Files that are already local complete immediately.
    func download(_ url: URL, completion: @escaping (Bool) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        let url = url.standardizedFileURL
        guard url.isCloudOnly else {
            states[url] = nil
            completion(true)
            return
        }

        completions[url, default: []].append(completion)
        if case .downloading = states[url] {
            return
        }
        states[url] = .downloading(since: Date())

        do {
            // Asks iCloud for the file without blocking; `poll()` notices when it arrives.
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            startPolling()
        } catch {
            // Not an iCloud item but another file provider: reading it downloads it. Read on a thread of its own,
            // so a stalled download can't hold up anything else.
            Thread.detachNewThread { [weak self] in
                let error = Self.materialize(url)
                DispatchQueue.main.async {
                    self?.finish(url, error: error)
                }
            }
        }
    }

    // MARK: - Private

    private static func materialize(_ url: URL) -> String? {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            _ = try handle.read(upToCount: 1)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func poll() {
        for url in Array(completions.keys) {
            guard case .downloading = states[url] else { continue }
            // A fresh URL, so resource values aren't served from the previous poll's cache.
            let current = URL(fileURLWithPath: url.path)
            if !current.isCloudOnly {
                finish(url, error: nil)
            } else if let error = (try? current.resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey]))?
                .ubiquitousItemDownloadingError {
                finish(url, error: error.localizedDescription)
            }
        }

        let isDownloading = states.values.contains { state in
            if case .downloading = state { return true }
            return false
        }
        if !isDownloading {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }

    private func finish(_ url: URL, error: String?) {
        var error = error
        if error == nil && url.isCloudOnly {
            error = "The file is still only stored in iCloud."
        }

        states[url] = error.map { State.failed(message: $0) }
        let waiting = completions.removeValue(forKey: url) ?? []
        waiting.forEach { $0(error == nil) }
    }
}
