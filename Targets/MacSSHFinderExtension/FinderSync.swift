import Cocoa
import FinderSync

final class FinderSync: FIFinderSync {
    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: "")
        switch menuKind {
        case .contextualMenuForItems, .contextualMenuForContainer, .toolbarItemMenu:
            let title = NSLocalizedString(
                "Open in MacSSH",
                bundle: Bundle(for: FinderSync.self),
                comment: "Finder context menu item to open the selected folder in MacSSH"
            )
            let item = NSMenuItem(
                title: title,
                action: #selector(openInMacSSH(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: title)
            menu.addItem(item)
        default:
            break
        }
        return menu
    }

    // FinderSync invokes menu item actions on its private XPC background queue rather than
    // the main thread. Using `@objc nonisolated` (instead of `@IBAction`, which infers
    // `@MainActor` under Swift 6) prevents a SIGTRAP main-executor assertion crash on click
    // while reading `selectedItemURLs()` / `targetedURL()` synchronously before the RPC ends.
    @objc nonisolated func openInMacSSH(_ sender: AnyObject?) {
        let controller = FIFinderSyncController.default()
        let rawTarget: URL?
        if let selected = controller.selectedItemURLs(), let first = selected.first {
            rawTarget = first
        } else {
            rawTarget = controller.targetedURL()
        }
        guard let targetURL = rawTarget else { return }

        let directoryURL: URL
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDirectory) {
            directoryURL = isDirectory.boolValue ? targetURL : targetURL.deletingLastPathComponent()
        } else if !targetURL.hasDirectoryPath, !targetURL.pathExtension.isEmpty {
            directoryURL = targetURL.deletingLastPathComponent()
        } else {
            directoryURL = targetURL
        }

        var components = URLComponents()
        components.scheme = "macssh"
        components.host = "open-local"
        components.queryItems = [
            URLQueryItem(name: "path", value: directoryURL.path)
        ]
        guard let openURL = components.url else { return }
        NSWorkspace.shared.open(openURL)
    }
}
