import Foundation
import Observation
import SSH2Kit
import TermCompleteKit

@MainActor
@Observable
final class SFTPViewModel {
    enum Status: Equatable {
        case idle
        case loading
        case transferring(String)
        case error(String)
    }

    private let service: SFTPService
    var currentPath: String = "."
    var items: [SFTPItem] = []
    var isLoadingDirectory: Bool = false
    var status: Status = .idle
    var settings: AppSettings? = nil

    private var refreshTask: Task<Void, Never>?
    private var transferTask: Task<Void, Never>?
    private var isTransferInFlight: Bool = false
    private var completionDirCache: [String: (fetchedAt: Date, entries: [RemoteDirectoryEntry])] = [:]

    init(service: SFTPService) {
        self.service = service
    }

    /// Lists a remote directory for terminal path autocomplete using a short 2-second TTL cache.
    func listDirectoryForCompletion(at remotePath: String) async throws -> [RemoteDirectoryEntry] {
        let now = Date()
        if let cached = completionDirCache[remotePath],
           now.timeIntervalSince(cached.fetchedAt) < 2.0 {
            return cached.entries
        }
        let listed = try await service.list(path: remotePath)
        let entries = listed.map { RemoteDirectoryEntry(name: $0.name, isDirectory: $0.isDirectory) }
        completionDirCache[remotePath] = (now, entries)
        if completionDirCache.count > 32 {
            completionDirCache.removeAll()
        }
        return entries
    }

    /// Cancels all in-flight directory listings and file transfers (e.g. on disconnect).
    func cancelAll() {
        refreshTask?.cancel()
        refreshTask = nil
        transferTask?.cancel()
        transferTask = nil
        isTransferInFlight = false
        isLoadingDirectory = false
        if case .idle = status {} else {
            status = .idle
        }
    }

    /// Pure POSIX parent directory calculation (never resolves relative remote paths against local macOS CWD).
    static func parentPOSIXPath(of remotePath: String) -> String {
        let trimmed = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "/" {
            return "/"
        }
        if trimmed == "." {
            return "."
        }
        var stripped = trimmed
        while stripped.count > 1 && stripped.hasSuffix("/") {
            stripped.removeLast()
        }
        if stripped == "/" { return "/" }
        guard let lastSlash = stripped.lastIndex(of: "/") else {
            return "."
        }
        if lastSlash == stripped.startIndex {
            return "/"
        }
        let parent = String(stripped[..<lastSlash])
        return parent.isEmpty ? "/" : parent
    }

    /// Pure POSIX path join for remote SFTP targets.
    static func joinPOSIXPath(_ base: String, component: String) -> String {
        let cleanComponent = component.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if base.isEmpty || base == "." {
            return "./\(cleanComponent)"
        }
        if base == "/" {
            return "/\(cleanComponent)"
        }
        let trimmedBase = base.hasSuffix("/") ? String(base.dropLast()) : base
        return "\(trimmedBase)/\(cleanComponent)"
    }

    /// Validates that a remote filename cannot traverse outside `directory` when downloading locally.
    static func safeLocalDownloadURL(directory: URL, remoteName: String) -> URL? {
        guard !remoteName.isEmpty,
              remoteName != ".",
              remoteName != "..",
              !remoteName.contains("/"),
              !remoteName.contains("\\"),
              !remoteName.contains("\0") else {
            return nil
        }
        let baseDir = directory.standardizedFileURL
        let candidate = baseDir.appendingPathComponent(remoteName, isDirectory: false).standardizedFileURL
        let basePrefix = baseDir.path.hasSuffix("/") ? baseDir.path : baseDir.path + "/"
        guard candidate.path.hasPrefix(basePrefix) else {
            return nil
        }
        return candidate
    }

    func refresh() {
        refreshTask?.cancel()
        isLoadingDirectory = true
        let requestedPath = currentPath
        refreshTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingDirectory = false }
            do {
                var effectivePath = requestedPath
                if requestedPath == "." {
                    if let resolved = try? await self.service.realPath("."), !resolved.isEmpty {
                        if Task.isCancelled { return }
                        if self.currentPath == "." {
                            self.currentPath = resolved
                            effectivePath = resolved
                        }
                    }
                }
                let items = try await self.service.list(path: effectivePath)
                if Task.isCancelled { return }
                guard effectivePath == self.currentPath else { return }
                self.items = items
                // Never overwrite an active transfer or error banner on background directory refresh.
                if case .loading = self.status {
                    self.status = .idle
                }
            } catch {
                if Task.isCancelled { return }
                if !self.isTransferInFlight {
                    self.status = .error(error.localizedDescription)
                }
            }
        }
    }

    func changeDirectory(_ item: SFTPItem) {
        guard item.isDirectory else { return }
        currentPath = item.path
        refresh()
    }

    func navigateTo(path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != currentPath else { return }
        currentPath = trimmed
        refresh()
    }

    func goUp() {
        guard currentPath != "/", currentPath != "." else { return }
        let parent = Self.parentPOSIXPath(of: currentPath)
        guard parent != currentPath else { return }
        currentPath = parent
        refresh()
    }

    func download(_ item: SFTPItem, to url: URL) {
        guard !isTransferInFlight else {
            ToastManager.shared.show(String(localized: "Another transfer is already in progress"), preset: .warning, duration: 2.0)
            return
        }
        let shouldOverwrite = settings?.overwriteExistingFiles ?? AppSettings().overwriteExistingFiles
        if !shouldOverwrite && FileManager.default.fileExists(atPath: url.path) {
            self.status = .error(String(localized: "File already exists. Overwrite is disabled in Settings."))
            return
        }

        isTransferInFlight = true
        status = .transferring(item.name)
        transferTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isTransferInFlight = false
                self.transferTask = nil
            }
            do {
                try await self.service.download(remotePath: item.path, localURL: url)
                if Task.isCancelled { return }
                self.status = .idle
                NotificationService.shared.notifySFTP(success: true, name: item.name)
            } catch {
                if Task.isCancelled { return }
                self.status = .error(error.localizedDescription)
                NotificationService.shared.notifySFTP(success: false, name: item.name)
            }
        }
    }

    func download(_ items: [SFTPItem], to directory: URL) {
        guard !isTransferInFlight else {
            ToastManager.shared.show(String(localized: "Another transfer is already in progress"), preset: .warning, duration: 2.0)
            return
        }
        let shouldOverwrite = settings?.overwriteExistingFiles ?? AppSettings().overwriteExistingFiles
        isTransferInFlight = true
        status = .loading
        transferTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isTransferInFlight = false
                self.transferTask = nil
            }
            do {
                var skippedCount = 0
                for item in items where !item.isDirectory {
                    if Task.isCancelled { return }
                    guard let target = Self.safeLocalDownloadURL(directory: directory, remoteName: item.name) else {
                        skippedCount += 1
                        continue
                    }
                    if !shouldOverwrite && FileManager.default.fileExists(atPath: target.path) {
                        skippedCount += 1
                        continue
                    }
                    self.status = .transferring(item.name)
                    try await self.service.download(remotePath: item.path, localURL: target)
                }
                if Task.isCancelled { return }
                self.status = .idle
                let summaryName = skippedCount > 0
                    ? String(localized: "Transferred with \(skippedCount) skipped")
                    : String(localized: "Multiple files")
                NotificationService.shared.notifySFTP(success: true, name: summaryName)
            } catch {
                if Task.isCancelled { return }
                self.status = .error(error.localizedDescription)
                NotificationService.shared.notifySFTP(success: false, name: String(localized: "Multiple files"))
            }
        }
    }

    func upload(from urls: [URL]) {
        guard !isTransferInFlight else {
            ToastManager.shared.show(String(localized: "Another transfer is already in progress"), preset: .warning, duration: 2.0)
            return
        }
        let regularFiles = urls.filter { url in
            guard url.isFileURL else { return false }
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
        guard !regularFiles.isEmpty else {
            self.status = .error(String(localized: "Only regular files can be uploaded via SFTP."))
            return
        }
        let shouldOverwrite = settings?.overwriteExistingFiles ?? AppSettings().overwriteExistingFiles
        let targetDir = currentPath

        isTransferInFlight = true
        status = .loading
        transferTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isTransferInFlight = false
                self.transferTask = nil
            }
            do {
                var seenNames: Set<String>
                if !shouldOverwrite {
                    if self.items.isEmpty {
                        let remoteItems = (try? await self.service.list(path: targetDir)) ?? []
                        seenNames = Set(remoteItems.map(\.name))
                    } else {
                        seenNames = Set(self.items.map(\.name))
                    }
                } else {
                    seenNames = []
                }

                var skippedCount = 0
                for url in regularFiles {
                    if Task.isCancelled { return }
                    let filename = url.lastPathComponent
                    if !shouldOverwrite && seenNames.contains(filename) {
                        skippedCount += 1
                        continue
                    }
                    seenNames.insert(filename)
                    self.status = .transferring(filename)
                    let target = Self.joinPOSIXPath(targetDir, component: filename)
                    try await self.service.upload(localURL: url, remotePath: target)
                }
                if Task.isCancelled { return }
                self.status = .idle
                self.refresh()
                let summaryName = skippedCount > 0
                    ? String(localized: "Uploaded with \(skippedCount) skipped")
                    : String(localized: "Multiple files")
                NotificationService.shared.notifySFTP(success: true, name: summaryName)
            } catch {
                if Task.isCancelled { return }
                self.status = .error(error.localizedDescription)
                NotificationService.shared.notifySFTP(success: false, name: String(localized: "Multiple files"))
            }
        }
    }
}
