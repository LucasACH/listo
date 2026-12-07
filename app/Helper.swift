import AppKit

/// What the engine reports, one JSON object per line on its standard output.
enum HelperEvent: Equatable {
    /// Claude Code is being started, the first time or again after it stopped.
    case starting
    /// Claude Code is warm and ready for dictation, signed in to this account when the sign-in
    /// check named one. `signInConfirmed` is false when that check gave no answer, or none the
    /// engine could read.
    case ready(ClaudeAccount?, signInConfirmed: Bool)
    /// The microphone is live.
    case recording
    /// The microphone's level, from 0 to 1.
    case level(Double)
    /// The helper ended the recording itself, at its time limit.
    case finishing
    /// The transcript, empty when no speech was heard, and what to tell the user when the engine
    /// could not confirm that it is all of it.
    case done(String, warning: String?)
    case cancelled
    /// What went wrong, and what kind of problem it is, so the app can offer the fix.
    case error(String, Problem)

    init?(line: Data) {
        guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return nil }
        switch event["state"] as? String {
        case "starting": self = .starting
        case "ready":
            self = .ready(ClaudeAccount(email: event["email"], plan: event["plan"]),
                          signInConfirmed: event["signIn"] == nil)
        case "recording": self = .recording
        case "level":
            guard let level = event["level"] as? Double else { return nil }
            self = .level(level)
        case "finishing": self = .finishing
        case "done":
            guard let text = event["text"] as? String else { return nil }
            self = .done(text, warning: event["warning"] as? String)
        case "cancelled": self = .cancelled
        case "error":
            self = .error(event["text"] as? String ?? "Dictation failed.",
                          (event["problem"] as? String).flatMap(Problem.init(rawValue:)) ?? .failed)
        default: return nil
        }
    }
}

/// The engine that keeps Claude Code warm: this app's own executable, run a second time. Requests
/// go in on its standard input, events come back on its standard output. Every callback arrives
/// on the main queue.
///
/// Who clears up: the engine does, for as long as it lives, and when asked to stop it has
/// `Engine.stopLimit` to do it. A helper still running `stopLimit` after it was asked is stopped
/// by force. Either way, once the process is gone, what it may have left (its tmux server, the
/// Claude Code in it, its folder and socket) is the app's to clean up before reporting the exit.
/// The next engine retries any unfinished cleanup before it launches Claude Code or tmux.
final class Helper {
    enum LaunchError: LocalizedError {
        case failed

        var errorDescription: String? {
            "Listo could not start its background session. Quit Listo and open it again."
        }
    }

    /// How long a helper that was asked to stop has before it is stopped by force. More than the
    /// engine allows itself, so one that is still clearing up is never killed in the middle.
    static var stopLimit = Engine.stopLimit + 2

    /// The helpers that were started and have yet to exit and attempt cleanup.
    private static var present = [Helper]()
    /// The helpers that start once those are gone.
    private static var waiting = [() -> Void]()
    /// The same, for the wait at quitting, which blocks the main queue.
    private static let departures = DispatchGroup()
    private static let quitting: Void = {
        _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                   queue: nil) { _ in settle() }
    }()

    private let process = Process()
    private let input: FileHandle
    /// An abandoned helper no longer has a say: nothing it reports reaches the app.
    private var abandoned = false
    private var started = false
    private var stopping = false

    /// Starts the helper, once the ones before it are gone. `onExit` follows the last event, once
    /// its output has closed and cleanup has been attempted.
    init(onEvent: @escaping (HelperEvent) -> Void, onExit: @escaping () -> Void) throws {
        let output = Pipe()
        let commands = Pipe()
        process.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--engine"]
        process.standardOutput = output
        process.standardInput = commands
        process.standardError = FileHandle.nullDevice
        input = commands.fileHandleForWriting
        // A helper that stops reading must never hold up the app: with its pipe full, a write is
        // refused at once instead of waiting for room.
        let descriptor = input.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        _ = Self.quitting
        if Self.present.isEmpty {
            try start(output, onEvent: onEvent, onExit: onExit)
            return
        }
        // Requests sent meanwhile wait in the pipe.
        Self.waiting.append { [self] in
            if stopping {
                if !abandoned { onExit() }
                return
            }
            do {
                try start(output, onEvent: onEvent, onExit: onExit)
            } catch {
                guard !abandoned else { return }
                onEvent(.error(error.localizedDescription, .failed))
                onExit()
            }
        }
    }

    private func start(_ output: Pipe, onEvent: @escaping (HelperEvent) -> Void,
                       onExit: @escaping () -> Void) throws {
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            Log.write("Could not start the engine: \(error)")
            throw LaunchError.failed
        }
        started = true
        Self.present.append(self)
        Self.departures.enter()
        read(output.fileHandleForReading, exited, onEvent: onEvent, onExit: onExit)
    }

    enum Delivery {
        case sent
        /// Its pipe is full: the helper has stopped reading, and is stuck.
        case notReading
        /// The helper has quit; its exit is reported as usual.
        case gone
    }

    /// Never waits. A request is a few bytes, far below PIPE_BUF, so the pipe takes all of it or
    /// none of it.
    func send(_ request: String) -> Delivery {
        let line = Array((request + "\n").utf8)
        var written = -1
        repeat {
            written = line.withUnsafeBytes { write(input.fileDescriptor, $0.baseAddress, $0.count) }
        } while written < 0 && errno == EINTR
        if written == line.count { return .sent }
        return written < 0 && errno == EAGAIN ? .notReading : .gone
    }

    /// Stops the helper, which takes its Claude Code session along. Its exit is still reported.
    func terminate() {
        guard !stopping else { return }
        stopping = true
        // One that has not started yet never will, and says so when its turn comes.
        guard started else { return }
        process.terminate()
        // One that is too stuck to stop when asked is stopped anyway.
        let process = process
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.stopLimit) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// Stops the helper and ignores anything it says from now on, its exit included.
    func abandon() {
        abandoned = true
        terminate()
    }

    /// Stops every helper and waits for it and its cleanup attempt. A later launch retries
    /// any unfinished cleanup.
    private static func settle() {
        present.forEach { $0.terminate() }
        _ = departures.wait(timeout: .now() + stopLimit + 15)
    }

    private func read(_ output: FileHandle, _ exited: DispatchSemaphore, onEvent: @escaping (HelperEvent) -> Void,
                      onExit: @escaping () -> Void) {
        let engine = process.processIdentifier
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var pending = Data()
            // This block lasts as long as the engine, so the pool GCD drains after each block is
            // never drained. Each read gets its own: `availableData` hands back a 16 KB buffer
            // and the JSON reader a dictionary, autoreleased, for every event.
            while autoreleasepool(invoking: { () -> Bool in
                let data = output.availableData
                guard !data.isEmpty else { return false }
                pending.append(data)
                while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                    let event = HelperEvent(line: Data(pending[..<newline]))
                    pending.removeSubrange(...newline)
                    guard let event else { continue }
                    DispatchQueue.main.async { [self] in if !abandoned { onEvent(event) } }
                }
                return true
            }) {}
            // Its output closed, so it is going. One that lingers all the same is stopped.
            if exited.wait(timeout: .now() + Self.stopLimit) == .timedOut {
                kill(engine, SIGKILL)
                exited.wait()
            }
            // It is gone, however it went, and whatever it left is the app's to remove.
            if !Temporary.sweep(only: engine) {
                Log.write("Background session cleanup is incomplete; the next engine will retry it before starting Claude Code")
            }
            Self.departures.leave()
            DispatchQueue.main.async { [self] in
                Self.present.removeAll { $0 === self }
                if !abandoned { onExit() }
                while Self.present.isEmpty, !Self.waiting.isEmpty { Self.waiting.removeFirst()() }
            }
        }
    }
}
