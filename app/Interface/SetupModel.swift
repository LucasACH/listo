/// Whether macOS lets the app use something.
enum Permission: Equatable {
    case granted, denied, undecided
}

/// Where Claude Code stands, as far as the engine has found out.
enum ClaudeState: Equatable {
    case checking, ready
    case problem(Problem, String)

    /// Where Claude Code stands once its engine is gone. An engine that said what was wrong left
    /// that problem. One that went without a word, or was stuck and stopped, leaves one of its
    /// own: no check is running any more, and a warm Claude Code went with it.
    var withoutEngine: ClaudeState {
        if case .problem = self { return self }
        return .problem(.failed, "Listo's background session stopped unexpectedly.")
    }
}

struct SetupButton: Equatable {
    enum Command: Equatable {
        case allowMicrophone, openMicrophoneSettings, openAccessibilitySettings, reopen
        case fix(Problem), retry, changeShortcut, openKeyboardSettings
    }

    let title: String
    let command: Command
}

struct SetupStep: Equatable {
    enum State: Equatable {
        case done, todo, checking
    }

    let title: String
    let detail: String
    let state: State
    var buttons = [SetupButton]()
    /// A smaller aside under the detail, for advice that only some people need.
    var note: String? = nil
}

/// What the setup window says: the four things dictation needs, each one done, being checked, or
/// waiting for the user with the button that takes them to it. Plain values, so tests can pin them.
enum SetupModel {
    /// `tapInstalled` is whether the shortcut is really being watched: macOS can report
    /// Accessibility as granted before it lets the app use it. `fnAction` is what macOS itself
    /// does when Fn is pressed (0 is nothing), nil when it is not known. `dictated` is whether a
    /// dictation has ever worked on this Mac. `signInConfirmed` is whether the engine that is
    /// ready said someone is signed in, rather than that it could not find out.
    static func steps(microphone: Permission, accessibility: Bool, tapInstalled: Bool, claude: ClaudeState,
                      signInConfirmed: Bool, shortcut: String, fnAlone: Bool, fnAction: Int?,
                      dictated: Bool) -> [SetupStep] {
        [microphoneStep(microphone), accessibilityStep(accessibility, tapInstalled),
         claudeStep(claude, signInConfirmed),
         dictateStep(shortcut: shortcut, fnAlone: fnAlone, fnAction: fnAction, dictated: dictated,
                     ready: microphone == .granted && accessibility && tapInstalled && claude == .ready)]
    }

    static func title(_ steps: [SetupStep]) -> String {
        steps.dropLast().allSatisfy { $0.state == .done } ? "Listo Is Ready" : "Set Up Listo"
    }

    private static func microphoneStep(_ permission: Permission) -> SetupStep {
        switch permission {
        case .granted:
            SetupStep(title: "Microphone", detail: "Listo can hear you while you hold the shortcut.", state: .done)
        case .undecided:
            SetupStep(title: "Microphone", detail: "Listo listens only while you hold the shortcut.", state: .todo,
                      buttons: [SetupButton(title: "Allow Microphone…", command: .allowMicrophone)])
        case .denied:
            SetupStep(title: "Microphone",
                      detail: "Microphone access is off. Turn on Listo in System Settings › Privacy & Security › Microphone.",
                      state: .todo,
                      buttons: [SetupButton(title: "Open Microphone Settings…", command: .openMicrophoneSettings)])
        }
    }

    private static func accessibilityStep(_ trusted: Bool, _ tapInstalled: Bool) -> SetupStep {
        if trusted && tapInstalled {
            return SetupStep(title: "Accessibility", detail: "Listo can see the shortcut and paste your words.",
                             state: .done)
        }
        if trusted {
            // Granted, yet macOS still refuses the keyboard: it applies some grants only at launch.
            return SetupStep(title: "Accessibility",
                             detail: "macOS has not applied the change yet. Reopen Listo to finish.", state: .todo,
                             buttons: [SetupButton(title: "Reopen Listo", command: .reopen)])
        }
        return SetupStep(title: "Accessibility",
                         detail: "Lets Listo see the shortcut and paste your words. Turn on Listo in "
                            + "System Settings › Privacy & Security › Accessibility.",
                         state: .todo,
                         buttons: [SetupButton(title: "Open Accessibility Settings…", command: .openAccessibilitySettings)])
    }

    /// How many engines in a row may go without saying why before a problem is no longer tried
    /// again by itself. The button still tries.
    static let unexplainedRetries = 3

    private static func claudeStep(_ claude: ClaudeState, _ signInConfirmed: Bool) -> SetupStep {
        switch claude {
        case .checking:
            return SetupStep(title: "Claude Code", detail: "Checking Claude Code…", state: .checking)
        case .ready where !signInConfirmed:
            // Never the tick: no answer, or one Listo cannot read, is not a yes.
            return SetupStep(title: "Claude Code",
                             detail: "Claude Code is running, but Listo could not check that you are signed in. "
                                + "Dictation works if you are.",
                             state: .todo, buttons: [SetupButton(title: "Check Again", command: .retry)])
        case .ready:
            return SetupStep(title: "Claude Code", detail: "Signed in with your Claude.ai account.",
                             state: .done)
        case .problem(let problem, let message):
            let button = problem.fix.map { SetupButton(title: $0, command: .fix(problem)) }
                ?? SetupButton(title: "Try Again", command: .retry)
            // The row keeps its name, so nothing moves and the message is not said twice.
            return SetupStep(title: "Claude Code", detail: message, state: .todo, buttons: [button])
        }
    }

    private static func dictateStep(shortcut: String, fnAlone: Bool, fnAction: Int?, dictated: Bool,
                                    ready: Bool) -> SetupStep {
        let detail = "Hold \(shortcut), speak, and let go. If Listo copies the transcript, press ⌘V to paste it. "
            + "Press the shortcut twice to go hands-free."
        var buttons = [SetupButton(title: "Change Shortcut…", command: .changeShortcut)]
        var note: String?
        // macOS has its own use for Fn (the emoji picker, the input source, or its own dictation
        // on a double press), and it happens as well as Listo's.
        if fnAlone, fnAction != 0 {
            note = "If \(shortcut) also opens the emoji picker, switches the input source or starts Apple's "
                + "dictation, set “Press 🌐 key to” to “Do Nothing” in Keyboard settings. "
                + "No Fn key? Choose another shortcut."
            buttons.append(SetupButton(title: "Keyboard Settings…", command: .openKeyboardSettings))
        }
        return SetupStep(title: dictated ? "Dictate" : "Try It", detail: detail,
                         state: dictated && ready ? .done : .todo, buttons: buttons, note: note)
    }
}
