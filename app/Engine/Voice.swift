import Foundation

/// Claude Code's voice state, read from its debug log and its screen.
enum Voice {
    static func pattern(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // Every pattern is a constant of this program.
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static let voiceError = pattern(
        "microphone access is denied|couldn.t.*microphone|no audio detected|"
            + "voice (?:connection failed|stream error|mode needs|"
            + "mode couldn.t|mode is disabled|mode is turned off|mode isn.t (?:available|ready)|input is failing)|"
            + "couldn.t (?:start recording|record)|audio recording isn.t available|no audio recording tool|"
            + "dictation stopped:",
        [.caseInsensitive])
    /// Claude Code renders an optional dimmed example in the empty input.
    private static let emptyPrompt = pattern("─{10,} *\\n *[❯>][^\\S\\n]*(?:Try \"[^\\n]*\")?[ ]*\\n─{10,}")
    private static let rule = pattern("^─{10,}$")

    static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        // Called on every look at the screen during a capture, from an engine with no run loop
        // to drain the match it autoreleases.
        autoreleasepool { expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
    }

    static func promptReady(_ screen: String) -> Bool {
        matches(emptyPrompt, screen)
    }

    private static let trustPrompt = pattern("Yes, I trust this (?:folder|workspace)", [.caseInsensitive])
    private static let trustSelected = pattern("[❯>›] *(?:\\d+\\. *)?Yes, I trust this", [.caseInsensitive])

    /// Whether Claude Code is asking if the workspace can be trusted.
    static func asksForTrust(_ screen: String) -> Bool {
        matches(trustPrompt, screen)
    }

    /// Whether the cursor is already on "Yes". Claude Code has put either answer first over time.
    static func trustIsSelected(_ screen: String) -> Bool {
        matches(trustSelected, screen)
    }

    /// Which of `lines` are inside Claude Code's prompt box: those between the last two rules,
    /// when the first of them opens with the prompt mark. The draft, wrapped onto as many lines as
    /// it needs, is drawn there and nowhere else. Nil when no such box can be told apart, as when
    /// a rule carries words or the box is drawn in another style.
    static func promptBox(_ lines: [String]) -> Range<Int>? {
        let rules = lines.indices.filter { matches(rule, lines[$0].trimmingCharacters(in: .whitespaces)) }
        guard rules.count > 1 else { return nil }
        let box = (rules[rules.count - 2] + 1)..<rules[rules.count - 1]
        guard let first = box.first.map({ lines[$0].drop(while: { $0 == " " }) }),
              first.hasPrefix("❯") || first.hasPrefix(">") else { return nil }
        return box
    }

    /// Claude's audio-driven block cursor in the bordered draft, from 0 to 1.
    static func level(_ screen: String) -> Double? {
        let lines = screen.components(separatedBy: "\n")
        guard let box = promptBox(lines) else { return nil }
        let low = UInt32(0x2581), high = UInt32(0x2588)
        guard let block = lines[box].joined(separator: "\n").unicodeScalars.last(where: { (low...high).contains($0.value) }) else {
            return nil
        }
        return Double(block.value - low) / 7
    }

    /// Whether the cursor rests at the start of an empty prompt. Claude Code fills an empty
    /// prompt with dimmed example text that changes between versions; the cursor does not move
    /// for it. `x` and `y` are the cursor's column and row on `screen`.
    static func promptEmpty(_ screen: String, cursorX x: Int, cursorY y: Int) -> Bool {
        let lines = screen.components(separatedBy: "\n")
        func isRule(_ index: Int) -> Bool {
            lines.indices.contains(index) && matches(rule, lines[index].trimmingCharacters(in: .whitespaces))
        }
        guard lines.indices.contains(y), x == 2, isRule(y - 1), isRule(y + 1) else { return false }
        return lines[y].hasPrefix("❯ ") || lines[y].hasPrefix("> ") || lines[y] == "❯" || lines[y] == ">"
    }

    private static let firstRun = pattern(
        "Choose the text style that looks best|Select login method|Security notes:|"
            + "Use Claude Code.s terminal setup|Press Enter to continue|Paste code here|"
            + "Help improve|includes a Claude Code trial|Browser didn.t open",
        [.caseInsensitive])

    /// Whether Claude Code is showing one of its first-run screens, which only the user can answer.
    static func asksFirstRunQuestion(_ screen: String) -> Bool {
        matches(firstRun, screen)
    }

    /// Each explanation is led by a phrase in Claude Code's own wording that its pattern matches,
    /// and no earlier pattern does. It stands for any line the pattern finds: see `said`.
    static let explanations: [(said: String, NSRegularExpression, String, Problem)] = [
        ("microphone access is denied", pattern("microphone access is denied", [.caseInsensitive]),
         "macOS is not letting Listo use the microphone. Turn on Listo in System Settings › Privacy & Security › "
            + "Microphone, then quit Listo and open it again.", .failed),
        ("no audio detected", pattern("no audio detected", [.caseInsensitive]),
         "The microphone recorded only silence. Choose another one in Listo's Microphone menu. "
            + "A MacBook's own microphone is silent while the lid is closed.", .failed),
        ("voice mode needs a claude.ai account", pattern("needs a claude\\.ai (?:account|login)|couldn.t read your claude\\.ai sign-in|no OAuth token|"
                    + "login (?:expired|reached its time limit)", [.caseInsensitive]),
         "Claude Code is no longer signed in with a Claude.ai account. Sign in again.", .needsSignIn),
        ("voice mode is disabled by your organization", pattern("disabled by your organization|turned off by enterprise", [.caseInsensitive]),
         "Your organization has turned off voice mode in Claude Code, so Listo cannot dictate with this account.",
         .failed),
        ("upgrade rejected with HTTP 403", pattern("upgrade rejected with HTTP 40[13]", [.caseInsensitive]),
         "Claude's voice service turned this account down. Voice mode needs a Claude.ai plan that includes Claude Code.",
         .failed),
        ("voice connection failed", pattern("voice connection failed|upgrade rejected|connection (?:error|closed)|lost the connection",
                 [.caseInsensitive]),
         "Listo could not reach Claude's voice service. Check your internet connection and try again.", .failed),
        ("voice mode isn't available", pattern("voice mode isn.t (?:available|ready)", [.caseInsensitive]),
         "Voice mode is not available in Claude Code right now. Try again in a moment; if it stays this way, "
            + "your Claude plan or organization may not include it.", .failed),
        ("no audio recording tool", pattern("SoX|no audio (?:recording )?tool|couldn.t (?:start recording|record)|audio recording isn.t available",
                 [.caseInsensitive]),
         "Claude Code could not open the microphone. Check that a microphone is connected, then try again.", .failed),
        ("voice input is failing repeatedly", pattern("input is failing repeatedly", [.caseInsensitive]),
         "Claude Code paused voice input after repeated failures. Check your microphone and try again in a moment.",
         .failed),
    ]

    /// Claude Code words its voice errors for someone sitting at its prompt ("run /voice again",
    /// "your terminal app"). This says the same thing to someone who only sees Listo, and names
    /// the problem when the fix is one Listo can offer.
    static func explained(_ message: String) -> (text: String, problem: Problem) {
        for (_, expression, text, problem) in explanations where matches(expression, message) {
            return (text, problem)
        }
        return (message, .failed)
    }

    /// The voice errors on screen that were not already there (`stale`), as whole lines.
    ///
    /// The prompt box holds the user's own dictation, which can read like an error ("tell them the
    /// voice connection failed"), so its lines are skipped: taking one for an error would throw the
    /// dictation away. Only the box goes unread: the voice errors Listo knows of are drawn outside
    /// it, and the lines just above and below it are still read, as is Claude Code's debug log,
    /// which reports a failed recording whatever the screen shows. A screen whose box cannot be
    /// told apart is read whole, as is every screen when `wholeScreen` says the prompt holds
    /// nothing dictated.
    ///
    /// A line read can still be dictated words, on a screen drawn in a way Listo does not know, so
    /// these are for comparing in memory. Neither the log nor the user gets one: `said` stands in.
    static func errors(_ screen: String, stale: Set<String> = [], wholeScreen: Bool = false) -> [String] {
        // The screen almost never shows an error, so one scan of it skips the per-line pass.
        guard matches(voiceError, screen) else { return [] }
        let lines = screen.components(separatedBy: "\n")
        let box = wholeScreen ? nil : promptBox(lines)
        return lines.indices.filter { box?.contains($0) != true }
            .map { lines[$0].trimmingCharacters(in: .whitespaces) }
            .filter { matches(voiceError, $0) && !stale.contains($0) }
    }

    /// The known error, in Claude Code's wording, that an error `line` on screen is an instance of.
    static func known(_ line: String) -> String? {
        explanations.first { matches($0.1, line) }?.said
    }

    /// What to log and to show for an error `line` on screen, in place of the line. A known error
    /// is said in wording that `explained` turns into its explanation. Any other is said the same
    /// way each time, since the line may be dictated words and not Claude Code's at all.
    static func said(_ line: String) -> String {
        known(line) ?? "Claude Code showed a voice error that Listo does not recognise. Open Claude Code in "
            + "Terminal and try /voice there. If it keeps happening, update Claude Code and Listo."
    }

    /// What `screen` shows, as facts that cannot carry a word of it. The prompt on that screen
    /// holds what was just dictated, so the log gets which known parts of Claude Code's interface
    /// are there and how big they are, never their text. `transcribing` is for the caller, which
    /// owns that wording.
    static func summary(_ screen: String, transcribing: Bool = false) -> String {
        let lines = screen.components(separatedBy: "\n")
        var facts = ["\(lines.count) lines, widest \(lines.map(\.count).max() ?? 0)"]
        if promptReady(screen) {
            facts.append("empty prompt")
        } else if let box = promptBox(lines).map({ lines[$0] }) {
            var typed = box.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if typed.hasPrefix("❯") || typed.hasPrefix(">") { typed.removeFirst() }
            typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            facts.append("prompt box with " + (typed.isEmpty ? "nothing in it" : "\(typed.count) chars")
                            + " on \(box.count) lines")
        } else {
            facts.append("no prompt box")
        }
        if asksForTrust(screen) { facts.append("trust question") }
        if asksFirstRunQuestion(screen) { facts.append("first-run question") }
        if transcribing { facts.append("transcribing") }
        if let meter = level(screen) { facts.append("level meter \(Int((meter * 7).rounded()))/7") }
        for error in errors(screen) {
            facts.append("voice error: \(known(error) ?? "unrecognised"), \(error.count) chars")
        }
        return facts.joined(separator: "; ")
    }
}

/// Claude Code's debug log is the earliest and most precise signal of its voice state.
/// Audio is captured and buffered from "startRecording" on, before the stream connects.
final class VoiceLog {
    private static let started = "[voice] startRecording: buffering audio"
    private static let stopped = Voice.pattern("\\[voice\\] (?:finishRecording|cancelRecording):")
    private static let finished = Voice.pattern("\\[voice\\] Final transcript assembled \\((\\d+) chars\\)")
    private static let failed = Voice.pattern(
        "\\[voice\\] (?:Recording failed \\S* |Recording not available: |voice_stream error: |"
            + "(Failed to connect to voice_stream))(.*)")

    private let file: FileHandle
    private var partial = Data()
    private(set) var failure: String?
    /// Characters transcribed across every hold of this capture.
    private(set) var heard = 0
    private(set) var hasStarted = false
    private(set) var hasStopped = false
    private(set) var finishedCount: Int?
    /// How many lines Claude Code has written, so that a log that stays empty can be told from
    /// one in words Listo does not know.
    private(set) var linesRead = 0

    init(path: String) throws {
        guard let file = FileHandle(forReadingAtPath: path) else { throw SessionLost() }
        self.file = file
        file.seekToEndOfFile()
    }

    func nextHold() {
        hasStarted = false
        hasStopped = false
        finishedCount = nil
    }

    /// Called every 20 to 50 ms during a capture. Each read autoreleases its data, empty or not,
    /// and the engine has no run loop to drain it.
    func read() {
        autoreleasepool { readLines() }
    }

    private func readLines() {
        partial.append(file.availableDataNow())
        while let newline = partial.firstIndex(of: UInt8(ascii: "\n")) {
            let line = String(decoding: partial[partial.startIndex..<newline], as: UTF8.self)
            partial.removeSubrange(partial.startIndex...newline)
            linesRead += 1
            let whole = NSRange(line.startIndex..., in: line)
            if line.contains(Self.started) {
                hasStarted = true
            } else if Self.stopped.firstMatch(in: line, range: whole) != nil {
                hasStopped = true
            } else if let match = Self.finished.firstMatch(in: line, range: whole),
                      let range = Range(match.range(at: 1), in: line), let count = Int(line[range]) {
                finishedCount = count
                heard += count
            } else if let match = Self.failed.firstMatch(in: line, range: whole) {
                let named = Range(match.range(at: 1), in: line).map { String(line[$0]) }
                let rest = Range(match.range(at: 2), in: line).map { String(line[$0]) } ?? ""
                let detail = (named ?? rest).trimmingCharacters(in: .whitespaces)
                // Claude Code's own account of what failed. Capped, so that nothing long ends up here.
                failure = "Claude Code could not record: \(detail.prefix(120))"
            }
        }
    }

    func close() {
        try? file.close()
    }
}

private extension FileHandle {
    /// Whatever has been appended to a regular file since the last read, without waiting.
    func availableDataNow() -> Data {
        (try? readToEnd()) ?? Data()
    }
}
