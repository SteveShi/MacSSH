import AppKit
import Foundation

@MainActor
final class MacSSHAppDelegate: NSObject, NSApplicationDelegate {
    private weak var model: AppModel?
    private weak var settings: AppSettings?
    private var pendingURLs: [URL] = []
    private var lastHandledURL: URL?
    private var lastHandledURLAt: Date = .distantPast

    func attach(model: AppModel, settings: AppSettings) {
        self.model = model
        self.settings = settings
        guard !pendingURLs.isEmpty else { return }
        let queued = pendingURLs
        pendingURLs.removeAll()
        for url in queued {
            handleIncomingURL(url)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard let model else { return }
        model.saveLocalSessionsHistory(settings: settings ?? AppSettings(), force: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            handleIncomingURL(url)
        }
    }

    @objc func openDirectoryFromService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = (pboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []

        if let first = urls.first {
            handleIncomingURL(first)
            return
        }

        let legacyFilenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        if let paths = pboard.propertyList(forType: legacyFilenamesType) as? [String],
           let firstPath = paths.first,
           !firstPath.isEmpty {
            handleIncomingURL(URL(fileURLWithPath: firstPath))
            return
        }

        if let text = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            let candidateURL = URL(fileURLWithPath: text)
            handleIncomingURL(candidateURL)
        }
    }

    func handleIncomingURL(_ url: URL) {
        let now = Date()
        if lastHandledURL == url && now.timeIntervalSince(lastHandledURLAt) < 0.4 {
            return
        }
        lastHandledURL = url
        lastHandledURLAt = now

        if let model {
            model.handleURL(url)
        } else {
            pendingURLs.append(url)
        }
    }
}

enum FinderExtensionManager {
    static let extensionBundleID = "com.steveshi.macssh.finder-extension"

    enum Status: Equatable, Sendable {
        case enabled
        case disabled
        case notInstalled
    }

    static func currentStatus() -> Status {
        guard let output = runPluginkit(["-m", "-i", extensionBundleID]) else {
            return .notInstalled
        }
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.contains(extensionBundleID) else { continue }
            if trimmed.hasPrefix("+") {
                return .enabled
            }
            return .disabled
        }
        return .notInstalled
    }

    @discardableResult
    static func enableExtension() -> Status {
        if let appexURL = Bundle.main.builtInPlugInsURL?.appendingPathComponent("MacSSHFinderExtension.appex"),
           FileManager.default.fileExists(atPath: appexURL.path) {
            _ = runPluginkit(["-a", appexURL.path])
        }
        _ = runPluginkit(["-e", "use", "-i", extensionBundleID])
        return currentStatus()
    }

    @MainActor
    static func openExtensionsSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.ExtensionsPreferences",
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    private static func runPluginkit(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
