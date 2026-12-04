import Foundation

/// The environment Claude Code runs in. An app opened from Finder inherits almost nothing: no
/// PATH from the user's shell, no proxy, no locale. What Claude Code needs from the login shell
/// is brought over, and nothing else, so a variable that happens to live in a shell profile
/// cannot change how the app behaves.
enum EngineEnvironment {
    /// Where Claude Code's installers put it, and where Homebrew and npm link it.
    static func usualDirectories(home: String) -> [String] {
        ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
         "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin", "/opt/local/bin"]
    }

    /// Variables adopted from the login shell when the app's own environment lacks them: how to
    /// reach the network from this Mac, and where this user keeps Claude Code's configuration.
    static let adopted: Set<String> = [
        "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy",
        "NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE", "SSL_CERT_DIR", "CLAUDE_CONFIG_DIR", "NVM_DIR", "VOLTA_HOME",
    ]

    static let home = NSHomeDirectory()

    /// The app's environment, completed from the login shell.
    static func resolve(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = scrubbed(base)
        let shell = base["LISTO_LOGIN_ENV"] == "0" ? [:] : loginShellEnvironment(base: environment)
        environment = merged(environment, shell: shell, home: base["HOME"] ?? home)
        return environment
    }

    /// The app's environment without what would change how Claude Code signs in or where it
    /// thinks it runs. A Finder launch has none of these; a launch from a terminal, or from inside
    /// another Claude Code or tmux, can have all of them, and an API key in the environment turns
    /// voice mode off even with a Claude.ai sign-in stored.
    static func scrubbed(_ base: [String: String]) -> [String: String] {
        base.filter { key, _ in
            !(key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CLAUDE_CODE_") || key == "CLAUDECODE"
                || key == "TMUX" || key == "TMUX_PANE")
        }
    }

    /// Pure, so tests can pin it: the app's own values win, the shell fills the gaps, and PATH is
    /// the usual places, then the app's PATH, then the shell's.
    static func merged(_ base: [String: String], shell: [String: String], home: String) -> [String: String] {
        var environment = base
        for key in adopted where environment[key] == nil {
            if let value = shell[key], !value.isEmpty { environment[key] = value }
        }
        var seen = Set<String>()
        let path = (usualDirectories(home: home)
            + (base["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
            + (shell["PATH"] ?? "").split(separator: ":").map(String.init))
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        environment["PATH"] = path.joined(separator: ":")
        // tmux and Claude Code draw with box characters and block cursors: without a UTF-8
        // locale tmux replaces them with underscores, and nothing on screen can be recognised.
        let locale = ["LC_ALL", "LC_CTYPE", "LANG"].compactMap { environment[$0] }.first { !$0.isEmpty } ?? ""
        if !locale.uppercased().replacingOccurrences(of: "-", with: "").contains("UTF8") {
            environment["LC_ALL"] = nil
            environment["LC_CTYPE"] = "en_US.UTF-8"
            if environment["LANG"] == nil { environment["LANG"] = "en_US.UTF-8" }
        }
        return environment
    }

    /// How to ask each shell for its login environment. `-i` matters: nvm, volta and most PATH
    /// edits live in the interactive profile.
    static func loginArguments(shell: String, command: String) -> [String] {
        switch (shell as NSString).lastPathComponent {
        case "zsh", "bash", "fish", "ksh", "sh", "dash": ["-ilc", command]
        case "tcsh", "csh": ["-c", command]
        default: ["-l", "-c", command]
        }
    }

    private static let marker = "__LISTO_ENV__"

    /// The shell the account logs in with, which is where the user's PATH is set up. The
    /// account's record is asked first: SHELL is whatever the launching process had.
    static func loginShell(_ base: [String: String]) -> String {
        if let entry = getpwuid(getuid()), let login = entry.pointee.pw_shell {
            let path = String(cString: login)
            if !path.isEmpty { return path }
        }
        return base["SHELL"] ?? "/bin/zsh"
    }

    /// The login shell's environment, or nothing if the shell cannot say in five seconds.
    static func loginShellEnvironment(base: [String: String], shell: String? = nil) -> [String: String] {
        let shell = shell ?? loginShell(base)
        guard FileManager.default.isExecutableFile(atPath: shell) else { return [:] }
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = loginArguments(
            shell: shell, command: "/bin/echo \(marker); /usr/bin/env -0; /bin/echo \(marker)")
        var environment = base
        // A profile that starts tmux or a prompt theme has no terminal to start it on.
        environment["TERM"] = "dumb"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = URL(fileURLWithPath: home)
        guard (try? process.run()) != nil else { return [:] }
        var data = Data()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            data = output.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + 8) == .timedOut {
            Log.write("The login shell \(shell) gave no environment in time; Claude Code is looked for in the usual places only")
            kill(process.processIdentifier, SIGKILL)
            return [:]
        }
        return parse(String(decoding: data, as: UTF8.self))
    }

    /// Reads `env -0` output between the two markers, skipping anything the profiles printed.
    static func parse(_ output: String) -> [String: String] {
        guard let end = output.range(of: marker, options: .backwards),
              let start = output.range(of: marker + "\n", options: .backwards, range: output.startIndex..<end.lowerBound)
        else { return [:] }
        var environment = [String: String]()
        for entry in output[start.upperBound..<end.lowerBound].split(separator: "\0") {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            environment[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
        }
        return environment
    }

    /// The first executable called `name` on `path`.
    static func find(_ name: String, path: String) -> String? {
        for directory in path.split(separator: ":") {
            let candidate = "\(directory)/\(name)"
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory), !isDirectory.boolValue,
               FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Claude Code on this Mac, or nil.
    static func claude(in environment: [String: String]) -> String? {
        if let override = environment["LISTO_CLAUDE"], !override.isEmpty { return override }
        return find("claude", path: environment["PATH"] ?? "")
    }

    /// The tmux that ships inside the app, next to its executable. A development build without
    /// one falls back to a tmux on the PATH.
    static func tmux(in environment: [String: String]) -> String? {
        if let override = environment["LISTO_TMUX"], !override.isEmpty { return override }
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "tmux")?.path,
           FileManager.default.isExecutableFile(atPath: bundled) {
            return bundled
        }
        return find("tmux", path: environment["PATH"] ?? "")
    }
}
