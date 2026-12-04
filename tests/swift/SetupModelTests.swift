@main
struct SetupModelTests {
    static func steps(microphone: Permission = .granted, accessibility: Bool = true, tapInstalled: Bool = true,
                      claude: ClaudeState = .ready, signInConfirmed: Bool = true, shortcut: String = "Fn",
                      fnAlone: Bool = true, fnAction: Int? = 0, dictated: Bool = false) -> [SetupStep] {
        SetupModel.steps(microphone: microphone, accessibility: accessibility, tapInstalled: tapInstalled,
                         claude: claude, signInConfirmed: signInConfirmed, shortcut: shortcut, fnAlone: fnAlone,
                         fnAction: fnAction, dictated: dictated)
    }

    static func commands(_ step: SetupStep) -> [SetupButton.Command] { step.buttons.map(\.command) }

    static func main() {
        // Always the same four steps in the same order, so nothing moves as they are ticked off.
        precondition(steps().map(\.title) == ["Microphone", "Accessibility", "Claude Code", "Try It"])

        // Everything in place: three ticks and an invitation, and the window says so.
        let ready = steps()
        precondition(ready.prefix(3).allSatisfy { $0.state == .done && $0.buttons.isEmpty })
        precondition(SetupModel.title(ready) == "Listo Is Ready")
        precondition(ready[3].state == .todo && ready[3].detail.hasPrefix("Hold Fn,"))
        precondition(ready[3].detail.contains("If Listo copies the transcript, press ⌘V to paste it."))
        precondition(commands(ready[3]) == [.changeShortcut])
        // Once a dictation has worked, the last step is ticked too.
        precondition(steps(dictated: true)[3].state == .done && steps(dictated: true)[3].title == "Dictate")

        // The microphone: asked for when macOS has not decided, sent to Settings when it said no.
        precondition(commands(steps(microphone: .undecided)[0]) == [.allowMicrophone])
        precondition(commands(steps(microphone: .denied)[0]) == [.openMicrophoneSettings])
        precondition(steps(microphone: .denied)[0].detail.contains("System Settings › Privacy & Security › Microphone"))
        precondition(steps(accessibility: false, tapInstalled: false)[1].detail
            .contains("System Settings › Privacy & Security › Accessibility"))
        precondition(SetupModel.title(steps(microphone: .denied)) == "Set Up Listo")

        // Accessibility: Settings when it is off; a reopen when macOS says yes but the keyboard
        // still cannot be watched.
        precondition(commands(steps(accessibility: false, tapInstalled: false)[1]) == [.openAccessibilitySettings])
        precondition(commands(steps(accessibility: true, tapInstalled: false)[1]) == [.reopen])
        precondition(steps(accessibility: true, tapInstalled: false)[1].state == .todo)

        // Claude Code: a spinner while it is checked, then the engine's sentence and the fix under
        // the same row name, so the headline and the sentence do not repeat each other.
        precondition(steps(claude: .checking)[2].state == .checking && steps(claude: .checking)[2].buttons.isEmpty)
        for problem in Problem.allCases where problem != .failed {
            let step = steps(claude: .problem(problem, "What is wrong."))[2]
            precondition(step.title == "Claude Code" && step.detail == "What is wrong." && step.state == .todo)
            precondition(step.buttons == [SetupButton(title: problem.fix!, command: .fix(problem))])
        }
        // A failure with no known fix can at least be tried again.
        let failed = steps(claude: .problem(.failed, "Listo could not write to its temporary folder."))[2]
        precondition(failed.title == "Claude Code" && commands(failed) == [.retry])
        // An engine that goes without a word, while Claude Code is checked or once it is warm, must
        // not leave the spinner turning with nothing behind it: a problem, and a way to try again.
        for state in [ClaudeState.checking, .ready] {
            guard case .problem(.failed, let message) = state.withoutEngine else { preconditionFailure() }
            let step = steps(claude: state.withoutEngine)[2]
            precondition(step.state == .todo && step.detail == message && commands(step) == [.retry])
        }
        // What an engine did say before it went stays, with its own fix.
        let said = ClaudeState.problem(.needsSignIn, "Sign in.")
        precondition(said.withoutEngine == said)
        precondition(SetupModel.unexplainedRetries > 0 && SetupModel.unexplainedRetries < 10)

        // A sign-in check that timed out or could not be read is not a yes: no tick, no "Signed
        // in", and a way to check again.
        let unknown = steps(signInConfirmed: false)
        precondition(unknown[2].title == "Claude Code" && unknown[2].state == .todo)
        precondition(!unknown[2].detail.contains("Signed in") && unknown[2].detail.contains("could not check"))
        precondition(unknown[2].buttons == [SetupButton(title: "Check Again", command: .retry)])
        precondition(SetupModel.title(unknown) == "Set Up Listo")
        precondition(steps(signInConfirmed: true)[2].detail == "Signed in with your Claude.ai account.")
        // It says nothing while Claude Code is still checked or has a problem of its own.
        precondition(steps(claude: .checking, signInConfirmed: false)[2].state == .checking)
        precondition(commands(steps(claude: .problem(.needsSignIn, "Sign in."), signInConfirmed: false)[2])
                        == [.fix(.needsSignIn)])

        // The last step is not ticked while something before it is missing, even after a dictation.
        precondition(steps(claude: .checking, dictated: true)[3].state == .todo)

        // Fn has a job of its own in macOS unless the user turned it off. The hint and the way to
        // Keyboard settings show only while that can be the case, and only for Fn alone.
        precondition(steps(fnAction: 0)[3].note == nil)
        for action in [nil, 1, 2, 3] as [Int?] {
            let step = steps(fnAction: action)[3]
            precondition(step.note?.contains("set “Press 🌐 key to” to “Do Nothing”") == true)
            precondition(!step.detail.contains("emoji"))
            precondition(commands(step) == [.changeShortcut, .openKeyboardSettings])
        }
        // The aside stays after a dictation has worked, while Fn may still be taken.
        precondition(steps(fnAction: 2, dictated: true)[3].note != nil)
        let other = steps(shortcut: "Right Option", fnAlone: false, fnAction: 2)[3]
        precondition(other.note == nil && other.detail.hasPrefix("Hold Right Option,"))
        precondition(commands(other) == [.changeShortcut])

        print("Setup model tests passed.")
    }
}
