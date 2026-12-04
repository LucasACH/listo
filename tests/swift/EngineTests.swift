import Foundation

@main
struct EngineTests {
    static func throwsProblem(_ output: String) -> Problem? {
        do {
            try SignIn.judge(output)
            return nil
        } catch let error as DictationError {
            return error.problem
        } catch {
            return .failed
        }
    }

    static func main() throws {
        // MARK: Claude Code's screen

        // Claude Code's voice errors, said for someone who only sees Listo. The sign-in ones name
        // the problem, so the app can offer the fix.
        for message in ["voice mode needs a claude.ai account · /login to sign in",
                        "Voice mode couldn't read your Claude.ai sign-in.",
                        "[voice] Failed to connect to voice_stream (no OAuth token?)"] {
            precondition(Voice.explained(message).problem == .needsSignIn, message)
        }
        precondition(Voice.explained("Microphone access is denied. Enable it in System Settings").text.contains("Privacy & Security"))
        precondition(Voice.explained("No audio detected from microphone. Check your input").text.contains("lid is closed"))
        precondition(Voice.explained("Voice connection failed. Check your network").text.contains("internet"))
        precondition(Voice.explained("Voice stream error: WebSocket upgrade rejected with HTTP 403").text.contains("plan"))
        precondition(Voice.explained("Voice stream error: WebSocket upgrade rejected with HTTP 503").text.contains("internet"))
        precondition(Voice.explained("Voice mode is turned off by enterprise managed settings").text.contains("organization"))
        precondition(Voice.explained("Voice mode needs SoX to record").text.contains("microphone"))
        // Anything unknown is passed on as Claude Code worded it.
        precondition(Voice.explained("Something new went wrong") == ("Something new went wrong", .failed))
        // Each of those is also noticed on the screen in the first place.
        for shown in ["Voice mode isn't available.", "voice mode isn't ready yet · try again in a moment",
                      "Voice mode is turned off by enterprise managed settings", "Couldn't start recording",
                      "Voice mode needs SoX to record", "Voice input is failing repeatedly"] {
            precondition(Voice.errors(shown, stale: []).count == 1, shown)
        }

        // First-run screens are recognised; an ordinary prompt is not one.
        for shown in ["Let's get started.\n Choose the text style that looks best with your terminal",
                      "Select login method:", "Security notes:\n Press Enter to continue"] {
            precondition(Voice.asksFirstRunQuestion(shown), shown)
        }
        let line = String(repeating: "─", count: 30)
        precondition(!Voice.asksFirstRunQuestion("\(line)\n❯ \n\(line)\n  ? for shortcuts"))
        // An empty prompt is found by the cursor when the example text is unknown, and only there.
        let unknown = "banner\n\(line)\n❯ Ask me anything\n\(line)"
        precondition(!Voice.promptReady(unknown))
        precondition(Voice.promptEmpty(unknown, cursorX: 2, cursorY: 2))
        precondition(!Voice.promptEmpty(unknown, cursorX: 9, cursorY: 2))
        precondition(!Voice.promptEmpty(unknown, cursorX: 2, cursorY: 1))
        precondition(!Voice.promptEmpty("❯ 1. No, exit\n  2. Yes", cursorX: 2, cursorY: 0))

        let rule = String(repeating: "─", count: 30)
        precondition(Voice.promptReady("\(rule)\n❯ \n\(rule)"))
        precondition(Voice.promptReady("banner\n\(rule)\n❯ Try \"write a test for <filepath>\"\n\(rule)\n  ⏵⏵ auto mode on"))
        precondition(!Voice.promptReady("\(rule)\n❯ some words\n\(rule)"))
        precondition(!Voice.promptReady("Choose the text style that looks best with your terminal"))

        // The meter is the block cursor inside the bordered draft, not any block on screen.
        let level = Voice.level("█ Claude Code\n\(rule)\n❯ some words\n  ▆\n\(rule)\n▃ listening…")
        precondition(abs((level ?? 0) - 5.0 / 7) < 0.0001)
        precondition(Voice.level("█ Claude Code\n\(rule)\n❯ text\n\(rule)") == nil)
        precondition(Voice.level("\(rule)\n❯ ▁\n\(rule)") == 0)

        // The trust question, as Claude Code 2.1.335 draws it with "No" first, and as earlier
        // versions drew it with "Yes" first and numbered.
        let noFirst = " Quick safety check\n\n ❯ No, exit\n   Yes, I trust this folder\n\n Enter to confirm"
        let yesFirst = " Do you trust the files in this folder?\n\n ❯ 1. Yes, I trust this folder\n   2. No, exit"
        precondition(Voice.asksForTrust(noFirst) && !Voice.trustIsSelected(noFirst))
        precondition(Voice.asksForTrust(yesFirst) && Voice.trustIsSelected(yesFirst))
        precondition(!Voice.asksForTrust("\(rule)\n❯ \n\(rule)"))

        // Errors Claude Code prints are picked out by line; ones already on screen are not blamed
        // on the next capture.
        let denied = "  Microphone access is denied. Enable it in System Settings."
        let screen = "banner\n\(denied)\n\(rule)\n❯ \n\(rule)"
        precondition(Voice.errors(screen) == [denied.trimmingCharacters(in: .whitespaces)])
        precondition(Voice.errors(screen, stale: [denied.trimmingCharacters(in: .whitespaces)]).isEmpty)
        precondition(Voice.errors("\(rule)\n❯ \n\(rule)").isEmpty)

        // A dictated line can read like an error. Neither the log nor the user gets the line: a
        // known error is said in Claude Code's wording for it, any other in one fixed sentence.
        for (said, expression, _, _) in Voice.explanations {
            precondition(Voice.matches(expression, said), said)
            precondition(Voice.explanations.first { Voice.matches($0.1, said) }?.said == said, said)
        }
        let dictated = ["I couldn't find my microphone near the quokka", "the voice connection failed on Marta's phone",
                        "no audio detected from the blue Zorgon", "voice mode is disabled for the quokka"]
        for words in dictated {
            let draft = "❯ \(words)"
            // In the prompt box it is the draft and is left alone. Without a box to tell it by,
            // it is read like any other line, and said in place of itself.
            precondition(Voice.errors("\(rule)\n\(draft)\n\(rule)").isEmpty, words)
            precondition(Voice.errors(draft) == [draft], words)
            let said = Voice.said(draft)
            precondition(!said.contains("quokka") && !said.contains("Marta") && !said.contains("Zorgon"), said)
            // A known error is still explained as the line itself would be.
            if Voice.known(draft) != nil { precondition(Voice.explained(said) == Voice.explained(draft), words) }
            precondition(!Voice.explained(said).text.contains(words))
        }
        precondition(Voice.known("❯ the voice connection failed on Marta's phone") == "voice connection failed")
        precondition(Voice.known("❯ I couldn't find my microphone near the quokka") == nil)
        precondition(Voice.explained(Voice.said("❯ I couldn't find my microphone near the quokka")).problem == .failed)

        // Only the inside of the box is skipped. The same wording just above it, just below it
        // or anywhere else on screen is Claude Code's, and is reported.
        let failed = "Voice connection failed. Check your network"
        let spoken = "\(rule)\n❯ tell them the voice connection failed again\n\(rule)"
        precondition(Voice.errors(spoken).isEmpty)
        precondition(Voice.errors("  \(failed)\n\(spoken)") == [failed])
        precondition(Voice.errors("\(spoken)\n  \(failed)") == [failed])
        precondition(Voice.errors("banner\n\(failed)\n\nmore\n\(spoken)\n  ? for shortcuts") == [failed])
        precondition(Voice.errors("\(rule)\n❯ \n\(rule)\n\(failed)", stale: [failed]).isEmpty)
        // A wrapped draft: every line of the box is skipped, the words split across a break and
        // the ones on a continuation line alike.
        let wrapped = "banner\n\(rule)\n❯ tell them the voice\n  connection failed again, and\n"
            + "  no audio detected in the recording ▆\n\(rule)\n  listening…"
        precondition(Voice.errors(wrapped).isEmpty)
        precondition(Voice.errors(wrapped + "\nNo audio detected from microphone") == ["No audio detected from microphone"])
        precondition(Voice.promptBox(wrapped.components(separatedBy: "\n")) == 2..<5)
        // With no box to tell the draft by, the whole screen is read, as before: a missing rule,
        // rules with no prompt mark between them, a rule with words in it, a box of another style.
        for unboxed in ["❯ no audio detected in the recording",
                        "\(rule)\n❯ no audio detected in the recording",
                        "\(rule)\n  no audio detected in the recording\n\(rule)",
                        "\(rule)\n❯ no audio detected in the recording\n──── Voice ────────────",
                        "╭\(rule)╮\n│ > no audio detected in the recording │\n╰\(rule)╯"] {
            precondition(Voice.errors(unboxed).count == 1, unboxed)
        }
        // When the prompt holds nothing dictated, the box is read too.
        precondition(Voice.errors("\(rule)\n❯ No audio detected from microphone\n\(rule)", wholeScreen: true)
                        == ["❯ No audio detected from microphone"])
        // The log does not count a draft that reads like an error as one.
        let calm = Voice.summary(wrapped)
        precondition(calm.contains("prompt box with") && !calm.contains("voice error"), calm)

        // The screen is described, never quoted. A prompt holding a draft shows its size and no words.
        let drafted = "banner\n\(rule)\n❯ buy oat milk for Marta\n  and call the quokka vet\n\(rule)\n  ? for shortcuts"
        let described = Voice.summary(drafted)
        precondition(described.contains("prompt box with 48 chars on 2 lines"), described)
        for word in ["oat", "Marta", "quokka", "milk", "shortcuts", "banner"] {
            precondition(!described.contains(word), word)
        }
        precondition(Voice.summary("\(rule)\n❯ \n\(rule)").contains("empty prompt"))
        precondition(Voice.summary("\(rule)\n❯ ▆\n\(rule)", transcribing: true).contains("transcribing; level meter 5/7"))
        precondition(Voice.summary("Select login method:").contains("no prompt box; first-run question"))
        let broken = Voice.summary("  I couldn't find my microphone near the quokka\n\(rule)\n❯ \n\(rule)")
        precondition(broken.contains("voice error: unrecognised, 45 chars") && !broken.contains("quokka"), broken)
        precondition(Voice.summary("Microphone access is denied.").contains("voice error: microphone access is denied"))

        // MARK: The end of a transcript, by the screen

        let idle = "\(rule)\n❯ \n\(rule)"
        let busy = "\(rule)\n❯ \n\(rule)\nTranscribing…"
        // Seen transcribing, then not: the screen confirmed the end, however long it took.
        var confirmed = Session.Finishing(at: 100)
        precondition(!confirmed.done(busy, stopped: false, at: 100.1))
        precondition(!confirmed.done(busy, stopped: true, at: 109) && !confirmed.assumed)
        precondition(confirmed.done(idle, stopped: true, at: 109.1) && !confirmed.assumed)
        // Gone again inside the wait for a log worded anew: still confirmed, once that is over.
        var quick = Session.Finishing(at: 100)
        precondition(!quick.done(busy, stopped: false, at: 100.2) && !quick.done(idle, stopped: false, at: 100.4))
        precondition(quick.done(idle, stopped: false, at: 100.9) && !quick.assumed)
        // Never seen, in a log that says nothing either: the end is assumed, and said to be.
        var silent = Session.Finishing(at: 100)
        precondition(!silent.done(idle, stopped: false, at: 100.7) && !silent.assumed)
        precondition(silent.done(idle, stopped: false, at: 100.9) && silent.assumed)
        // A log that says the hold stopped buys a slow transcript more time, and no more certainty.
        var slow = Session.Finishing(at: 100)
        precondition(!slow.done(idle, stopped: true, at: 102.9) && !slow.assumed)
        precondition(slow.done(idle, stopped: true, at: 103.1) && slow.assumed)

        // MARK: Claude Code's version and sign-in

        precondition(ClaudeVersion(parsing: "2.1.335 (Claude Code)")?.description == "2.1.335")
        precondition(ClaudeVersion(parsing: "claude 10.0.2-beta\n")! > ClaudeVersion(2, 99, 99))
        precondition(ClaudeVersion(2, 1, 9) < ClaudeVersion(2, 1, 10) && !(ClaudeVersion(2, 1, 10) < ClaudeVersion(2, 1, 10)))
        precondition(ClaudeVersion(parsing: "command not found") == nil)

        precondition(throwsProblem(#"{"loggedIn": true, "authMethod": "claude.ai"}"#) == nil)
        precondition(throwsProblem(#"{"loggedIn": false, "authMethod": "none"}"#) == .needsSignIn)
        // An API key or a cloud provider is signed in, but has no voice mode.
        precondition(throwsProblem(#"{"loggedIn": true, "authMethod": "api_key"}"#) == .needsSignIn)
        precondition(throwsProblem(#"{"loggedIn": true, "authMethod": "third_party"}"#) == .needsSignIn)
        // An answer Listo cannot read stops nothing: voice mode reports a missing sign-in itself.
        precondition(throwsProblem("Logged in as ana@example.com") == nil)
        precondition(throwsProblem("") == nil)
        // The account comes from the same answer: the email, and the plan when there is one.
        precondition(try! SignIn.judge(#"{"loggedIn": true, "authMethod": "claude.ai", "email": "ana@example.com", "subscriptionType": "max"}"#)
                        == .signedIn(ClaudeAccount(email: "ana@example.com", plan: "max")))
        precondition(try! SignIn.judge(#"{"loggedIn": true, "authMethod": "claude.ai", "email": "ana@example.com"}"#)
                        == .signedIn(ClaudeAccount(email: "ana@example.com", plan: nil)))
        precondition(try! SignIn.judge(#"{"loggedIn": true, "authMethod": "claude.ai", "email": "ana@example.com", "subscriptionType": null}"#)
                        == .signedIn(ClaudeAccount(email: "ana@example.com", plan: nil)))
        // A yes that names nobody is still a yes. An answer Listo cannot read is not, and neither
        // is one that never came or a claude that could not be run.
        precondition(try! SignIn.judge(#"{"loggedIn": true, "authMethod": "claude.ai"}"#) == .signedIn(nil))
        precondition(try! SignIn.judge("Logged in as ana@example.com") == .unknown)
        precondition(try! SignIn.judge("") == .unknown)
        precondition(try! SignIn.judge(Subprocess.Result(status: -2, output: "", error: "timed out")) == .unknown)
        precondition(try! SignIn.judge(Subprocess.Result(status: -1, output: "", error: "could not start")) == .unknown)
        precondition(try! SignIn.judge(nil) == .unknown)
        precondition(try! SignIn.judge(Subprocess.Result(status: 0, output: #"{"loggedIn": true, "authMethod": "claude.ai"}"#, error: ""))
                        == .signedIn(nil))
        // The log never keeps an email address, whatever Claude Code printed around it.
        precondition(Log.redacted("Unreadable claude auth status: Logged in as ana.b+x@example.co.uk.")
                        == "Unreadable claude auth status: Logged in as <email>.")
        precondition(Log.redacted("│ ana@example.com's Organization │") == "│ <email>'s Organization │")
        precondition(Log.redacted("Claude Code quit during startup") == "Claude Code quit during startup")
        Log.write("Unreadable claude auth status: Logged in as ana@example.com")
        precondition((try? String(contentsOfFile: Log.path, encoding: .utf8))?.contains("ana@example.com") == false)

        // MARK: The environment Claude Code runs in

        let home = "/Users/ana"
        // An app opened from Finder: a bare PATH and no locale.
        let finder = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home, "SHELL": "/bin/zsh"]
        let bare = EngineEnvironment.merged(finder, shell: [:], home: home)
        let path = bare["PATH"]!.split(separator: ":").map(String.init)
        // Claude Code's installers and Homebrew are found with no help from a shell profile.
        for directory in ["/Users/ana/.local/bin", "/Users/ana/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"] {
            precondition(path.contains(directory), directory)
        }
        precondition(path.suffix(4) == ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
        // tmux and Claude Code draw in UTF-8 whatever the app was given.
        precondition(bare["LC_CTYPE"] == "en_US.UTF-8" && bare["LANG"] == "en_US.UTF-8")
        precondition(EngineEnvironment.merged(["LANG": "es_AR.UTF-8"], shell: [:], home: home)["LC_CTYPE"] == nil)
        precondition(EngineEnvironment.merged(["LC_ALL": "C"], shell: [:], home: home)["LC_ALL"] == nil)

        // The login shell adds its PATH after the usual places, and the few variables that say
        // how to reach the network or where Claude Code's configuration lives. Nothing else: an
        // API key exported in a profile must not turn voice mode off.
        let shell = ["PATH": "/Users/ana/.nvm/versions/node/v22/bin:/usr/bin", "HTTPS_PROXY": "http://proxy:8080",
                     "CLAUDE_CONFIG_DIR": "/Users/ana/.config/claude", "ANTHROPIC_API_KEY": "sk-ant-secret",
                     "CLAUDE_CODE_USE_BEDROCK": "1", "EDITOR": "vim"]
        let merged = EngineEnvironment.merged(finder, shell: shell, home: home)
        precondition(merged["PATH"]!.hasSuffix(":/sbin:/Users/ana/.nvm/versions/node/v22/bin"))
        precondition(merged["HTTPS_PROXY"] == "http://proxy:8080" && merged["CLAUDE_CONFIG_DIR"] == "/Users/ana/.config/claude")
        precondition(merged["ANTHROPIC_API_KEY"] == nil && merged["CLAUDE_CODE_USE_BEDROCK"] == nil && merged["EDITOR"] == nil)
        // What the app itself was given wins over the shell.
        precondition(EngineEnvironment.merged(["HTTPS_PROXY": "http://mine"], shell: shell, home: home)["HTTPS_PROXY"] == "http://mine")

        // Auth that would replace the Claude.ai sign-in is dropped even when the app inherited it.
        let inherited = EngineEnvironment.scrubbed(["ANTHROPIC_API_KEY": "x", "ANTHROPIC_AUTH_TOKEN": "x",
                                                    "CLAUDE_CODE_USE_BEDROCK": "1", "CLAUDE_CODE_USE_VERTEX": "1",
                                                    "ANTHROPIC_BASE_URL": "http://x", "TMUX": "x", "TMUX_PANE": "%1",
                                                    "CLAUDECODE": "1", "HOME": home])
        precondition(inherited == ["HOME": home])

        // Every shell is asked in a way it understands.
        precondition(EngineEnvironment.loginArguments(shell: "/bin/zsh", command: "c") == ["-ilc", "c"])
        precondition(EngineEnvironment.loginArguments(shell: "/opt/homebrew/bin/fish", command: "c") == ["-ilc", "c"])
        precondition(EngineEnvironment.loginArguments(shell: "/bin/tcsh", command: "c") == ["-c", "c"])
        precondition(EngineEnvironment.loginArguments(shell: "/opt/homebrew/bin/nu", command: "c") == ["-l", "-c", "c"])

        // What the profiles print around the environment is skipped, and values keep their
        // newlines and equals signs.
        let printed = "Welcome back!\n__LISTO_ENV__\nPATH=/a:/b\0MULTI=one\ntwo\0EQ=a=b\0\n__LISTO_ENV__\nbye\n"
        precondition(EngineEnvironment.parse(printed) == ["PATH": "/a:/b", "MULTI": "one\ntwo", "EQ": "a=b"])
        precondition(EngineEnvironment.parse("no markers at all").isEmpty)

        // A real login shell on this Mac answers, and a shell that never returns is given up on.
        let real = EngineEnvironment.loginShellEnvironment(base: ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"],
                                                          shell: "/bin/sh")
        precondition(real["PATH"]?.isEmpty == false)

        // Finding an executable: the first on the path, never a directory of that name.
        let work = NSTemporaryDirectory() + "listo-engine-tests-\(getpid())"
        defer { try? FileManager.default.removeItem(atPath: work) }
        try FileManager.default.createDirectory(atPath: work + "/a/claude", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: work + "/b", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: work + "/b/claude", contents: Data(), attributes: [.posixPermissions: 0o755])
        precondition(EngineEnvironment.find("claude", path: "\(work)/missing:\(work)/a:\(work)/b") == work + "/b/claude")
        precondition(EngineEnvironment.find("claude", path: "\(work)/a") == nil)

        print("Engine tests passed.")
    }
}
