import AppKit

/// The app's side of an engine's life and death, with a real engine behind it: this test run
/// again with --engine, as the app runs itself, the tmux that ships with Listo, and the stand-in
/// for Claude Code. scripts/test.sh says where those are.
@main
struct HelperTests {
    static let environment = ProcessInfo.processInfo.environment
    static let root = environment["LISTO_TMP"]!

    /// One engine's session: its folder, and the three processes that must not outlive it.
    struct Session {
        let directory: String
        let engine: pid_t
        var server: pid_t = 0
        var claude: pid_t = 0

        var left: [String] {
            var left = [String]()
            if kill(engine, 0) == 0 { left.append("the engine") }
            if kill(server, 0) == 0 { left.append("its tmux server") }
            if kill(claude, 0) == 0 { left.append("its Claude Code") }
            if FileManager.default.fileExists(atPath: directory) { left.append("its folder") }
            return left
        }
    }

    final class Heard {
        var events = [HelperEvent]()
        var exited = false
        var ready: Bool { events.contains { if case .ready = $0 { true } else { false } } }
    }

    static var sessions = [Session]()

    /// Stops what a failed test would otherwise leave running.
    static func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
        if condition { return }
        print("Helper test failed: \(message())")
        for session in sessions {
            for process in [session.engine, session.server, session.claude] where process > 1 {
                kill(process, SIGKILL)
            }
            try? FileManager.default.removeItem(atPath: session.directory)
        }
        exit(1)
    }

    /// Serves the main queue, where a helper reports, until `condition` holds.
    static func wait(for what: String, _ seconds: Double = 30, until condition: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            expect(Date() < deadline, "no \(what) after \(seconds) s")
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
            usleep(2000)
        }
    }

    static func launch() -> (Helper, Heard) {
        let heard = Heard()
        let helper = try! Helper(onEvent: { heard.events.append($0) }, onExit: { heard.exited = true })
        return (helper, heard)
    }

    static func folders() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { $0.hasPrefix("listo-") }
            .map { "\(root)/\($0)" }.filter { FileManager.default.fileExists(atPath: $0 + "/pid") }
    }

    /// The session of the engine that is warm now: the one folder not seen before.
    static func newSession() -> Session {
        let known = Set(sessions.map(\.directory))
        let new = folders().filter { !known.contains($0) }
        expect(new.count == 1, "expected one new session, found \(new)")
        let engine = pid_t(try! String(contentsOfFile: new[0] + "/pid", encoding: .utf8))!
        var session = Session(directory: new[0], engine: engine)
        let asked = Subprocess.run([environment["LISTO_TMUX"]!, "-S", new[0] + "/socket", "display-message", "-p",
                                    "#{pid} #{pane_pid}"], environment: environment, timeout: 5)
        let processes = asked.output.split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
        expect(processes.count == 2, "tmux did not name its processes: \(asked.output)\(asked.error)")
        (session.server, session.claude) = (processes[0], processes[1])
        sessions.append(session)
        expect(session.left.count == 4, "the session is not all there: \(session.left)")
        return session
    }

    static func main() {
        if CommandLine.arguments.dropFirst().first == "--engine" { Engine.run() }
        signal(SIGPIPE, SIG_IGN)
        // The engine's own time to stop is not at stake here: these engines are frozen or killed.
        Helper.stopLimit = 1.5

        // A helper that hangs is abandoned and replaced at once, as a dictation that got no
        // answer does. The replacement must not start while anything of the old session is
        // there, and the app finishes what the helper it had to kill could not.
        let (first, heardFirst) = launch()
        wait(for: "first ready") { heardFirst.ready }
        expect(heardFirst.events.last == .ready(nil, signInConfirmed: true), "\(heardFirst.events)")
        let old = newSession()
        kill(old.engine, SIGSTOP)
        let abandoned = Date()
        first.abandon()
        let (second, heardSecond) = launch()
        expect(second.send("start") == .sent, "a request to a helper that waits its turn is kept")
        // Its folder is the first that is seen of a new engine, its first event the second.
        wait(for: "the replacement to start") {
            !heardSecond.events.isEmpty || folders().contains { $0 != old.directory }
        }
        expect(old.left.isEmpty, "the replacement started with \(old.left) of the old session still there")
        expect(Date().timeIntervalSince(abandoned) >= Helper.stopLimit, "the frozen helper went before its time was up")
        wait(for: "the replacement's first word") { !heardSecond.events.isEmpty }
        expect(heardSecond.events.first == .starting, "\(heardSecond.events)")
        expect(!heardFirst.exited, "an abandoned helper reported its exit")
        // The request that waited with it is served.
        wait(for: "a recording") { heardSecond.events.contains(.recording) }
        expect(second.send("cancel") == .sent, "cancel")
        wait(for: "the cancel") { heardSecond.events.contains(.cancelled) }

        // A helper that is killed says nothing and clears nothing. Its exit is reported only
        // once the app has removed what it left.
        let killed = newSession()
        kill(killed.engine, SIGKILL)
        wait(for: "the killed helper's exit") {
            if heardSecond.exited {
                expect(killed.left.isEmpty, "the exit was reported with \(killed.left) still there")
            }
            return heardSecond.exited
        }

        // Quitting the app with a helper that hangs: the app does not go before the session has.
        let (_, heardThird) = launch()
        wait(for: "third ready") { heardThird.ready }
        let last = newSession()
        kill(last.engine, SIGSTOP)
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        expect(last.left.isEmpty, "the app would quit with \(last.left) still there")
        expect(folders().isEmpty, "left behind: \(folders())")

        print("Helper tests passed.")
    }
}
