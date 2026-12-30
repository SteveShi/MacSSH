import Foundation
import TermCompleteKit

/// Builds the environment for a local shell PTY.
///
/// Beyond inheriting the user's environment and guaranteeing a sane `TERM`, this
/// presents a Ghostty terminal identity and optionally injects TermCompleteKit's
/// lightweight zero-fork OSC 7502 shell integration hook (without modifying `~/.zshrc`).
enum LocalShellEnvironment {
    /// Fallback terminal type when none is inherited (libghostty normally sets
    /// `TERM=xterm-ghostty` itself when it spawns the PTY).
    static let fallbackTerm = "xterm-256color"

    static func make(enableCompletionHook: Bool = true) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = fallbackTerm
        env["TERM_PROGRAM"] = "ghostty"
        env["TERM_PROGRAM_VERSION"] = "1.4.0"
        if env["LANG"] == nil || env["LANG"]?.isEmpty == true {
            env["LANG"] = "en_US.UTF-8"
        }
        if env["LC_ALL"] == nil || env["LC_ALL"]?.isEmpty == true {
            env["LC_ALL"] = "en_US.UTF-8"
        }
        if enableCompletionHook {
            let overrides = ShellIntegrationScripts.prepareEnvironmentOverrides(baseEnvironment: env)
            for (k, v) in overrides {
                env[k] = v
            }
        }
        return env
    }
}
