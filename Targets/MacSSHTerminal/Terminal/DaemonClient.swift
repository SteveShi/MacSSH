import Darwin
import Foundation

public enum CLISymlinkError: LocalizedError, Sendable {
    case executableNotFound
    case symlinkCreationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .executableNotFound:
            return String(localized: "Could not locate macssh-cli inside the application bundle.")
        case .symlinkCreationFailed(let reason):
            return reason
        }
    }
}

public struct DaemonStatus: Sendable, Equatable {
    public let protocolVersion: UInt32
    public let pid: Int32
    public let activeSessionCount: Int
    public let runningExecutablePath: String?
    public let expectedExecutablePath: String?
    public let isBinaryMismatched: Bool

    public init(
        protocolVersion: UInt32,
        pid: Int32,
        activeSessionCount: Int,
        runningExecutablePath: String?,
        expectedExecutablePath: String?,
        isBinaryMismatched: Bool
    ) {
        self.protocolVersion = protocolVersion
        self.pid = pid
        self.activeSessionCount = activeSessionCount
        self.runningExecutablePath = runningExecutablePath
        self.expectedExecutablePath = expectedExecutablePath
        self.isBinaryMismatched = isBinaryMismatched
    }
}

@MainActor
public final class DaemonClient {
    public static let shared = DaemonClient()

    private nonisolated let ioQueue = DispatchQueue(
        label: "com.steveshi.macssh.daemon-client",
        qos: .utility
    )

    private init() {}

    private nonisolated func runBlocking<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                continuation.resume(returning: work())
            }
        }
    }

    nonisolated private static func buildStatus(from response: DaemonControlResponse) -> DaemonStatus? {
        guard case .pong(let version, let pid, let count, let reportedIdentity) = response else {
            return nil
        }
        let expectedPath = DaemonPaths.resolveExecutable(named: "macsshd").map { DaemonPaths.canonicalPath($0) }
        let expectedIdentity = expectedPath.flatMap { DaemonPaths.binaryIdentity(atPath: $0) }
        let runningProcessPath = DaemonPaths.processExecutablePath(pid: pid)
        let runningPath = reportedIdentity?.executablePath ?? runningProcessPath
        let mismatched = DaemonPaths.evaluateBinaryMismatch(
            reportedIdentity: reportedIdentity,
            expectedIdentity: expectedIdentity,
            runningProcessPath: runningProcessPath,
            expectedExecutablePath: expectedPath
        )
        return DaemonStatus(
            protocolVersion: version,
            pid: pid,
            activeSessionCount: count,
            runningExecutablePath: runningPath,
            expectedExecutablePath: expectedPath,
            isBinaryMismatched: mismatched
        )
    }

    /// Queries `macsshd` status and binary mismatch state without autostarting it.
    public func status() async -> DaemonStatus? {
        await runBlocking {
            guard let response = try? UnixSocketWire.sendOneShotRequest(.ping, autostart: false) else {
                return nil
            }
            return Self.buildStatus(from: response)
        }
    }

    /// Pings `macsshd` without autostarting it. Returns `(pid, activeSessionCount)` if running.
    public func ping() async -> (pid: Int32, activeSessionCount: Int)? {
        guard let currentStatus = await status() else { return nil }
        return (currentStatus.pid, currentStatus.activeSessionCount)
    }

    /// Stops any running `macsshd` instance, starts a fresh one, and returns its updated status.
    public func restartDaemon() async throws -> DaemonStatus {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                do {
                    var currentPID: Int32?
                    if let pingResponse = try? UnixSocketWire.sendOneShotRequest(.ping, autostart: false),
                       case .pong(_, let pid, _, _) = pingResponse {
                        currentPID = pid
                    }
                    try UnixSocketWire.shutdownDaemonIfRunning(knownPID: currentPID)
                    let freshResponse = try UnixSocketWire.sendOneShotRequest(.ping, autostart: true)
                    guard let freshStatus = Self.buildStatus(from: freshResponse) else {
                        throw DaemonWireError.invalidFrame
                    }
                    continuation.resume(returning: freshStatus)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Lists all active sessions in `macsshd`.
    public func listSessions(autostart: Bool = false) async -> [DaemonSessionSummary] {
        await runBlocking {
            guard let response = try? UnixSocketWire.sendOneShotRequest(.listSessions, autostart: autostart) else {
                return []
            }
            if case .sessionList(let sessions) = response {
                return sessions
            }
            return []
        }
    }

    /// Terminates and removes a session in `macsshd`.
    public func closeSession(target: String) async {
        await runBlocking {
            _ = try? UnixSocketWire.sendOneShotRequest(
                .closeSession(target: target, exactMatchOnly: true),
                autostart: false
            )
        }
    }

    /// Detaches any attached client from a session in `macsshd` while keeping the shell alive.
    public func detachSession(target: String) async {
        await runBlocking {
            _ = try? UnixSocketWire.sendOneShotRequest(
                .detachSession(target: target, exactMatchOnly: true),
                autostart: false
            )
        }
    }

    /// Updates custom key-value attributes on a session in `macsshd`.
    public func setAttributes(target: String, attributes: [String: String]) async {
        await runBlocking {
            _ = try? UnixSocketWire.sendOneShotRequest(
                .setAttributes(target: target, attributes: attributes, exactMatchOnly: true),
                autostart: false
            )
        }
    }

    /// Builds the `macssh-cli bridge` command string for `GhosttySurfaceConfiguration.command`.
    nonisolated public static func bridgeCommand(
        sessionKey: String,
        title: String,
        workingDirectory: String?,
        shell: String? = nil,
        historyTabID: UUID? = nil,
        historyLineLimit: Int? = nil
    ) -> String? {
        guard let cliPath = DaemonPaths.resolveExecutable(named: "macssh-cli") else {
            return nil
        }
        var args: [String] = [
            ShellQuoting.quote(cliPath),
            "bridge",
            "--session", ShellQuoting.quote(sessionKey),
            "--name", ShellQuoting.quote(title)
        ]
        if let cwd = workingDirectory, !cwd.isEmpty {
            args.append("--cwd")
            args.append(ShellQuoting.quote(cwd))
        }
        if let shell, !shell.isEmpty {
            args.append("--shell")
            args.append(ShellQuoting.quote(shell))
        }
        if let historyTabID {
            args.append("--history-tab")
            args.append(ShellQuoting.quote(historyTabID.uuidString))
            if let historyLineLimit {
                args.append("--history-limit")
                args.append(String(min(max(historyLineLimit, 100), 50_000)))
            }
        }
        return args.joined(separator: " ")
    }

    // MARK: - CLI Symlink Management

    /// Returns the currently installed symlink path (`/usr/local/bin/macssh` or `~/.local/bin/macssh`)
    /// if it resolves directly to the bundled `macssh-cli` executable.
    nonisolated public func installedCLISymlinkPath() -> String? {
        let fm = FileManager.default
        let candidates = [
            "/usr/local/bin/macssh",
            (NSHomeDirectory() as NSString).appendingPathComponent(".local/bin/macssh")
        ]
        guard let expectedTarget = DaemonPaths.resolveExecutable(named: "macssh-cli") else {
            return nil
        }
        let resolvedExpected = URL(fileURLWithPath: expectedTarget).resolvingSymlinksInPath().path
        for path in candidates {
            if (try? fm.destinationOfSymbolicLink(atPath: path)) != nil {
                let resolvedLink = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                if resolvedLink == resolvedExpected && fm.isExecutableFile(atPath: resolvedLink) {
                    return path
                }
            }
        }
        return nil
    }

    /// Installs the `macssh` symlink pointing to `macssh-cli`.
    /// Tries `/usr/local/bin/macssh` first; falls back to `~/.local/bin/macssh` on permission error.
    nonisolated public func installCLISymlink() -> Result<String, Error> {
        guard let cliPath = DaemonPaths.resolveExecutable(named: "macssh-cli") else {
            return .failure(CLISymlinkError.executableNotFound)
        }

        let primaryDir = "/usr/local/bin"
        let primaryPath = "/usr/local/bin/macssh"

        if tryInstallSymlink(target: cliPath, at: primaryPath, directory: primaryDir) {
            return .success(primaryPath)
        }

        let fallbackDir = (NSHomeDirectory() as NSString).appendingPathComponent(".local/bin")
        let fallbackPath = (fallbackDir as NSString).appendingPathComponent("macssh")

        if Self.installSymlinkAtomically(target: cliPath, at: fallbackPath, directory: fallbackDir) {
            return .success(fallbackPath)
        }
        return .failure(CLISymlinkError.symlinkCreationFailed("Failed to create symlink at \(fallbackPath) (refused to overwrite non-symlink or lacked permission)."))
    }

    nonisolated static func installSymlinkAtomically(target: String, at linkPath: String, directory: String) -> Bool {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory) {
            do {
                try fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
            } catch {
                return false
            }
        }
        var st = stat()
        if Darwin.lstat(linkPath, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFLNK else {
                return false
            }
        } else if errno != ENOENT {
            return false
        }
        let tempName = ".macssh.symlink.\(UUID().uuidString)"
        let tempPath = (directory as NSString).appendingPathComponent(tempName)
        _ = Darwin.unlink(tempPath)
        do {
            try fm.createSymbolicLink(atPath: tempPath, withDestinationPath: target)
        } catch {
            return false
        }
        if Darwin.rename(tempPath, linkPath) != 0 {
            _ = Darwin.unlink(tempPath)
            return false
        }
        return true
    }

    nonisolated private func tryInstallSymlink(target: String, at linkPath: String, directory: String) -> Bool {
        Self.installSymlinkAtomically(target: target, at: linkPath, directory: directory)
    }
}
