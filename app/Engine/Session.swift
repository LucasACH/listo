import Foundation

/// A private Claude Code session, ready to turn one held key into one unsent draft.
final class Session {
    // Claude Code's hold-to-talk starts after 5 Spaces arrive less than 120 ms apart. One burst
    // counts in full, so the session starts listening on the first keystroke we send.
    private static let holdBurst = String(repeating: " ", count: 5)
    // Claude Code finishes a hold 200 ms after the last Space. Repeat well inside that window.
    private static let keyRepeat = 0.05
    // Keep the mic live through the end of the last word. Claude Code's own 200 ms after the last
    // Space does most of that, so this only tops it up.
    private static let releaseGrace = 0.05
    private static let levelInterval = 0.08
    // Claude Code ends a long hold on its own (about a minute on 2.1.334). The engine starts a new
    // hold into the same draft, so a capture lasts as long as the key is held, up to this safety
    // net for a locked recording that was forgotten.
    private static let maxCapture = 30.0 * 60

    // A cold start on a slow disk, with Claude Code checking for its own update, takes a while.
    static let startupTimeout = 30.0
    private static let listenTimeout = 10.0
    private static let finalizeTimeout = 12.0
    private static let handoffTimeout = 4.0
    // If a Claude Code update renames its log events, fall back to the screen after this long.
    private static let screenFallback = 0.8
    // Unless the log says Claude stopped to transcribe and the screen never showed it: then a
    // slow transcript gets this long before the screen is believed.
    private static let unseenFallback = 3.0
    private static let screenInterval = 0.1
    // Claude shows a voice error a moment after the log reports it.
    private static let errorGrace = 0.3
    // A first-run question that stays this long is waiting for a person, not still drawing.
    private static let questionPatience = 1.5
    // Any other screen that is neither empty nor a prompt, and has not changed for this long.
    private static let stillPatience = 10.0

    static let settings = #"{"voice":{"enabled":true,"mode":"hold","autoSubmit":false}}"#
    private static let transcribing = ["Transcribing…", "Transcribing..."]
    // Emptying the file hands an empty prompt back to Claude Code, so the next capture needs no
    // cleanup keys. Ctrl-C would arm Claude's "press again to exit".
    private static let editorScript = """
        #!/bin/sh
        /bin/cp "$1" "$LISTO_DRAFT.tmp" && : > "$1" && exec /bin/mv "$LISTO_DRAFT.tmp" "$LISTO_DRAFT"

        """

    private let claude: String
    private let workspace: String
    private let directory: String
    private let tmux: [String]
    private let draft: String
    private let debug: String
    private let environment: [String: String]
    private var terminal: TmuxClient?
    /// The Claude Code version, which the log names beside what its screen showed.
    var claudeVersion: ClaudeVersion?
    // A capture ended while Claude was still transcribing, so the rest may yet land in the prompt.
    private var owesTranscript = false
    // Claude was taken to have finished a hold with no sign of it that Listo knows, in its log or
    // on its screen. If it had not, the rest may yet land in the prompt as well.
    private var unconfirmed = false
    /// Whether the transcript of the last capture may lack words that Claude had yet to add.
    var mayBeIncomplete: Bool { owesTranscript || unconfirmed }
    /// Said with such a transcript. The words collected are delivered all the same: see `Engine`.
    static let incomplete = "The transcript may be incomplete: Claude Code did not show that it had finished "
        + "transcribing. Check the text and dictate again what is missing. If this keeps happening, update "
        + "Claude Code and Listo."

    init(claude: String, tmux: String, directory: String, workspace: String,
         environment: [String: String]) throws {
        self.claude = claude
        self.workspace = workspace
        self.directory = directory
        // -u: an app opened from Finder has no locale, and without UTF-8 tmux draws Claude Code's
        // rules and block cursor as underscores.
        self.tmux = [tmux, "-u", "-S", directory + "/socket", "-f", "/dev/null"]
        draft = directory + "/draft"
        debug = directory + "/voice.log"
        let editor = directory + "/copy-draft"
        guard FileManager.default.createFile(atPath: debug, contents: Data()),
              FileManager.default.createFile(atPath: editor, contents: Data(Self.editorScript.utf8),
                                             attributes: [.posixPermissions: 0o700]) else {
            throw DictationError("Listo could not write to its temporary folder.")
        }
        var environment = environment
        environment["VISUAL"] = editor
        environment["EDITOR"] = editor
        environment["LISTO_DRAFT"] = draft
        environment["CLAUDE_CODE_NO_FLICKER"] = "1"
        // A "how is Claude doing?" question would sit on top of the prompt.
        environment["CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY"] = "1"
        self.environment = environment
    }

    private func keys(_ keys: String...) throws {
        try client().run(["send-keys"] + keys)
    }

    private func hold() throws {
        try keys("-l", Self.holdBurst)
    }

    func screen() throws -> String {
        try client().run("capture-pane", "-p", "-J")
    }

    /// What `screen` shows, for the log. The prompt on it holds what was just dictated, so this is
    /// facts about the screen (see `Voice.summary`) and Claude Code's version, never its text.
    private func describe(_ screen: String) -> String {
        let transcribing = Self.transcribing.contains(where: screen.contains)
        return "Claude Code \(claudeVersion.map(String.init(describing:)) ?? "of unknown version"); "
            + Voice.summary(screen, transcribing: transcribing)
    }

    private func seconds(since start: Double) -> String {
        String(format: "%.1f", monotonic() - start)
    }

    /// A voice error found on screen, said for the log and the user in place of its line, which
    /// can be the dictated draft. What the log keeps of the line is its length.
    private func said(_ line: String) -> String {
        Log.write("Voice error on screen: \(Voice.known(line) ?? "unrecognised"), \(line.count) chars")
        return Voice.said(line)
    }

    private func client() throws -> TmuxClient {
        guard let terminal else { throw SessionLost() }
        return terminal
    }

    /// Whether `screen` shows an empty prompt. The cursor is asked when the text alone does not
    /// say so, which covers example text this version of Listo has not seen.
    private func atPrompt(_ screen: String) throws -> Bool {
        if Voice.promptReady(screen) { return true }
        guard screen.contains("❯") || screen.contains(">") else { return false }
        let cursor = try client().run("display-message", "-p", "#{cursor_x} #{cursor_y}")
            .split(separator: " ").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard cursor.count == 2 else { return false }
        return Voice.promptEmpty(screen, cursorX: cursor[0], cursorY: cursor[1])
    }

    private func waitForPrompt(_ timeout: Double) throws -> Bool {
        let deadline = monotonic() + timeout
        while monotonic() < deadline {
            if try autoreleasepool(invoking: { try atPrompt(try screen()) }) { return true }
            pause(0.02)
        }
        return false
    }

    /// Starts tmux and records both process identities before waiting for Claude Code.
    func launch() throws {
        // tmux-256color, this tmux's own default, has no terminfo entry before macOS 14.
        let launch = [
            "start-server", ";", "set-option", "-g", "default-terminal", "screen-256color", ";",
            "new-session", "-d", "-P", "-F", "#{pid} #{pane_pid}", "-x", "120", "-y", "32", "-c", workspace,
            claude, "--safe-mode", "--strict-mcp-config", "--tools", "",
            "--prompt-suggestions", "off", "--settings", Self.settings, "--debug-file", debug,
        ]
        let result = Subprocess.run(tmux + launch, environment: environment, timeout: 10)
        guard result.status == 0 else {
            Log.write("tmux new-session failed (\(result.status)): \(result.error)")
            throw DictationError("Listo could not start its background session. Quit Listo and open it again.")
        }
        guard Temporary.rememberProcesses(result.output, in: directory) else {
            throw DictationError("Listo could not record how to stop its background session.")
        }
    }

    /// Waits for Claude Code's empty prompt. The sign-in check runs while Claude Code boots.
    func start(signedIn: (() throws -> Void)?) throws {
        do {
            terminal = try TmuxClient(tmux: tmux, environment: environment)
        } catch {
            // The pane closed at once: Claude Code quit before it drew anything.
            throw DictationError(
                "Claude Code quit as soon as it started. Check that claude runs in Terminal.", .needsAttention)
        }
        try signedIn?()
        let began = monotonic()
        let deadline = began + Self.startupTimeout
        var trusted = false
        var last = ""
        var changed = monotonic()
        var asked: Double?
        var ready = false
        do {
            // A pool per pass: see `listen`.
            while monotonic() < deadline, try autoreleasepool(invoking: { () throws -> Bool in
                let now = try screen()
                if now != last { changed = monotonic() }
                last = now
                if try atPrompt(last) {
                    ready = true
                    return false
                }
                // Claude Code's first-run screens (theme, sign-in, notes) need a person. Say so
                // now instead of after the full wait.
                if Voice.asksFirstRunQuestion(last) {
                    if let asked, monotonic() - asked > Self.questionPatience { return false }
                    asked = asked ?? monotonic()
                } else {
                    asked = nil
                }
                if trusted || !Voice.asksForTrust(last),
                   !last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   monotonic() - changed > Self.stillPatience {
                    return false
                }
                if !trusted, Voice.asksForTrust(last) {
                    // The private workspace is Listo's own empty folder.
                    pause(0.5)
                    try keys(Voice.trustIsSelected(try screen()) ? "Enter" : "Down", "Enter")
                    trusted = true
                }
                pause(0.05)
                return true
            }) {}
            if ready { return }
        } catch is SessionLost {
            // The one place the log keeps a screen's text, and the only one that can: this session
            // is new and nothing has been dictated into it, so the screen is Claude Code's own.
            Log.write("Claude Code quit \(seconds(since: began)) s into startup. \(describe(last)). "
                        + "Last screen:\n\(last)")
            throw DictationError(
                "Claude Code quit as soon as it started. Check that claude runs in Terminal.", .needsAttention)
        }
        // Likewise: before the first capture, so there is no draft on this screen.
        Log.write("Claude Code showed no empty prompt after \(seconds(since: began)) s, with its screen "
                    + "unchanged for \(seconds(since: changed)) s. \(describe(last)). Last screen:\n\(last)")
        guard asked != nil else {
            throw DictationError(
                "Claude Code did not show its prompt. Open it once to see what it shows. If it looks normal "
                    + "there, update Claude Code and Listo.",
                .needsAttention)
        }
        throw DictationError(
            "Claude Code is asking a question that only you can answer. Open it once, answer what it asks, "
                + "and Listo will carry on.",
            .needsAttention)
    }

    func close() -> Bool {
        terminal?.close()
        terminal = nil
        return clean()
    }

    /// Signal handlers use only these immutable session properties during shutdown.
    func clean() -> Bool {
        Temporary.remove(directory, using: tmux, environment: environment)
    }

    /// Waits briefly for a voice error that was not on screen before this capture. `wholeScreen`
    /// reads the prompt box too (see `Voice.errors`).
    private func freshError(_ stale: Set<String>, wholeScreen: Bool = false) throws -> String? {
        let deadline = monotonic() + Self.errorGrace
        while true {
            if let error = Voice.errors(try screen(), stale: stale, wholeScreen: wholeScreen).first {
                return said(error)
            }
            if monotonic() >= deadline { return nil }
            pause(0.03)
        }
    }

    private func check(_ log: VoiceLog, _ stale: Set<String>, _ screen: String) throws {
        if let failure = log.failure {
            throw CaptureError(try freshError(stale) ?? failure)
        }
        if let error = Voice.errors(screen, stale: stale).first {
            throw CaptureError(said(error))
        }
    }

    /// One capture: hold, listen, collect the draft. Returns the transcript, empty for silence.
    func record(_ commands: Commands) throws -> String {
        try? FileManager.default.removeItem(atPath: draft)
        // Claude keeps an error on screen for 10 s. Do not blame this capture for it, wherever it
        // is drawn: the prompt is empty now, so its box holds nothing dictated.
        let stale = Set(Voice.errors(try screen(), wholeScreen: true))
        let log = try VoiceLog(path: debug)
        defer { log.close() }
        try listen(commands, log, stale)
        Channel.emit("finishing")
        return try transcript(commands, log, stale)
    }

    private func listen(_ commands: Commands, _ log: VoiceLog, _ stale: Set<String>) throws {
        try hold()
        var started = monotonic()
        var stopAt = started + Self.maxCapture
        var recording = false
        var released = false
        var nextLevel = 0.0
        // A pool per pass: a capture can poll for 30 minutes, and the engine has no run loop to
        // drain what each look at the screen autoreleases.
        while try autoreleasepool(invoking: { () throws -> Bool in
            let request = try commands.receive(timeout: Self.keyRepeat)
            if request == "cancel" { throw CaptureCancelled() }
            let now = monotonic()
            if request == "stop" {
                released = true
                stopAt = min(stopAt, now + Self.releaseGrace)
            }
            if now >= stopAt { return false }
            log.read()
            if log.hasStopped || log.finishedCount != nil {
                // The key is already up: Claude ending the hold now is the end of the capture.
                if released { return false }
                // Claude ended the hold on its own while the key is still down. Its text stays in
                // the draft, so hold again and the next words are appended to it.
                if try !resume(commands, log, stale) { return false }
                started = monotonic()
                return true
            }
            try keys("Space")
            if !recording {
                if log.hasStarted {
                    recording = true
                    Channel.emit("recording")
                } else if now >= started + Self.listenTimeout {
                    // Facts only: by now the prompt can hold words from an earlier hold of this capture.
                    Log.write("Claude Code did not start listening after \(seconds(since: started)) s. "
                                + "\(describe((try? screen()) ?? "")). Its debug log gave \(log.linesRead) lines, "
                                + "started \(log.hasStarted), stopped \(log.hasStopped), "
                                + "finished \(log.finishedCount.map(String.init) ?? "no")")
                    throw CaptureError(
                        "Claude Code did not start listening. Voice mode may not be available for your Claude "
                            + "account, or Claude Code may need an update.")
                }
            }
            let screen = try screen()
            try check(log, stale, screen)
            if !recording, now >= started + Self.screenFallback, Voice.level(screen) != nil {
                // The log did not say so in words this version knows, but the level meter is up.
                recording = true
                Channel.emit("recording")
            }
            if recording, now >= nextLevel {
                if let level = Voice.level(screen) { Channel.emit("level", ["level": level]) }
                nextLevel = now + Self.levelInterval
            }
            return true
        }) {}
    }

    /// Starts a new hold once Claude has added the last one to the draft. Returns false if the
    /// user let go meanwhile. Words spoken during this gap are lost.
    private func resume(_ commands: Commands, _ log: VoiceLog, _ stale: Set<String>) throws -> Bool {
        var finishing = Finishing()
        var resumes = true
        // A pool per pass: see `listen`.
        while log.finishedCount == nil, try autoreleasepool(invoking: { () throws -> Bool in
            let request = try commands.receive(timeout: 0.02)
            if request == "cancel" { throw CaptureCancelled() }
            if request == "stop" {
                resumes = false
                return false
            }
            log.read()
            let screen = try screen()
            try check(log, stale, screen)
            if finishing.done(screen, stopped: log.hasStopped) { return false }
            if log.finishedCount == nil, monotonic() >= finishing.since + Self.finalizeTimeout {
                // A new hold now could land in the middle of it. End the capture with the draft so far.
                Log.write("Claude Code was still finalizing between holds; kept the draft so far. \(describe(screen))")
                owesTranscript = true
                resumes = false
                return false
            }
            return true
        }) {}
        if !resumes { return false }
        try doubt(finishing, log)
        log.nextHold()
        try hold()
        return true
    }

    /// Whether Claude has added the hold that ended to the draft, by the screen, for a log that
    /// does not say so in words this version knows.
    struct Finishing {
        let since: Double
        private var seen = false
        /// Whether `done` said yes on the strength of time alone: the screen never showed Claude
        /// transcribing, so it did not show it stopping either, and it may still be at it.
        private(set) var assumed = false

        init(at now: Double = monotonic()) { since = now }

        mutating func done(_ screen: String, stopped: Bool, at now: Double = monotonic()) -> Bool {
            if Session.transcribing.contains(where: screen.contains) {
                seen = true
                return false
            }
            // A log that says the hold stopped means Claude is transcribing, however long that
            // takes, so the indicator going away is what says it is done. One never seen either
            // came and went between looks or is worded anew too, so a slow transcript gets longer.
            guard now >= since + (stopped && !seen ? Session.unseenFallback : Session.screenFallback) else {
                return false
            }
            assumed = !seen
            return true
        }
    }

    /// Notes a hold whose end was only assumed, unless the log said it after all. This session is
    /// then not used again (see `reset`), and the app is told (see `mayBeIncomplete`).
    private func doubt(_ finishing: Finishing, _ log: VoiceLog) throws {
        guard finishing.assumed, log.finishedCount == nil, !unconfirmed else { return }
        unconfirmed = true
        // Facts only: the prompt holds what was dictated.
        Log.write("Claude Code gave no sign of finishing its transcript, in its log or on its screen, after "
                    + "\(seconds(since: finishing.since)) s; took it as finished. \(describe(try screen())). "
                    + "Its debug log gave \(log.linesRead) lines, stopped \(log.hasStopped)")
    }

    private func transcript(_ commands: Commands, _ log: VoiceLog, _ stale: Set<String>) throws -> String {
        // Claude finishes 200 ms after the last Space, then waits for the final transcript.
        var finishing = Finishing()
        var nextScreen = finishing.since
        // A pool per pass: see `listen`.
        while log.finishedCount == nil, !owesTranscript, try autoreleasepool(invoking: { () throws -> Bool in
            try commands.wait(0.02)
            log.read()
            let now = monotonic()
            if now >= nextScreen {
                let screen = try screen()
                try check(log, stale, screen)
                if finishing.done(screen, stopped: log.hasStopped) { return false }
                nextScreen = now + Self.screenInterval
            }
            if log.finishedCount == nil, now >= finishing.since + Self.finalizeTimeout {
                // Still transcribing. The words already in the prompt beat none, and replacing
                // this session keeps the rest, if it comes, out of the next draft.
                Log.write("Claude Code was still finalizing; collected the draft so far. "
                            + "\(describe((try? screen()) ?? ""))")
                owesTranscript = true
            }
            return true
        }) {}
        try doubt(finishing, log)
        if log.finishedCount != nil, log.heard == 0 {
            // Silence is not an error, but a dead microphone is: Claude says so a moment later.
            // Nothing was transcribed, so nothing dictated is in the box and none is lost by
            // reading it too, in case an error is ever drawn there.
            if let error = try freshError(stale, wholeScreen: true) { throw CaptureError(error) }
            return ""
        }
        // Otherwise there are words in the prompt, or the log no longer says: the prompt is
        // collected either way, and an empty one comes back empty.

        try keys("C-g")
        let deadline = monotonic() + Self.handoffTimeout
        while !FileManager.default.fileExists(atPath: draft) {
            if monotonic() >= deadline {
                throw CaptureError("Claude Code did not hand off its draft to the editor.")
            }
            try commands.wait(0.01)
        }
        let result = (try? String(contentsOfFile: draft, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(atPath: draft)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Leaves an empty, idle prompt. False means the session must be replaced.
    func reset(cancelled: Bool) -> Bool {
        // Words that land late would open the next draft.
        if mayBeIncomplete { return false }
        do {
            if cancelled {
                // Escape discards a recording in progress. A key that follows too soon
                // merges with it into an Alt chord, so give it time to land alone.
                try keys("Escape")
                pause(0.1)
            }
            if try waitForPrompt(0.5) { return true }
            try keys("C-u")
            return try waitForPrompt(0.5)
        } catch {
            return false
        }
    }
}
