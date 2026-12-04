import AppKit

/// The fix for each Claude Code problem is a command in Terminal. Listo writes it into a script
/// and opens that, so the user sees what runs and never has to type or know a command.
enum ClaudeFix {
    /// Anthropic's own installer, as its documentation gives it. This is the line a user types when
    /// Terminal cannot be opened; the script downloads first instead, because a pipe hides curl's failure.
    static let installer = "curl -fsSL https://claude.ai/install.sh | bash"

    /// Installing, as a function the script calls. The installer is saved before it runs because
    /// the last command of `curl | bash` decides the status: a failed download feeds bash nothing,
    /// bash exits 0, and the script would announce an install that never happened. Saving it also
    /// means a download cut short is never run.
    private static let install = """
        install_claude() {
            local file result
            file="$(mktemp)" || return 1
            curl -fsSL https://claude.ai/install.sh -o "$file" && [ -s "$file" ] && bash "$file"
            result=$?
            rm -f "$file"
            return $result
        }
        """

    /// The script for `problem`. It finds Claude Code wherever its installers put it, even when the
    /// user's shell profile does not, and ends inside Claude Code so its first-run questions
    /// (theme, sign-in) are answered in one sitting.
    static func script(for problem: Problem, workspace: String, home: String = NSHomeDirectory()) -> String {
        let folder = quoted(workspace)
        let open = """
            echo
            echo "When Claude Code shows its prompt, you are done. Close this window and go back to Listo."
            echo
            cd \(folder) && exec claude
            """
        let body: String
        switch problem {
        case .needsClaude:
            body = """
                \(install)
                echo "Listo: installing Claude Code with Anthropic's installer."
                echo
                # Installed only if the installer succeeded and Claude Code is where this script looks.
                install_claude && command -v claude >/dev/null || {
                    echo
                    echo "The installer did not finish. Read the message above, then choose Install Claude Code in Listo again."
                    exit 1
                }
                echo
                echo "Claude Code is installed. Next: sign in with your Claude.ai account."
                \(open)
                """
        case .needsUpdate:
            body = """
                \(install)
                echo "Listo: updating Claude Code."
                echo
                claude update || {
                    echo
                    echo "Claude Code could not update itself, so Listo is installing the current version with Anthropic's installer."
                    echo
                    install_claude && command -v claude >/dev/null || {
                        echo
                        echo "That did not finish either. Read the messages above, then choose Update Claude Code in Listo again."
                        exit 1
                    }
                }
                echo
                echo "Done. Close this window and go back to Listo."
                """
        case .needsSignIn:
            body = """
                echo "Listo: signing in to Claude Code. Choose your Claude.ai account in the browser."
                echo
                claude auth login --claudeai || {
                    echo
                    echo "Sign-in did not finish. Choose Sign In in Listo to try again."
                    exit 1
                }
                \(open)
                """
        case .needsAttention, .failed:
            body = """
                echo "Listo: opening Claude Code. Answer what it asks."
                \(open)
                """
        }
        return """
            #!/bin/bash
            # The same places, in the same order, that Listo itself looks for Claude Code.
            export PATH=\(quoted(EngineEnvironment.usualDirectories(home: home).joined(separator: ":"))):"$PATH"
            clear
            \(body)

            """
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Opens Terminal on the fix and reports, on the main queue, whether Terminal really opened the
    /// script: false if it could not be written, Terminal cannot be found, or the open failed.
    static func run(_ problem: Problem, completion: @escaping (Bool) -> Void) {
        func finish(_ opened: Bool) { DispatchQueue.main.async { completion(opened) } }
        let support = NSHomeDirectory() + "/Library/Application Support/Listo"
        let workspace = support + "/workspace"
        let path = support + "/Listo Setup.command"
        do {
            try FileManager.default.createDirectory(atPath: workspace, withIntermediateDirectories: true)
            try script(for: problem, workspace: workspace).write(toFile: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        } catch {
            Log.write("Could not write \(path): \(error)")
            return finish(false)
        }
        // Terminal by name: another app may have claimed .command files, or none at all.
        guard let terminal = terminalURL() else {
            Log.write("Could not find Terminal")
            return finish(false)
        }
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: terminal,
                                configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { Log.write("Could not open Terminal: \(error)") }
            finish(error == nil)
        }
    }

    /// Terminal where macOS keeps it, else wherever Launch Services finds it by identifier.
    private static func terminalURL() -> URL? {
        let usual = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        if FileManager.default.fileExists(atPath: usual.path) { return usual }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
    }
}
