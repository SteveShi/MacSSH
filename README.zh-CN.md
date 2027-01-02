# MacSSH

[![License: MITNC-1.1](https://img.shields.io/badge/License-MITNC--1.1-red.svg)](LICENSE)

[English](README.md) | [简体中文](README.zh-CN.md)

`MacSSH` 是一款专为 macOS 精心打造的原生现代 **SSH、SFTP 与本地终端客户端**。

应用面向 **macOS 26** 全量基于 SwiftUI 与 Swift 6 严格并发模型构建，借助 Ghostty 终端核心引擎（`MactermKit`）实现丝滑的 Metal GPU 硬件加速渲染，通过独立的 Swift Package 模块（`SSH2Kit`）保障高并发 SSH2 会话的稳定性与安全性，集成跟随光标的 Liquid Glass 命令自动补全浮窗（`TermCompleteKit`）与访达右键扩展（`MacSSHFinderExtension`），并内置常驻终端助手守护进程（`macsshd`）与原生命令行控制工具（`macssh-cli` / `macssh`）。

![MacSSH 本地终端与跟随光标的 Liquid Glass 命令自动补全浮窗](docs/screenshots/local-terminal-autocomplete.png)

---

## 📸 应用截图

### 远程 SSH 会话与可视 SFTP 文件面板（深色模式）

![MacSSH 远程 SSH 会话与右侧 SFTP 检查器](docs/screenshots/ssh-sftp-inspector.png)

### 实时主机系统监控与暖米色浅色外观（浅色模式）

![MacSSH 浅色模式与右侧实时主机监控面板](docs/screenshots/ssh-system-monitor-light.png)

### 原生侧边栏设置与 110+ 甄选主题

| 终端、命令补全与 `macsshd` 设置 | 甄选主题选择器 |
| :---: | :---: |
| ![MacSSH 终端设置](docs/screenshots/settings-terminal.png) | ![MacSSH 主题选择器](docs/screenshots/theme-picker.png) |

---

## 🏛️ 核心架构与系统组件

为了杜绝后台网络阻塞导致终端卡顿、保障本地长任务后台保活并保持极高的系统可靠性，`MacSSH` 采用独创的 **多通道解耦与 Client–Daemon 架构**：

1. **主终端交互通道（PTY）**：直接通过 Ghostty 引擎运行 macOS 原生 `/usr/bin/ssh`（钥匙串密码通过一次性 OpenSSH `SSH_ASKPASS` 辅助脚本注入），依托 Metal GPU 进行硬件渲染，完整支持 ANSI TrueColor（真彩色）、原生中文/日文输入法（IME）、语义化 Shell Integration（OSC 7 / OSC 133 / OSC 2）以及基于 OSC 7502 的实时命令补全同步。
2. **常驻终端助手守护进程（`macsshd`）**：由独立后台守护进程直接持有并管理原生 POSIX 伪终端（`forkpty` + `execve`），支持二进制版本不一致检测与一键重启，并结合 256 KiB 内存回放环与磁盘滚屏历史实现冷/热启动无缝恢复。
3. **透明 PTY 桥接器与命令行工具（`macssh-cli` / `macssh`）**：双模可执行文件，一方面在 `GhosttySurfaceView` 内部以 `cfmakeraw` 模式流式桥接 `macsshd`（冷启动时在登录 Shell 并行初始化的同时直接以 CRLF 写出历史记录），另一方面对外暴露强大的命令行控制接口，方便外部脚本、Raycast/Alfred 及 AI Agent 编程调用。
4. **辅助服务通道（后台遥测、SFTP 与补全服务）**：由 `SSH2Kit`（静态封装 `libssh2` 与 `AWS-LC`）提供基于 Swift Actor 隔离的 `SSHSession` 与 `SFTPService`，在后台独立执行多级目录遍历、文件传输、远端 SFTP 路径实时补全与主机性能指标采集，彻底避免与主终端交互流量产生争抢；同时由 `TermCompleteKit` 提供离线 Fig 命令库检索。

```mermaid
flowchart TB
    subgraph Entry_Layer["系统入口与视图层 (SwiftUI · macOS 26 Liquid Glass)"]
        FinderExt["MacSSHFinderExtension / 系统服务 (在 MacSSH 中打开)"]
        MainWindow["主窗口与标题栏标签栏 (Tabs & Split)"]
        LocalView["本地终端视图 (LocalTerminalView)"]
        CompletionUI["TermCompleteKit 命令补全浮窗 (Liquid Glass)"]
        SettingsView["侧边栏设置 (搜索、语言、外观与 CLI)"]
        Inspector["右侧检查器 (SFTP 与系统指标面板)"]
    end

    subgraph State_Layer["核心状态与服务层 (@Observable)"]
        AppModel["AppModel (全局导航、URL 路由与生命周期)"]
        SessionTab["SessionTab (SSH) / LocalTerminalTab (本地)"]
        CompletionBridge["TerminalCompletionAttachment & MacSSHCompletionManager"]
        HistoryStore["SessionHistoryStore / Formatter (CRLF 兼容 VT 历史)"]
        DaemonClient["DaemonClient (IPC 控制与版本一致检测)"]
        SFTPVM["SFTPViewModel (目录导航与远端路径补全)"]
        MonitorVM["TerminalSessionViewModel (系统指标解析)"]
    end

    subgraph Terminal_Bridge["PTY 桥接与命令行层"]
        Bridge["macssh-cli bridge (Raw PTY + 直写 CRLF 历史)"]
        CLI["macssh CLI (list / capture / send / new / kill / restart-daemon)"]
    end

    subgraph Daemon_Core["macsshd (后台终端助手守护进程)"]
        Server["DaemonServer (macsshd.sock, 0700/0600 + Token 鉴权)"]
        Registry["SessionRegistry (活跃 / 挂起会话池)"]
        PTYSession["PTYSession (forkpty + 256KiB 回放缓冲)"]
    end

    subgraph Execution_Targets["底层进程与离线数据源"]
        LocalShell["本地 Shell (zsh / bash / fish + OSC 7502 钩子)"]
        NativeSSH["macOS /usr/bin/ssh (一次性 SSH_ASKPASS)"]
        SSH2Actor["SSH2Kit Actors (libssh2 辅助通道)"]
        SpecDB["离线 Fig 命令库 SQLite 与 Shell 历史"]
    end

    %% 入口与视图到状态层
    FinderExt -->|"macssh://open-local"| AppModel
    MainWindow --> AppModel
    LocalView --> AppModel
    SettingsView --> DaemonClient
    Inspector --> SFTPVM
    Inspector --> MonitorVM
    CompletionUI <--> CompletionBridge

    %% 状态层到桥接、历史与补全
    AppModel --> SessionTab
    AppModel <--> HistoryStore
    SessionTab -->|"本地标签"| Bridge
    SessionTab -->|"SSH 标签"| NativeSSH
    SessionTab <-->|"OSC 7502 与按键拦截"| CompletionBridge
    CompletionBridge --> SpecDB
    CompletionBridge -->|"远端路径"| SFTPVM
    DaemonClient <-->|"控制套接字"| Server
    CLI <-->|"命令 IPC"| Server

    %% 桥接与守护进程
    HistoryStore -.->|"冷启动直写"| Bridge
    HistoryStore -.->|"热重连预置"| Registry
    Bridge <-->|"流式 IPC"| Server
    Server --> Registry --> PTYSession --> LocalShell

    %% 远端辅助通道
    SFTPVM --> SSH2Actor
    MonitorVM --> SSH2Actor
```

---

## ⚡ 常驻终端助手守护进程 (`macsshd`)

`macsshd` 是 MacSSH 专为本地终端打造的后台助手守护进程，旨在彻底解耦本地终端任务与图形窗口生命周期。

### 为什么需要 `macsshd`？

- **零中断挂起与无损恢复 (Detach & Reattach)**：当您按 `Cmd+Q` 退出 MacSSH、关闭窗口或通过 Sparkle 自动更新重启时，所有本地终端会话仅执行非破坏性的**解绑 (Detach)**，后台进程绝不会被杀死。正在运行的长耗时编译 (`cargo watch`、`make`、`xcodebuild`)、前端开发服务器 (`npm run dev`)、Docker 构建及交互式脚本在后台保持持续运行。
- **256 KiB 原始 VT 环形回放缓冲区**：`macsshd` 为每个会话在内存中保留 256 KiB 的循环输出数据流。重新打开 MacSSH 或重新附着时，原始 VT 字节流瞬间重灌入 Ghostty 解析器，完美恢复色彩、光标位置与历史滚动行，并触发 `redrawForeground()` (`kill(-pgrp, SIGWINCH)`) 强制 Vim、Htop、Claude Code 等全屏 TUI 程序立即完成整屏重绘。
- **防粘贴截断输入保护**：大段文本与 Bracketed Paste 在 macOS XNU 内核 PTY 队列 (`TTYHOG` 约 1022 字节) 满载时往往会返回 `EAGAIN` 导致丢字。`macsshd` 内置 `pendingInput` 与 `DispatchSourceWrite` 缓冲调度，确保任意长度的粘贴内容完整有序地进入 Shell。
- **非阻塞式进程回收**：使用 `waitpid(pid, &status, WNOHANG)` 在专用派发队列上轮询回收退出的子进程，杜绝控制线程死锁。
- **按需无感生命周期与安全隔离**：基于专属 Unix Domain Socket (`~/Library/Application Support/MacSSH/run/macsshd.sock`，权限 `0600`，父目录 `0700`) 与对端有效 UID 校验 (`getpeereid`) 通信。按需以独立会话组 (`POSIX_SPAWN_SETSID`) 静默拉起，并在无会话且无连接满 30 秒后自动优雅退出，零系统弹窗打扰。

---

## 💻 原生命令行工具 (`macssh` / `macssh-cli`)

`macssh-cli` 二进制文件内置于 `MacSSH.app/Contents/MacOS/macssh-cli` 中。您可以在 **设置 → 终端** 中一键安装软链接至 `/usr/local/bin/macssh`（或 `~/.local/bin/macssh`），也可手动创建：

```bash
sudo ln -sf "/Applications/MacSSH.app/Contents/MacOS/macssh-cli" /usr/local/bin/macssh
```

### 命令速查表

| 命令 | 说明 | 示例 |
| :--- | :--- | :--- |
| `macssh list` (`ls`) | 列出所有活跃及后台挂起的会话 | `macssh list` |
| `macssh capture <target>` | 捕获当前可见屏幕文本快照 | `macssh capture 1` |
| `macssh capture <target> --full` | 捕获当前屏幕以及完整的滚动回滚历史 | `macssh capture 1 --full` |
| `macssh capture <target> --last` | 仅捕获上一条执行命令的完整输出（基于 OSC 133） | `macssh capture 1 --last` |
| `macssh send <target> ...` | 向指定会话静默注入文本或 tmux 风格按键 | `macssh send 1 text "git status" key Enter` |
| `macssh new [--name] [--cwd] [-- cmd]` | 在后台创建常驻终端会话 | `macssh new --name "Build" --cwd ~/Repo` |
| `macssh kill <target>` | 终止运行中的会话 (`SIGHUP` → `SIGKILL`) | `macssh kill 1` |
| `macssh detach <target>` | 断开已挂载的客户端连接，会话保留后台运行 | `macssh detach 1` |
| `macssh status` | 检查守护进程 PID、协议版本、二进制过期状态与活跃会话数 | `macssh status` |
| `macssh restart-daemon` | 平滑重启 `macsshd`，应用新版本与最新 macOS 隐私权限 | `macssh restart-daemon` |
| `macssh ssh <[user@]host[:port]>` | 在 MacSSH 中快速唤起或聚焦指定 SSH 连接 | `macssh ssh root@example.com` |

#### `macssh send` 支持的按键词汇表

`macssh send` 原生兼容全部 `tmux send-keys` 按键名称：
```text
Enter, Return, Tab, Escape, Esc, Space, BSpace, Backspace, Delete, DC, IC, Insert,
Up, Down, Right, Left, Home, End, PgUp, PgDn, F1-F12, C-<key>, M-<key>
```

#### 常见使用场景

```bash
# 1. 在后台创建一个常驻前端开发服务器
macssh new --name "WebDev" --cwd ~/Projects/my-app -- npm run dev

# 2. 查看当前正在运行的会话列表
macssh list
# 输出:
# ID  NAME    PROCESS  PID    SIZE   STATE     DIRECTORY             KEY
# 1   WebDev  node     82140  80x24  detached  ~/Projects/my-app     a1b2c3d4...

# 3. 从其他脚本或终端抓取该服务当前的屏幕输出
macssh capture 1

# 4. 发送 Ctrl+C 优雅停止该服务
macssh send 1 key C-c
```

---

## ✨ 核心特性

- ⚡ **Metal GPU 硬件加速（Ghostty 1.4.0 核心）**：基于 Ghostty v1.4.0 打造，支持 120Hz VSYNC 垂直同步渲染、亚毫秒级输入响应、无损滚动缓冲压缩、Mode 2031 外观配色同步与 OSC 8 链接悬浮预览。
- 💎 **原生 macOS 26 Liquid Glass 控件**：底部悬浮状态栏、顶部 Toast 提示、侧边栏模式切换器、标题栏会话标签栏与右侧检查器控件均采用 SwiftUI 原生 `.glassEffect(_:in:)` 与 `GlassEffectContainer` 构建。
- 🧠 **跟随光标命令自动补全（`TermCompleteKit`）**：为本地终端与远程 SSH 会话提供原生 Liquid Glass 命令提示浮窗，融合 700+ 离线 Fig CLI 命令库（4.5 万+ 子命令、11.5 万+ 选项）与本地路径、Git、Docker、`package.json`、`Makefile`、`~/.ssh/config`、Shell 历史、MacSSH 代码片段、已保存主机及远端 SFTP 实时目录补全；内置零 fork 的 zsh/bash/fish OSC 7502 集成，自动避让全屏 TUI、密码输入与中文 IME 拼字，并在「设置 → 终端」支持一键 SHA-256 校验在线更新。
- 📂 **访达右键「在 MacSSH 中打开」**：内置带 App Sandbox 权限的 Finder Sync 扩展（`MacSSHFinderExtension`），支持右键文件夹与访达空白处一级菜单，同时提供原生 macOS 服务（「服务 → 在 MacSSH 中打开」）、打开方式与拖放至 Dock 图标打开。
- 🕰️ **兼容后台保活的本地终端会话历史**：跨应用重启、守护进程重启与系统重启自动保存并恢复本地终端 VT 滚屏历史，采用 UTF-8 单遍 CRLF 兼容解析、raw-mode CRLF 规范化输出与无额外子进程的冷启动并行恢复。
- 🌐 **原生侧边栏设置与应用内语言切换**：采用系统设置风格侧边栏与关键词检索，并在「设置 → 通用」内置语言选择器（跟随系统 / English / 简体中文）及一键保存历史平滑重启。
- 🚦 **程序状态协议（OSC 7501 & OSC 9;4）**：实时侧边栏状态徽章、进度百分比显示，以及在 CLI 工具与 AI 编码代理执行完成、发生错误或等待输入时的原生 Toast 提醒。
- 🧊 **后台标签页 GPU 显存自动释放**：非活跃终端标签页自动调用 `setOccluded` 暂停 Metal 渲染与释放显存帧缓冲，切换回前台时 1ms 内瞬时恢复。
- 🛡️ **Client–Daemon 会话持久化 (`macsshd`)**：本地终端在后台守护进程中运行，支持二进制版本不一致检测与「设置 → 终端」一键重启（或 `macssh restart-daemon`），热重连瞬间回放 256 KiB 屏幕状态。
- 💻 **原生自动化命令行 (`macssh`)**：提供无头列出会话、屏幕快照捕获、按键注入、静默会话创建与守护进程重启的全套命令行接口。
- 📦 **后台会话可视化管理**：支持一键“将标签页转入后台 (`Cmd+Shift+D`)”，工具栏“后台会话”菜单直观展示挂起状态，支持随时一键无损找回。
- 🎨 **甄选主题生态与实时无感热切换**：内置 110+ 款主流经典主题（Tokyo Night、Catppuccin、Nord、Dracula、Gruvbox、One Dark、Solarized、Warm Beige Cream 与 Slate Dark），支持深浅外观自动配对与实时热切换。
- 🪄 **原生 Shell 深度集成与智能 HUD 气泡**：
  - **OSC 7 目录实时跟随**：远端终端切换工作目录时，右侧 SFTP 检查器面板自动同步跳转至对应路径。
  - **OSC 0 / OSC 2 动态标题更新**：窗口与标签栏标题随执行程序动态呈现。
  - **零外部依赖 Toast HUD**：长耗时命令（>=5秒）执行完毕后自动弹出耗时与退出码悬浮胶囊，后台静默时联动 macOS 原生系统通知。
- 🔀 **多向分屏与本地终端**：支持水平与垂直方向多向分屏，拥有独立的 PTY 生命周期，同时支持并排运行原生 macOS 本地 Shell。
- 📊 **实时主机系统监控**：全宽微拟态胶囊进度条呈现 CPU、内存、交换分区、磁盘使用、网络实时吞吐与多核平均负载。
- 📁 **内置可视 SFTP 面板**：集成侧边栏文件管理器，支持多层目录快速浏览、拖拽上传与递归批量下载。
- 🛡️ **双通道严苛并发隔离**：100% 遵循 Swift 6 并发模型，彻底物理隔离终端交互 PTY 与后台 SFTP / 监控流量。
- 🔑 **系统级密钥安全管理**：智能支持 `.pub` 公钥到私钥自动推导回退，全量密码存储于 macOS 系统钥匙串（Keychain）并通过一次性 `SSH_ASKPASS` 注入，严格执行 Host Key 变更安全校验。
- 🔄 **Sparkle 2.x 自动更新**：支持一键检查新版本，所有更新包均由 EdDSA 高强度数字签名保障。

---

## 🛠️ 源码构建

### 环境要求

1. **macOS 26.0+**（Apple Silicon / `arm64`）。
2. **Xcode 26+**（包含 macOS 26 SDK 与 Swift 6.0+）。
3. **Tuist**：确保已安装 Tuist（`mise install tuist` 或 `curl -fsSL https://get.tuist.io | bash`）。

### 生成与编译工程

```bash
# 1. 克隆代码仓库
git clone https://github.com/SteveShi/MacSSH.git
cd MacSSH

# 2. 通过 Tuist 生成 Xcode Workspace
tuist generate --no-open

# 3. 通过 xcodebuild 编译调试版本
xcodebuild -workspace MacSSH.xcworkspace -scheme MacSSH -configuration Debug build
```

---

## 📄 开源协议

`MacSSH` 遵循 [MIT + No Capture License (MITNC-1.1)](LICENSE)。
