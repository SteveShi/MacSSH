## [2.6.4] - 2027-01-02

### Changed
- **Unified Data & Sync Settings (`DataSyncSettingsPane`)**: Merged the separate **Data** and **Sync** settings tabs into a single **Data & Sync** category with unified backup/restore, sync provider selection, and encryption controls.
- **Unified Backup & Sync Bundle (Connections + Snippets)**: Upgraded local JSON backup/restore (`macssh-backup.json`) and cloud/folder sync (`macssh-sync.json`) to schema v2 covering both SSH connections and command snippets (`MacSSHDataBundle` / `DataBundleCodec`), while remaining backwards-compatible with legacy connections-only `connections.json` files (including preserving existing snippets when replacing connections from a legacy file). Clearly discloses in the UI that Keychain passwords and private key files are never exported or synced.
- **Replaced Dropbox Static Token Sync with Sync Folder Backend**: Removed the broken static-token Dropbox sync implementation (whose manually generated tokens expire after 4 hours) and introduced a **Sync Folder** provider (`FolderSyncService`) that atomically reads and writes `macssh-sync.json` in any local or cloud-synced directory (iCloud Drive, Dropbox desktop folder, OneDrive, Syncthing, etc.), with optional PBKDF2-HMAC-SHA256 + AES-GCM encryption and independent per-provider sync timestamps and status tracking alongside **GitHub Gist**.

---

### Chinese
### 变更
- **整合「数据与同步」设置页（`DataSyncSettingsPane`）**：将原有的「数据」与「同步」两个独立设置选项卡合并为单一「数据与同步」面板，统一管理本地备份恢复、同步方式切换与加密配置。
- **统一数据备份与同步格式（SSH 连接 + 命令片段）**：将本地导入/导出（`macssh-backup.json`）与云端/文件夹同步（`macssh-sync.json`）升级为 schema v2 统一数据信封（`MacSSHDataBundle` / `DataBundleCodec`），同时涵盖 SSH 连接配置与命令片段，并完整兼容旧版仅含连接的 `connections.json`（使用旧版文件执行「全部替换」时保留现有命令片段不被误删）；界面实时显示数据条数并明确提示不包含 Keychain 密码与私钥文件内容。
- **移除 Dropbox 静态 Token 同步并新增「同步文件夹」后端**：移除因官方 4 小时强制过期而无法长期使用的 Dropbox 静态 Token 方案，新增通用「同步文件夹」同步方式（`FolderSyncService`），支持任选 iCloud 云盘、Dropbox 客户端目录、OneDrive 或 Syncthing 目录原子读写 `macssh-sync.json`，与 **GitHub Gist** 共享可选端到端加密，并按同步方式各自独立记录最近同步时间与明确状态（上传/下载成功或失败）。

---
## [2.6.3] - 2026-12-31

### Fixed
- **Finder Extension Click Crash (Swift 6 MainActor Assertion)**: Changed `FinderSync.openInMacSSH(_:)` from `@IBAction` (which implicitly infers `@MainActor` under Swift 6) to `@objc nonisolated`, eliminating the `SIGTRAP` main-queue executor assertion crash when `FinderSync.framework` invokes menu actions on its background XPC queue. Added sandbox-safe directory fallback (`hasDirectoryPath`) and short-window URL deduplication across `MacSSHAppDelegate` and SwiftUI `.onOpenURL` so a single click never opens duplicate local terminal tabs.
- **Finder Services Menu Registration & Settings Guidance**: Added `<key>NSRequiredContext</key><dict/>` and removed the conflicting `NSSendTypes` entry in `Info.plist` so "Services → Open in MacSSH" appears by default for Finder folders, added `NSFilenamesPboardType` pasteboard fallback in `openDirectoryFromService`, and clarified in **Settings → General** that macOS manages Finder Sync Extensions under **Login Items & Extensions → File Providers**.

---

### Chinese
### 修复
- **访达右键「在 MacSSH 中打开」点击崩溃（Swift 6 主线程断言）**：将 `FinderSync.openInMacSSH(_:)` 从隐式推断 `@MainActor` 的 `@IBAction` 改为 `@objc nonisolated`，彻底修复 `FinderSync.framework` 在 XPC 后台队列回调时触发主队列断言导致的 `SIGTRAP` 崩溃与无响应；同步补充沙盒目录判断兜底，并对 `MacSSHAppDelegate` 与 SwiftUI `.onOpenURL` 的入站 URL 做去重，避免单次点击打开双标签页。
- **访达「服务」菜单未显示与设置指引**：在 `Info.plist` 的 `NSServices` 补齐 `NSRequiredContext = {}` 并移除冲突的 `NSSendTypes`，确保右键文件夹默认显示「服务 → 在 MacSSH 中打开」，补充 `NSFilenamesPboardType` 粘贴板兜底，并在「设置 → 通用」明确提示 macOS 的访达同步扩展位于「系统设置 → 通用 → 登录项与扩展 → 文件提供程序」。

---
## [2.6.2] - 2026-12-31

### Fixed
- **Local Terminal Session History Persistence & Raw-Mode Restore Regression**: Fixed a critical v2.6.1 regression where Swift's `String.split(separator: "\n")` treated Ghostty VT output's CRLF (`\r\n`) line endings as a single grapheme cluster (`Character("\r\n") != Character("\n")`), collapsing entire scrollback buffers into 1 line (or dropping them entirely when starting with `Last login:`) and deleting saved history on every save. Replaced line splitting in `SessionHistoryFormatter` with a UTF-8 `0x0A` scanner that strips trailing `\r`, extended `stripANSI` to handle full ECMA-48 CSI parameter/intermediate bytes (including SGR colon subparameters), anchored trailing-window restoration to the last real content line, and added `useCRLF: true` for raw-mode `BridgeRunner` and `macsshd` replay buffer seeding to eliminate staircase rendering.
- **Daemon Restart, Async Flush & Window-Closed Termination History Guardrails**: Passed `restoreHistory: true` when restarting local tabs after `macsshd` restart so scrollback is preserved instead of overwritten by a blank prompt, flushed queued `SessionHistoryStore` async snapshots before forced synchronous saves, and wired `MacSSHAppDelegate.applicationWillTerminate(_:)` so quitting after closing the main window still persists terminal history.

---

### Chinese
### 修复
- **本地终端会话历史保存失效与 raw-mode 恢复错位回归**：修复 v2.6.1 引入的致命回归——Ghostty VT 导出文本以 `\r\n`（CRLF）分行，而 Swift 标准库 `String.split(separator: "\n")` 将 `\r\n` 视为单个字符簇（不等于 `"\n"`），导致整段滚屏被合并为 1 行（首行含 `Last login:` 时更会被整段过滤为空）并在每次保存时触发清理删除磁盘历史。现改用基于 UTF-8 `0x0A` 并剥离行尾 `\r` 的单遍切行器，补全 `stripANSI` 对 ECMA-48 CSI 字节（含冒号子参数 SGR）的解析，将恢复窗口锚定至最后一个有效内容行，并在 `BridgeRunner` 与 `macsshd` 回放环预置中显式输出 `\r\n` 消除 raw-mode 阶梯错位。
- **守护进程重启、异步落盘与关窗退出历史保护**：重启 `macsshd` 后重建本地标签页时传入 `restoreHistory: true` 保留滚屏历史；强制同步保存前先排空 `SessionHistoryStore` 后台队列消除竞态覆盖；在 `MacSSHAppDelegate.applicationWillTerminate(_:)` 中补充退出强存兜底，确保关闭主窗口后再退出应用仍完整落盘历史。

---
## [2.6.1] - 2026-12-31

### Added
- **In-App Language Selector**: Added a native language selector (`Follow System`, `English`, `简体中文`) at the top of **Settings → General**, syncing the app-domain `AppleLanguages` preference (without leaking `NSGlobalDomain`), applying SwiftUI `.environment(\.locale, ...)` across main and settings scenes, indexing language keywords in Settings search, and providing a one-click **Restart Now** action that saves terminal history and tabs before relaunching.

### Fixed
- **Autocomplete Popup Positioning & Stability (`TermCompleteKit` 1.0.1)**: Replaced stale `NSHostingView.fittingSize` reads and implicit AppKit downward panel resizing (`sizingOptions = []`) with deterministic height metrics and a hysteresis-preserving geometry solver (`CompletionPopupLayout`). The popup now locks above/below placement per cursor row using maximum panel height so candidate count changes never flip or clip behind the macOS Dock, anchors horizontally to the active token start to eliminate per-keystroke jitter, increases local OSC 7502 settle debounce to `35ms` for multi-line/right prompts (Starship/Powerlevel10k), and dismisses cleanly on window resign, resize, or close.
- **Fast Terminal Session History & Startup Loading**: Eliminated the redundant `macssh-cli restore-exec` child process and double-PTY history pumping on cold daemon starts—`macsshd` now launches the login shell immediately in parallel while `BridgeRunner` writes restored history directly to the terminal and `macsshd` seeds the 256 KiB replay ring for warm reattaches. Replaced `NSRegularExpression` and `O(N²)` leading-blank trimming in `SessionHistoryFormatter` with a single-pass UTF-8 ANSI/OSC scanner, sped up cold `macsshd` autostart polling (`10ms` initial backoff), offloaded non-exit history saves and SQLite completion database warmup off `@MainActor`, added TTL caching for custom snippet/host completion providers, and upgraded `TermCompleteKit` shell history to `(mtime, size)`-cached trailing-256 KiB reads.

---

### Chinese
### 新增
- **应用内语言选择器**：在「设置 → 通用」顶部新增语言选择器（跟随系统 / English / 简体中文），仅在应用持久化域同步 `AppleLanguages`（不穿透读取系统 `NSGlobalDomain`），在主窗口与设置窗口注入 `.environment(\.locale, ...)`，支持设置搜索检索，并在切换语言后提供「立即重启」一键保存终端历史与标签页并平滑重启生效。

### 修复
- **命令补全浮窗位置跳动与遮挡 Dock（升级 `TermCompleteKit` 1.0.1）**：禁用 `NSHostingView` 隐式向下撑开面板（`sizingOptions = []`），改为基于确定性行高与迟滞几何求解器（`CompletionPopupLayout`）精确布局。首次弹出即按最大高度决定上方/下方并在同一光标行锁定方向，彻底消除候选数变化时的上下剧烈跳动与底部探入 Dock；X 轴锚定当前词元起点并锁定，消除逐字横移；本地 OSC 7502 防抖调整为 `35ms` 适配多行与右侧提示符（Starship/Powerlevel10k）重绘，并在窗口失焦、缩放或关闭时自动收起。
- **终端历史记录与启动加载极速优化**：移除 `macsshd` 冷启动时的额外 `macssh-cli restore-exec` 子进程与双 PTY 串行泵送，改为守护进程立即并行启动登录 Shell 并预置末尾 256 KiB 回放环，`BridgeRunner` 直接将历史写入终端，大幅缩短冷恢复等待；`SessionHistoryFormatter` 用单遍 UTF-8 字节扫描器替换双遍正则与 `O(N²)` 头部空行删除；缩短 `macsshd` 冷启动连接轮询退避至 `10ms`；将非退出历史落盘与 SQLite 补全库初始化移出 `@MainActor`，为自定义主机/代码片段补全增加短 TTL 缓存，并在 `TermCompleteKit` 中改为按 `(mtime, size)` 缓存与尾部 256 KiB 偏移读取 Shell 历史。

---
## [2.6.0] - 2026-12-30

### Added
- **Native Terminal Command Autocomplete Popup (`TermCompleteKit`)**: Added a cursor-following macOS 26 Liquid Glass autocomplete floating panel for both local terminals and remote SSH sessions. Bundles an offline SQLite database compiled from 700+ MIT-licensed Fig CLI specs (45,000+ subcommands, 115,000+ options) alongside native local filesystem, Git, Docker, `package.json`, `Makefile`, `~/.ssh/config`, shell history, MacSSH snippets, saved SSH hosts, and live remote SFTP directory path completions. Includes zero-fork zsh/bash/fish OSC 7502 shell integration, automatic silence guards for alternate-screen TUIs (`vim`/`htop`), password prompts (secure input), and CJK IME composition, plus master toggles and one-click SHA-256 verified database updates in **Settings → Terminal**.
- **Finder "Open in MacSSH" Integration**: Added a sandboxed Finder Sync Extension (`MacSSHFinderExtension`) for top-level right-click menus on folders and Finder window backgrounds, backed by native macOS `NSServices` ("Services → Open in MacSSH"), folder "Open With" / Dock drag-and-drop support, and a status & one-click enable guide in **Settings → General**. Updated release packaging to inside-out ad-hoc signing so extension sandbox entitlements remain intact without requiring a paid Developer ID.

---

### Chinese
### 新增
- **原生终端命令提示浮窗（`TermCompleteKit`）**：为本地终端与远程 SSH 会话新增跟随光标的 macOS 26 Liquid Glass 命令自动补全浮窗。内置基于开源 MIT Fig 规范离线编译的 SQLite 命令库（700+ 常用 CLI、4.5 万+ 子命令、11.5 万+ 选项），融合本地/远端 SFTP 路径、Git、Docker、`package.json`、`Makefile`、`~/.ssh/config`、Shell 历史、MacSSH 代码片段与已保存主机补全；本地终端支持零 fork 的 zsh/bash/fish OSC 7502 精准同步，并自动避让全屏 TUI（`vim`/`htop`）、密码输入与中文 IME 拼字；在「设置 → 终端」提供功能开关、Shell 钩子开关及一键 SHA-256 校验在线更新命令库按钮。
- **访达右键「在 MacSSH 中打开」**：新增带 App Sandbox 权限的 Finder Sync 扩展（支持右键文件夹与访达空白处一级菜单），同时提供原生 `NSServices`（「服务 → 在 MacSSH 中打开」）与文件夹打开方式/拖放至 Dock 兜底，并在「设置 → 通用」内置扩展状态检测与一键启用引导；发布打包同步升级为由内而外签名以完整保留扩展沙盒权限（无需付费开发者签名）。

---
## [2.5.8] - 2026-12-30

### Changed
- **Native macOS 26 Liquid Glass Controls**: Migrated floating and navigation chrome—including Toast overlays (`ToastView`), SSH and local floating status bars (`TerminalStatusBar`), sidebar mode switcher (`LiquidGlassIconPicker`), titlebar session tab bar (`TitlebarSessionTabBar`), and inspector segmented picker (`InspectorContentView`)—from hand-drawn capsules and `.ultraThinMaterial` to native SwiftUI `.glassEffect(_:in:)` and `GlassEffectContainer` with `.glassEffectID` morphing. Removed the redundant navigation toolbar glass shell via `.sharedBackgroundVisibility(.hidden)` and decoupled sidebar list row selection (`SidebarSelectionCapsule`) from glass surfaces to preserve content-layer contrast across both dark Slate and light warm-beige themes.

---

### Chinese
### 变更
- **原生 macOS 26 Liquid Glass 控件升级**：将悬浮与导航控制层——包括顶部 Toast 提示（`ToastView`）、SSH 与本地底部悬浮状态栏（`TerminalStatusBar`）、侧栏模式切换器（`LiquidGlassIconPicker`）、标题栏会话标签栏（`TitlebarSessionTabBar`）及右侧检查器分段切换器（`InspectorContentView`）——从手绘胶囊与 `.ultraThinMaterial` 迁移至 SwiftUI 原生 `.glassEffect(_:in:)` 与 `GlassEffectContainer`（支持 `.glassEffectID` 液态融合切换）；同时为标题栏导航区补齐 `.sharedBackgroundVisibility(.hidden)` 消除双层玻璃外壳，并将侧栏列表行选中态解耦为非玻璃胶囊（`SidebarSelectionCapsule`），兼顾深色 Slate 与浅色暖米色主题的文字清晰度。

---
## [2.5.7] - 2026-12-29

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.39 and MactermKit version 1.0.40.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.39，MactermKit 至版本 1.0.40。

---
## [2.5.6] - 2026-12-29

### Added
- **`macsshd` Binary Mismatch Detection & One-Click Restart**: Added startup binary identity fingerprinting (`DaemonBinaryIdentity`) and graceful `.shutdown` RPC to `macsshd` (with backwards-compatible `.pong` decoding and PID-verified `SIGTERM`/`SIGKILL` fallback for older daemons). MacSSH now warns on launch when the running background daemon differs from the current app bundle, adds a **Restart** button with active-session confirmation and live status/PID indicator in **Settings → Terminal**, and adds `macssh restart-daemon` plus mismatch diagnostics in `macssh status`.

---

### Chinese
### 新增
- **`macsshd` 二进制版本不一致检测与一键重启**：为 `macsshd` 增加启动时二进制指纹（`DaemonBinaryIdentity`）与平滑关闭请求（`.shutdown`），并兼容旧版 `.pong` 响应及带进程校验的 `SIGTERM`/`SIGKILL` 兜底退出。应用启动检测到后台守护进程与当前应用包不一致时自动提醒；在「设置 → 终端」状态栏新增 PID 显示、过期警告提示与一键「重启」入口（有活跃会话时弹窗确认，重启前自动保存终端历史并重连当前本地标签页）；CLI 新增 `macssh restart-daemon` 并在 `macssh status` 中标出过期状态。

---
## [2.5.5] - 2026-12-27

### Fixed
- **Real-Time Monitor & Surface Lifecycle Across Mode Switches**: Unified the remote detail view in `ContentView` via `AppModel.resolvedRemoteConnection`, added token-set mount tracking (`SessionTab` / `TerminalMountTracker`), and added generation-matched `TaskHolder` cleanup so stale SwiftUI `onDisappear` callbacks preserve active system monitoring and visible terminal occlusion state across Local Shell and Remote SSH transitions. Added static invariant `INV-12` and persistence-isolated lifecycle integration tests.

---

### Chinese
### 修复
- **侧边栏模式切换与实时监控生命周期**：归并 `ContentView` 远程详情分支（`AppModel.resolvedRemoteConnection`），引入令牌集合挂载追踪（`SessionTab` / `TerminalMountTracker`）与 `TaskHolder` 代际匹配清理，消除本地终端切远程 SSH 引发的 `onDisappear` 乱序覆盖、首台主机监控停摆及终端表面遮挡态失步；新增 `INV-12` 静态门禁与持久化隔离集成测试。

---
## [2.5.4] - 2026-12-25

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.38 and MactermKit version 1.0.40.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.38，MactermKit 至版本 1.0.40。

---
## [2.5.3] - 2026-12-16

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.37 and MactermKit version 1.0.40.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.37，MactermKit 至版本 1.0.40。

---
## [2.5.2] - 2026-12-13

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.36 and MactermKit version 1.0.40.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.36，MactermKit 至版本 1.0.40。

---
## [2.5.1] - 2026-12-13

### Fixed
- **Main Window Toolbar Alignment on Dock Reopen**: Added `.toolbar(removing: .title)` and `ToolbarSpacer(.flexible)` to `ContentView`'s detail toolbar so trailing toolbar actions (Background Sessions, Split Terminal, Inspector toggle) stay right-aligned beside an explicit flexible spacer after closing the window and reopening from the Dock. Added a regression test verifying toolbar item order and trailing alignment across launch, Dock reopen, inspector toggle, and Local/Remote mode switches.

---

### Chinese
### 修复
- **主窗口重开后工具栏图标对齐**：`ContentView` 详情工具栏新增 `.toolbar(removing: .title)` 与 `ToolbarSpacer(.flexible)`，解决关闭主窗口并点击 Dock 图标重开后右侧按钮组（后台会话、分屏终端、检查器切换）偏移至标签页旁的问题，补充覆盖首次启动、Dock 重开、检查器切换与本地/远程模式切换的回归测试。

---
## [2.5.0] - 2026-12-13

### Added
- **Redesigned macOS Sidebar Settings & Search**: Rebuilt `SettingsView` with a native macOS `NavigationSplitView` sidebar, colorful category icon badges, live bilingual sidebar search (`SettingsSearchItem`), and a roomier `700×560` window layout. Split the settings monolith into 7 dedicated pane modules (`General`, `Appearance`, `Terminal`, `SFTP`, `Data`, `Sync`, `About`), extracted `SyncPayloadDecoder` into `SyncService.swift`, and removed redundant explanatory footers for cleaner scannability.

### Fixed
- **Persistent Local Terminal History with `macsshd`**: Fixed a conflict where enabling "Keep Local Sessions Alive in Background" disabled and bypassed "Load Previous Terminal History", leaving terminals empty after reboots, daemon restarts, or shell exits. Extracted `SessionHistoryFormatter` into `MacSSHDaemonShared` with `O_NOFOLLOW` regular-file verification, added `macssh-cli restore-exec` and `bridge --history-tab / --history-limit`, enabled scrollback persistence for daemon-backed tabs, and ensured live daemon reattaches replay from `macsshd` without duplicating disk history or leaving `/tmp` files.

---

### Chinese
### 新增
- **全新 macOS 侧边栏设置与搜索**：以原生 `NavigationSplitView` 重构 `SettingsView`，配备彩色圆角分类图标、实时中英双语侧边栏搜索（`SettingsSearchItem`）与更舒展的 `700×560` 窗口布局；将设置页拆分为 7 个独立子面板文件（通用、外观、终端、SFTP、数据、同步、关于），抽离 `SyncPayloadDecoder` 至 `SyncService.swift`，并精简冗余说明性副标题文字。

### 修复
- **后台保活模式下的本地终端历史恢复**：修复启用「在后台保持本地终端会话存活」时「加载上次终端历史记录」被禁用且无法在系统重启、守护进程重启或 Shell 退出后恢复历史记录的缺陷。将历史格式化与 `O_NOFOLLOW` 安全读取抽取至 `MacSSHDaemonShared/SessionHistoryFormatter.swift`，新增 `macssh-cli restore-exec` 与 `bridge --history-tab / --history-limit`，开放守护进程标签页历史持久化，并在热重连存活会话时由 `macsshd` 直接回放而不产生重复记录或 `/tmp` 临时文件残留。

---
## [2.4.14] - 2026-12-09

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.35 and MactermKit version 1.0.40.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.35，MactermKit 至版本 1.0.40。

---
## [2.4.13] - 2026-12-07

### Fixed
- **Disk & Linux Network Metrics**: Converted `TerminalSessionViewModel.monitorScript` to a raw multiline string literal (`#"""..."""#`) to preserve `awk` `printf` `\n` and `\t` escapes, restoring root disk usage (`df -Pk /` with `df -k /` fallback) and Linux `/proc/net/dev` throughput, with `M` unit formatting for sub-1 GiB root filesystems in `SystemInfoPanelView`.
- **ARM64 Linux SoC & CPU Identification**: Added ARM64 probes (`lscpu`, `/proc/cpuinfo` `CPU implementer`/`CPU part`/`Hardware`, `/proc/device-tree/compatible` & `model`, `/sys/devices/soc0/soc_id`) and `resolveCPUModel(from:)` decoding for ARM/Apple/Ampere/Qualcomm/Broadcom/Rockchip/Allwinner/Amlogic/NVIDIA/MediaTek SoCs and cores (e.g. `Broadcom BCM2837 · Cortex-A53`, `Rockchip RK3588 · Cortex-A55 / Cortex-A76`), replacing `Unknown` on ARM64 Linux hosts.

---

### Chinese
### 修复
- **磁盘与 Linux 网络监控采集**：将 `TerminalSessionViewModel.monitorScript` 改为原始多行字符串（`#"""..."""#`），保留 `awk` `printf` 中的 `\n` 与 `\t` 转义，恢复根分区磁盘容量（`df -Pk /` 与 `df -k /` 兜底）及 Linux `/proc/net/dev` 网络速率采集；`SystemInfoPanelView` 补充小于 1 GiB 根分区的 `M` 单位展示。
- **ARM64 Linux SoC 与 CPU 型号识别**：补充 `lscpu`、`/proc/cpuinfo`（`CPU implementer`/`CPU part`、`Hardware`）、Device Tree（`compatible`/`model`）及 `/sys/devices/soc0/soc_id` 采集逻辑，新增 `resolveCPUModel(from:)` 解码常见 ARM64 SoC 与核心组合（如 `Broadcom BCM2837 · Cortex-A53`、`Rockchip RK3588 · Cortex-A55 / Cortex-A76`），修复 ARM64 主机 CPU 显示 `Unknown` 的缺陷。

---
## [2.4.12] - 2026-12-07

### Security
- **SSH & Keychain Hardening (`SSH2Kit 1.3.34`)**: Enforced constant-time host verification and stricter `KnownHostsStore` / `KeychainStore` error propagation and secret handling; hardened local daemon IPC framing, socket permissions, and command/SFTP path validation across `MacSSHDaemon` and `MacSSHCLI`.

### Fixed
- **Daemon, Bridge & Terminal Stability (`MactermKit 1.0.40`)**: Fixed non-blocking byte-queue backpressure, ring-buffer edge cases, Ghostty runtime callback/IME edge handling, OSC 7501 patch checks, SFTP directory listing/transfer edge cases, CloudKit sync merge handling, and status-bar/sidebar UI responsiveness.
- **Localization & Release Hygiene**: Completed missing `Localizable.xcstrings` translations, added `zh-Hans` alert localization in `MactermKit`, removed unreferenced third-party caches/legacy scripts, and aligned CI release workflows and invariant checks.

### Changed
- Bumped dependencies to `SSH2Kit` `1.3.34`, `MactermKit` `1.0.40`, and `Sparkle` `2.10.1`.

---

### Chinese
### 安全
- **SSH 与钥匙串加固（`SSH2Kit 1.3.34`）**：强化 `KnownHostsStore` 与 `KeychainStore` 凭据处理、错误传递及主机密钥校验；完善 `MacSSHDaemon`、`MacSSHCLI` 本地守护进程通信校验、套接字权限控制与 SFTP 路径安全边界。

### 修复
- **守护进程、终端渲染与同步稳定性（`MactermKit 1.0.40`）**：修复非阻塞输出队列背压与环形缓冲区边界问题、Ghostty 运行时回调与输入法边缘逻辑、OSC 7501 补丁校验、SFTP 传输与目录解析问题、CloudKit 同步合并缺陷及界面状态栏响应异常。
- **本地化与工程清理**：补全 `Localizable.xcstrings` 缺失译文并在 `MactermKit` 增加 `zh-Hans` 提示语；清理废弃脚本与冗余缓存，完善 CI 发布与测试校验链路。

### 变更
- 升级依赖 `SSH2Kit` 至 `1.3.34`，`MactermKit` 至 `1.0.40`，`Sparkle` 至 `2.10.1`。

---
## [2.4.11] - 2026-12-07

### Fixed
- **Local Status Bar Process Name & Daemon Badge**: Filtered `/usr/bin/login` and `macssh-cli` wrappers in `LocalProcessMonitor.resolveProcessSnapshot`, stopping traversal at `macssh-cli` / `macsshd` so daemon-backed tabs query `macsshd` for the true foreground process instead of displaying `login` or bleeding into sibling tabs. Replaced the `bolt.horizontal.circle.fill` daemon badge with `bolt.circle.fill` to avoid looking like a disconnected plug.

---

### Chinese
### 修复
- **本地状态栏进程名与持久会话图标**：在 `LocalProcessMonitor.resolveProcessSnapshot` 中过滤 `/usr/bin/login` 与 `macssh-cli` 包装进程，并在 `macssh-cli` / `macsshd` 节点停止向下遍历兄弟标签进程树，确保持久会话准确查询 `macsshd` 内的实际前台进程名；将 `macsshd` 徽标从 `bolt.horizontal.circle.fill` 替换为 `bolt.circle.fill`，消除断开连接歧义。

---
## [2.4.10] - 2026-12-07

### Fixed
- **Local Terminal Exit State & Restart (`MactermKit 1.0.39`)**: Wired `LocalTerminalTab` to track primary shell exit state (`isProcessExited`, `exitCode`, `exitedAt`) from `.childExited` and `LocalProcessMonitor` liveness snapshots while preserving `macsshd` background persistence. Updated the titlebar tab chip, sidebar indicator, and bottom status bar to reflect clean and error exits (stopping duration ticks, showing exit codes, and offering an inline/context-menu Restart action).
- **Ghostty Clean-Exit Callback (`MactermKit 1.0.39`)**: Connected `close_surface_cb` in `GhosttyRuntime` so normal shell exits (`!processAlive`) emit `.childExited(exitCode: 0)` instead of dropping the callback; eliminated `LocalProcessMonitor`'s fallback to sibling tab PIDs after a root PTY process exits.

---

### Chinese
### 修复
- **本地终端退出状态与重启入口（`MactermKit 1.0.39`）**：`LocalTerminalTab` 记录主终端退出状态、退出码与退出时间，保留 `macsshd` 后台保活能力；顶部标签圆点、侧边栏竖条与底部状态栏同步展示正常退出与错误退出态，停止连接计时并提供状态栏与右键菜单「重新启动」入口。
- **Ghostty 正常退出回调与进程存活检测（`MactermKit 1.0.39`）**：`GhosttyRuntime` 接入 `close_surface_cb`，子进程正常结束（`!processAlive`）发射 `.childExited(exitCode: 0)`；重构 `LocalProcessMonitor` 为 `LocalProcessSnapshot`，消除失效 `ptyPID` 误匹配兄弟标签页进程的缺陷。

---
## [2.4.9] - 2026-12-06

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.33 and MactermKit version 1.0.38.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.33，MactermKit 至版本 1.0.38。

---
## [2.4.8] - 2026-12-06

### Fixed
- **Status Bar CPU/Memory/Disk Monitoring**: Activated `TerminalSessionViewModel` monitoring whenever `TerminalView` is visible (`onAppear` / `onDisappear` / `onChange(of: tab.id)`) rather than gating on `tab.showInspector && tab.inspectorTab == .monitor`, so the bottom status bar loads CPU, Memory, and Disk metrics upon connecting and pauses background polling when switching tabs.
- **Sidebar / Inspector Toggle `SIGWINCH` Flood (`MactermKit 1.0.37`)**: Restored an 80ms debounce for non-live-resize (`window.inLiveResize == false`) updates in `GhosttySurfaceView.updateSurfaceSize()` while keeping 30ms throttling during window-drag live resize and flushing on `viewDidEndLiveResize()`, preventing SwiftUI sidebar/inspector animations from flooding `oh-my-zsh` / `RPROMPT` SSH shells with stacked prompt redraws.

---

### Chinese
### 修复
- **底部状态栏 CPU / 内存 / 磁盘监控即时加载**：解除 `TerminalView` 对检查器打开且停留在实时监控标签页的限制，改为随终端视图可见状态（`onAppear` / `onDisappear` / `onChange(of: tab.id)`）启用与暂停后台监控，连接后状态栏即可直接显示资源占用并在切换会话标签时自动暂停旧会话轮询。
- **侧边栏切换导致 oh-my-zsh 刷屏与提示符错位（`MactermKit 1.0.37`）**：在 `GhosttySurfaceView.updateSurfaceSize()` 中区分窗口拖拽（`inLiveResize == true` 保持 30ms 节流并在 `viewDidEndLiveResize` 刷新最终尺寸）与界面动画（`inLiveResize == false` 恢复 80ms 防抖并合并相同目标尺寸），消除侧边栏/检查器开关动画期间连续发送 `SIGWINCH` 导致的提示符多行堆叠与错位问题。

---
## [2.4.7] - 2026-12-06

### Fixed
- **SSH Agent Auth Fallback (`SSH auth failed (-19)`)**: Passed `allowAgentFallback: true` across all `SSHSession` connect and host-key-acceptance calls so passphrase-encrypted SSH keys loaded in `ssh-agent` authenticate SFTP and System Monitor without failing with `LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED (-19)`.
- **Interactive Ghostty PTY Fallback After Host-Key Verification**: Fixed a v2.4.6 regression in `TerminalView` where `.connecting`/`.failed` gating blocked mounting `GhosttyTerminalView` after host-key-verified `.authFailed`, restoring interactive password/passphrase/2FA login; reset `hostKeyVerifiedToken` on disconnect/reconnect and cleared exited tab state on sidebar double-click reconnect.
- **Port Display & Appearance Consistency**: Removed locale thousands-grouping commas from SSH port numbers (`28,222` → `28222`) in `TerminalView`, the external `macssh://` confirmation dialog, and `ConnectionEditorView`; removed `.preferredColorScheme` override from `ThemePickerView` to keep `AppearanceController` as the single source of truth for system-follow appearance.

---

### Chinese
### 修复
- **SSH Agent 认证回退（`SSH auth failed (-19)`）**：在全部 `SSHSession` 连接与 Host Key 确认路径传入 `allowAgentFallback: true`，使已加载至 `ssh-agent` 的加密私钥可完成 SFTP 与系统监控认证，消除 `LIBSSH2_ERROR_PUBLICKEY_UNVERIFIED (-19)` 报错。
- **Host Key 校验后交互式 Ghostty 终端挂载**：修复 v2.4.6 中 `TerminalView` 将 `.connecting`/`.failed` 纳入拦截条件导致 `case .authFailed` 无法挂载 `GhosttyTerminalView` 的回归，恢复交互式口令/密码/2FA 登录；在断开与重连路径重置 `hostKeyVerifiedToken` 与已退出标签状态。
- **端口号显示与外观一致性**：消除 `TerminalView`、外部 `macssh://` 确认弹窗与 `ConnectionEditorView` 中端口号的千分位逗号（`28,222` → `28222`）；移除 `ThemePickerView` 中的 `.preferredColorScheme` 覆写，保持 `AppearanceController` 为跟随系统外观的单一事实源。

---
## [2.4.6] - 2026-12-05

### Security
- **Cloud Sync Encryption Persistence & Transport Hardening**: Fixed a critical bug where `syncEncryptData` was omitted from `AppSettings.save()`, preventing silent plaintext uploads after restart. Switched sync requests to ephemeral `URLSession` (no disk cache), rejected unencrypted remote payloads when encryption is enabled, validated Gist IDs, masked GitHub PATs with `SecureField`, and handled truncated >1 MB Gist responses.
- **Per-Launch Random Auth Token for `macsshd` IPC**: `macsshd` now generates a 256-bit random token (`0o600` inside `0o700` run dir) verified in constant time on every client connection, preventing unauthorized same-UID terminal hijacking and TCC inheritance. Scrubbed inherited daemon secrets and `DYLD_*` from spawned sessions.
- **SSH, SFTP & URL Scheme Hardening**:
  - Blocked SFTP multi-file download path traversal and fixed `SSH2Kit` `SFTPService.upload()` partial-write data corruption and `KnownHostsStore` non-standard `[host]:port` formatting.
  - Enforced `KnownHostsStore` host-key verification with SHA-256 fingerprint display before launching interactive Ghostty SSH PTY (`StrictHostKeyChecking=yes`), and added `-l <user> -- <host>` + strict username/host validation + external `macssh://` URL confirmation to prevent OpenSSH option injection.
  - Eliminated world-readable TOCTOU windows on `connections.json`, `snippets.json`, session history, and temp auth files (using per-launch UUIDs to avoid split-pane collisions).
  - Marked copied passwords as concealed/transient on `NSPasteboard` with 45-second auto-clear.
- **Terminal Engine Security (`MactermKit 1.0.36`)**:
  - Enforced explicit `clipboard-read = ask` and `clipboard-write = ask` defaults (no silent OSC 52 clipboard overwrites or `~/.config/ghostty/config` inheritance), eliminated clipboard modal UAF & implicit persistent grants, sanitized theme config directives, and prevented `file://` URL clicks from executing scripts/bundles.

### Fixed
- **Deadlocks, Crashes & Memory Leaks**:
  - Fixed `TerminalMenuHandler` strong reference cycle that leaked every closed/detached local tab's Metal surface and PTY forever.
  - Fixed `macsshd` `lockFD` missing `O_CLOEXEC`, single-slow-client backpressure deadlock (all-clients pause + 5s write-stall watchdog), `ScreenRenderer` crash on `capture --last` after `clear` (`\x1b[3J`), unbounded CSI `SU`/`SD` loop DoS, `DispatchSource` FD-reuse races, zombie child reaping, `DaemonPaths.resolveExecutable` CWD hijacking, `PTYSession.resolveCommand` shell injection, and `UnixSocketWire` timeout underflow.
  - Fixed `SSH2Kit 1.3.33` `send()` reentrancy UAF, `rollback()` dangling channel, `libssh2_exit()` refcount underflow, `executeCommand` stderr window deadlock, `SO_NOSIGPIPE`, and cooperative thread-pool blocking.
  - Fixed `MactermKit 1.0.36` `GhosttySurfaceView.deinit` UAF/ABA, `ScrollMods` ABI bitfield, CJK IME positioning/selection, `isReadOnly` enforcement, and `NSApp.servicesMenu` clobbering.
- **Sidebar, Inspector & Settings Fixes**:
  - Editing a connection now immediately updates open/cached tabs; deleting a connection cleanly disconnects, releases resources, and removes its Keychain password.
  - Fixed sidebar mode switching, double-click to connect, status indicators respecting `isTerminalActive`, `Cmd+R` / Reconnect restoring `SSHSession` (SFTP + Monitor), SSH split pane closing, local split directions, and local tab rename persistence.
  - Fixed SFTP `goUp()` POSIX path resolution, `.loading` wedge on OSC 7, live `showHiddenFiles`/`overwriteExistingFiles` updates, and Snippets targeting active split panes with bracketed paste.
  - Fixed macOS/Alpine/locale System Monitor metrics (disk, memory, uptime, CPU normalization), paused background polling when hidden, and honored `scrollbackHistoryLimit`, `shellIntegrationEnabled`, `confirmBeforeDisconnect`, per-connection themes, and inspector visibility preferences.

### Performance
- Moved 600,000-round PBKDF2 sync encryption/decryption off `@MainActor`, cached `availableFonts`, eliminated redundant Ghostty config reloads, replaced `ScreenRenderer` quadratic scrollback eviction with an O(1) ring buffer offloaded off `registry.queue`, and removed unused `MSDisplayLink` dependency from `MactermKit`.

---

### Chinese
### 安全加固
- **云同步加密持久化与传输加固**：修复 `AppSettings.save()` 遗漏 `syncEncryptData` 导致重启后静默明文上传主机配置的高危缺陷；切换无磁盘缓存的 `ephemeral` 会话，开启加密时拒绝静默降级接收明文，校验 Gist ID 格式，将 GitHub PAT 改为密文输入框，并支持大于 1 MB 的 Gist 截断拉取。
- **`macsshd` IPC 每启动随机令牌鉴权**：守护进程启动时在 `0o700` 目录生成 `0o600` 256 位随机令牌，所有客户端连接首帧常量时间验签，防止同 UID 任意进程劫持终端与继承 TCC 权限；清理守护进程继承的敏感环境变量与 `DYLD_*`。
- **SSH / SFTP 与外部 URL 安全修复**：
  - 修复 SFTP 批量下载路径穿越、修复 `SSH2Kit` `SFTPService.upload()` 短写静默数据损坏与 `KnownHostsStore` 丢失非 22 端口的问题。
  - 统一先经 `KnownHostsStore` 校验并展示 SHA-256 指纹再启动 Ghostty 交互式 SSH 终端（启用 `StrictHostKeyChecking=yes`），并通过 `-l <user> -- <host>`、用户名/主机名严格校验与 `macssh://` 外部链接弹窗确认消除 OpenSSH 参数注入风险。
  - 消除 `connections.json`、`snippets.json`、本地历史及临时认证文件的 `0644 -> 0600` 权限时间窗，分屏使用独立随机临时文件名；复制密码标记系统隐私/瞬态属性并在 45 秒后自动清空。
- **终端引擎安全（`MactermKit 1.0.36`）**：
  - 强制内置 `clipboard-read = ask` 与 `clipboard-write = ask`（禁止 OSC 52 静默覆写剪贴板，不再继承用户外部 `~/.config/ghostty/config`），修复剪贴板确认弹窗 UAF 与隐式持久授权，过滤主题配置换行注入，并阻止点击 `file://` 路径直接执行本地脚本或应用包。

### 修复
- **死锁、崩溃与内存泄漏**：
  - 修复 `TerminalMenuHandler` 强引用环，彻底解决所有关闭/分离的本地终端标签永久泄漏 Metal Surface 与 PTY 的问题。
  - 修复 `macsshd` 锁文件缺 `O_CLOEXEC` 导致的重启永久锁死、单慢客户端 512 KB 背压永久冻结 PTY（改为全客户端背压暂停 + 5 秒写停滞看门狗）、`clear`（`\x1b[3J`）后 `capture --last` 越界崩溃、CSI `SU`/`SD` 无限循环 DoS、`DispatchSource` FD 复用竞态、僵尸子进程回收、`macssh` CLI 当前目录劫持、`resolveCommand` 命令注入及超时 `UInt64` 下溢崩溃。
  - 升级 `SSH2Kit 1.3.33` 修复 `send()` 重入 UAF、`rollback()` 悬空通道、`libssh2_exit()` 引用计数下溢、`executeCommand` stderr 窗口死锁、`SO_NOSIGPIPE` 缺失及协作线程池阻塞。
  - 升级 `MactermKit 1.0.36` 修复 `GhosttySurfaceView.deinit` UAF/ABA、`ScrollMods` 位域 ABI、CJK 输入法定位/选区错位、`isReadOnly` 绕过及右键覆盖全局 `NSApp.servicesMenu`。
- **侧边栏、右侧面板与设置项**：
  - 编辑主机即时刷新已打开/缓存标签，删除主机同步断开连接并清理孤儿 Keychain 密码。
  - 修复侧边栏模式切换错位、支持双击直连、状态绿条纳入交互终端状态、`Cmd+R`/重连同步恢复 SFTP 与系统监控、SSH 分屏支持关闭且子分屏退出不影响主标签、本地分屏支持全部方向、重命名标签持久化保存。
  - 修复 SFTP `goUp()` 路径解析与 OSC 7 并发卡死、设置项热更新、Snippets 面向当前聚焦分屏并使用括号粘贴。
  - 修复 macOS/Alpine/非英语区域系统监控指标失真（磁盘、内存、运行时间、多核 CPU 归一化），面板隐藏时停止后台轮询，并让 `scrollbackHistoryLimit`、`shellIntegrationEnabled`、`confirmBeforeDisconnect` 与单主机自定义主题完整生效。

### 性能优化
- 将 60 万轮 PBKDF2 同步加解密移出主线程，缓存系统等宽字体列表，消除外观修改的 3–4 次重复落盘重载，将 `ScreenRenderer` 回滚缓冲改为 O(1) 环形队列并移出 `registry.queue`，并移除 `MactermKit` 未使用的 `MSDisplayLink` 依赖。

---
## [2.4.5] - 2026-12-01

### Fixed
- **Terminal Freeze Under High-Throughput Output (`yes` + `Ctrl+C`)**:
  - Replaced the unbounded PTY drain loop in `macsshd` (`PTYSession`) with bounded 64 KiB read turns so continuous high-volume output can no longer monopolize the shared serial queue and starve `Ctrl+C` or daemon control commands.
  - Replaced blocking socket writes in `macsshd` (`ClientConnection`) with a non-blocking `DispatchSourceWrite` queue (`NonBlockingByteQueue`) and watermark-based PTY read backpressure (512 KiB high-water / 128 KiB low-water / 4 MiB hard cap).
  - Rewrote `macssh-cli bridge` (`BridgeRunner`) as a single-threaded non-blocking full-duplex `poll` loop with strict `STDIN` input priority and a `SIGWINCH` self-pipe, eliminating lock contention and input starvation under backpressure.
  - Added 5-second timeouts to one-shot daemon control socket requests to prevent indefinite hangs.

### Performance
- Replaced `O(N)` 256 KiB replay buffer reallocation per read in `PTYSession` with a fixed-capacity zero-allocation `ReplayRingBuffer`.
- Eliminated main-thread Keychain IPC storms by caching `AppSettings` sync secrets in-process and removing repeated `AppSettings()` instantiations in `LocalTerminalStatusBar` and terminal OSC event handlers.
- Bumped `MactermKit` to `1.0.35` to coalesce `wakeup_cb` ticks via `OSAllocatedUnfairLock` and remove redundant 60–120Hz `MSDisplayLink` `appTick()` polling.

---

### Chinese
### 修复
- **高吞吐终端输出（如 `yes` 命令）卡死且无法 `Ctrl+C` 中断**：
  - 将 `macsshd`（`PTYSession`）的无界 PTY 读取循环改为单次 64 KiB 有界读取，避免持续刷屏独占共享串行队列而饿死 `Ctrl+C` 与控制命令。
  - 将 `macsshd`（`ClientConnection`）的阻塞式 socket 写入重构为非阻塞 `DispatchSourceWrite` 队列（`NonBlockingByteQueue`）与基于高低水位的 PTY 读背压流控（512 KiB 暂停读 / 128 KiB 恢复读 / 4 MiB 保护上限）。
  - 重写 `macssh-cli bridge`（`BridgeRunner`）为单线程全双工非阻塞 `poll` 循环，严格优先调度 `STDIN` 输入并用 `SIGWINCH` 自管道替代跨线程锁，消除背压下的输入饥饿与死锁风险。
  - 为一次性守护进程控制请求增加 5 秒超时保护。

### 性能优化
- 将 `PTYSession` 每次读取都重新分配并拷贝 256 KiB 的回放缓存替换为固定容量的零分配环形缓冲 `ReplayRingBuffer`。
- 为 `AppSettings` 的 Keychain 同步密钥增加进程内线程安全缓存，并移除 `LocalTerminalStatusBar` 每秒刷新及终端事件处理中重复构造 `AppSettings()` 导致的主线程 Keychain IPC 阻塞。
- 更新 `MactermKit` 至 `1.0.35`，合并后台 `wakeup_cb` 唤醒并移除冗余的 60–120Hz `MSDisplayLink` 轮询。

---
## [2.4.4] - 2026-11-18

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.32 and MactermKit version 1.0.34.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.32，MactermKit 至版本 1.0.34。

---
## [2.4.3] - 2026-11-11

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.31 and MactermKit version 1.0.34.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.31，MactermKit 至版本 1.0.34。

---
## [2.4.2] - 2026-11-07

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.30 and MactermKit version 1.0.34.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.30，MactermKit 至版本 1.0.34。

---
## [2.4.1] - 2026-10-29

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.29 and MactermKit version 1.0.34.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.29，MactermKit 至版本 1.0.34。

---
## [2.4.0] - 2026-10-28

### Added
- **Program Status Protocol (OSC 7501 & ConEmu OSC 9;4)**:
  - Added native multi-instance program status tracking (`TerminalProgramStatusStore`) conforming to the OSC 7501 specification.
  - Interactive status badges in sidebar host rows, local terminal rows, and title bar session tabs displaying real-time task state (`blocked`, `error`, `working`, `done`).
  - Intelligent status inheritance resolving application identities from hierarchical URI paths (`build/step1` -> `build`).
  - Native Toast alerts triggered when long-running background tasks or AI coding agents require human input (`needs input`) or encounter errors.
  - Interactive status bar item with OSC 8 hover link previews and program state summaries.
- **Ghostty 1.4.0 Terminal Engine Upgrade**:
  - Upgraded core terminal emulation to Ghostty v1.4.0 (via MactermKit v1.0.32) with Zig 0.17 build pipeline.
  - Enabled lossless `scrollback-compression` for minimal memory footprint during heavy terminal throughput.
  - Mode 2031 color scheme synchronization ensuring instant runtime terminal palette parity with macOS appearance.
  - Kitty Clipboard Protocol (OSC 5522) rich paste listing, MIME content reading (`text/plain`, `text/html`, `image/png`), and multi-format clipboard writes.
  - Direct foreground process resolution via `foregroundProcessID`, accelerating status bar process detection to sub-millisecond execution without tree walks.
- **Background Tab GPU Resource Release (`setOccluded`)**:
  - Automatically triggers `setOccluded(true)` on inactive or occluded terminal tabs, freeing Metal textures and GPU framebuffers.
  - Restores active GPU rendering in under 1ms upon tab selection (`setOccluded(false)`).

### Security
- **LaunchServices & URL Scheme Hardening (`GHOSTTY_ACTION_OPEN_URL`)**:
  - Always intercepts URL actions to prevent fallback to unsafe OS openers.
  - Strict scheme whitelist (`http`, `https`, `mailto`), stripping control characters and blocking URLs with embedded credentials.
  - Restricted `file://` URLs exclusively to auto-detected plain-text links, opening with the system default text editor rather than generic execution handlers.
- **Multi-MIME Clipboard Write Isolation & 16 MiB Size Bounds**:
  - Isolated `text/html` from general text writes, bounded individual clipboard payloads to 16 MiB, and enforced strict confirmation gating before modifying pasteboards.
- **OSC 7501 DoS Mitigation & Rate Limiting**:
  - Capped active status table size to 64 records with automatic eviction of idle and done states.
  - Sanitized all inbound strings against ASCII control characters and enforced a 1.5-second cooldown on Toast notifications to prevent alert storms.

---

### Chinese
### 新增
- **程序状态协议支持（OSC 7501 & ConEmu OSC 9;4）**：
  - 原生支持 OSC 7501 多实例程序状态协议（`TerminalProgramStatusStore`），实时追踪命令与 AI 代理运行状态。
  - 侧边栏主机行、本地标签页行及顶栏会话标签栏中集成动态状态徽章，直观展示 `blocked`（等待输入）、`error`（错误）、`working`（运行中）与 `done`（完成）。
  - 智能 URI 路径继承，自动从分层路径中推导所属应用（如 `deploy/test` 继承 `deploy`）。
  - 原生 Toast 提醒：当 CLI 工具或 AI 编码代理阻断需要输入或报错时，自动弹出轻量 HUD 提示。
  - 底部状态栏集成 OSC 8 悬浮超链接实时预览与程序状态摘要。
- **Ghostty 1.4.0 终端引擎全面升级**：
  - 升级至 Ghostty v1.4.0 渲染核心（MactermKit v1.0.32，基于 Zig 0.17 构建管线）。
  - 开启无损滚动缓冲压缩（`scrollback-compression`），高频日志输出下显存占用显著下降。
  - Mode 2031 外观配色同步机制，深浅色外观热切换瞬间生效。
  - 完整支持 Kitty 剪贴板协议（OSC 5522），支持富文本列表查询、多 MIME 内容读取（`text/plain`、`text/html`、`image/png`）与写入。
  - 接入 `foregroundProcessID` 原生内省接口，状态栏前台进程获取进入亚毫秒时代，无需遍历系统进程树。
- **后台标签页 GPU 显存自动释放 (`setOccluded`)**：
  - 离开标签页或切入后台时自动触发 `setOccluded(true)`，释放 Metal 纹理与帧缓冲区。
  - 切换回活跃终端时 1ms 内瞬时恢复渲染（`setOccluded(false)`）。

### 安全加固
- **URL 跳转安全加固与 LaunchServices 隔离 (`GHOSTTY_ACTION_OPEN_URL`)**：
  - 全面拦截 URL 操作，禁止回退至非安全底层系统执行器。
  - 严格限制合法 Scheme（`http`、`https`、`mailto`），剔除控制字符并禁止嵌入凭证的恶意 URL。
  - 严格限制 `file://` 仅在纯文本检测下以系统默认文本编辑器安全打开，杜绝二进制与脚本被 LaunchServices 意外执行。
- **多 MIME 剪贴板写入物理隔离与 16 MiB 尺寸限制**：
  - 修复 `text/html` 与纯文本识别混叠，单项剪贴板尺寸硬性限制为 16 MiB，并对确认模式下的富文本写入施加严格拦截。
- **OSC 7501 DoS 防御与 Toast 频率限制**：
  - 状态字典硬性上限为 64 项并自动修剪空闲与完成记录，防止内存溢出。
  - 全面清洗控制字符，对 Toast 提醒施加 1.5 秒冷却时间，防止恶意脚本产生弹窗风暴。

---

## [2.3.0] - 2026-10-27

### Added
- **Client–Daemon Persistent Terminal Architecture (`macsshd`)**:
  - Decoupled local terminal execution from the GUI lifecycle: introduced `macsshd`, an on-demand background helper daemon that manages native POSIX pseudo-terminals (`forkpty` + `execve`) and holds session states independently of `MacSSH.app`.
  - **Zero-Interrupt Detach & Reattach**: Quitting MacSSH (`Cmd+Q`) or relaunching for Sparkle updates now performs a non-destructive detach. Running build jobs, development servers (`npm run dev`, `cargo watch`), Docker tasks, and REPLs continue executing uninterrupted in the background.
  - **256 KiB Raw VT Replay Ring Buffer**: Maintained in memory for every active session. When MacSSH relaunches or reattaches to an existing session, the raw VT output stream is replayed directly into Ghostty's parser to instantly reconstruct screen content, ANSI palettes, and scrollback, paired with `redrawForeground()` (`kill(-pgrp, SIGWINCH)`) to force TUI applications (Vim, Htop, Claude Code, etc.) to refresh immediately.
  - **Anti-Truncation Paste Queue**: Added `pendingInput` buffered dispatch writes (`DispatchSourceWrite`) to prevent chunked bracketed pastes from being dropped when XNU kernel PTY input queues (`TTYHOG` ~1022 bytes) return `EAGAIN`.
  - **Asynchronous Child Reaping**: Implemented non-blocking `waitpid(pid, &status, WNOHANG)` polling on a dedicated dispatch queue to eliminate control queue freezes during process termination.
  - **On-Demand Lifecycle & Security**: Communicates over a private Unix domain socket (`~/Library/Application Support/MacSSH/run/macsshd.sock`, mode `0600`, directory `0700`) with peer UID verification (`getpeereid`). Automatically spawns in a detached process session (`POSIX_SPAWN_SETSID`) on demand, and gracefully shuts down after 30 seconds of idle time only when no sessions exist and no clients are connected.

- **Native Command-Line Interface & PTY Bridge (`macssh` / `macssh-cli`)**:
  - Embedded `macssh-cli` binary inside `MacSSH.app/Contents/MacOS/`, with one-click symlink installation to `/usr/local/bin/macssh` (or `~/.local/bin/macssh`) available in Settings → Terminal.
  - **`macssh list` (`ls`)**: Displays all active and detached sessions with ID, name, foreground process, PID, dimensions, state, and current working directory.
  - **`macssh capture <target> [--full] [--last]`**: Headless VT screen capture engine (`ScreenRenderer`) parsing raw VT streams into clean plaintext screens, full scrollback, or last command output (via OSC 133 semantic marks) without requiring a GUI window.
  - **`macssh send <target> (text <string> | key <name>)...`**: Injects text or keys into live sessions using standard `tmux send-keys` vocabulary (`Enter`, `Escape`, `Tab`, `Up/Down/Left/Right`, `Home/End`, `PgUp/PgDn`, `F1-F12`, `C-<key>`, `M-<key>`).
  - **`macssh new [--name <title>] [--cwd <dir>] [-- <command> [args...]]`**: Programmatically starts a persistent background session that can be viewed or attached from both CLI and MacSSH GUI.
  - **`macssh kill <target>` & `macssh detach <target>`**: Terminates or detaches live sessions from the command line.
  - **`macssh status` & `macssh ssh <host>`**: Inspects daemon health or opens/focuses SSH connections in MacSSH.
  - **Transparent PTY Bridge (`bridge`)**: Spawns inside `GhosttySurfaceView` in `cfmakeraw` mode to seamlessly stream I/O and forward `SIGWINCH` resize events to `macsshd` while maintaining 100% compatibility with Ghostty Metal rendering, Nerd Fonts, and CJK IME.

- **Background Sessions Management & GUI Integration**:
  - Added **"Background Sessions"** toolbar menu in local terminal views showing detached session counts, running processes, and working directories with one-click "Reattach" and "Terminate" controls.
  - Added **"Detach Tab to Background"** (`Cmd+Shift+D`) shortcut in Session menu and tab context menus to hide busy tabs without killing their jobs.
  - Transparent process telemetry in status bar: `LocalProcessMonitor` penetrates the PTY bridge to report real underlying foreground processes (`zsh`, `vim`, `cargo`) alongside a persistent session shield indicator.
  - Added dedicated **"Terminal Helper & CLI"** section in Settings → Terminal with live daemon status monitoring and one-click CLI tool installation.

---

### Chinese
### 新增
- **Client–Daemon 架构常驻终端助手守护进程 (`macsshd`)**：
  - 本地终端执行与 GUI 生命周期彻底解耦：引入后台终端助手守护进程 `macsshd`，由其直接持有并管理原生 POSIX 伪终端（`forkpty` + `execve`），使终端会话独立于 `MacSSH.app` 运行。
  - **零中断挂起与无损恢复 (Detach & Reattach)**：用户退出 MacSSH (`Cmd+Q`) 或通过 Sparkle 自动更新重启时仅执行无损解绑；正在运行的开发服务器 (`npm run dev`、`cargo watch`)、长时间编译打包、Docker 构建及交互式脚本在后台保持无中断运行。
  - **256 KiB 原始 VT 环形回放缓冲区**：为每个活跃会话维护内存回放队列。重新启动 MacSSH 或重新附着会话时，原始 VT 字节流瞬间重灌入 Ghostty 解析器恢复色彩、屏幕布局与历史滚动行，并触发 `redrawForeground()` (`kill(-pgrp, SIGWINCH)`) 强制 TUI 程序（Vim、Htop、Claude Code 等）即时刷新全屏。
  - **防粘贴截断输入队列**：加入 `pendingInput` 缓冲式派发写入 (`DispatchSourceWrite`)，彻底解决批量文本与 Bracketed Paste 在 macOS XNU 内核 PTY 队列 (`TTYHOG` 约 1022 字节) 满载返回 `EAGAIN` 时导致丢字的问题。
  - **非阻塞式子进程回收**：在专用派发队列上使用 `waitpid(pid, &status, WNOHANG)` 轮询回收退出进程，彻底杜绝主控制队列与监听套接字卡死。
  - **按需无感生命周期与安全机制**：基于专属 Unix Domain Socket (`~/Library/Application Support/MacSSH/run/macsshd.sock`，权限 `0600`，目录 `0700`) 与对端 UID 校验 (`getpeereid`) 通信。按需以独立会话组 (`POSIX_SPAWN_SETSID`) 静默拉起，并在无会话且无连接满 30 秒后自动优雅退出，零系统弹窗打扰。

- **原生命令行自动化工具与透明 PTY 桥接器 (`macssh` / `macssh-cli`)**：
  - 内置 `macssh-cli` 二进制文件，支持在“设置 → 终端”中一键安装符号链接至 `/usr/local/bin/macssh`（或 `~/.local/bin/macssh`）。
  - **`macssh list` (`ls`)**：以格式化表格列出所有存活及后台挂起会话（短 ID、名称、前台进程、PID、终端尺寸、状态与工作目录）。
  - **`macssh capture <target> [--full] [--last]`**：内置无头 VT 状态机引擎 (`ScreenRenderer`)，无需窗口即可将原始 VT 流解析为干净的纯文本屏幕快照、完整滚动历史或上一条命令输出（基于 OSC 133 标记）。
  - **`macssh send <target> (text <string> | key <name>)...`**：向指定会话静默注入文本或按键，原生兼容 `tmux send-keys` 语法（`Enter`、`Escape`、`Tab`、方向键、`F1-F12`、`C-<key>`、`M-<key>`）。
  - **`macssh new [--name <title>] [--cwd <dir>] [-- <command> [args...]]`**：命令行无头创建常驻后台会话，GUI 与 CLI 随时可查可连。
  - **`macssh kill <target>` 与 `macssh detach <target>`**：命令行优雅终止或挂起指定会话。
  - **`macssh status` 与 `macssh ssh <host>`**：检查守护进程健康状态或一键在 MacSSH 中唤起 SSH 连接。
  - **透明 PTY 桥接器 (`bridge`)**：在 `GhosttySurfaceView` 内部以 `cfmakeraw` 模式运行，透明转发字节流与 `SIGWINCH` 尺寸事件，100% 保留 Ghostty Metal 渲染加速、Nerd Fonts 图标及中日文输入法体验。

- **后台会话可视化管理与 GUI 深度集成**：
  - 本地终端工具栏新增 **“后台会话 (Background Sessions)”** 快捷菜单，直观呈现挂起会话数、进程名与工作目录，支持一键恢复与终止。
  - 会话菜单与标签右键菜单新增 **“将标签页转入后台 (`Cmd+Shift+D`)”**，随时隐蔽正在执行的任务。
  - 状态栏透明穿透进程监控：`LocalProcessMonitor` 穿透 PTY 桥接器精准感知 `macsshd` 中的真实前台任务（`zsh`、`vim`、`cargo` 等），并显示保活护盾标识。
  - “设置 → 终端”新增 **“终端助手与命令行 (Terminal Helper & CLI)”** 分组，支持查看守护进程运行状态与一键安装 CLI 工具。

---

## [2.2.7] - 2026-10-26

### Fixed
- **Root-Cause Remediation for Local Terminal `clear` Command Hangs & Sluggish History Restore**:
  - Eliminated the severe 1–2 second main-thread freeze when executing `clear` or pressing Return in local terminal tabs: replaced synchronous whole-system `sysctl(KERN_PROC_ALL)` process walks in `LocalTerminalStatusBar` with an asynchronous, throttled background query service (`LocalProcessMonitor`), dropping main-thread query latency from over 1,500ms to 0ms.
  - Eliminated dual-shell spawning overhead and double `~/.zshrc` profile loading during local session restoration: replaced the multi-stage temporary shell script with an atomic inline bootstrap pipeline (`/bin/sh -c "cat ...; rm ...; exec <shell> -l"`), making terminal history restoration instantaneous.
  - Capped session restore replay buffer to the most recent 250 lines to prevent PTY queue saturation and window re-flow congestion.
  - Fixed persistent scrollback snowballing and desync: `.commandFinished` terminal events now immediately detect screen clear states and purge stale on-disk session history, ensuring cleared terminals stay clean across app restarts.
  - Added a 3-second debounce to session history persistence to prevent redundant disk I/O on UI focus changes.

---

### Chinese
### 修复
- **根因修复本地终端执行 `clear` 清屏卡顿与历史记录恢复极慢**：
  - 彻底消灭本地终端在输入 `clear` 或回车时界面冻结停顿 1~2 秒的致命卡顿：将 `LocalTerminalStatusBar` 状态栏求值中在主线程同步调用 `sysctl(KERN_PROC_ALL)` 扫描全系统进程的阻塞逻辑，重构为后台异步扫描与 2 秒缓存防抖机制（`LocalProcessMonitor`），主线程进程名查询耗时直接由 1500ms+ 降至 0ms。
  - 彻底消除恢复本地会话历史时的双重 Shell 嵌套启动与两次加载巨型 `~/.zshrc`（Homebrew、Starship、Zoxide 等）的重负：废弃外置 `.sh` 临时脚本，改用轻量级单行内联管道（`/bin/sh -c "cat ...; rm ...; exec <shell> -l"`），恢复历史时只启动一次原生用户登录 Shell，耗时缩减 95% 以上，秒开立现。
  - 将历史恢复行数上限收敛至最近 250 行，彻底避免初建 PTY 视口未完成折行布局时被数千行 VT 转义序列塞爆造成的严重拥塞。
  - 修复已清屏会话历史无法被清理而产生滚雪球效应的问题：在终端事件 `.commandFinished` 中加入即时清屏感知，若屏幕内容已被清空则立刻同步清除磁盘持久化文件，确保下次启动不再带出已清空的旧历史。
  - 会话历史保存加入 3 秒时间戳防抖保护，彻底消除窗口失焦与控件切换时的高频磁盘 I/O。

---

## [2.2.6] - 2026-10-25

### Fixed
- **Root-Cause Remediation for System Theme Following & Appearance Mode Switching**:
  - Resolved severe appearance synchronization defects when switching from dark mode to light mode with "Follow System" enabled, eliminating residual dark block artifacts and unreadable white-on-light terminal text.
  - Eliminated contradictory `.preferredColorScheme` modifiers and per-window `NSAppearance` overrides that pinned `NSApp.effectiveAppearance` and broke system appearance propagation.
  - Introduced `AppearanceController` as the application-wide single source of truth for appearance state: directly manages `NSApp.appearance` and observes `NSApp.effectiveAppearance` via KVO, providing reactive `@MainActor` state to SwiftUI and terminal configuration pipelines.
  - Replaced premature `AppleInterfaceThemeChangedNotification` hooks with reliable KVO-backed notifications, guaranteeing `effectiveAppearance` is fully settled before re-resolving terminal palettes.
  - Enhanced `GhosttyTerminalView` update coordinator to track dark/light transitions across view refreshes, immediately triggering terminal configuration rebuilds and full surface redraws upon system theme flips.

---

### Chinese
### 修复
- **根因修复外观跟随系统与深浅模式无缝切换**：
  - 彻底解决主题选择“跟随系统”时从深色模式切换至浅色模式出现的严重显示缺陷，消除残余深色黑块以及终端文字保持白色导致浅色模式下完全不可读的问题。
  - 彻底清除主窗口与设置窗口写死的 `.preferredColorScheme` 修饰符以及窗口级 `appearance` 强制覆盖，解除对 `NSApp.effectiveAppearance` 的锁定，让系统外观切换通知与渲染管道畅通无阻。
  - 引入统一的 `AppearanceController` 作为全局外观唯一定义中心：主导 `NSApp.appearance`，并通过 KVO 严格监听已完全生效的 `NSApp.effectiveAppearance`，为 SwiftUI 及终端配置流程提供响应式 `@MainActor` 外观状态源。
  - 移除先于系统实际生效触发的 `AppleInterfaceThemeChangedNotification` 分布式通知竞态，杜绝根据未更新的外观读取到过时深色状态。
  - 完善 `GhosttyTerminalView` 协调器对 `isDarkMode` 外观翻转的差异对比，确保在系统深浅色切换时立即构建并应用新主题配置、同步全量重绘终端画布。

---

## [2.2.5] - 2026-10-24

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.29 and MactermKit version 1.0.27.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.29，MactermKit 至版本 1.0.27。

---
## [2.2.4] - 2026-10-23

### Fixed
- **Root-Cause Remediation for Terminal PTY I/O Latency, Slow History Restore, and Sluggish Screen Clear**:
  - Eliminated the severe VSYNC throttling bottleneck in `MactermKit`: background `ghostty_wakeup_callback` now immediately dispatches and triggers `runtime.appTick()` on the main runloop, unlocking true real-time PTY I/O throughput (from dial-up speed to hundreds of MB/s native throughput).
  - Terminal session scrollback restoration is now virtually instantaneous instead of rendering line-by-line like a sluggish typewriter.
  - Shell `clear` commands now execute and clear the screen immediately without hanging across display link refresh frames.
  - Added native `Cmd+K` ("Clear Terminal") shortcut and menu action to wipe the terminal screen and scrollback buffer instantly via Ghostty's native `clear_screen` action while automatically clearing persisted session history.
  - Added safe history replay line-capping protection in `AppModel.prepareHistoryRestoreCommand` to keep launch times snappy.
- **Dependency Updates**:
  - Upgraded `MactermKit` to version 1.0.27.

---

### Chinese
### 修复
- **根因修复终端 PTY I/O 延迟、历史记录恢复慢与清屏迟钝问题**：
  - 彻底清除 `MactermKit` 中限制 PTY I/O 消费的 60Hz 帧率节流严重缺陷：后台 `ghostty_wakeup_callback` 唤醒回调现在直接在主队列调度执行 `runtime.appTick()`，消除了将 I/O 消费延期至下一个 VSYNC 帧和多重异步 Task 调度的瓶颈，PTY 吞吐量恢复至数百 MB/s 原生级别。
  - 本地终端会话启动与历史记录回放达到秒级瞬间加载，彻底告别旧版逐行打字机式的卡顿慢速滚动。
  - 终端中执行 `clear` 命令时，清屏控制序列能够被瞬间读取消费，屏幕即刻刷空无迟滞。
  - 新增 macOS 原生 `Cmd+K`（“清除终端”）快捷键与菜单命令，直调 Ghostty 原生 `clear_screen` 动作瞬间清空屏幕与回滚缓冲区，并自动同步清除当前会话的本地持久化历史。
  - 在 `AppModel.prepareHistoryRestoreCommand` 中增加单次回放最大行数保护，保证会话恢复始终极速轻盈。
- **依赖项更新**：
  - 升级 `MactermKit` 至版本 1.0.27。

---

## [2.2.3] - 2026-10-18

### Fixed
- **Root-Cause Remediation for Settings Appearance Mode, Theme Picker, and Light Mode UI Adaptation**:
  - Bound `.preferredColorScheme(settings.isDarkMode ? .dark : .light)` across both the main window and Settings scene, ensuring all text labels, icons, and components in the sidebar, tabs, toolbar, and status bar automatically flip between dark and light Aqua mode (preventing unreadable white-on-beige text).
  - Hoisted `.sheet(item: $activeThemeTarget)` to the root of `SettingsView` (outside `TabView`), resolving AppKit's `NSTabViewController` child presentation isolation that previously required interacting with an input control to trigger presentation.
  - Dynamically bound `ThemePickerView` color scheme to match target mode (Dark / Light Aqua), resized to 480x380 to naturally fit the Settings window without clipping.
  - Refactored `RaisedCapsule` to dynamically adapt to color schemes: renders a crisp pure-white raised capsule with soft shadow in light mode (completely eliminating dirty grayish glass tint on beige surfaces), and smooth translucent glass in dark mode.
  - Expanded tap hit targets across Dark and Light mode theme rows to full row width with `.contentShape(Rectangle())` for an intuitive macOS native experience.
  - Reorganized Settings tabs: moved Shell Integration (OSC 7 / OSC 133, long-running command alerts) and Rendering engine settings from Appearance to the Terminal tab for correct category separation.
- **Dependency Updates**:
  - Automatically bumped dependencies to SSH2Kit version 1.3.28 and MactermKit version 1.0.26.

---

### Chinese
### 修复
- **根因修复外观设置、主题选择器与全界面亮色模式适配**：
  - 设置选项卡归类根因修正：将 “Shell 集成”（OSC 7 / OSC 133、后台长耗时命令提醒）与渲染引擎设置由“外观”选项卡迁移至“终端”选项卡，外观页纯粹保留主题与字体，分类严格符合 macOS 规范。
  - 全界面深浅模式动态同步：为主窗口与设置窗口场景双向绑定 `.preferredColorScheme(settings.isDarkMode ? .dark : .light)`，侧边栏、Tab 栏、未连接状态与状态栏组件完全自适应浅色模式，文字由白变黑、图标精准变深灰，彻底杜绝浅色米白底色上白字不可见的问题。
  - 模态呈现层级根因修复：将 `.sheet(item: $activeThemeTarget)` 提升至 `SettingsView` 根视图（`TabView` 外层），彻底解决 macOS AppKit `NSTabViewController` 容器子视图层级隔离导致的模态展示挂起问题，点击即可秒级原生呼出。
  - 主题选择器深浅配色与尺寸适配：将 `ThemePickerView` 尺寸优化为 480×380，完美契合偏好设置窗口并避免溢出；弹窗深浅模式自适应当前所选的深色/浅色目标。
  - 胶囊视觉高光彻底消除灰脏块：重构 `RaisedCapsule` 组件，浅色模式下采用原生精致纯白浮起胶囊配合柔和微投影，彻底清除深色玻璃滤镜在米白背景上产生的暗沉脏灰色块；深色模式维持通透单层玻璃质感。
  - 交互优化：将暗色模式与浅色模式主题选择项的热区扩大为整行点击（`.contentShape(Rectangle())`），带来丝滑的原生系统设置操作手感。
- **依赖项更新**：
  - 更新依赖项 SSH2Kit 至版本 1.3.28，MactermKit 至版本 1.0.26。

---

## [2.2.2] - 2026-10-17

### Fixed
- **Root-Cause Remediation for Auxiliary SSH Authentication (`SSH auth failed (-16)`)**:
  - Corrected custom socket I/O callbacks in `SSH2Kit` to bind the underlying `socketFD` passed from libssh2 instead of hardcoding `context.socketFD`. This prevents local Unix Domain Socket traffic destined for `ssh-agent` from being mistakenly transmitted across the remote SSH TCP stream, entirely eliminating connection stream corruption.
  - Optimized SSH authentication order: prioritize direct password authentication when configured; prioritize `ssh-agent` for public-key sessions to enable seamless passphraseless authentication.
  - Added automatic system Agent discovery: automatically query `/bin/launchctl getenv SSH_AUTH_SOCK` when launched from macOS LaunchServices / GUI environments without inherited shell environment variables.
  - Upgraded `SSH2Kit` to `1.3.27`.

---

### Chinese
### 修复
- **根因修复辅助服务通道 SSH 鉴权失败（`SSH auth failed (-16)`）**：
  - 根因修复 `SSH2Kit` 底层自定义 Socket I/O 回调：准确绑定并使用 libssh2 传递的底层实际 `socketFD`，彻底解决此前硬编码远程 TCP 连接描述符导致与本地 `ssh-agent` 通信的数据包错发至远端 SSH 会话、破坏协议数据流的严重缺陷。
  - 优化认证策略与执行顺序：配置密码时优先走密码认证，公钥会话优先尝试系统 `ssh-agent`（无感解锁受密码保护的私钥）。
  - GUI 运行环境自适应：脱离终端直接启动时，自动通过 `/bin/launchctl getenv SSH_AUTH_SOCK` 动态定位 macOS 系统 Agent Socket，确保免密能力始终可用。
  - 核心依赖升级：升级至 `SSH2Kit 1.3.27`。

---

## [2.2.1] - 2026-10-17

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.26 and MactermKit version 1.0.26.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.26，MactermKit 至版本 1.0.26。

---
## [2.2.0] - 2026-10-17

### Added
- **Curated Color Scheme Catalog & Real-Time Live Reloading**:
  - Integrated a rich catalog of 112 popular, carefully curated terminal themes derived from `iTerm2-Color-Schemes` (Tokyo Night, Catppuccin Mocha/Latte, Nord, Dracula, Gruvbox Dark, One Dark, Solarized Dark/Light, Monokai Pro, GitHub Dark/Light, Warm Beige Cream, and Slate Dark).
  - Designed dynamic theme pairing for both Dark and Light system appearances, plus per-host theme overrides for distinguishing staging, test, and production environments.
  - Implemented instant live reloading across all active SSH sessions and split panes upon theme changes with zero terminal restart or reconnect.
- **Native Shell Integration & Productivity HUD**:
  - Enabled deep Ghostty shell integration (`TERM_PROGRAM = "ghostty"`) across local shells and remote SSH sessions.
  - Automatic SFTP directory tracking: remote directory changes (OSC 7) automatically synchronize the right SFTP Inspector to the current working directory.
  - Dynamic window and tab title updates driven by shell OSC 0 and OSC 2 escape sequences.
  - Native SwiftUI Toast HUD (`ToastManager` & `ToastView`) delivering floating status toasts with execution duration and exit codes when long-running commands (>=5s) complete, paired with background system notifications.
- **Dual-Channel SSH Architecture & Handshake Resilience**:
  - Fixed root cause of `LIBSSH2_ERROR_SOCKET_RECV (-43)` in `SSH2Kit` by strictly returning `-EAGAIN` during non-blocking Socket I/O as required by libssh2.
  - Decoupled interactive terminal PTY state from auxiliary SFTP and host telemetry, ensuring the status bar accurately reflects active terminal connectivity even when auxiliary telemetry is establishing.
  - Added seamless public key (`.pub`) to private key fallback and path normalization across both PTY and libssh2 channels.
  - Upgraded dependencies: `SSH2Kit` to 1.3.25 and `MactermKit` to 1.0.26.

---

### Chinese
### 新增
- **甄选终端配色库与实时动态无感热切换**：
  - 深度集成精选自 `iTerm2-Color-Schemes` 的 112 款主流经典配色方案（Tokyo Night、Catppuccin Mocha/Latte、Nord、Dracula、Gruvbox Dark、One Dark、Solarized Dark/Light、Monokai Pro、GitHub Dark/Light、Warm Beige Cream 与 Slate Dark）。
  - 支持随系统深浅外观自适应切换的双主题配对，并支持为单台主机单独配置专属高亮主题（如为生产环境设置醒目警示色）。
  - 全面打通活跃终端实时渲染联动，切换主题或字号时所有活动终端及分屏会话毫秒级重绘生效，无需重启或重新连接。
- **原生 Shell 深度集成与智能 HUD 气泡**：
  - 自动向本地 Shell 与远端 SSH 会话注入 Ghostty Shell Integration 特性（`TERM_PROGRAM = "ghostty"`）。
  - OSC 7 远端目录智能联动：终端切换工作目录时，右侧 SFTP 检查器面板自动同步跳转至对应路径。
  - 支持 OSC 0 / OSC 2 动态窗口与标签标题智能更新。
  - 内置零外部依赖的原生 SwiftUI 浮动气泡 HUD（`ToastManager` 与 `ToastView`），长耗时命令（>=5秒）执行完毕后自动弹出耗时与退出码提示，并在后台静默时联动 macOS 系统通知。
- **双通道 SSH 稳态架构与握手韧性修复**：
  - 根因修复 `SSH2Kit` 在非阻塞 Socket I/O 中遇到 `EAGAIN` 时错误返回 `-1` 导致 libssh2 握手抛出 `LIBSSH2_ERROR_SOCKET_RECV (-43)` 的核心缺陷，恢复严格的 `-EAGAIN` 规范返回。
  - 彻底解耦交互式 PTY 终端通道与后台 SFTP / 系统指标遥测通道，消除界面虚假“连接失败”报错与状态割裂。
  - 全流程支持误选 `.pub` 公钥文件时自动推导对应私钥，保证认证路径的鲁棒性。
  - 核心依赖升级：升级至 `SSH2Kit 1.3.25` 与 `MactermKit 1.0.26`。

---

## [2.1.8] - 2026-10-13

### Added
- **Warm Beige Light Theme with Unified Palette**:
  - Implemented an elegant, warm beige cream light palette (`#f5f2eb`) designed for extended reading comfort.
  - Strict color unification across the titlebar, terminal surface canvas, and bottom status bar, achieving complete seamlessness with zero color seams.
  - Sidebar styled in a slightly deeper warm beige tone (`#ebe5da`) for distinct visual hierarchy.
  - Tailored light terminal typography: deep charcoal text (`#24292f`), subtle selection highlight (`#d8d0bf`), refined blue cursor (`#0969da`), and a high-contrast ANSI 16-color palette.
  - Adaptive floating status bar capsule and window appearance synchronization for seamless hot switching between dark Slate and light Beige.

---

### Chinese
### 新增
- **无缝米色浅色主题（Warm Beige Cream）**：
  - 带来温润优雅的高级暖米色调浅色主题（`#f5f2eb`），温和护眼且富有现代质感。
  - 严格保持终端部分标题栏、终端主界面画布与底部状态栏色调完全统一，实现纯粹的无缝融合。
  - 侧边栏采用稍微深一点的暖米色（`#ebe5da`），层次分明且视觉自然。
  - 适配深炭灰高对比文字（`#24292f`）、雅致蓝光标（`#0969da`）、柔和选区与清晰明丽的 16 色 ANSI 调色板。
  - 底部浮动状态栏胶囊与系统窗口外观随深浅主题动态自适应，支持秒级无感热切换。

---

## [2.1.7] - 2026-10-13

### Fixed
- **Seamless Terminal Slate Background Unification**:
  - Restored unified slate background color (`#24272e`) across Ghostty terminal canvas in dark appearance, perfectly matching the top titlebar / session tab bar and bottom status bar.
  - Eliminated the visual regression where GitHub Dark forced an opaque jet-black canvas (`#101216`), removing all visible color seams and border discrepancy around the terminal body.
  - Standardized container views (`TerminalView` & `LocalTerminalView`) with solid Slate theme background to maintain visual cohesion across split panes and vibrancy states.

---

### Chinese
### 修复
- **终端背景色与上下栏无缝统一**：
  - 彻底恢复深色模式下终端画布与应用全局 Liquid Glass Slate 灰青色调（`#24272e`）的严格统一，使终端内容区域与顶部标题/标签栏、底部状态栏完全浑然一体。
  - 修复深色模式下 Ghostty 渲染器因引入 GitHub Dark 导致画布变为纯黑（`#101216`）的视觉断层回归，彻底消除终端四周与上下两条栏之间的色差缝隙。
  - 规范 SSH 远程会话与本地终端容器底色层级，确保在开启或关闭“生动感（玻璃效果）”时均呈现一致纯正的 Slate 质感。

---

## [2.1.6] - 2026-10-13

### Fixed
- **Terminal Appearance Real-Time Synchronization**:
  - Connected live Ghostty surfaces (both local shell and SSH tabs, including split views) to Appearance settings via main-thread notification and real-time observers. Font size, font family, color scheme themes, and background vibrancy take effect instantly across all active terminals without requiring restart or reconnection.
  - Resolved Ghostty font-family list caching by clearing the repeatable font list before applying user selection.
  - Added localization for terminal theme options ("Follow System", "Light", "Dark").

---

### Chinese
### 修复
- **终端外观设置实时动态联动**：
  - 全面打通本地终端与 SSH 远程会话（含所有分屏终端）与“外观”设置的即时联动。调整字体大小、字体家族、配色主题及毛玻璃生动感效果时，所有处于活跃状态的终端界面均能即时毫秒级重绘生效，无需重启或重新连接。
  - 修复 Ghostty 字体列表增量追加导致的字体家族切换无效问题，切换时重置字体列表以确保所选字体优先加载。
  - 补充主题选项（“跟随系统”、“浅色”、“深色”）完整的本地化多语言支持。

---

## [2.1.5] - 2026-10-12

### Added
- **Complete Logic Implementation for Settings**:
  - **Terminal Appearance & Themes**: Fully connected the Appearance tab to Ghostty Metal renderer. Theme selection (System, Light, Dark) now dynamically updates the terminal palette in real time, and the Vibrancy toggle enables native semi-transparent background blur.
  - **Disconnect Confirmation**: Added session disconnect confirmation dialog when closing active SSH tabs via tab close button, shortcut (Cmd+W), or context menu when "Confirm before disconnecting" is enabled.
  - **Auto-Reconnect**: Implemented automatic retry mechanism for unexpected SSH session disconnections with backoff delay.
  - **SFTP Preferences**: Added live filtering for hidden files based on the "Show hidden files" toggle, and implemented overwrite protection for uploads and downloads when "Overwrite existing files" is disabled.
- **Settings Architecture Cleanup**:
  - Reorganized Appearance and Terminal settings tabs, moving theme and typography into Appearance while focusing Terminal on session history and buffer management.
  - Removed deprecated zombie placeholders (subtle grid and text glow) from legacy views.

---

### Chinese
### 新增
- **全面补齐所有设置项实际逻辑**：
  - **终端外观与色彩主题**：彻底打通“外观”设置与 Ghostty Metal 渲染核心。主题配色（跟随系统、浅色、深色）现已实时动态生效，且“生动感（玻璃效果）”原生接入 Ghostty 半透明磨砂背景模糊。
  - **断开连接前确认**：在开启“断开连接前确认”时，通过标签栏关闭按钮、快捷键 (Cmd+W) 或右键菜单关闭活跃 SSH 会话均会弹出安全确认弹窗。
  - **连接异常自动重连**：为非主动退出的 SSH 异常断开添加自动重连重试机制及退避延迟。
  - **SFTP 偏好设置生效**：在文件列表中根据“显示隐藏文件”开关实时过滤以点号开头的文件；在上传和下载时遵循“覆盖已有文件”开关，保护已有文件不被意外覆盖。
- **设置界面架构重构**：
  - 重新梳理“外观”与“终端”选项卡划分，将色彩风格与排版收归“外观”，将“终端”聚焦于会话历史与缓冲区控制。
  - 彻底清理早期纯 SwiftUI 临时视图遗留的无效假开关（隐形网格与文本发光）。

---

## [2.1.4] - 2026-10-02

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.23 and MactermKit version 1.0.24.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.23，MactermKit 至版本 1.0.24。

---
## [2.1.3] - 2026-09-24

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.22 and MactermKit version 1.0.24.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.22，MactermKit 至版本 1.0.24。

---
## [2.1.2] - 2026-09-20

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.21 and MactermKit version 1.0.24.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.21，MactermKit 至版本 1.0.24。

---
## [2.1.1] - 2026-09-20

### Fixed
- **Local Terminal Shell Detection**: The bottom status bar always showed the fallback shell name (e.g. "zsh") regardless of what was actually running in the terminal. Root cause: `proc_listchildpids` returns an empty list on current macOS releases — even for live, direct children of the calling process — so the targeted child-enumeration walk shipped in 2.1.0 silently found nothing and always fell through. Child enumeration now uses a sysctl `KERN_PROC_ALL` snapshot (the API that powered the original working implementation), with a race-safe retry loop. When MactermKit's `ptyPID` is available (1.0.24+) it anchors the walk at the exact shell process, removing the start-time heuristic entirely.

---

### Chinese
### 修复
- **本地终端 Shell 检测**：底部状态栏无论如何都显示兜底的 shell 名（如 "zsh"），与终端里实际运行的程序无关。根因：当前 macOS 版本中 `proc_listchildpids` 即使对调用者自己存活的直接子进程也返回空列表，导致 2.1.0 引入的定向子进程枚举静默失效、每次都穿透到兜底分支。子进程枚举改回 sysctl `KERN_PROC_ALL` 快照方案（最初验证可用的实现），并加入竞态重试；MactermKit 的 `ptyPID`（1.0.24+）可用时仍优先以它精确定位遍历起点，彻底去除启动时间猜测。

---

## [2.1.0] - 2026-09-20

### Fixed
- **SSH Host Key Verification**: Host keys are no longer auto-accepted. A changed or unknown host key now requires an explicit user decision in the trust dialog (Cancel actually cancels), and the embedded `ssh` fallback path uses `StrictHostKeyChecking=accept-new` instead of `no`. Man-in-the-middle attacks via changed host keys are now detected and blocked.
- **Window Size Persistence**: Rewrote window frame persistence to save/restore under a stable `UserDefaults` key. The previous approach relied on `setFrameAutosaveName`, which SwiftUI replaces with an unstable autosave name embedding a runtime type-metadata address, so saved frames could never be found again on the next launch.
- **Sync Token Storage**: GitHub/Dropbox OAuth tokens and the sync master password are now stored in the Keychain instead of plaintext `UserDefaults` (existing values migrate automatically on first launch).
- **Weak Sync Encryption**: Cloud sync encryption upgraded from a single SHA-256 round with a static salt to PBKDF2-HMAC-SHA256 (600,000 iterations) with a per-message random salt (`MACSSH_ENC:v2:` format). Previously synced legacy payloads remain decryptable.
- **Scrollback History Hardening**: Local terminal scrollback files are now written with `0600` permissions inside a `0700` directory, and orphaned history files of closed tabs are pruned on launch.
- **Cooperative SSH Cancellation** (requires SSH2Kit 1.3.21): Cancelling a stuck connection now aborts the underlying libssh2 handshake immediately via socket I/O callbacks instead of leaving a zombie connection; `disconnect()` also works while the session actor is blocked inside a handshake.
- **Connection Editor Password**: Clearing the password field now removes the stored Keychain password on save instead of silently keeping the old one.
- **Launch Crash Guard**: Replaced a `Dictionary(uniqueKeysWithValues:)` call in tab restoration that crashed at startup when `connections.json` contained duplicated ids.
- **macssh:// URL Scheme**: Validates port range (1–65535) and hostname characters before auto-creating connections from external links.

### Changed
- **Foreground Process Detection**: The local terminal status bar now reads the PTY child pid directly from the terminal surface (requires MactermKit 1.0.24) instead of enumerating the whole system process table every few seconds; a targeted libproc query over the app's own process tree remains as fallback.
- **Ghostty User Config**: No longer overwrites the user's `~/.config/ghostty/config` on every surface update; font settings are applied per-surface via the C API and only when they actually change.
- **Status Bar History Writes**: Switching sidebar tabs no longer rewrites all terminal scrollback files; history is persisted on app resign/terminate only.
- **Monitor Loop**: Remote metrics polling stops after repeated consecutive failures and logs via `os.Logger` instead of `print`.
- **Dependency Updates**: SSH2Kit 1.3.21 (cooperative cancellation, ECANCELED-aware I/O callbacks), MactermKit 1.0.24 (ghostty v1.3.1 core + `ghostty_surface_pid` API).

---

### Chinese
### 修复
- **SSH 主机密钥校验**：主机密钥不再被自动接受。密钥未知或变更时必须在信任对话框中明确确认（"取消"真正生效），内嵌 `ssh` 回退路径也从 `StrictHostKeyChecking=no` 改为 `accept-new`。通过篡改主机密钥发起的中间人攻击现在会被检测并阻止。
- **窗口尺寸记忆**：重写窗口 frame 持久化，改为在稳定的 `UserDefaults` 键下手动保存/恢复。原方案依赖的 `setFrameAutosaveName` 会被 SwiftUI 以内嵌运行时类型元数据地址（ASLR 随机）的不稳定键名覆盖，导致每次启动都查不到上次保存的尺寸。
- **同步凭据存储**：GitHub/Dropbox OAuth token 与同步主密码从明文 `UserDefaults` 迁移至钥匙串（首次启动自动迁移旧值）。
- **同步加密增强**：云端同步加密从"固定盐 + 单轮 SHA-256"升级为 PBKDF2-HMAC-SHA256（600,000 轮迭代）+ 每条消息独立随机盐（`MACSSH_ENC:v2:` 格式），旧格式数据仍可解密。
- **终端历史加固**：本地终端 scrollback 文件以 `0600` 权限写入 `0700` 权限目录，启动时自动清理已关闭标签页的孤儿历史文件。
- **SSH 连接协作取消**（需 SSH2Kit 1.3.21）：取消卡住的连接时，现在通过 socket I/O 回调立即中止底层 libssh2 握手，不再留下僵尸连接；会话 actor 被握手阻塞时 `disconnect()` 也能正常执行。
- **连接编辑器密码**：清空密码字段后保存会真正删除钥匙串中的旧密码。
- **启动崩溃防护**：修复标签页恢复中 `Dictionary(uniqueKeysWithValues:)` 在 `connections.json` 含重复 id 时启动即崩溃的问题。
- **macssh:// URL Scheme**：外部链接自动建连前校验端口范围（1–65535）与主机名字符。

### 变更
- **前台进程检测**：本地终端状态栏现在直接从终端 surface 读取 PTY 子进程 pid（需 MactermKit 1.0.24），不再每隔几秒全量枚举系统进程表；保留基于 libproc 的定向进程树查询作为兜底。
- **Ghostty 用户配置**：不再在每次 surface 更新时覆写用户的 `~/.config/ghostty/config`；字体设置通过 C API 按表面应用，且仅在设置实际变化时执行。
- **状态栏历史写入**：切换侧栏标签不再重写全部终端 scrollback 文件，历史仅在应用失焦/退出时持久化。
- **监控循环**：远程指标轮询在连续失败后自动停止，日志改用 `os.Logger`。
- **依赖更新**：SSH2Kit 1.3.21（协作取消、ECANCELED 感知 I/O 回调）、MactermKit 1.0.24（ghostty v1.3.1 核心 + `ghostty_surface_pid` API）。

---

## [2.0.14] - 2026-09-16

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.18 and MactermKit version 1.0.23.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.18，MactermKit 至版本 1.0.23。

---
## [2.0.13] - 2026-09-10

### Fixed
- **Window Size Persistence**: Fixed an issue where the application window failed to reliably remember its size and position across launches. The root cause was a race condition where `setFrameAutosaveName` was called asynchronously via `DispatchQueue.main.async`, allowing SwiftUI's `WindowGroup` to overwrite the restored frame. Replaced the async `NSView` callback with a synchronous `viewDidMoveToWindow()` lifecycle hook to ensure frame autosave is registered before SwiftUI applies its default geometry.

---

### Chinese
### 修复
- **窗口尺寸记忆修复**：修复应用窗口在重新启动后无法可靠恢复上次关闭时大小与位置的问题。根因是 `setFrameAutosaveName` 通过 `DispatchQueue.main.async` 异步调用，导致与 SwiftUI `WindowGroup` 的窗口恢复逻辑产生时序竞争，SwiftUI 会在 autosave 生效前覆盖已保存的窗口尺寸。改用 `viewDidMoveToWindow()` 同步生命周期回调，确保在 SwiftUI 应用默认几何之前完成 frame autosave 注册。

---

## [2.0.12] - 2026-09-09

### Fixed
- **Local Terminal Tab Switching**: Fixed an issue where switching between local terminal tabs failed to update the visible terminal surface, continuing to display output from the previous tab. Refactored `SurfaceViewHost` into a dedicated container architecture (`SurfaceHostContainerView`) to dynamically manage surface detachment, attachment, and focus, and bound explicit SwiftUI Identity to local terminal surface hosts.
- **Local Terminal Tab Auto-Naming**: Fixed an issue where closed tab numbers were never reclaimed, causing new tabs to use ever-increasing numbers (e.g., Terminal 6 after closing Terminal 2–5). Replaced the monotonically-incrementing counter with a dynamic smallest-available-number algorithm.
- **Dynamic Shell & Foreground Process Detection**: Fixed an issue where the status bar statically displayed the default shell (e.g., `zsh`) and failed to update when switching shells (e.g., running `bash`, `fish`) or commands. Now dynamically queries the PTY process tree via `sysctl` to reflect the active foreground process in real time.

---

### Chinese
### 修复
- **本地终端标签页切换内容同步修复**：修复在多个本地终端标签页之间切换时，中间终端区域仍渲染旧标签页画面、新标签页内容未能及时展示的问题。将 `SurfaceViewHost` 重构为标准容器架构（`SurfaceHostContainerView`），动态管理底层终端视图的卸载、挂载与键盘焦点传递，并为本地终端视图绑定显式 Tab 标识，确保标签页切换时内容与焦点实时同步。
- **本地终端标签页自动命名修复**：修复关闭标签页后其编号不会被回收、新建标签页编号持续递增的问题（例如关闭 Terminal 2–5 后新建仍为 Terminal 6）。移除单调递增的全局计数器，改为动态查找最小可用编号。
- **底部状态栏 Shell 与前台进程动态识别**：修复本地终端底部状态栏固定显示系统静态默认 Shell（如 `zsh`），在用户切换 Shell（如启动 `bash`、`fish`）或运行交互命令时未能动态更新的问题。现通过 `sysctl` 实时追踪 PTY 子进程树，精准呈现当前活跃前台命令名称。

---

## [2.0.11] - 2026-09-06

### Fixed
- **Interactive Single-Key Input (topgrade / CLI prompts)**: Fixed an issue where interactive CLI prompt responses (e.g., `(y)es/(N)o/(s)hell/(q)uit` during `topgrade` update errors) were ignored or dropped because typed keys were dispatched as raw text streams rather than key events, triggering bracketed paste wrapping or silent key dropping. Upgraded to **MactermKit 1.0.23**.

### Changed
- Updated dependencies to **MactermKit 1.0.23**.

---

### Chinese
### 修复
- **交互式单键输入修复（topgrade / CLI 交互提示）**：修复在终端执行 `topgrade` 等工具遇到错误交互提示（如 `Retry? (y)es/(N)o/(s)hell/(q)uit`）时，终端无法接收单字符 `y/n/s/q` 输入的问题。根因是输入字符被当做纯文本流而非键盘事件派发，触发了终端括号粘贴（Bracketed Paste）或被静默丢弃。升级至 **MactermKit 1.0.23**，统一使用按键事件派发按键输入。

### 变更
- 升级核心依赖组件至 **MactermKit 1.0.23**。

---

## [2.0.10] - 2026-09-04

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.17 and MactermKit version 1.0.22.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.17，MactermKit 至版本 1.0.22。

---
## [2.0.9] - 2026-09-01

### Added
- **Terminal Drag-and-Drop Path Pasting**: Dragging files or folders from Finder directly into the terminal window automatically pastes their POSIX shell-escaped paths.
- **SFTP Drag-and-Drop Upload**: Dragging files or folders into the SFTP Inspector panel automatically uploads them to the current remote directory with a drop target overlay.
- **Tab Drag-and-Drop Reordering**: Rearrange session and local terminal tabs in the titlebar tab bar via drag-and-drop with spring animation and persisted ordering.

### Fixed
- **Inspector Panel Resize Flood**: Fixed a critical issue where opening/closing the SFTP Inspector panel caused dozens of SIGWINCH signals to the remote shell during animation, flooding the terminal with duplicate prompt lines. Upgraded to **MactermKit 1.0.22** which debounces rapid resize events.

### Changed
- Updated dependencies to **MactermKit 1.0.22**.

---

### Chinese
### 新增
- **终端文件拖放路径粘贴**：支持从 Finder 直接拖放文件或文件夹到终端窗口，自动进行 POSIX Shell 特殊字符转义并粘贴文件路径。
- **SFTP 拖放上传**：支持将本地文件或文件夹直接拖放至 SFTP 侧边栏面板，带有视觉拖放高亮区域并自动上传到当前远程目录。
- **Tab 标签页拖拽重排**：支持在顶部标题栏中拖拽会话标签页与本地终端标签页进行重新排序，支持弹性动画与顺序持久化保存。

### 修复
- **侧面板 Resize 风暴修复**：修复打开/关闭 SFTP Inspector 侧面板时，面板动画过程中向远端 Shell 连续发送大量 SIGWINCH 信号，导致终端被重复提示符行淹没的严重问题。升级至 **MactermKit 1.0.22**，对快速连续的窗口尺寸变更进行防抖合并。

### 变更
- 升级核心依赖组件至 **MactermKit 1.0.22**。

---

## [2.0.8] - 2026-09-01

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.16 and MactermKit version 1.0.20.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.16，MactermKit 至版本 1.0.20。

---
## [2.0.7] - 2026-09-01

### Fixed
- **Complete Terminal Scrollback Capture**: Upgraded to **MactermKit 1.0.20** using `GHOSTTY_POINT_ACTIVE` coordinate targeting, ensuring the full terminal scrollback buffer and active grid are completely captured without viewport height truncation.
- **Inspector Panel Resize Flood**: Fixed a critical issue where opening/closing the SFTP Inspector panel caused dozens of SIGWINCH signals to the remote shell during animation, flooding the terminal with duplicate prompt lines. Upgraded to **MactermKit 1.0.21** which debounces rapid resize events.
- **Terminal History Clear**: Fixed `clear` command not resetting saved session history; the terminal now correctly purges persisted history when the scrollback buffer is empty.

### Changed
- Updated dependencies to **MactermKit 1.0.21**.

---

### Chinese
### 修复
- **终端回滚历史完整读取与防截断**：升级核心引擎至 **MactermKit 1.0.20**，切换至 `GHOSTTY_POINT_ACTIVE` 全域坐标锚定，彻底解决历史记录读取仅获取当前视口高度被截断的问题，完整捕获并持久化全部回滚缓冲区与活跃网格内容。
- **侧面板 Resize 风暴修复**：修复打开/关闭 SFTP Inspector 侧面板时，面板动画过程中向远端 Shell 连续发送大量 SIGWINCH 信号，导致终端被重复提示符行淹没的严重问题。升级至 **MactermKit 1.0.21**，对快速连续的窗口尺寸变更进行防抖合并。
- **终端历史 `clear` 修复**：修复执行 `clear` 命令后已保存的会话历史未被正确清除的问题，现在当回滚缓冲区为空时正确清理持久化历史。

### 变更
- 升级核心依赖组件至 **MactermKit 1.0.21**。

---

## [2.0.6] - 2026-08-29

### Fixed
- **CI Dependency Upgrade Pipeline**: Fixed the automated dependency bumping workflow to use strict SemVer tag sorting and single-direction upgrade checks, preventing accidental dependency downgrades.
- **Dependency Locking**: Locked MactermKit to 1.0.19 and SSH2Kit to 1.3.15.

---

### Chinese
### 修复
- **CI 依赖升级流水线**：重构依赖检查机制，改用严格的 SemVer Git Tag 解析与单向递增校验，彻底杜绝依赖反向降级。
- **依赖版本锁定**：严格锁定 MactermKit 至 1.0.19，SSH2Kit 至 1.3.15。

---

## [2.0.5] - 2026-08-29

### Fixed
- **Local Shell History & Clean Startup**: Fixed an issue where reopening local terminal tabs would cause duplicate login banners (`Last login`) and stacked divider artifacts (`Quitted at` / `Restored at`), ensuring clean, native shell startup and seamless history restoration.
- **Clipboard Non-Text & Image Paste Crash**: Fixed a fatal `SIGSEGV` crash when pasting images or non-text data from the clipboard by safeguarding against NULL pointer dereferences in the native clipboard bridge.
- **Active-Only Titlebar Session Tabs**: The top titlebar tab bar now only displays actively connected SSH host sessions instead of listing all saved hosts from the sidebar, preventing horizontal overflow and keeping multi-tab navigation clean and uncluttered.
- **Unified Modern Unconnected Prompt**: Completely eliminated legacy prompt views and standardized all host preview states on the modern Liquid Glass host view.

### Changed
- Updated dependencies to **MactermKit 1.0.19** (with safe clipboard decoding, full scrollback buffer reading, and resize deduplication) and **SSH2Kit 1.3.15**.

---

### Chinese
### 修复
- **本地 Shell 启动与历史恢复纯净化**：彻底修复本地终端恢复时产生双重登录信息（`Last login`）以及堆叠分割线（`Quitted at` / `Restored at`）的显示异常，实现纯净的原生 Shell 启动与无污染的历史恢复。
- **剪贴板图片与非文本粘贴崩溃**：彻底修复剪切板内容为图片或非纯文本时在终端内粘贴导致程序崩溃（SIGSEGV）的底层空指针解引用问题。
- **顶部会话标签栏仅显示已连接主机**：顶部标签栏现在仅展示真正已连接或正在连接的远程会话，侧边栏切换浏览未连接主机时不再污染顶部标签栏，彻底杜绝横向标签拥挤溢出。
- **统一现代未连接卡片**：彻底移除旧版简陋提示界面，统一呈现全套现代 Liquid Glass 主机就绪卡片。

### 变更
- 升级核心依赖组件至 **MactermKit 1.0.19**（安全剪贴板解析、全量滚动缓冲区读取与窗口缩放去重）与 **SSH2Kit 1.3.15**。

---

## [2.0.4] - 2026-08-29

### Changed
- Automatically bumped dependencies to SSH2Kit version 1.3.15 and MactermKit version 1.0.17.

---

### Chinese
### 变更
- 自动更新依赖项 SSH2Kit 至版本 1.3.15，MactermKit 至版本 1.0.17。

---
## [2.0.3] - 2026-08-29

### Fixed
- **Local Shell History & Clean Startup**: Fixed an issue where reopening local terminal tabs would cause duplicate login banners (`Last login`) and stacked divider artifacts (`Quitted at` / `Restored at`), ensuring clean, native shell startup and seamless history restoration.
- **Clipboard Non-Text & Image Paste Crash**: Fixed a fatal `SIGSEGV` crash when pasting images or non-text data from the clipboard by safeguarding against NULL pointer dereferences in the native clipboard bridge.
- **Active-Only Titlebar Session Tabs**: The top titlebar tab bar now only displays actively connected SSH host sessions instead of listing all saved hosts from the sidebar, preventing horizontal overflow and keeping multi-tab navigation clean and uncluttered.
- **Unified Modern Unconnected Prompt**: Completely eliminated legacy prompt views and standardized all host preview states on the modern Liquid Glass host view.

### Changed
- Updated dependencies to **MactermKit 1.0.19** (with safe clipboard decoding, full scrollback buffer reading, and resize deduplication) and **SSH2Kit 1.3.15**.

---

### Chinese
### 修复
- **本地 Shell 启动与历史恢复纯净化**：彻底修复本地终端恢复时产生双重登录信息（`Last login`）以及堆叠分割线（`Quitted at` / `Restored at`）的显示异常，实现纯净的原生 Shell 启动与无污染的历史恢复。
- **剪贴板图片与非文本粘贴崩溃**：彻底修复剪切板内容为图片或非纯文本时在终端内粘贴导致程序崩溃（SIGSEGV）的底层空指针解引用问题。
- **顶部会话标签栏仅显示已连接主机**：顶部标签栏现在仅展示真正已连接或正在连接的远程会话，侧边栏切换浏览未连接主机时不再污染顶部标签栏，彻底杜绝横向标签拥挤溢出。
- **统一现代未连接卡片**：彻底移除旧版简陋提示界面，统一呈现全套现代 Liquid Glass 主机就绪卡片。

### 变更
- 升级核心依赖组件至 **MactermKit 1.0.19**（安全剪贴板解析、全量滚动缓冲区读取与窗口缩放去重）与 **SSH2Kit 1.3.15**。

---
## [2.0.2] - 2026-08-28

### Fixed
- **Terminal Scrollback & Window Resize Stability**: Fixed an issue where terminal history would be wiped upon resizing the application window by reading full scrollback surface buffer (`GHOSTTY_POINT_SURFACE`), deduplicating resize events, and preserving login shell session environments.
- **Inspector State Persistence**: Right-side inspector panel toggle state is now persistently remembered across app restarts and tab switches.
- **Menu Bar What's New Entry**: Added "What's New in MacSSH" to both the main application menu and the Help menu for quick access to feature highlights.

---

### Chinese
### 修复
- **终端回滚与窗口缩放稳定性**：彻底修复调整软件窗口大小时历史记录被清除的问题，升级为全量滚动缓冲区读取（`GHOSTTY_POINT_SURFACE`）、尺寸去重节流以及原生 Login Shell 环境保留。
- **右侧侧边栏状态持久化**：右侧检查器侧边栏展开/折叠状态现已支持跨标签页和跨应用重启的永久记忆。
- **菜单栏新功能介绍入口**：在应用主菜单和“帮助”菜单中新增“MacSSH 新功能介绍”，支持随时查看版本核心亮点。

---

## [2.0.1] - 2026-08-27

### Added
- **Manual SSH Connection Control**: SSH sessions now never auto-connect upon selection; explicit click on "Connect" button or toolbar is required.
- **Sidebar Host Context Actions**: Added dedicated "Connect" and "Disconnect" options directly in the sidebar host right-click context menu.
- **Dedicated Disconnect Handling**: Clicking Disconnect cleanly terminates the remote SSH session without closing the active tab or kicking the user back to the local shell.

### Fixed
- Fixed multi-SSH parallel state synchronization and accurately resolved false "disconnected" indicators when managing concurrent SSH tabs.
- Fixed CPU metric calculation diff base and added non-Linux fallback to ensure real-time CPU percentages report accurately.

---

### Chinese
### 新增
- **SSH 手动显式连接控制**：打开或切换 SSH 主机时不自动触发连接，必须点击「连接」按钮或工具栏播放键才启动连接。
- **侧边栏主机右键快捷操作**：侧边栏主机右键菜单新增「连接」与「断开」选项。
- **独立断开连接处理**：点击断开连接仅终止当前 SSH 会话并保留在当前页面，绝不关闭标签页，绝不跳转到本地 Shell。

### 修复
- 彻底解决多 SSH 连接并行状态脱节问题，准确同步多标签页连接指示器。
- 修复 CPU 监控指标差分基准偏差与非 Linux 环境 Fallback，确保实时 CPU 百分比真实准确反馈。

---

## [2.0.0] - 2026-08-27

### Added
- **Code Snippets Library**: Built-in shell snippets panel inside the right Inspector sidebar, supporting one-click execution into active SSH and local terminal sessions, custom categories, and command search.
- **Liquid Glass Design System**: Native macOS modern visual hierarchy with 2-layer session tabs, unified Slate background (`#24272e`), and transparent titlebar integration.
- **Modern System Metrics & Inspector**: Redesigned server resource cards with full-width capsule progress indicators (Memory, Disk, Load, CPU) and 3-mode Inspector tabs (`[SFTP | Monitor | Snippets]`).
- **Local Shell Inspector & Floating Status**: Local terminals now support the right Inspector sidebar with snippets library, live uptime status bar, and horizontal/vertical split terminal multiplexing.
- **What's New Sheet**: Native SwiftUI `WhatsNewSheetView` onboarding experience for major release introductions.

### Fixed
- Fixed third-layer toolbar frame wrapper on macOS 26+ and removed background color seam discrepancies across titlebar and status bar.
- Eliminated upstream libssh2 link-time object file version mismatch warnings.

---

### Chinese
### 新增
- **全功能代码片段库（Code Snippets）**：右侧检查器侧边栏内置代码片段管理，支持一键注入并执行到当前 SSH 或本地终端、分类管理与快捷搜索。
- **全新 Liquid Glass 设计语言**：极简双层会话标签栏，全屏统一 Slate 灰青色调（`#24272e`），透明标题栏与终端无缝融合。
- **现代化系统监控与检查器**：全宽胶囊进度条呈现内存、磁盘与负载监控，右侧 Inspector 提供 `[SFTP | 监控 | 代码片段]` 3 项纯图标切换。
- **本地终端检查器与悬浮状态栏**：本地 Shell 全面支持右侧代码片段侧边栏、实时会话计时状态栏与多方向一键分屏。
- **大版本新功能提示窗**：内置原生 SwiftUI `WhatsNewSheetView`，直观呈现 2.0.0 核心更新。

### 修复
- 彻底移除 macOS 26+ 顶部工具栏多余的系统外壳，消除标题栏与底部状态栏区域的色差。
- 治理并消除上游 libssh2 静态库与目标 SDK 版本不匹配的链接器告警。

---

## [1.10.0] - 2026-08-26

### Added
- Local terminal session history persistence: automatically saves and restores terminal output and scrollback buffer across app restarts with timestamp dividers (`Quitted at` / `Restored at`).
- Configurable session history settings: toggle history restoration, customize scrollback line limit (1,000 ~ 50,000 lines), and clear history cache directly in Preferences.
- Multi-stage input source synchronization and first-responder focus hooks to reliably lock default keyboard input source (e.g. ABC) without interference from other apps.

### Fixed
- Fixed foreground system notification suppression on macOS by implementing `UNUserNotificationCenterDelegate` presentation handler.

---

### Chinese
### 新增
- 本地终端输出历史持久化与恢复：应用重启后自动恢复上次本地终端的输出内容与回滚缓冲区，并带有退出与恢复时间分隔线（`Quitted at` / `Restored at`）。
- 会话历史偏好设置：支持开关历史记录加载、自定义历史保留行数上限（1,000 ~ 50,000 行）以及一键清空历史记录。
- 增强默认输入法锁定机制：引入多阶段延迟确认与第一响应者焦点联动，彻底解决从其他应用切回时输入法被重置的问题。

### 修复
- 修复 macOS 前台系统通知被静默抑制的问题（实现 `UNUserNotificationCenterDelegate` 代理）。

---

## [1.9.17] - 2026-08-25

### Added
- Migrated local terminal tabs from the horizontal top bar to vertical list items in the "Local Shell" sidebar section.
- Added collapsible sidebar sections for "Local Shell" and "Connections" with always-visible add buttons (`+`) and persistent collapse state.
- Added full Terminal.app-style context menu for local tabs (Rename, Close, Close Other Tabs, Close Tabs Below, Move Up, Move Down, Duplicate Tab).
- Added shortcut support: `Command+T` to create new local terminal tab (auto-expanding section), `Command+N` for new SSH connection, `Command+W` to close tab.

### Changed
- Removed horizontal tab bar container for a cleaner terminal workspace.
- Enhanced state persistence across app restarts (tabs, active selection, section collapse state, and window geometry).

---

### Chinese
### 新增
- 将本地终端标签页从界面顶部的横向 Tab Bar 迁移至侧边栏「本地 Shell」中纵向排列。
- 为侧边栏「本地 Shell」和「连接」分区添加一键折叠/展开功能，折叠状态下 `+` 按钮常驻可见，并支持持久化。
- 为本地终端标签页引入完整的 Terminal.app 风格右键菜单（重命名、关闭、关闭其他标签页、关闭下方标签页、上移、下移、复制标签页）。
- 快捷键优化：`Command+T` 新建本地终端（折叠时自动展开并聚焦）、`Command+N` 新建 SSH 连接配置、`Command+W` 关闭标签页。

### 变更
- 移除顶部横向标签栏，提供更纯净专注的终端视野。
- 增强全维度状态持久化（标签页列表、选中项、侧边栏折叠状态与窗口大小位置）。

---

## [1.9.16] - 2026-08-09

### Fixed
- Fixed live font switching in terminal view by adding missing `ghostty_config_load_default_files` call during runtime surface config update and persisting selected font config to `~/.config/ghostty/config`.

---

### Chinese
### 修复
- 彻底解决终端字体无法即时切换生效的问题：在运行时表面配置更新中补充调用 `ghostty_config_load_default_files`，并同步写出字体与回退链配置至 `~/.config/ghostty/config`，确保新旧标签页与设置更改均能立即无缝切换渲染字体。

---

## [1.9.15] - 2026-08-09

### Fixed
- Fixed Nerd Font icons (e.g. Apple logo, powerline symbols) displaying incorrectly as pi (`π`) when using standard fonts like JetBrains Mono, by configuring automatic font fallback chains (`Symbols Nerd Font`, `FiraCode Nerd Font`, etc.).
- Broadened font picker filtering to include all installed Nerd Fonts (such as `FiraCode Nerd Font`, `Hack Nerd Font`, `SFMono Nerd Font Mono`, `Symbols Nerd Font`).

---

### Chinese
### 修复
- 修复在使用 JetBrains Mono 等标准无图标字体时，提示符中的 Nerd Font 图案符号被系统错判显示为希腊字母 `π` 的问题（自动注入 `Symbols Nerd Font`、`FiraCode Nerd Font` 等回退字体链）。
- 扩展设置中的字体选择列表，解除对 `isFixedPitch` 的过度限制，使 `FiraCode Nerd Font`、`Hack Nerd Font`、`Symbols Nerd Font` 等所有已安装的 Nerd Fonts 均可被正常选中。

---

## [1.9.14] - 2026-08-09

### Fixed
- Fixed terminal font selection not taking effect, now supporting dynamic font updates and prioritizing Nerd Font compatible fonts (e.g. JetBrains Mono).
- Fixed terminal graphic/pattern characters displaying incorrectly as pi (π) symbols by enforcing UTF-8 locale environment variables (`LANG=en_US.UTF-8`, `LC_ALL=en_US.UTF-8`).
- Restored missing app icon and Chinese (zh-Hans) localization by including resource files in Tuist project manifest and Info.plist metadata.

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.12 and libghostty-swift version 1.0.13.

---

### Chinese
### 修复
- 修复终端字体无法设置的问题，支持动态列举与实时更新，并优先展示 JetBrains Mono 等 Nerd Font 兼容字体。
- 修复终端图案/画线字符错误显示为希腊字母 `π` 的问题（补全 UTF-8 环境变量 `LANG=en_US.UTF-8`）。
- 修复 App 图标缺失与简体中文本地化丢失问题（在 Tuist 构建配置与 Info.plist 中补充资源文件与语言声明）。

### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.12，libghostty-swift 至版本 1.0.13。

---
## [1.9.9] - 2026-08-07

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.12 and libghostty-swift version 1.0.13.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.12，libghostty-swift 至版本 1.0.13。

---
## [1.9.11] - 2026-08-06

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.12 and libghostty-swift version 1.0.13.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.12，libghostty-swift 至版本 1.0.13。

---
## [1.9.10] - 2026-07-24

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.11 and libghostty-swift version 1.0.13.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.11，libghostty-swift 至版本 1.0.13。

---
## [1.9.9] - 2026-07-24

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.10 and libghostty-swift version 1.0.13.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.10，libghostty-swift 至版本 1.0.13。

---
## [1.9.8] - 2026-07-23

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.8 and libghostty-swift version 1.0.12.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.8，libghostty-swift 至版本 1.0.12。

---
## [1.9.7] - 2026-07-23

### Refactored
- Conducted codebase audit to eliminate over-engineering and redundant boilerplate:
  - Consolidated duplicate context menu handlers into a single unified `TerminalMenuHandler`.
  - Extracted shared `SplitTerminalLayout` view to deduplicate terminal split-screen layouts.
  - Converted stateless `GistSyncService` and `DropboxSyncService` actors to enums.
  - Replaced manual JSON serialization in Gist download with native `JSONDecoder`.
  - Purged dead code, unused properties (`cols`/`rows`, `showReconnectError`, `localTab`), and redundant background retries.

---

### Chinese
### 重构
- 全面优化架构并清理冗余代码：
  - 合并 SSH 与本地终端重合的右键菜单处理逻辑，统一收载于 `TerminalMenuHandler`。
  - 抽离共享 `SplitTerminalLayout` 布局视图，消除分屏逻辑的重复。
  - 将无状态的 `GistSyncService` 和 `DropboxSyncService` actor 调整为 enum。
  - 将 Gist 下载中的 `JSONSerialization` 手动解析替换为原生的 `JSONDecoder`。
  - 清理多余死代码、弃用属性（如 `cols`/`rows`、`showReconnectError`、`localTab`）及冗余的后台重试机制。

---

## [1.9.6] - 2026-07-22

### Fixed
- Fixed an issue where SSH connections to LAN hosts failed with `No route to host` when proxy environment variables were active. Added `NO_PROXY` environment configuration to automatically bypass proxy for local IP ranges (`192.168.0.0/16`, `10.0.0.0/8`, `172.16.0.0/12`) and removed redundant `--` arguments from automated expect scripts.

---

### Chinese
### 修复
- 修复了在系统开启代理时连接局域网主机报 `No route to host` 的问题。自动配置了 `NO_PROXY` 环境变量以直接绕过局域网 IP 段（`192.168.0.0/16`、`10.0.0.0/8`、`172.16.0.0/12`），并清理了内部 expect 自动化脚本中多余的 `--` 参数。

---

## [1.9.5] - 2026-07-22

### Fixed
- Upgraded `libssh2-swift` to version `1.3.7` with native `ssh-agent` integration and `.pub` file existence checking. Resolves Inspector SSH auth failure (`-16`) for sessions using SSH Agent or keys without explicit `.pub` companion files.

---

### Chinese
### 修复
- 将依赖项 `libssh2-swift` 升级至 `1.3.7`，合入了原生的 `ssh-agent` 认证以及 `.pub` 文件存在性校验。彻底解决了使用 SSH Agent 或无配套 `.pub` 文件的密钥时 Inspector 报 `SSH auth failed (-16)` 的问题。

---

## [1.9.4] - 2026-07-22

### Fixed
- Fixed an issue where the Inspector panel (real-time monitor and SFTP) failed with `SSH auth failed (-16)` when the main terminal connected using default SSH keys without a saved Keychain password. `TerminalSessionViewModel` now automatically probes standard local OpenSSH key paths (`id_ed25519`, `id_ecdsa`, `id_rsa`, `id_dsa`) and falls back to public key authentication when password authentication fails or is omitted.

---

### Chinese
### 修复
- 修复了主终端已连接但 Inspector 面板（实时监控和 SFTP）报 `SSH auth failed (-16)` 的问题。当连接未保存密码时，后台现已支持自动检索本地标准 OpenSSH 密钥（`id_ed25519`、`id_ecdsa`、`id_rsa`、`id_dsa`），并在密码认证缺失或失败时自动退回使用公钥重试认证。

---

## [1.9.3] - 2026-07-18

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.6 and libghostty-swift version 1.0.12.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.6，libghostty-swift 至版本 1.0.12。

---
## [1.9.2] - 2026-07-17

### Fixed
- Fixed an issue where interactive raw-mode terminal prompts (e.g. Y/N confirmation dialogs) would ignore alphanumeric inputs and only respond to Enter. This was resolved by stripping spoofed Ghostty environment variables from the local shell to prevent tools from incorrectly negotiating advanced keyboard protocols.

---

### Chinese
### 修复
- 修复了本地终端在原始模式（raw mode）交互确认（如 Y/N 提示符）时忽略普通字母输入、仅回车有响应的问题。通过清除本地终端环境变量中伪装的 Ghostty 标识，避免交互工具错误启用高级键盘协议而导致无法解析按键。

---

## [1.9.1] - 2026-07-16

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.5 and libghostty-swift version 1.0.12.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.5，libghostty-swift 至版本 1.0.12。

---
## [1.9.0] - 2026-07-15

### Added
- Persistence of the main window's custom size and position across launches, ensuring the workspace layout is remembered.
- Sidebar connections list enhancement: right-click context menu now supports "Copy IP" and "Copy Password" (auto-disabled if no password exists).
- Optional zero-knowledge e2e encryption for sync data. Users can enable "Encrypt Sync Data" and set a "Sync Master Password" to encrypt metadata locally using AES-256 (GCM) via Apple's native CryptoKit framework.
- Connection fail diagnostics: the Inspector's "System Monitor" panel now renders a detailed red error alert containing connection diagnostic messages.

### Fixed
- Fixed an issue where the background ssh monitoring connection would get stuck on `hostKeyNotTrusted` because the confirmation dialog got suppressed by SwiftUI split navigation rendering. The app now silently auto-trusts unknown host keys on first connection (matching CLI ssh behavior).

---

### Chinese
### 新增
- 自动记住上次调整后的窗口大小与位置，跨启动持久化窗口布局。
- 侧栏远程连接项目右键菜单功能增强：新增“复制 IP”与“复制密码”（若未设置密码则自动置灰）。
- 支持可选的端到端强加密多云同步配置。用户可以在设置中启用“加密同步配置”并输入“同步主密码”，利用苹果原生 CryptoKit 框架对本地连接配置进行 AES-256 (GCM) 级别加密。
- 完善了连接异常诊断：在 Inspector 右侧的“系统监控”面板中，增加了专门展示连接失败具体错误信息的红色警告卡片。

### 修复
- 修复了因为首次连接未知主机时 SwiftUI 拆分视图渲染 Bug 吞掉确认弹窗，导致 `libssh2` 后台监控静默连接被迫卡死在未连接状态的问题。现在首次连接时会静默自动信任未知的 HostKey 并记录，与命令行 ssh 的自动信任体验对齐。

---

## [1.8.10] - 2026-06-27

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.4 and libghostty-swift version 1.0.12.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.4，libghostty-swift 至版本 1.0.12。

---
## [1.8.9] - 2026-06-23

### Fixed
- Fixed an intermittent bug where keyboard input could freeze in the terminal (mouse, menus, and scrolling still worked) when a default input source was configured. The automatic input-source switch now skips re-selection when the target source is already active, preventing the text input client from being wedged mid-composition.
- Hardened password authentication cleanup: any plaintext password / expect helper files left in the temporary directory by a previous abnormal exit are now purged on launch, so credentials no longer linger on disk.

---

### Chinese
### 修复
- 修复了在设置了默认输入法后，终端偶发的键盘输入失灵问题（鼠标、菜单、滚动均正常，仅无法输入文字）。自动输入法切换现在会在目标输入源已激活时跳过重复选择，避免在组字过程中锁死文本输入通道。
- 加固了密码认证的清理逻辑：上次异常退出时残留在临时目录中的明文密码 / expect 辅助文件，现在会在启动时被清除，避免凭据滞留磁盘。

---

## [1.8.8] - 2026-06-20

### Added
- Integrated native terminal right-click context menu with fully functional features:
  - Copy and Paste.
  - "Search with Google" to automatically search selected text in the default web browser.
  - Terminal split screen sessions (Split Left, Split Right, Split Up, Split Down) rendering multiple interactive terminals in a single tab.
  - "Reset Terminal" to clear and reset the terminal state.
  - "Toggle Terminal Inspector" to collapse or expand the SFTP monitor panel.
  - "Terminal Read-only" mode to toggle keyboard input interception.
  - "Change Tab/Terminal Title..." with alert dialog inputs.
  - AutoFill support to input SSH username or retrieve and paste password from Keychain.
- Added localization strings for all new context menu items in English and Simplified Chinese.

### Changed
- Removed support for `ssh://` URL scheme to avoid conflicts with system utilities; `macssh://` is now the only protocol handler.
- Pointed the `libghostty-swift` package dependency to the newly released remote tag version `1.0.12`.

### Fixed
- Fixed a linker error in Xcode 15/16 / macOS 15.0 SDK where `___dso_handle` from `libghostty-fat.a` could not be resolved by the new linker.

---

### Chinese
### 新增
- 接入了全新的终端原生右键菜单，所有选项均已对接真实功能：
  - 复制与粘贴。
  - “使用Google搜索”：支持在有选中文本时自动通过默认浏览器搜索选中关键字。
  - 终端分屏：支持在同一个标签页内进行向左/向右/向上/向下多终端交互式分屏会话。
  - “重置终端”：发送重置控制序列清空终端屏幕状态。
  - “切换终端监控”：显示或收起右侧 SFTP/系统监控面板。
  - “终端只读”：一键锁定终端输入，拦截全部键盘按键。
  - “修改标签标题...” / “修改终端标题...”：支持通过弹窗输入修改当前终端标签名。
  - “自动填充”：支持自动往终端填充 SSH 用户名或从 Keychain 钥匙串提取对应密码进行粘贴。
- 新增了所有右键菜单英文与简体中文的本地化翻译支持。

### 变更
- 去除了对 `ssh://` 协议解析的支持，避免与系统自带终端或其他 SSH 客户端冲突，仅保留 `macssh://` 专属协议。
- 更新并锁定了 `libghostty-swift` 依赖至最新的线上正式发布版本 `1.0.12`，不依赖本地路径。

### 修复
- 修复了在 Xcode 15/16 / macOS 15.0 SDK 编译环境下，因新版链接器无法解析 `libghostty-fat.a` 中的 `___dso_handle` 符号导致链接失败的 Bug。

---

## [1.8.7] - 2026-06-20

### Added
- Added CLI helper script and registered URL schemes (ssh:// and macssh://) to support launching SSH sessions from terminal commands, browsers, and shortcuts.
- Added native right-click context menu (Copy/Paste) inside the terminal view.
- Added accessibility support (NSAccessibility role .textArea and notification broadcasts) to support PopClip and command-line prompt autocomplete tools (Kiro CLI, Fig).

### Changed
- Pointed libghostty-swift package dependency to version 1.0.10.

---

### Chinese
### 新增
- 增加了命令行 Helper 脚本并注册了自定义 URL 协议（ssh:// 和 macssh://），支持从终端、浏览器以及快捷方式唤起并自动开启 SSH 会话。
- 终端界面内支持右键原生上下文菜单（包含“复制”与“粘贴”选项）。
- 增加了系统级辅助功能支持（重构 NSAccessibility textArea 角色并发送 selectedTextChanged / valueChanged 变化通知），实现对 PopClip 以及终端自动命令补全提示工具（Kiro CLI / Fig）的完美兼容。

### 变更
- 更新 libghostty-swift 依赖至版本 1.0.10。

---

## [1.8.6] - 2026-06-08

### Added
- Added multi-stage input source auto-switch retry mechanism (immediate, 0.2s, 0.6s, 1.5s delay) to resolve input method failure on application startup.
- Implemented automatic local terminal tabs persistence and restoration on application restart.
- Enabled instant persistence after renaming local terminal tabs.

---

### Chinese
### 新增
- 引入了输入法多级延迟自动切换与重试机制（立即、0.2秒、0.6秒及1.5秒延迟），彻底解决软件启动和焦点抖动时输入法切换偶尔失效的问题。
- 实现了本地终端标签页的自动记忆与重启恢复。
- 支持本地终端标签页重命名后即时保存。

---

## [1.8.5] - 2026-06-07

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.3 and libghostty-swift version 1.0.9.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.3，libghostty-swift 至版本 1.0.9。

---
## [1.8.4] - 2026-06-07

### Added
- System notifications for SSH connection success/failure, SFTP transfer completion/failure, and local terminal events — app-requested notifications (OSC 9 / OSC 777), process exit, and the terminal bell. Configurable per category in Settings → General → Notifications; by default they only fire while the app is in the background (the bell is off by default).

---

### Chinese
### 新增
- 新增系统通知:SSH 连接成功/失败、SFTP 传输完成/失败,以及本地终端事件——应用请求的通知(OSC 9 / OSC 777)、进程退出、终端响铃。可在 设置 → 通用 → 通知 中分类开关;默认仅当应用在后台时提醒(响铃默认关闭)。

---
## [1.8.3] - 2026-06-07

### Changed
- Automatically bumped dependencies to libssh2-swift 1.3.3 and libghostty-swift 1.0.7.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至 1.3.3，libghostty-swift 至 1.0.7。

---
## [1.8.2] - 2026-06-07

### Changed
- Redesigned the local terminal tab bar: native-style in-window tabs with per-tab close and rename, adopting Liquid Glass on macOS 26 (translucent material on earlier systems).

### Fixed
- Fixed being unable to select terminal text — including in SSH sessions — with the mouse; mouse button and drag events are now forwarded to the terminal engine (libghostty-swift 1.0.6).

---

### Chinese
### 变更
- 重新设计本地终端标签栏：窗口内原生风格标签，支持逐个标签的关闭与重命名；在 macOS 26 上采用 Liquid Glass 毛玻璃效果（更早系统回退为半透明材质）。

### 修复
- 修复终端（含 SSH 会话）无法用鼠标选中文本的问题；现已将鼠标按键与拖拽事件转发给终端引擎（libghostty-swift 1.0.6）。

---
## [1.8.1] - 2026-05-30

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.3 and libghostty-swift version 1.0.5.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.3，libghostty-swift 至版本 1.0.5。

---
## [1.8.0] - 2026-05-30

### Added
- Added a "Default Input Method" option in Settings → General that automatically switches to the selected input method whenever the app becomes active.
- The input method list is dynamically populated from all system-enabled keyboard input sources.

### Fixed
- Fixed all placeholder settings toggles (Confirm before disconnecting, Auto reconnect, Show hidden files, Overwrite existing files) that were previously display-only with hardcoded `.constant()` values — they are now fully persisted via UserDefaults.
- Fixed the About tab showing a hardcoded version "0.1.0 (1)" instead of the actual app version; it now reads from the app bundle dynamically.
- Fixed input method switching not triggering on app activation by replacing `.onAppear` with `NSApplication.didBecomeActiveNotification`.

---

### Chinese
### 新增
- 在设置 → 通用中新增「默认输入法」选项，应用每次被激活时自动切换到用户选择的输入法。
- 输入法列表动态读取系统中所有已启用的键盘输入源。

### 修复
- 修复通用和 SFTP 标签页中 4 个设置开关（断开前确认、自动重连、显示隐藏文件、覆盖已有文件）仅为展示效果、无法实际切换的问题，现已全部接入 UserDefaults 持久化。
- 修复关于页面版本号硬编码为 "0.1.0 (1)" 的问题，改为从应用 Bundle 动态读取实际版本号。
- 修复输入法切换功能未生效的问题，将 `.onAppear` 替换为监听 `NSApplication.didBecomeActiveNotification`，确保每次应用激活时触发切换。

---


## [1.7.6] - 2026-05-28

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.2 and libghostty-swift version 1.0.5.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.2，libghostty-swift 至版本 1.0.5。

---
## [1.7.5] - 2026-05-28

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.2 and libghostty-swift version 1.0.4.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.2，libghostty-swift 至版本 1.0.4。

---
## [1.7.4] - 2026-05-28

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.2 and libghostty-swift version 1.0.0.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.2，libghostty-swift 至版本 1.0.0。

---
## [1.7.3] - 2026-05-28

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.2 and libghostty-swift version 1.0.0.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.2，libghostty-swift 至版本 1.0.0。

---
## [1.7.2] - 2026-05-28

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.2 and libghostty-swift version 1.0.0.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.2，libghostty-swift 至版本 1.0.0。

---
## [1.7.1] - 2026-05-28

### Changed
- Automatically bumped dependencies to libssh2-swift version 1.3.2 and libghostty-swift version 1.0.0.

---

### Chinese
### 变更
- 自动更新依赖项 libssh2-swift 至版本 1.3.2，libghostty-swift 至版本 1.0.0。

---
# Changelog

All notable changes to this project will be documented in this file.

## [1.7.0] - 2026-05-28

### Changed
- Switched the underlying cryptographic and SSL/TLS backend of libssh2 from LibreSSL to BoringSSL (version 0.20260526.0).
- Renamed the binary target library references inside dependencies to `libssh2kit`.

---

### Chinese
### 变更
- 将底层的密码学和 SSL/TLS 加密内核从 LibreSSL 切换为了 BoringSSL（版本 0.20260526.0）。
- 将依赖库内部引用的二进制目标文件整合重命名为了 `libssh2kit`。

---

## [1.6.1] - 2026-05-28

### Changed
- Upgraded the underlying LibreSSL dependency of libssh2 to 4.3.2.
- Renamed the binary target inside libssh2-swift package from `libssh2` to `libssh2kit`.

---

### Chinese
### 变更
- 将底层的 LibreSSL 加密核心依赖升级到了最新的 4.3.2 版本。
- 将 `libssh2-swift` 中的二进制目标从 `libssh2` 重命名为了 `libssh2kit`。

---

## [1.6.0] - 2026-05-28

### Added
- Added a "Default Input Method" option in Settings → General, allowing users to select a preferred input method that is automatically activated when the app launches.
- The input method list is dynamically populated from all enabled keyboard input sources on the system.

---

### Chinese
### 新增
- 在设置 → 通用中新增「默认输入法」选项，用户可选择一个首选输入法，应用启动时将自动切换到该输入法。
- 输入法列表动态读取系统中所有已启用的键盘输入源。

---

## [1.5.4] - 2026-05-28

### Changed
- Decoupled SSH protocol and cryptography core from MacSSH and extracted into a standalone package `libssh2-swift` to enable lightweight CI build automation.
- Replaced local bulky static `.a` binary libraries with SPM remote targets via GitHub Release zip assets.

### Fixed
- Fixed duplicate command execution warnings and `module.modulemap` collisions between dependencies (such as GhosttyKit) during compilation by wrapping libraries using an external bridge C target `Clibssh2`.
- Fixed data race compiler errors under Swift 6 strict concurrency by making `SSHAuth` conform to `Sendable`.

---

### Chinese
### 变更
- 从 MacSSH 主壳程序中彻底解耦了 SSH 协议及加密核心，并抽离为独立的 `libssh2-swift` 远程依赖包，实现了极为轻量的 CI 自动化构建。
- 用基于 GitHub Release zip 的 SPM 远程 Target 依赖，取代了本地体积庞大的 `.a` 静态二进制库。

### 修复
- 通过引入外部 C 桥接目标 `Clibssh2` 重新包装 C 头文件与模块字典，修复了编译时由于多个第三方依赖包（如 GhosttyKit 与 libssh2）重复拷贝 `module.modulemap` 引起的冲突错误。
- 将 `SSHAuth` 升级符合 `Sendable` 协议规范，消除了在 Swift 6 严格并发检查下跨 Actor 边界传参导致的数据竞争错误。

---

## [1.5.3] - 2026-05-27

### Fixed
- Fixed clipboard copy and paste operations in the Ghostty terminal by implementing the native NSPasteboard-backed read and write callbacks.

---

### Chinese
### 修复
- 修复了 Ghostty 终端剪切板复制与粘贴失效的问题，通过对接 macOS 原生 NSPasteboard 实现了剪切板的读取与写入回调。

---

## [1.5.2] - 2026-05-26

### Fixed
- Fixed the inspector window layout in fullscreen mode by elevating the `.inspector` modifier to the window-level `NavigationSplitView`.
- Fixed connection sidebar and inspector sidebar resizability by applying explicit column width configurations.

---

### Chinese
### 修复
- 修复在全屏模式下右侧 Inspector 顶部多出圆角分隔和黑色背景的问题，将 `.inspector` 提升至窗口级最外层 `NavigationSplitView` 上渲染。
- 修复左侧连接列表侧边栏和右侧监控侧边栏宽度不可调节的问题，分别显式应用了最小、理想及最大列宽配置。

---

## [1.5.1] - 2026-05-23

### Changed
- Reworked the SSH session lifecycle so failed handshakes and host-key checks no longer leak sockets, libssh2 sessions, or the global init counter; concurrent connections are now reference-counted safely.
- Made the libssh2 read loop adaptive (2 ms → 50 ms backoff with real EOF detection) instead of a fixed 10 ms spin, cutting idle CPU usage of every open SSH tab.
- Added a 15 s socket connect/IO timeout plus `TCP_NODELAY` and `SO_KEEPALIVE` so unreachable hosts fail fast and interactive input feels snappier.
- Cached `ByteCountFormatter` and `DateComponentsFormatter` in the System Monitor card; the panel re-renders every 3 s and the formatters were a measurable hotspot.

### Fixed
- Fixed the SFTP panel showing stale directory contents when the user quickly switched folders — listings and transfers now cancel the previous in-flight task and discard outdated results.
- Fixed `executeCommand` closing the SSH channel before sending EOF and silently truncating output on non-EAGAIN read errors.
- Fixed reconnect attempts being able to overlap each other; the previous connect task is now cancelled before a new one starts.
- Replaced silent persistence failures in `ConnectionsStore` with `os.Logger` diagnostics.

---

### Chinese
### 变更
- 重写 SSH 会话生命周期：握手或 known-hosts 校验失败时不再泄漏 socket、libssh2 会话与全局初始化计数；多连接并发时改为线程安全的引用计数。
- 将 libssh2 读取循环由固定 10 ms 自旋改为 2 ms→50 ms 自适应退避，并通过 `libssh2_channel_eof` 区分真实 EOF，显著降低空闲 SSH 标签的 CPU 占用。
- 增加 15 秒 socket 连接/收发超时，并启用 `TCP_NODELAY` 与 `SO_KEEPALIVE`，不可达主机能快速失败，交互输入更跟手。
- 系统监控卡片中复用 `ByteCountFormatter`/`DateComponentsFormatter`，避免每 3 秒重绘时重复构造格式化器的性能热点。

### 修复
- 修复快速切换目录时 SFTP 面板出现旧结果覆盖新结果的竞态：列举与传输任务现在会取消上一个进行中的任务并丢弃过期结果。
- 修复 `executeCommand` 在发送 EOF 之前已关闭通道，以及非 EAGAIN 读错误时静默截断输出的问题。
- 修复重复点击连接时多个 connect Task 同时运行的问题：新连接启动前会取消前一个任务。
- 将 `ConnectionsStore` 中被静默吞掉的持久化错误改为通过 `os.Logger` 输出诊断信息。

---

## [1.5.0] - 2026-05-20

### Added
- Added a segmented Picker tab control in the inspector sidebar, integrating the SFTP panel and the new Real-time System Monitor panel.
- Implemented a Real-time System Monitor panel that displays remote CPU usage, memory, disk, network RX/TX bandwidth, uptime, and system specifications.
- Added comprehensive Chinese (Simplified) translation support for the System Monitor dashboard.

### Changed
- Refactored the inspector sidebar to support user-adjustable resizable width, ranging between 280 and 600 pixels.

### Fixed
- Fixed the monitoring script evaluating as literal text by removing the nested shell Here-Doc `cat << 'EOF'` structure.
- Fixed a potential arithmetic overflow/underflow crash during CPU ticks subtraction under CPU core frequency scaling or load fluctuations.

---

### Chinese
### 新增
- 侧边栏集成了分段式 Picker 标签切换控件，无缝整合 SFTP 面板和全新的系统实时监控面板。
- 引入服务器系统实时监控面板，能够动态收集并呈现远程主机的 CPU 占用率、内存/SWAP 占用、磁盘用量、实时网速吞吐、运行时间及系统型号规格等核心指标。
- 完成了系统监控面板所有界面文本的简体中文国际化适配。

### 变更
- 重构了侧边栏的宽度调整逻辑，允许用户自由拖动分割线以 280 至 600 像素范围缩放侧边栏。

### 修复
- 修复监控脚本因 nested Here-Doc `cat << 'EOF'` 机制导致以字面量形式输出命令原文而非执行结果的 Bug。
- 修复了在远程主机 CPU 滴答数（ticks）数据偏差或频率变动时，计算 tick 减法差值可能导致 Swift 触发算术下溢崩溃的问题。

---

## [1.1.0] - 2026-05-16

### Added
- Rebuilt the embedded Ghostty terminal dependency from the latest upstream source and refreshed the bundled macOS library products.

### Changed
- Updated the Ghostty build helper to use the official Zig 0.15.2 toolchain requirement and copy the current upstream artifact layout.
- Updated the application bundle identifier to `com.steveshi.macssh`.

### Fixed
- Fixed saved-password SSH sessions becoming unresponsive after login by handing terminal control back to the interactive SSH process after authentication.
- Removed stale temporary SSH password handoff files and made new handoff files clean themselves up after launch.

---

### Chinese
### 新增
- 基于最新上游源码重新编译内置 Ghostty 终端依赖，并刷新随应用打包的 macOS 库产物。

### 变更
- 更新 Ghostty 构建辅助脚本，遵循官方 Zig 0.15.2 工具链要求，并复制当前上游产物布局。
- 将应用 Bundle Identifier 更新为 `com.steveshi.macssh`。

### 修复
- 修复保存密码的 SSH 会话在登录后运行命令无响应的问题，认证完成后会将终端控制权交还给交互式 SSH 进程。
- 清理旧的 SSH 密码交接临时文件，并让新的交接文件在启动后自动删除。

---

## [1.0.0] - 2026-03-29

### Added
- Integrated Sparkle update framework for automated in-app updates.
- Added "Check for Updates..." to the application menu.
- Updated application version to 1.0.0 for the first official stable release.

---

### Chinese
### 新增
- 集成了 Sparkle 更新框架，支持应用内自动检查更新。
- 在应用菜单中添加了“检查更新...”选项。
- 将应用程序版本更新至 1.0.0，作为首个正式稳定版发布。

---

## [0.1.0] - 2026-03-28

### Added
- **Backup & Restore**: Added a new "Data" tab in Settings to export all SSH connection data to a JSON file and import it back.
- **Improved Connection Controls**: Added explicit "Connect" and "Disconnect" buttons to the terminal toolbar for better visibility and control.

### Changed
- **Liquid Glass UI**: Refined the local terminal tab selection style with a modern, clean "Liquid Glass" frosted material effect (no glow or shadows).
- **Tab Bar Relocation**: Moved local terminal tabs out of the title bar to a dedicated tab bar below the toolbar, eliminating the common "collapsing menu" (>>) issue.
- **SSH Workflow**: Simplified SSH session management by removing internal tabs, focusing on a 1:1 relationship between sidebar connections and terminal sessions.
- **Streamlined Toolbar**: Simplified the title bar and sidebar toolbars to provide a cleaner macOS-native experience.

### Fixed
- Fixed a fatal crash in the "Tab" menu caused by index-based access during connection state changes.
- Fixed the "ugly blue frame" selection indicator in the local terminal tabs.
- Moved backup/import/export features from the sidebar to the Settings window for better organization.
- Resolved an issue where local terminal tabs would remain visible when switching to an SSH connection.

---

## [0.1.0] - 2026-03-28

### 新增
- **备份与恢复**：在设置中新增“数据”选项卡，支持将所有 SSH 连接数据导出为 JSON 文件并在需要时导入。
- **改进的连接控制**：在终端工具栏中添加了显式的“连接”和“断开”按钮，提升了操作的可视性和便捷性。

### 变更
- **Liquid Glass UI**：优化了本地终端标签页的选中样式，采用干净、简约的“Liquid Glass”磨砂玻璃特效（取消了蓝色发光和阴影效果）。
- **标签栏重构**：将本地终端标签页从标题栏移至下方的专门标签栏中，彻底解决了标题栏按钮溢出（>>）的问题。
- **SSH 工作流**：移除了 SSH 的内部标签页，使其与侧边栏的连接项保持 1:1 的清晰关系。
- **精简工具栏**：简化了标题栏和侧边栏工具栏，提供了更清爽的原生 macOS 体验。

### 修复
- 修复了“标签”菜单由于在连接状态切换期间使用索引访问导致的严重崩溃。
- 修复了本地终端标签页中“丑陋的蓝色边框”选中指示器。
- 将备份/导入/导出功能从侧边栏移动到设置窗口，使界面组织更合理。
- 解决了切换到 SSH 连接时本地终端标签页仍保持可见的问题。

---

## [0.0.3] - 2026-03-24

### Fixed
- Terminal scroll direction now correctly follows macOS Natural Scrolling preference.
- Terminal content truncation: added a deferred size update so the PTY receives the correct column count after layout completes.
- Removed redundant "Native Ghostty Engine" subtitle from the Local Terminal toolbar.

---

## [0.0.2] - 2026-03-21

### Added
- Full Chinese (Simplified) localization via `Localizable.xcstrings`.
- Local Terminal support powered by the native Ghostty engine.
- SFTP panel with file browsing and transfer; fixed race condition crash on first open.
- Mouse scroll wheel / trackpad scrolling support inside the terminal.

### Fixed
- Local terminal shell crashing on launch due to empty environment; now injects the host Mac's environment variables.
- Starship prompt reporting `TERM=dumb` error inside terminal; forced `TERM=xterm-256color`.
- Terminal content compressed to very few columns; fixed `setFrameSize` not triggering Ghostty dimension recalculation.
- Terminal view rendered underneath the sidebar; removed incorrect `.ignoresSafeArea()` modifier.
- SSH session socket not released when closing a tab, causing background resource leak; added async `deinit` cleanup.

### Removed
- Deprecated legacy VT100 source files (`AnsiParser`, `GhosttyVTBridge`, etc.).

---

## [0.0.1] - 2026-03-20

### Added
- Initial release of MacSSH.
- Integrated Ghostty terminal engine for high-performance rendering.
- Added full ANSI color support (256-color and 24-bit TrueColor).
- Integrated SFTP panel with file browsing and transfer capabilities.
- Added localized UI support.
- Implemented non-blocking SSH I/O to prevent UI/Terminal deadlocks.
- Configured Git LFS for efficient binary dependency management.
- Optimized repository size by excluding 2.4GB of redundant build artifacts.
