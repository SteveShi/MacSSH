# MacSSH

[![License: MITNC-1.1](https://img.shields.io/badge/License-MITNC--1.1-red.svg)](LICENSE)

[English](README.md) | [简体中文](README.zh-CN.md)

`MacSSH` is a modern, fast, and native **SSH, SFTP, and Local Terminal client** handcrafted for macOS.

Built entirely with SwiftUI and Swift 6 strict concurrency for **macOS 26**, it features Metal-accelerated terminal rendering powered by the Ghostty emulator engine (`MactermKit`), robust SSH2 session handling via an isolated SPM package (`SSH2Kit`), cursor-following Liquid Glass command autocomplete (`TermCompleteKit`), a sandboxed Finder Sync Extension (`MacSSHFinderExtension`), and a persistent background terminal helper (`macsshd`) paired with a native command-line interface (`macssh-cli` / `macssh`).

![MacSSH Local Terminal with Cursor-Following Liquid Glass Autocomplete](docs/screenshots/local-terminal-autocomplete.png)

---

## 📸 Screenshots

### Remote SSH & Visual SFTP Inspector (Dark Mode)

![MacSSH Remote SSH Session and SFTP Inspector](docs/screenshots/ssh-sftp-inspector.png)

### Real-Time Host Telemetry & Warm Beige Cream Theme (Light Mode)

![MacSSH Light Mode with Real-Time Host System Monitor](docs/screenshots/ssh-system-monitor-light.png)

### Native Sidebar Settings & 110+ Curated Themes

| Terminal, Autocomplete & `macsshd` Settings | Curated Theme Picker |
| :---: | :---: |
| ![MacSSH Terminal Settings](docs/screenshots/settings-terminal.png) | ![MacSSH Theme Picker](docs/screenshots/theme-picker.png) |

---

## 🏛️ Architecture & Core Components

To deliver non-blocking responsiveness, resilient background task persistence, and clean module boundaries, `MacSSH` implements a **Multi-Channel & Client–Daemon Architecture**:

1. **Interactive Terminal Channel (PTY)**: Drives the interactive shell session via Ghostty and macOS native `/usr/bin/ssh` (with one-shot OpenSSH `SSH_ASKPASS` helpers for Keychain-stored passwords), rendering directly on the Metal GPU with full ANSI TrueColor, IME input support, semantic Shell Integration (OSC 7 / OSC 133 / OSC 2), and cursor-following command autocomplete (OSC 7502).
2. **Persistent Terminal Helper Daemon (`macsshd`)**: An on-demand background daemon that owns native POSIX pseudo-terminals (`forkpty` + `execve`), supports binary mismatch detection and one-click restart, and pairs a 256 KiB live replay ring with persistent disk scrollback history for seamless cold and warm session restoration.
3. **Transparent PTY Bridge & CLI (`macssh-cli` / `macssh`)**: A dual-purpose binary that bridges `GhosttySurfaceView` with `macsshd` in `cfmakeraw` mode (writing CRLF-normalized cold history directly while the login shell boots in parallel), while exposing a powerful command-line interface for scripts, Raycast/Alfred, and AI coding agents.
4. **Auxiliary Telemetry, SFTP & Completion Services**: Dedicated Swift actor-isolated `SSHSession` and `SFTPService` via `SSH2Kit` (wrapping `libssh2` and `AWS-LC`) handle directory browsing, file transfers, live remote SFTP path completions, and real-time host metrics without interfering with interactive terminal PTY traffic, alongside offline Fig CLI spec matching via `TermCompleteKit`.

```mermaid
flowchart TB
    subgraph Entry_Layer["System Entry & UI Layer (SwiftUI · macOS 26 Liquid Glass)"]
        FinderExt["MacSSHFinderExtension / NSServices (Open in MacSSH)"]
        MainWindow["Main Window & Titlebar Tab Bar"]
        LocalView["LocalTerminalView (Tabs & Split Panes)"]
        CompletionUI["TermCompleteKit Popup (Cursor-Following Liquid Glass)"]
        SettingsView["Sidebar Settings (Search, Language, Themes & CLI)"]
        Inspector["Right Inspector (SFTP & Telemetry Panels)"]
    end

    subgraph State_Layer["Core State & Services (@Observable)"]
        AppModel["AppModel (Global Navigation, URL Routing & Lifecycle)"]
        SessionTab["SessionTab (SSH) / LocalTerminalTab (Local)"]
        CompletionBridge["TerminalCompletionAttachment & MacSSHCompletionManager"]
        HistoryStore["SessionHistoryStore / Formatter (CRLF-Safe VT Disk Cache)"]
        DaemonClient["DaemonClient (IPC & Binary Mismatch Detection)"]
        SFTPVM["SFTPViewModel (Directory Navigator & Remote Paths)"]
        MonitorVM["TerminalSessionViewModel (Host Telemetry)"]
    end

    subgraph Terminal_Bridge["PTY Bridge & CLI Layer"]
        Bridge["macssh-cli bridge (Raw PTY + Direct CRLF History)"]
        CLI["macssh CLI (list / capture / send / new / kill / restart-daemon)"]
    end

    subgraph Daemon_Core["macsshd (Background Terminal Helper Daemon)"]
        Server["DaemonServer (macsshd.sock, 0700/0600 + Token Auth)"]
        Registry["SessionRegistry (Active / Detached Sessions)"]
        PTYSession["PTYSession (forkpty + 256KiB Replay Buffer)"]
    end

    subgraph Execution_Targets["Execution Targets & Offline Data"]
        LocalShell["Local Shells (zsh / bash / fish + OSC 7502 Hook)"]
        NativeSSH["macOS /usr/bin/ssh (One-Shot SSH_ASKPASS)"]
        SSH2Actor["SSH2Kit Actors (libssh2 SFTP & Telemetry)"]
        SpecDB["Offline Fig Spec SQLite DB & Shell History"]
    end

    %% UI & Entry to State
    FinderExt -->|"macssh://open-local"| AppModel
    MainWindow --> AppModel
    LocalView --> AppModel
    SettingsView --> DaemonClient
    Inspector --> SFTPVM
    Inspector --> MonitorVM
    CompletionUI <--> CompletionBridge

    %% State to Bridge, History & Completion
    AppModel --> SessionTab
    AppModel <--> HistoryStore
    SessionTab -->|"Local Tabs"| Bridge
    SessionTab -->|"SSH Tabs"| NativeSSH
    SessionTab <-->|"OSC 7502 & Key Hooks"| CompletionBridge
    CompletionBridge --> SpecDB
    CompletionBridge -->|"Remote Paths"| SFTPVM
    DaemonClient <-->|"Control Socket"| Server
    CLI <-->|"Command IPC"| Server

    %% Bridge & Daemon
    HistoryStore -.->|"Cold Restore / Seed"| Bridge
    HistoryStore -.->|"Warm Replay Seed"| Registry
    Bridge <-->|"Streaming IPC"| Server
    Server --> Registry --> PTYSession --> LocalShell

    %% Remote Aux Channel
    SFTPVM --> SSH2Actor
    MonitorVM --> SSH2Actor
```

---

## ⚡ Persistent Terminal Helper (`macsshd`)

`macsshd` is MacSSH's dedicated background helper daemon, designed to decouple local terminal execution from the graphical window lifecycle.

### Why `macsshd`?

- **Zero-Interrupt Detach & Reattach**: When you quit MacSSH (`Cmd+Q`), close a window, or restart for a Sparkle auto-update, your local terminal sessions are non-destructively **detached** rather than killed. Long-running tasks (`npm run dev`, `cargo watch`, `xcodebuild`, Docker containers, and interactive REPLs) continue running uninterrupted in the background.
- **256 KiB Raw VT Replay Ring Buffer**: `macsshd` maintains an in-memory 256 KiB circular output buffer for each session. When MacSSH relaunches or reattaches, the raw VT byte stream is replayed into Ghostty's parser to instantly reconstruct colors, cursor position, and scrollback history. It also sends `SIGWINCH` (`redrawForeground()`) to the foreground process group so full-screen TUI apps (Vim, Htop, Claude Code) redraw cleanly.
- **Anti-Truncation Paste Protection**: Large pastes and Bracketed Paste payloads that exceed macOS XNU kernel PTY limits (`TTYHOG` ~1022 bytes) are safely queued in `pendingInput` via `DispatchSourceWrite`, preventing data loss on `EAGAIN`.
- **Non-Blocking Process Reaping**: Uses `waitpid(pid, &status, WNOHANG)` polling on a dedicated dispatch queue, eliminating control-thread deadlocks.
- **On-Demand Lifecycle & Strict Security**: Communicates over a private Unix domain socket at `~/Library/Application Support/MacSSH/run/macsshd.sock` (mode `0600`, parent directory `0700`) with peer UID verification (`getpeereid`). Spawns automatically in an independent session (`POSIX_SPAWN_SETSID`) on demand, and gracefully shuts down after 30 seconds of idle time only when no sessions exist.

---

## 💻 Command-Line Interface (`macssh` / `macssh-cli`)

`macssh-cli` is embedded directly inside `MacSSH.app/Contents/MacOS/macssh-cli`. You can install the `macssh` symlink to `/usr/local/bin/macssh` (or `~/.local/bin/macssh`) with one click in **Settings → Terminal**, or manually:

```bash
sudo ln -sf "/Applications/MacSSH.app/Contents/MacOS/macssh-cli" /usr/local/bin/macssh
```

### Command Reference

| Command | Description | Example |
| :--- | :--- | :--- |
| `macssh list` (`ls`) | List all active and detached sessions | `macssh list` |
| `macssh capture <target>` | Print visible screen text as headless snapshot | `macssh capture 1` |
| `macssh capture <target> --full` | Print visible screen and full scrollback buffer | `macssh capture 1 --full` |
| `macssh capture <target> --last` | Print only the output of the last executed command | `macssh capture 1 --last` |
| `macssh send <target> ...` | Inject text and tmux-compatible keys into session | `macssh send 1 text "git status" key Enter` |
| `macssh new [--name] [--cwd] [-- cmd]` | Create a persistent background session | `macssh new --name "Build" --cwd ~/Repo` |
| `macssh kill <target>` | Terminate a running session (`SIGHUP` → `SIGKILL`) | `macssh kill 1` |
| `macssh detach <target>` | Detach attached clients without stopping session | `macssh detach 1` |
| `macssh status` | Check daemon PID, protocol version, binary mismatch state, and active session count | `macssh status` |
| `macssh restart-daemon` | Gracefully restart `macsshd` to apply app bundle updates and macOS permissions | `macssh restart-daemon` |
| `macssh ssh <[user@]host[:port]>` | Open or focus an SSH connection in MacSSH | `macssh ssh root@example.com` |

#### Key Vocabulary for `macssh send`

`macssh send` supports all standard `tmux send-keys` key names:
```text
Enter, Return, Tab, Escape, Esc, Space, BSpace, Backspace, Delete, DC, IC, Insert,
Up, Down, Right, Left, Home, End, PgUp, PgDn, F1-F12, C-<key>, M-<key>
```

#### Examples

```bash
# 1. Start a persistent background dev server
macssh new --name "WebDev" --cwd ~/Projects/my-app -- npm run dev

# 2. Check running sessions
macssh list
# Output:
# ID  NAME    PROCESS  PID    SIZE   STATE     DIRECTORY             KEY
# 1   WebDev  node     82140  80x24  detached  ~/Projects/my-app     a1b2c3d4...

# 3. Capture the dev server output from another script or terminal
macssh capture 1

# 4. Inject a Ctrl+C to stop it gracefully
macssh send 1 key C-c
```

---

## ✨ Core Features

- ⚡ **Metal-Accelerated VT (Ghostty 1.4.0)**: Powered by Ghostty v1.4.0 with 120Hz VSYNC-synchronized rendering, sub-millisecond latency, lossless scrollback compression, Mode 2031 color scheme synchronization, and OSC 8 link hover previews.
- 💎 **Native macOS 26 Liquid Glass UI**: Floating status bars, toasts, sidebar mode switchers, titlebar session tab bars, and inspector controls built with native SwiftUI `.glassEffect(_:in:)` and `GlassEffectContainer`.
- 🧠 **Cursor-Following Command Autocomplete (`TermCompleteKit`)**: Native Liquid Glass suggestion popup for both local terminals and remote SSH sessions. Combines an offline SQLite database of 700+ MIT-licensed Fig CLI specs (45,000+ subcommands, 115,000+ options) with local filesystem, Git, Docker, `package.json`, `Makefile`, `~/.ssh/config`, shell history, MacSSH snippets, saved SSH hosts, and live remote SFTP directory paths—backed by zero-fork zsh/bash/fish OSC 7502 integration, automatic silence during alt-screen TUIs / password prompts / CJK IME preedit, and one-click SHA-256 verified updates in **Settings → Terminal**.
- 📂 **Finder "Open in MacSSH" Integration**: Sandboxed Finder Sync Extension (`MacSSHFinderExtension`) for top-level right-click menus on folders and Finder backgrounds, backed by native macOS Services ("Services → Open in MacSSH"), folder "Open With", and Dock drag-and-drop.
- 🕰️ **Daemon-Compatible Local Terminal History**: Automatically persists local terminal VT scrollback across app restarts, daemon restarts, and reboots with fast UTF-8 CRLF-safe parsing, raw-mode CRLF restoration, and zero-overhead parallel shell startup.
- 🌐 **Native Sidebar Settings & In-App Language Switcher**: System Settings–style sidebar navigation with instant search, plus an in-app language selector (`Follow System`, `English`, `简体中文`) with one-click graceful restart.
- 🚦 **Program Status Protocol (OSC 7501 & OSC 9;4)**: Real-time sidebar badges, progress indicators, and native Toast alerts when CLI tools or AI coding agents finish, error, or wait for input.
- 🧊 **Background Tab GPU Resource Release**: Inactive terminal tabs automatically release Metal textures and framebuffers via `setOccluded`, restoring rendering in under 1ms when switched back.
- 🛡️ **Client–Daemon Session Persistence (`macsshd`)**: Local terminal sessions run in the background with binary mismatch detection and one-click restart in **Settings → Terminal** (or `macssh restart-daemon`); warm reattach replays the full 256 KiB screen state.
- 💻 **Automation CLI (`macssh`)**: Comprehensive command-line control for listing, capturing headless terminal output, sending keystrokes, spawning sessions, and restarting `macsshd`.
- 📦 **Background Sessions UI**: One-click "Detach Tab to Background" (`Cmd+Shift+D`), toolbar "Background Sessions" menu with live process badges, and instant reattachment.
- 🎨 **Curated Theme Ecosystem**: 110+ curated color schemes (Tokyo Night, Catppuccin, Dracula, Nord, Gruvbox, One Dark, Solarized, Warm Beige Cream, and Slate Dark) with adaptive Dark/Light system pairing and instant live reloading.
- 🪄 **Native Shell Integration & Productivity HUD**:
  - **OSC 7 Working Directory Tracking**: Automatically synchronizes the right SFTP Inspector to the active remote shell directory.
  - **OSC 0 / OSC 2 Title Updates**: Dynamic window and tab titles driven by shell processes.
  - **Zero-Dependency Toast HUD**: Floating status toasts alerting command completion time and exit codes for long-running commands (>=5s), paired with background system notifications.
- 🔀 **Split Panes & Local Shells**: Multi-directional split panes (horizontal & vertical) with independent PTY lifecycles, plus native local macOS shell tabs.
- 📊 **Real-time Host System Monitoring**: Full-width capsule progress indicators for CPU, memory, swap, disk, network throughput, and load averages.
- 📁 **Visual SFTP Inspector**: Integrated sidebar file manager supporting recursive transfers, drag-and-drop uploads, and directory navigation.
- 🛡️ **Dual-Channel Concurrency Isolation**: Built on Swift 6 strict concurrency, completely separating interactive terminal PTY traffic from background SFTP and telemetry tasks.
- 🔑 **Keychain Security & Robust Key Handling**: Seamless `.pub` to private key resolution, secure macOS Keychain integration, one-shot `SSH_ASKPASS` password helpers, and StrictHostKeyChecking trust prompts.
- 🔄 **Sparkle 2.x Auto-Updates**: Secure, seamless in-app update checks signed with EdDSA keys.

---

## 🛠️ Build from Source

### Prerequisites

1. **macOS 26.0+** running on Apple Silicon (`arm64`).
2. **Xcode 26+** with macOS 26 SDK and Swift 6.0+.
3. **Tuist**: Ensure Tuist is installed (`mise install tuist` or `curl -fsSL https://get.tuist.io | bash`).

### Generating & Building Project

```bash
# 1. Clone repository
git clone https://github.com/SteveShi/MacSSH.git
cd MacSSH

# 2. Generate workspace via Tuist
tuist generate --no-open

# 3. Build via xcodebuild
xcodebuild -workspace MacSSH.xcworkspace -scheme MacSSH -configuration Debug build
```

---

## 📄 License

`MacSSH` is released under the [MIT + No Capture License (MITNC-1.1)](LICENSE).
