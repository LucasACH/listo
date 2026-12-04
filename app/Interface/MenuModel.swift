import Foundation

/// Everything the status item and its menu say, as plain values that tests can pin.
enum DictationStatus: Equatable {
    case needsAccessibility, needsMicrophone
    case idle, starting, recording(locked: Bool), transcribing, discarding
    /// Outcomes of the last dictation. They clear themselves after a moment, except a failure,
    /// which stays until the menu has shown it or the next dictation starts.
    case pasted(alsoCopied: Bool), copied, noSpeech, notReady, failed(String)
    /// Claude Code is missing, too old, signed out or waiting for an answer. It stays until that
    /// is fixed, and the menu offers the fix. Pressing the shortcut tries again.
    case setup(Problem, String)

    /// Whether a new dictation can start now.
    var isResting: Bool {
        switch self {
        case .idle, .pasted, .copied, .noSpeech, .notReady, .failed, .setup: true
        case .needsAccessibility, .needsMicrophone, .starting, .recording, .transcribing, .discarding: false
        }
    }

    /// A failure stays on the status item until the menu has shown it. The capsule has already
    /// said everything there is to say about the other outcomes.
    var isProblem: Bool {
        if case .failed = self { return true }
        return false
    }

    /// How long an outcome stays on the status item by itself.
    var lingers: Double? {
        switch self {
        case .pasted, .copied: 2
        case .noSpeech, .notReady: 4
        default: nil
        }
    }
}

struct MenuRow: Equatable {
    enum Command: Equatable {
        case openAccessibilitySettings, openMicrophoneSettings, changeShortcut, toggleSounds, toggleAlsoCopy, toggleHeadsetQuality,
             toggleOpenAtLogin, quit
        /// Opens Terminal with the command that fixes a Claude Code problem.
        case fix(Problem)
        /// Shows the setup window: what Listo needs, and what is still missing.
        case showSetup
        /// A microphone's UID, or nil for Automatic.
        case chooseInput(String?)
    }

    enum Kind: Equatable {
        /// Never clickable. A headline says what is happening now; a detail says what to do about
        /// it, or what the shortcut does. Each is drawn in its own style, unlike a disabled action.
        case headline, detail
        case action(Command, enabled: Bool)
        case toggle(Command, on: Bool)
        case submenu([MenuRow])
        case separator
    }

    var title = ""
    var kind: Kind
    var help: String?

    static let separator = MenuRow(kind: .separator)
}

/// Whether Listo opens at login, as macOS has it rather than as last chosen: the choice can also
/// be changed in System Settings, which must approve it there before it takes effect.
enum LoginItem: Equatable {
    case off, on, needsApproval
}

/// A microphone as the menu lists it.
struct MenuInput: Equatable {
    let uid: String
    let name: String
}

/// The microphone dictation records from when it is not the one asked for, and why. No name
/// means none works: the lid is closed and the Mac's own microphone is all there is.
struct InputInUse: Equatable {
    enum Reason: Equatable {
        /// Another app is recording from the default input, so it stays.
        case busy
        /// The Mac's own microphone records only silence with the lid closed.
        case lidClosed
        /// macOS would not switch to the microphone asked for, so the default input stays.
        case refused
    }

    var name: String?
    let reason: Reason
}

enum MenuModel {
    /// Stands for Listo's own mark where the status item would otherwise name an SF Symbol.
    static let logo = "listo"

    /// The symbol and tooltip of the status item: the logo at rest, an SF Symbol for everything else.
    static func item(_ status: DictationStatus, shortcut: String) -> (symbol: String, tooltip: String) {
        switch status {
        case .needsAccessibility:
            return ("hand.raised", "Listo needs Accessibility access. Click for details.")
        case .needsMicrophone:
            return ("mic.slash", "Listo needs microphone access. Click for details.")
        case .idle:
            return (logo, "Hold \(shortcut) to dictate, or press it twice for hands-free dictation.")
        case .starting:
            return ("mic.fill", "Starting dictation…")
        case .recording(locked: false):
            return ("waveform", "Recording. Release \(shortcut) to finish and paste.")
        case .recording(locked: true):
            return ("waveform.circle.fill", "Recording hands-free. Press \(shortcut) to finish and paste, or Esc to discard.")
        case .transcribing:
            return ("hourglass", "Transcribing…")
        case .discarding:
            // Over in a moment, so the icon does not flicker for it.
            return (logo, "Discarding the recording…")
        case .pasted(alsoCopied: false):
            return ("checkmark", "Transcript pasted.")
        case .pasted(alsoCopied: true):
            return ("checkmark", "Transcript pasted and copied.")
        case .copied:
            return ("doc.on.clipboard", "Transcript copied. Press ⌘V to paste it.")
        case .noSpeech:
            return ("waveform.slash", "No speech was heard, so nothing was pasted.")
        case .notReady:
            return ("mic.badge.xmark", "Stopped before recording started, so nothing was recorded.")
        case .failed(let message):
            return ("exclamationmark.triangle", "Dictation failed: \(message)")
        case .setup(_, let message):
            return ("exclamationmark.triangle", "\(message) Click for details.")
        }
    }

    /// Every state says what is happening in a headline and what to do in a detail: always two
    /// lines, so the commands below them stay where they are while an open menu follows a
    /// dictation. Headlines and commands are in title case; details are plain sentences, so
    /// information never reads like a command that is switched off.
    static func rows(_ status: DictationStatus, shortcut: String, sounds: Bool, alsoCopy: Bool,
                     headsetQuality: Bool = true, inputs: [MenuInput] = [], chosenInput: MenuInput? = nil,
                     inputInUse: InputInUse? = nil, openAtLogin: LoginItem = .off,
                     account: ClaudeAccount? = nil) -> [MenuRow] {
        func headline(_ title: String) -> MenuRow { MenuRow(title: title, kind: .headline) }
        func detail(_ title: String) -> MenuRow { MenuRow(title: title, kind: .detail) }
        var rows: [MenuRow]
        switch status {
        case .needsAccessibility:
            rows = [headline("Accessibility Access Needed"),
                    detail("Turn on Listo to use the shortcut and to paste"),
                    .separator,
                    MenuRow(title: "Open Accessibility Settings…", kind: .action(.openAccessibilitySettings, enabled: true))]
        case .needsMicrophone:
            rows = [headline("Microphone Access Needed"),
                    detail("Turn on Listo to dictate"),
                    .separator,
                    MenuRow(title: "Open Microphone Settings…", kind: .action(.openMicrophoneSettings, enabled: true))]
        case .idle:
            rows = [detail("Hold \(shortcut) to dictate"), detail("Press \(shortcut) twice for hands-free dictation")]
        case .starting:
            rows = [headline("Starting Dictation…"), detail("Speak after the waveform appears")]
        case .recording(locked: false):
            rows = [headline("Recording"), detail("Release \(shortcut) to finish and paste")]
        case .recording(locked: true):
            rows = [headline("Recording Hands-Free"),
                    detail("Press \(shortcut) to finish and paste, or Esc to discard")]
        case .transcribing:
            // Whether it will be pasted or copied is only known when it arrives.
            rows = [headline("Transcribing…"), detail("Your transcript is on its way")]
        case .discarding:
            rows = [headline("Discarding…"), detail("Nothing will be pasted")]
        case .pasted(let alsoCopied):
            rows = [headline(alsoCopied ? "Transcript Pasted and Copied" : "Transcript Pasted"),
                    detail("Hold \(shortcut) to dictate again")]
        case .copied:
            rows = [headline("Transcript Copied"), detail("Press ⌘V to paste it")]
        case .noSpeech:
            rows = [headline("No Speech Was Heard"), detail("Nothing was pasted")]
        case .notReady:
            rows = [headline("Stopped Before Recording Started"),
                    detail("Keep holding \(shortcut) until the waveform appears")]
        case .failed(let message):
            // The helper's own sentence, wrapped so it cannot stretch the menu.
            rows = [headline("Dictation Failed"), detail(wrapped(message, width: 44))]
        case .setup(let problem, let message):
            rows = [headline(problem.headline ?? "Dictation Failed"), detail(wrapped(message, width: 44))]
            if let fix = problem.fix {
                rows += [.separator, MenuRow(title: fix, kind: .action(.fix(problem), enabled: true))]
            }
        }
        rows.append(.separator)
        if status != .needsAccessibility {
            rows.append(MenuRow(title: "Change Shortcut…", kind: .action(.changeShortcut, enabled: canChangeShortcut(status))))
        }
        rows += [
            MenuRow(title: microphone(inputInUse), kind: .submenu(
                microphones(inputs, chosen: chosenInput, inUse: inputInUse, headsetQuality: headsetQuality))),
            .separator,
            MenuRow(title: "Play Sounds", kind: .toggle(.toggleSounds, on: sounds)),
            MenuRow(title: "Copy Transcripts", kind: .toggle(.toggleAlsoCopy, on: alsoCopy),
                    help: "When this is off, pasting puts your previous clipboard back. "
                        + "If there is nowhere to paste, the transcript is copied instead."),
            Self.openAtLogin(openAtLogin),
            .separator,
            MenuRow(title: "Setup…", kind: .action(.showSetup, enabled: true),
                    help: "What Listo needs to work, and whether each part is in place."),
        ]
        // Who dictation runs as, alone above Quit and in every state, so it moves nothing else.
        if let account { rows += [.separator, detail(signedIn(account))] }
        return rows + [MenuRow(title: "Quit Listo", kind: .action(.quit, enabled: true))]
    }

    /// The account line, with the plan named as Claude names it: "Signed in as ana@example.com · Max".
    static func signedIn(_ account: ClaudeAccount) -> String {
        guard let plan = account.plan else { return "Signed in as \(account.email)" }
        return "Signed in as \(account.email) · \(plan.prefix(1).uppercased() + plan.dropFirst())"
    }

    /// Waiting for approval, the choice stays checked, as an unplugged microphone does, and the
    /// row says why it has no effect yet.
    static func openAtLogin(_ state: LoginItem) -> MenuRow {
        state == .needsApproval
            ? MenuRow(title: "Open at Login (Needs Approval)", kind: .toggle(.toggleOpenAtLogin, on: true),
                      help: "Allow Listo in System Settings › General › Login Items to open it at login.")
            : MenuRow(title: "Open at Login", kind: .toggle(.toggleOpenAtLogin, on: state == .on),
                      help: "Open Listo when you log in, so the shortcut works from the start.")
    }

    /// Why a dictation does not start with the lid closed and no other microphone. Recording
    /// silence would only end in "No Speech Was Heard".
    static let lidClosedFailure = "The built-in microphone does not work with the lid closed. Connect a microphone or open the lid."
    /// Why a dictation does not start when macOS would not switch away from the built-in
    /// microphone with the lid closed. Another microphone is connected; it just could not be used.
    static let refusedFailure = "macOS would not switch microphones, and the built-in one does not work with the lid closed. "
        + "Choose another microphone or open the lid."

    /// The Microphone row names the input dictation really uses when it is not the one checked
    /// in the submenu, so the difference shows without opening it.
    static func microphone(_ inUse: InputInUse?) -> String {
        guard let inUse else { return "Microphone" }
        return inUse.name.map { "Microphone (Using \($0))" } ?? "Microphone (Lid Closed)"
    }

    /// The line atop the Microphone submenu that says which input is used instead, and why.
    static func inUse(_ inUse: InputInUse) -> String {
        guard let name = inUse.name else {
            return inUse.reason == .refused
                ? "macOS would not switch microphones, and the built-in one does not work with the lid closed"
                : "The built-in microphone does not work with the lid closed"
        }
        switch inUse.reason {
        case .busy: return "Using \(name) because another app is recording from it"
        case .lidClosed: return "Using \(name) because the lid is closed"
        case .refused: return "Using \(name) because macOS would not switch microphones"
        }
    }

    /// The Microphone submenu: Automatic, every input by name, then the headphones switch that
    /// Automatic follows. A chosen microphone that is unplugged stays listed and checked, so the
    /// choice is visibly kept for when it comes back. The checkmark is always the choice; when
    /// dictation uses another input, a line above says which and why.
    static func microphones(_ inputs: [MenuInput], chosen: MenuInput?, inUse: InputInUse? = nil,
                            headsetQuality: Bool) -> [MenuRow] {
        var rows = inUse.map { [MenuRow(title: wrapped(Self.inUse($0), width: 44), kind: .detail), .separator] } ?? []
        rows += [MenuRow(title: "Automatic", kind: .toggle(.chooseInput(nil), on: chosen == nil),
                         help: "Dictate from the input selected in System Settings."),
                 .separator]
        rows += inputs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map {
            MenuRow(title: $0.name, kind: .toggle(.chooseInput($0.uid), on: $0.uid == chosen?.uid))
        }
        if let chosen, !inputs.contains(where: { $0.uid == chosen.uid }) {
            rows.append(MenuRow(title: "\(chosen.name) (Not Connected)", kind: .toggle(.chooseInput(chosen.uid), on: true),
                                help: "Dictation uses Automatic until this microphone is connected again."))
        }
        return rows + [
            .separator,
            MenuRow(title: "Keep Headphones in High Quality", kind: .toggle(.toggleHeadsetQuality, on: headsetQuality),
                    help: "With Automatic, record from a wired or built-in microphone instead of Bluetooth "
                        + "headphones, which would otherwise drop to call-quality sound. Skipped during a call, "
                        + "and the built-in microphone is skipped while the lid is closed."),
        ]
    }

    /// Breaks a sentence into lines of at most `width` characters, at spaces.
    static func wrapped(_ text: String, width: Int) -> String {
        var lines = [String]()
        for word in text.split(separator: " ") {
            if let last = lines.last, last.count + 1 + word.count <= width {
                lines[lines.count - 1] = last + " " + word
            } else {
                lines.append(String(word))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The shortcut can change whenever no dictation is in progress, microphone access or not.
    static func canChangeShortcut(_ status: DictationStatus) -> Bool {
        status.isResting || status == .needsMicrophone
    }

    /// Where the Change Shortcut dialog is: waiting, following the keys, turning them down, or
    /// holding a choice that Done will keep and Cancel will drop.
    enum ShortcutStep: Equatable {
        case waiting
        case holding(String)
        /// A key that cannot be a shortcut alone.
        case refused(String)
        /// A key that is not a modifier was pressed.
        case wrongKey
        /// The keys were not all down together.
        case staggered
        case picked(String)
    }

    /// The dialog's title and instructions never change, so nothing in it moves; the line under
    /// them follows the keys. `caution` marks an echo that says the last attempt was not taken.
    static let shortcutTitle = "Hold the New Shortcut"
    static let shortcutDetail = "Hold the modifier keys you want (Fn, Control, Option, Shift or Command), "
        + "then release them. Left and right keys count separately. Press Esc to cancel."

    static func shortcutEcho(_ step: ShortcutStep, current: String) -> (text: String, caution: Bool) {
        switch step {
        case .waiting:
            return ("Waiting for keys… Current shortcut: \(current)", false)
        case .holding(let held):
            return ("\(held) — release to choose", false)
        case .refused(let key):
            return ("\(key) alone would start dictation while you type. Hold it with another key.", true)
        case .wrongKey:
            return ("Use modifier keys only. Current shortcut: \(current)", true)
        case .staggered:
            return ("Hold the keys together, then release them. Current shortcut: \(current)", true)
        case .picked(let picked):
            return (picked == current ? "\(picked) is already the shortcut. Hold other keys to change it."
                        : "New shortcut: \(picked). Click Done to keep it, or hold other keys.", false)
        }
    }
}
