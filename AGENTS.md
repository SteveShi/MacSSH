# MacSSH

Native macOS SSH & SFTP client (Swift 6.0, macOS 26.0, arm64). Source lives under `Targets/` (`MacSSHApp`, `MacSSHCore`, `MacSSHTerminal`, `MacSSHDaemonShared`, `MacSSHDaemon`, `MacSSHCLI`, `MacSSHTests`).

## Commands

- Project generation (edit `Project.swift`, never `MacSSH.xcodeproj` or `MacSSH.xcworkspace`):
  `tuist generate --no-open`
- Invariant lint (menu placement, appearance single source of truth, window frame guardrails, settings wiring, manifest/changelog sync, localization JSON, SSH security, test/SwiftUI hygiene):
  `python3 scripts/check_invariants.py`
- Build & unit tests:
  `xcodebuild -project MacSSH.xcodeproj -scheme MacSSH -destination platform=macOS test`

## Release Trigger

Pushing a `CHANGELOG.md` update to `main` triggers `.github/workflows/release.yml`, which extracts the top `## [x.y.z]` and `### Chinese` sections, builds arm64 ZIP/DMG, generates the Sparkle appcast, publishes the GitHub Release, and updates the Homebrew tap.

## Domain Judgment Calls (Not Caught by Lints)

- **Local terminal daemon bridge (`macsshd` / `macssh-cli`)**: `GhosttySurfaceView` launches `macssh-cli bridge --session <key>` so local shells survive GUI restarts without patching `MactermKitCore.xcframework`. Keep daemon/bridge I/O non-blocking with bounded reads (`64 KiB` turns), `NonBlockingByteQueue` backpressure, and `ReplayRingBuffer` so flood output (`yes` + `Ctrl+C`) never stalls input.
- **Surface & PTY ownership**: PTY file descriptors belong to `MactermKit` or `macsshd` (never close them manually). Cache `GhosttySurfaceView` on tab models to survive SwiftUI rebuilds, clear `cachedSurface` on reconnect, and call `setOccluded(true/false)` on tab switch to release background GPU memory.
- **Localization & credentials**: Route all user-visible copy through `String(localized:)` + `Localizable.xcstrings`. Keep passwords and sync secrets exclusively in Keychain (never `UserDefaults` or >`0600` files).
- **Rejected dependencies**: Do not add iOS-only toast/HUD packages (`SPIndicator`) or external `bash-preexec` scripts (Ghostty handles OSC 7/133/2 natively). Keep `Themes.json` curated instead of bundling the entire upstream iTerm2 scheme repository.
