#!/usr/bin/env python3
"""Executable architectural invariant checks for MacSSH.

Replaces prose guardrails previously duplicated across AGENTS.md, brain/,
and docs/ with fast, deterministic static checks runnable locally and in CI.
"""

from __future__ import annotations

import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TARGETS = ROOT / "Targets"


def strip_swift_comments(text: str) -> str:
    """Remove // and /* */ comments while preserving string literals and line count."""
    pattern = re.compile(
        r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*[\s\S]*?\*/',
        re.MULTILINE,
    )

    def repl(match: re.Match[str]) -> str:
        token = match.group(0)
        if token.startswith('"'):
            return token
        return "\n" * token.count("\n")

    return pattern.sub(repl, text)


def extract_brace_block(text: str, start_idx: int) -> str | None:
    open_idx = text.find("{", start_idx)
    if open_idx == -1:
        return None
    depth = 0
    in_string = False
    escaped = False
    for idx in range(open_idx, len(text)):
        ch = text[idx]
        if in_string:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_string = False
            continue
        if ch == '"':
            in_string = True
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return text[open_idx : idx + 1]
    return None


def swift_files() -> list[pathlib.Path]:
    return sorted(TARGETS.rglob("*.swift"))


def check_menu_placement(errors: list[str]) -> None:
    """INV-01: What's New belongs only in Help menu, never in About/App Info menu."""
    app_file = TARGETS / "MacSSHApp/App/MacSSHApp.swift"
    code = strip_swift_comments(app_file.read_text(encoding="utf-8"))

    app_info_match = re.search(r"CommandGroup\s*\(\s*after:\s*\.appInfo\s*\)", code)
    if not app_info_match:
        errors.append("INV-01: Missing CommandGroup(after: .appInfo) in MacSSHApp.swift")
    else:
        block = extract_brace_block(code, app_info_match.start()) or ""
        if re.search(r"WhatsNew|showingWhatsNew|What's New", block):
            errors.append(
                "INV-01: What's New entry must not be placed in CommandGroup(after: .appInfo)"
            )

    help_match = re.search(r"CommandGroup\s*\(\s*replacing:\s*\.help\s*\)", code)
    if not help_match:
        errors.append("INV-01: Missing CommandGroup(replacing: .help) in MacSSHApp.swift")
    else:
        block = extract_brace_block(code, help_match.start()) or ""
        if "showingWhatsNew" not in block:
            errors.append(
                "INV-01: CommandGroup(replacing: .help) must present What's New (showingWhatsNew)"
            )


def check_appearance_single_source(errors: list[str]) -> None:
    """INV-02: AppearanceController owns NSApp.appearance; forbid .preferredColorScheme and stale notifications."""
    for path in swift_files():
        rel = path.relative_to(ROOT)
        code = strip_swift_comments(path.read_text(encoding="utf-8"))
        if ".preferredColorScheme(" in code:
            errors.append(
                f"INV-02: Forbidden .preferredColorScheme(...) in {rel} (pins effectiveAppearance and breaks system-follow)"
            )
        if "AppleInterfaceThemeChangedNotification" in code:
            errors.append(
                f"INV-02: Forbidden AppleInterfaceThemeChangedNotification in {rel} (fires before effectiveAppearance updates)"
            )
        for m in re.finditer(r"\bwindow\.appearance\s*=\s*([^\n]+)", code):
            rhs = m.group(1).strip()
            if rhs != "nil":
                errors.append(
                    f"INV-02: Forbidden per-window appearance override 'window.appearance = {rhs}' in {rel}"
                )
        if path.name != "AppearanceController.swift":
            if re.search(r"NSApp(?:lication\.shared)?\.appearance\s*=", code):
                errors.append(
                    f"INV-02: Only AppearanceController.swift may mutate NSApp.appearance (found in {rel})"
                )


def check_window_frame_guardrails(errors: list[str]) -> None:
    """INV-03: Enforce WindowGroup scene stability, min-size single source, and WindowAccessorView lifecycle."""
    app_code = strip_swift_comments(
        (TARGETS / "MacSSHApp/App/MacSSHApp.swift").read_text(encoding="utf-8")
    )
    content_code = strip_swift_comments(
        (TARGETS / "MacSSHApp/App/ContentView.swift").read_text(encoding="utf-8")
    )

    if 'WindowGroup(id: "MacSSHMainWindow")' not in app_code:
        errors.append('INV-03: MacSSHApp.swift must declare WindowGroup(id: "MacSSHMainWindow")')

    if "WindowFrameStore.initialDefaultSize.width" not in app_code or "WindowFrameStore.initialDefaultSize.height" not in app_code:
        errors.append(
            "INV-03: MacSSHApp.swift WindowGroup must bind .defaultSize to WindowFrameStore.initialDefaultSize"
        )

    if (
        "minWidth: WindowFrameStore.minWindowWidth" not in content_code
        or "minHeight: WindowFrameStore.minWindowHeight" not in content_code
    ):
        errors.append(
            "INV-03: ContentView.swift must bind .frame(minWidth:minHeight:) to WindowFrameStore.minWindowWidth/Height"
        )

    # Guard against private types on ContentView stored properties (triggers ASLR mangled SwiftUI scene names)
    cv_match = re.search(r"\bstruct\s+ContentView\s*:\s*View\b", content_code)
    if not cv_match:
        errors.append("INV-03: Missing struct ContentView: View in ContentView.swift")
    else:
        cv_block = extract_brace_block(content_code, cv_match.start()) or ""
        if re.search(r"\bprivate\s+(?:enum|struct|class)\b", cv_block):
            errors.append(
                "INV-03: ContentView must not declare private nested types (causes ASLR SwiftUI WindowGroup frame keys)"
            )
    if re.search(r"\bprivate\s+enum\s+SidebarTab\b", content_code):
        errors.append(
            "INV-03: SidebarTab must not be private (causes ASLR SwiftUI WindowGroup frame keys)"
        )

    # WindowAccessorView checks
    wav_match = re.search(r"\bclass\s+WindowAccessorView\s*:\s*NSView\b", content_code)
    if not wav_match:
        errors.append("INV-03: Missing WindowAccessorView in ContentView.swift")
    else:
        wav_block = extract_brace_block(content_code, wav_match.start()) or ""
        if "window.isRestorable = false" not in wav_block:
            errors.append("INV-03: WindowAccessorView must set window.isRestorable = false")
        for m in re.finditer(r'setFrameAutosaveName\(\s*"([^"]*)"\s*\)', wav_block):
            if m.group(1) != "":
                errors.append(
                    f'INV-03: WindowAccessorView must not set non-empty setFrameAutosaveName("{m.group(1)}")'
                )
        if 'setFrameAutosaveName("")' not in wav_block:
            errors.append('INV-03: WindowAccessorView must clear setFrameAutosaveName("")')

        snapshot_idx = wav_block.find("beginRestoration(")
        observer_idx = wav_block.find("addObserver(")
        if snapshot_idx == -1 or observer_idx == -1 or snapshot_idx > observer_idx:
            errors.append(
                "INV-03: WindowAccessorView must snapshot saved frame & lock restoration BEFORE registering observers"
            )

        required_notifications = [
            "NSWindow.didResizeNotification",
            "NSWindow.didEndLiveResizeNotification",
            "NSWindow.didMoveNotification",
            "NSWindow.didExitFullScreenNotification",
            "NSApplication.didResignActiveNotification",
            "NSWindow.willCloseNotification",
            "NSApplication.willTerminateNotification",
        ]
        for notif in required_notifications:
            if notif not in wav_block:
                errors.append(f"INV-03: WindowAccessorView missing required observer for {notif}")

        if "freezeForCloseOrTerminate()" not in wav_block:
            errors.append(
                "INV-03: WindowAccessorView must freeze writes on close/terminate via freezeForCloseOrTerminate()"
            )


def check_ghostty_runtime_init_order(errors: list[str]) -> None:
    """INV-04: GhosttyRuntime.shared must initialize before AppModel in MacSSHApp.init()."""
    app_code = strip_swift_comments(
        (TARGETS / "MacSSHApp/App/MacSSHApp.swift").read_text(encoding="utf-8")
    )
    init_match = re.search(r"\binit\s*\(\s*\)", app_code)
    if not init_match:
        errors.append("INV-04: Missing MacSSHApp.init()")
        return
    block = extract_brace_block(app_code, init_match.start()) or ""
    ghostty_idx = block.find("GhosttyRuntime.shared")
    model_idx = block.find("AppModel(")
    if ghostty_idx == -1 or model_idx == -1 or ghostty_idx > model_idx:
        errors.append(
            "INV-04: MacSSHApp.init() must initialize GhosttyRuntime.shared before AppModel"
        )


def check_settings_integrity(errors: list[str]) -> None:
    """INV-05: Every persisted setting must be wired to functional code; sync secrets stay out of UserDefaults."""
    settings_path = TARGETS / "MacSSHApp/App/AppSettings.swift"
    settings_code = strip_swift_comments(settings_path.read_text(encoding="utf-8"))
    props = re.findall(r"^\s*var\s+(\w+)\s*:[^\{\n]+\{\s*didSet\b", settings_code, re.M)
    if not props:
        errors.append("INV-05: Failed to extract persisted properties from AppSettings.swift")
        return

    other_swift = "\n".join(
        strip_swift_comments(p.read_text(encoding="utf-8"))
        for p in swift_files()
        if p != settings_path and "MacSSHTests" not in p.parts
    )
    for prop in props:
        if not re.search(rf"\b{re.escape(prop)}\b", other_swift):
            errors.append(
                f"INV-05: Placeholder/unwired setting '{prop}' in AppSettings.swift is never referenced"
            )

    save_match = re.search(r"private\s+func\s+save\s*\(\s*\)", settings_code)
    if not save_match:
        errors.append("INV-05: Missing AppSettings.save()")
    else:
        save_block = extract_brace_block(settings_code, save_match.start()) or ""
        for secret in ("syncGithubToken", "syncDropboxToken", "syncMasterPassword"):
            if secret in save_block:
                errors.append(
                    f"INV-05: Secret '{secret}' must stay in Keychain and never be written in AppSettings.save()"
                )


def check_manifest_and_version_consistency(errors: list[str]) -> None:
    """INV-06: Project.swift versions, arch, Swift version, targets, and CHANGELOG.md stay synchronized."""
    project_text = (ROOT / "Project.swift").read_text(encoding="utf-8")
    changelog_text = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")

    mv = re.search(r'"MARKETING_VERSION"\s*:\s*"(\d+)\.(\d+)\.(\d+)"', project_text)
    cv = re.search(r'"CURRENT_PROJECT_VERSION"\s*:\s*"(\d+)"', project_text)
    if not mv or not cv:
        errors.append("INV-06: Missing MARKETING_VERSION or CURRENT_PROJECT_VERSION in Project.swift")
    else:
        major, minor, patch = map(int, mv.groups())
        version_str = f"{major}.{minor}.{patch}"
        expected_build = str(major * 10000 + minor * 100 + patch)
        if cv.group(1) != expected_build:
            errors.append(
                f"INV-06: CURRENT_PROJECT_VERSION={cv.group(1)} does not match {expected_build} for {version_str}"
            )
        cl = re.search(r"^##\s*\[(\d+\.\d+\.\d+)\]", changelog_text, re.M)
        if not cl or cl.group(1) != version_str:
            found = cl.group(1) if cl else "none"
            errors.append(
                f"INV-06: Project.swift MARKETING_VERSION ({version_str}) != top CHANGELOG.md version ({found})"
            )

    if '"ARCHS": "arm64"' not in project_text:
        errors.append('INV-06: Project.swift must set "ARCHS": "arm64"')
    if '"SWIFT_VERSION": "6.0"' not in project_text:
        errors.append('INV-06: Project.swift must set "SWIFT_VERSION": "6.0"')

    for src_glob in re.findall(r'"(Targets/[^"]+)/\*\*"', project_text):
        if not (ROOT / src_glob).is_dir():
            errors.append(f"INV-06: Project.swift references missing target directory {src_glob}")


def check_localization_catalog(errors: list[str]) -> None:
    """INV-07: Localizable.xcstrings must be valid JSON with populated strings map."""
    xcstrings = TARGETS / "MacSSHApp/App/Localizable.xcstrings"
    try:
        data = json.loads(xcstrings.read_text(encoding="utf-8"))
        if not isinstance(data.get("strings"), dict) or len(data["strings"]) == 0:
            errors.append("INV-07: Localizable.xcstrings missing non-empty 'strings' dictionary")
    except Exception as exc:
        errors.append(f"INV-07: Failed to parse Localizable.xcstrings: {exc}")


def check_security_and_repo_hygiene(errors: list[str]) -> None:
    """INV-08: Block insecure StrictHostKeyChecking=no and tracked generated Xcode projects."""
    ghostty_view = TARGETS / "MacSSHTerminal/Terminal/GhosttyTerminalView.swift"
    if ghostty_view.exists():
        code = strip_swift_comments(ghostty_view.read_text(encoding="utf-8"))
        if "StrictHostKeyChecking=no" in code:
            errors.append(
                "INV-08: Forbidden StrictHostKeyChecking=no in GhosttyTerminalView.swift"
            )

    if (ROOT / ".git").exists():
        tracked = subprocess.check_output(
            ["git", "ls-files", "MacSSH.xcodeproj", "MacSSH.xcworkspace"],
            cwd=ROOT,
            text=True,
        ).strip()
        if tracked:
            errors.append(
                "INV-08: Generated MacSSH.xcodeproj / MacSSH.xcworkspace must not be tracked in git"
            )


def check_test_userdefaults_isolation(errors: list[str]) -> None:
    """INV-09: Swift Testing suites mutating UserDefaults.standard must declare .serialized."""
    tests_dir = TARGETS / "MacSSHTests"
    for path in sorted(tests_dir.rglob("*.swift")):
        rel = path.relative_to(ROOT)
        code = strip_swift_comments(path.read_text(encoding="utf-8"))
        if "UserDefaults.standard" in code and "@Suite(" in code:
            if ".serialized" not in code:
                errors.append(
                    f"INV-09: {rel} mutates UserDefaults.standard without @Suite(..., .serialized)"
                )


def check_swiftui_view_stable_ids(errors: list[str]) -> None:
    """INV-10: SwiftUI View files must not define ephemeral `id = UUID()` on view-local row models."""
    for path in swift_files():
        if "MacSSHTests" in path.parts:
            continue
        rel = path.relative_to(ROOT)
        code = strip_swift_comments(path.read_text(encoding="utf-8"))
        if ": View" in code and re.search(r"\b(?:let|var)\s+id\s*=\s*UUID\(\)", code):
            errors.append(
                f"INV-10: {rel} uses ephemeral `id = UUID()` in a SwiftUI View file (use stable String/enum IDs)"
            )


def check_settings_didset_reentrancy(errors: list[str]) -> None:
    """INV-11: Self-clamping didSet observers in AppSettings must return early before persisting."""
    settings_path = TARGETS / "MacSSHApp/App/AppSettings.swift"
    code = strip_swift_comments(settings_path.read_text(encoding="utf-8"))
    for m in re.finditer(r"^\s*var\s+(\w+)\s*:\s*[^\{]+\{", code, re.M):
        prop = m.group(1)
        block = extract_brace_block(code, m.start()) or ""
        didset_m = re.search(r"\bdidSet\b", block)
        if not didset_m:
            continue
        didset_block = extract_brace_block(block, didset_m.start()) or ""
        if re.search(rf"\b{re.escape(prop)}\s*=", didset_block):
            if "return" not in didset_block:
                errors.append(
                    f"INV-11: AppSettings.{prop} didSet mutates itself without an early `return` guard before save()"
                )


def check_single_terminal_detail_branch(errors: list[str]) -> None:
    """INV-12: ContentView detail area must instantiate TerminalView and LocalTerminalView once each."""
    content_path = TARGETS / "MacSSHApp/App/ContentView.swift"
    code = strip_swift_comments(content_path.read_text(encoding="utf-8"))
    for view_name in ("TerminalView", "LocalTerminalView"):
        count = len(re.findall(rf"\b{view_name}\s*\(", code))
        if count != 1:
            errors.append(
                f"INV-12: ContentView.swift must instantiate {view_name}(...) exactly once (found {count})"
            )


def main() -> int:
    errors: list[str] = []
    checks = [
        check_menu_placement,
        check_appearance_single_source,
        check_window_frame_guardrails,
        check_ghostty_runtime_init_order,
        check_settings_integrity,
        check_manifest_and_version_consistency,
        check_localization_catalog,
        check_security_and_repo_hygiene,
        check_test_userdefaults_isolation,
        check_swiftui_view_stable_ids,
        check_settings_didset_reentrancy,
        check_single_terminal_detail_branch,
    ]
    for check in checks:
        check(errors)

    if errors:
        print("MacSSH invariant check FAILED:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print(f"MacSSH invariant check PASSED ({len(checks)} invariant suites).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
