import Darwin
import Foundation

/// The engine: a second process of the app's own executable that keeps one Claude Code session
/// warm and serves the app's capture requests. It is a process of its own so that a session
/// which stops answering can be killed and replaced without taking the menu bar with it.
enum Engine {
    /// Below this, Listo cannot rely on Claude Code: --safe-mode arrived in 2.1.169, auth status
    /// reported an API-key sign-in as a Claude.ai one until 2.1.286, and before 2.1.290 the first
    /// launch asked for the sign-in method again after `claude auth login`.
    static let minimumClaude = ClaudeVersion(2, 1, 290)
    /// How long the engine gives itself to stop, including a session launch already in progress.
    /// If the engine runs out of time, its recovery record is available to the app.
    static let stopLimit = 10.0
    static let cleanupFailed = "Listo could not stop its previous background session. Try again."

    private static let lock = NSLock()
    private static var session: Session?
    private static var signals = [DispatchSourceSignal]()

    static func run() -> Never {
        // Asked to stop: take the tmux server and Claude Code along, or they would run for ever.
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { finish(0) }
            source.resume()
            signals.append(source)
        }
        do {
            try serve()
        } catch is EndOfInput {
            finish(0)
        } catch let error as DictationError {
            Log.write("Setup failed (\(error.problem.rawValue)): \(error.message)")
            Channel.emit("error", ["text": error.message, "problem": error.problem.rawValue])
            finish(1)
        } catch {
            Log.write("Engine stopped: \(error)")
            Channel.emit("error", ["text": "Claude Code stopped unexpectedly. Try again.",
                                   "problem": Problem.failed.rawValue])
            finish(1)
        }
        finish(0)
    }

    private static func finish(_ status: Int32) -> Never {
        // Closing a session that hangs must not keep the engine alive. What it then leaves is
        // removed by whoever started it, once it is gone (see `Temporary.sweep`).
        DispatchQueue.global().asyncAfter(deadline: .now() + stopLimit) { _exit(status) }
        lock.lock()
        let clean = session?.clean() ?? true
        exit(clean ? status : 1)
    }

    private static func serve() throws {
        let environment = EngineEnvironment.resolve()
        guard Temporary.sweep(environment: environment) else { throw DictationError(cleanupFailed) }
        guard let claude = EngineEnvironment.claude(in: environment) else {
            throw DictationError("Claude Code is not installed on this Mac.", .needsClaude)
        }
        guard let tmux = EngineEnvironment.tmux(in: environment) else {
            throw DictationError("Listo is missing a part of itself. Download it again.")
        }
        let version = try checkVersion(claude, environment)
        let workspace = environment["LISTO_WORKSPACE"]
            ?? NSHomeDirectory() + "/Library/Application Support/Listo/workspace"
        // A stable workspace is trusted once, instead of a new trust prompt and a new
        // ~/.claude.json project entry on every restart.
        do {
            try FileManager.default.createDirectory(atPath: workspace, withIntermediateDirectories: true)
        } catch {
            throw DictationError("Listo could not create its folder in Application Support.")
        }
        // The sign-in check runs while Claude Code boots.
        var status = Optional(SignIn(claude: claude, environment: environment, directory: workspace))
        // Who is signed in, as the check found it. Said with every ready, also after a session
        // that broke was replaced, which does not check again.
        var signIn = SignIn.Answer.unknown
        let commands = Commands()
        while true {
            // A pool per session. Without it, what each start and close autoreleases stays until
            // the engine exits, and a session that breaks is replaced here.
            try autoreleasepool {
                let session = try launch(claude: claude, tmux: tmux, workspace: workspace, environment: environment)
                session.claudeVersion = version
                let check = status
                status = nil
                try session.start(signedIn: check.map { check in { signIn = try check.require() } })
                var ready = [String: Any]()
                switch signIn {
                case .signedIn(let account):
                    if let account {
                        ready["email"] = account.email
                        if let plan = account.plan { ready["plan"] = plan }
                    }
                case .unknown:
                    // Said, so that the app never shows a sign-in nobody confirmed.
                    ready["signIn"] = "unknown"
                }
                Channel.emit("ready", ready)
                try capture(session, commands)
                lock.lock()
                let clean = session.close()
                if clean { Self.session = nil }
                lock.unlock()
                guard clean else { throw DictationError(cleanupFailed) }
            }
        }
    }

    private static func launch(claude: String, tmux: String, workspace: String,
                               environment: [String: String]) throws -> Session {
        lock.lock()
        defer { lock.unlock() }
        let directory = try Temporary.make()
        let newSession: Session
        do {
            newSession = try Session(claude: claude, tmux: tmux, directory: directory,
                                     workspace: workspace, environment: environment)
        } catch {
            try? FileManager.default.removeItem(atPath: directory)
            throw error
        }
        // A signal waits until tmux has finished launching and its recovery record is ready.
        session = newSession
        Channel.emit("starting")
        try newSession.launch()
        return newSession
    }

    /// Captures drafts until the session can no longer be reused.
    private static func capture(_ session: Session, _ commands: Commands) throws {
        // The engine never returns to a run loop, so nothing drains autoreleased objects but a
        // pool of its own. One per request bounds whatever the hot paths' own pools miss.
        while try autoreleasepool(invoking: { try handle(session, commands) }) {}
    }

    /// Serves one request. False means the session can no longer be reused.
    private static func handle(_ session: Session, _ commands: Commands) throws -> Bool {
        if try commands.receive() != "start" { return true }
        var cancelled = false
        do {
            let text = try session.record(commands)
            // Paste first. Cleanup runs while the user reads the result. Words that may not be
            // all of them are still the user's: they are delivered, and the doubt said with them.
            Channel.emit("done", session.mayBeIncomplete ? ["text": text, "warning": Session.incomplete]
                                                         : ["text": text])
        } catch is CaptureCancelled {
            cancelled = true
            Channel.emit("cancelled")
        } catch let error as CaptureError {
            // The message is Listo's own or Claude Code's debug log's, never a line of its screen.
            Log.write("Capture failed: \(error.message)")
            let explained = Voice.explained(error.message)
            // Signed out: this session cannot recover, and the next engine checks afresh.
            if explained.problem != .failed { throw DictationError(explained.text, explained.problem) }
            Channel.emit("error", ["text": explained.text, "problem": explained.problem.rawValue])
        } catch is SessionLost {
            Log.write("Claude Code stopped during a capture")
            Channel.emit("error", ["text": "Claude Code stopped unexpectedly. Try again.",
                                   "problem": Problem.failed.rawValue])
            return false
        } catch let error as TmuxError {
            Log.write("tmux refused a command: \(error.message)")
            Channel.emit("error", ["text": "Claude Code stopped unexpectedly. Try again.",
                                   "problem": Problem.failed.rawValue])
            return false
        }
        return session.reset(cancelled: cancelled)
    }

    /// Throws when Claude Code cannot be relied on. Returns its version, if it said one.
    private static func checkVersion(_ claude: String, _ environment: [String: String]) throws -> ClaudeVersion? {
        let result = Subprocess.run([claude, "--version"], environment: environment, timeout: 20)
        if result.status == 0, let version = ClaudeVersion(parsing: result.output) {
            if version < minimumClaude {
                throw DictationError(
                    "Claude Code \(version) is too old for voice dictation. Update it, then try again.", .needsUpdate)
            }
            return version
        }
        Log.write("\(claude) --version failed (\(result.status)): \(result.error)")
        // No answer in time, or an answer in a form not seen before, is not proof of a fault:
        // starting the session will show whether Claude Code works.
        guard result.status != 0, result.status != -2 else { return nil }
        if result.error.contains("node") {
            // An npm install whose Node.js is gone or not on the PATH.
            throw DictationError(
                "Claude Code is installed but cannot run: its Node.js is missing. Reinstall Claude Code.",
                .needsClaude)
        }
        throw DictationError("Claude Code is installed but does not start. Reinstall it, then try again.",
                             .needsClaude)
    }
}

struct ClaudeVersion: Comparable, CustomStringConvertible {
    let parts: [Int]

    init(_ parts: Int...) { self.parts = parts }

    /// Reads "2.1.335 (Claude Code)".
    init?(parsing output: String) {
        guard let range = output.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression) else { return nil }
        parts = output[range].split(separator: ".").compactMap { Int($0) }
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    static func < (left: Self, right: Self) -> Bool {
        left.parts.lexicographicallyPrecedes(right.parts)
    }
}

/// `claude auth status`, started early and read when the session needs it.
final class SignIn {
    private var result: Subprocess.Result?
    private let done = DispatchSemaphore(value: 0)

    init(claude: String, environment: [String: String], directory: String) {
        DispatchQueue.global().async { [self] in
            result = Subprocess.run([claude, "auth", "status"], environment: environment, timeout: 20,
                                    directory: directory)
            done.signal()
        }
    }

    /// What the check found, short of nobody being signed in, which is thrown.
    enum Answer: Equatable {
        /// Signed in with a Claude.ai account, which the answer may name.
        case signedIn(ClaudeAccount?)
        /// No answer in time, or one Listo cannot read. Not a yes.
        case unknown
    }

    /// Throws unless someone is signed in with a Claude.ai account, or the check could not tell.
    func require() throws -> Answer {
        done.wait()
        return try Self.judge(result)
    }

    static func judge(_ result: Subprocess.Result?) throws -> Answer {
        guard let result, result.status >= 0 else {
            // A slow Mac, not a signed-out one. Voice mode itself says so if nobody is signed in.
            Log.write("claude auth status gave no answer in time")
            return .unknown
        }
        return try judge(result.output)
    }

    @discardableResult
    static func judge(_ output: String) throws -> Answer {
        guard let status = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any] else {
            // Not an answer Listo knows, so not a reason to stop: voice mode itself reports a
            // missing sign-in, and that is recognised when it happens. The log hides the email.
            Log.write("Unreadable claude auth status: \(output.prefix(300))")
            return .unknown
        }
        guard status["loggedIn"] as? Bool == true else {
            throw DictationError("Sign in to Claude Code with your Claude.ai account.", .needsSignIn)
        }
        let method = status["authMethod"] as? String ?? ""
        guard method == "claude.ai" else {
            Log.write("Signed in another way: \(method) \(status["apiProvider"] ?? "")")
            // Set in Claude Code's own settings or by an administrator; signing in does not undo it.
            let how = method == "third_party" ? "a cloud provider (Bedrock, Vertex or Foundry)" : "an API key"
            throw DictationError(
                "Claude Code is set up to use \(how), and voice mode only works with a Claude.ai subscription. "
                    + "Sign in with your Claude.ai account, and remove the other sign-in from Claude Code's settings.",
                .needsSignIn)
        }
        return .signedIn(ClaudeAccount(email: status["email"], plan: status["subscriptionType"]))
    }
}

/// The engine's folder in /tmp: the tmux socket, Claude Code's debug log and the draft.
enum Temporary {
    /// Short on purpose: a Unix socket's path has to fit in 104 bytes, and the usual per-user
    /// temporary folder is already half of that. LISTO_TMP moves it for the tests.
    private static let root = ProcessInfo.processInfo.environment["LISTO_TMP"] ?? "/tmp"
    private static let prefix = "listo-"
    private static let processFile = "processes.json"

    /// The PID can be reused. Check the process owner and start time before signaling it.
    private struct ProcessIdentity: Codable, Equatable {
        let pid: pid_t
        let seconds: UInt64
        let microseconds: UInt64

        init?(_ pid: pid_t) {
            guard let info = Self.info(pid), info.pbi_ruid == getuid() else { return nil }
            self.pid = pid
            seconds = info.pbi_start_tvsec
            microseconds = info.pbi_start_tvusec
        }

        var isGone: Bool {
            guard pid > 1 else { return true }
            if let info = Self.info(pid) {
                // An exited process awaiting collection can neither retain a socket nor log.
                return info.pbi_ruid != getuid() || info.pbi_start_tvsec != seconds
                    || info.pbi_start_tvusec != microseconds || info.pbi_status == UInt32(SZOMB)
            }
            return kill(pid, 0) != 0 && errno == ESRCH
        }

        func stop() {
            if !isGone, Self(pid) == self { kill(pid, SIGKILL) }
        }

        private static func info(_ pid: pid_t) -> proc_bsdinfo? {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            return info
        }
    }

    static func make() throws -> String {
        var template = Array("\(root)/\(prefix)XXXXXX".utf8CString)
        guard mkdtemp(&template) != nil else {
            throw DictationError("Listo could not write to its temporary folder.")
        }
        let directory = String(cString: template)
        do {
            try Data("\(getpid())".utf8).write(to: URL(fileURLWithPath: directory + "/pid"), options: .atomic)
            if let owner = ProcessIdentity(getpid()) {
                try JSONEncoder().encode(owner).write(to: URL(fileURLWithPath: directory + "/owner.json"), options: .atomic)
            }
        } catch {
            try? FileManager.default.removeItem(atPath: directory)
            throw DictationError("Listo could not write to its temporary folder.")
        }
        return directory
    }

    /// Removes what an engine that was killed left behind: its folder, and above all its tmux
    /// server, which would keep a Claude Code running for ever. An engine clears up after itself
    /// for as long as it lives. Once it is dead, what is left belongs to the app that started it,
    /// which calls this with `only` that engine, after seeing it end and before it starts another
    /// (see `Helper`). A new engine calls it for the rest: the sessions of engines whose app died
    /// too. False if something of them may still be there.
    static func sweep(only engine: pid_t? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(atPath: root) else { return false }
        var clean = true
        for name in entries where name.hasPrefix(prefix) {
            let directory = "\(root)/\(name)"
            var info = stat()
            guard lstat(directory, &info) == 0, info.st_uid == getuid(),
                  info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else { continue }
            if !manager.fileExists(atPath: directory + "/pid"), !manager.fileExists(atPath: directory + "/socket") {
                // Only a log that a dying Claude Code wrote after its folder was removed.
                if let attributes = try? manager.attributesOfItem(atPath: directory),
                   let modified = attributes[.modificationDate] as? Date, modified.timeIntervalSinceNow < -60,
                   Set((try? manager.contentsOfDirectory(atPath: directory)) ?? ["?"]).isSubset(of: ["voice.log"]) {
                    try? manager.removeItem(atPath: directory)
                }
                continue
            }
            guard let text = try? String(contentsOfFile: directory + "/pid", encoding: .utf8),
                  let owner = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), owner > 1,
                  owner != getpid(), engine == nil || engine == owner else { continue }
            let identity: ProcessIdentity? = readRecord("owner.json", in: directory)
            guard identity.map({ $0.pid == owner && $0.isGone }) ?? (kill(owner, 0) != 0 && errno == ESRCH) else {
                continue
            }
            let tmux = EngineEnvironment.tmux(in: environment).map { [$0, "-S", directory + "/socket"] }
            if remove(directory, using: tmux, environment: environment) {
                Log.write("Removed a leftover session at \(directory)")
            } else {
                clean = false
                Log.write("A leftover session at \(directory) could not be seen to stop")
            }
        }
        return clean
    }

    private static func readRecord<T: Decodable>(_ file: String, in directory: String) -> T? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: directory + "/" + file)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// A missing process is already gone. A PID that cannot be identified and may still be
    /// alive makes cleanup uncertain, so preserve the socket and try again later.
    static func rememberProcesses(_ output: String, in directory: String) -> Bool {
        recordProcesses(output, in: directory) != nil
    }

    private static func recordProcesses(_ output: String, in directory: String) -> [ProcessIdentity]? {
        let fields = output.split(whereSeparator: \.isWhitespace)
        let pids = fields.compactMap { pid_t($0) }
        guard fields.count == 2, pids.count == fields.count,
              pids.allSatisfy({ $0 > 1 }) else { return nil }
        var identities = [ProcessIdentity]()
        for pid in pids {
            if let identity = ProcessIdentity(pid) {
                identities.append(identity)
            } else if kill(pid, 0) == 0 || errno != ESRCH {
                return nil
            }
        }
        let record = URL(fileURLWithPath: directory + "/" + processFile)
        do {
            try JSONEncoder().encode(identities).write(to: record, options: .atomic)
            return identities
        } catch {
            return nil
        }
    }

    /// Removes the folder only when the server and Claude Code have both stopped.
    static func remove(_ directory: String, using tmux: [String]?, environment: [String: String]) -> Bool {
        let manager = FileManager.default
        let socket = directory + "/socket"
        let record: [ProcessIdentity]? = readRecord(processFile, in: directory)
        let processes: [ProcessIdentity]
        if let record {
            processes = record
        } else if manager.fileExists(atPath: socket) {
            guard let tmux else { return false }
            let found = Subprocess.run(tmux + ["display-message", "-p", "#{pid} #{pane_pid}"],
                                       environment: environment, timeout: 5)
            if found.status == 0, let discovered = recordProcesses(found.output, in: directory) {
                processes = discovered
            } else if found.status == 1 && found.error.hasPrefix("no server running on ") {
                // A stale legacy socket can outlive a server that has already gone.
                processes = []
            } else {
                return false
            }
        } else {
            // An unreadable record may still describe live processes, even without a socket.
            guard !manager.fileExists(atPath: directory + "/" + processFile) else { return false }
            // With no recovery record and no socket, there is no session to recover.
            processes = []
        }

        if !gone(processes, within: 0) {
            if let tmux, manager.fileExists(atPath: socket) {
                _ = Subprocess.run(tmux + ["kill-server"], environment: environment, timeout: 5)
            }
            if !gone(processes, within: 3) {
                processes.forEach { $0.stop() }
                guard gone(processes, within: 1) else { return false }
            }
        }
        try? manager.removeItem(atPath: directory)
        return !manager.fileExists(atPath: directory)
    }

    private static func gone(_ processes: [ProcessIdentity], within seconds: Double) -> Bool {
        let deadline = monotonic() + seconds
        while processes.contains(where: { !$0.isGone }) {
            if monotonic() >= deadline { return false }
            pause(0.02)
        }
        return true
    }
}
