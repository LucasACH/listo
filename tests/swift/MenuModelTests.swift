@main
struct MenuModelTests {
    static func rows(_ status: DictationStatus, sounds: Bool = true, alsoCopy: Bool = false,
                     openAtLogin: LoginItem = .off) -> [MenuRow] {
        MenuModel.rows(status, shortcut: "Fn", sounds: sounds, alsoCopy: alsoCopy, openAtLogin: openAtLogin)
    }

    static func titles(_ status: DictationStatus) -> [String] {
        rows(status).filter { $0.kind != .separator }.map(\.title)
    }

    /// The row for `command`, in the menu or in one of its submenus.
    static func row(_ status: DictationStatus, _ command: MenuRow.Command) -> MenuRow? {
        func find(_ rows: [MenuRow]) -> MenuRow? {
            for row in rows {
                switch row.kind {
                case .action(command, _), .toggle(command, _): return row
                case .submenu(let children): if let found = find(children) { return found }
                default: break
                }
            }
            return nil
        }
        return find(rows(status))
    }

    static func microphoneTitles(_ inputs: [MenuInput], chosen: MenuInput?) -> [String] {
        MenuModel.microphones(inputs, chosen: chosen, headsetQuality: true)
            .filter { $0.kind != .separator }.map(\.title)
    }

    static func main() {
        let everything: [DictationStatus] = [
            .needsAccessibility, .needsMicrophone, .idle, .starting, .recording(locked: false),
            .recording(locked: true), .transcribing, .discarding, .pasted(alsoCopied: false), .pasted(alsoCopied: true),
            .copied, .noSpeech, .notReady, .failed("Claude Code stopped unexpectedly."),
        ]

        // Ready and idle: two lines of how-to, then actions, toggles and Quit, in that order.
        precondition(titles(.idle) == [
            "Hold Fn to dictate", "Press Fn twice for hands-free dictation", "Change Shortcut…",
            "Microphone", "Play Sounds", "Copy Transcripts", "Open at Login", "Setup…", "Quit Listo",
        ])
        precondition(rows(.idle).prefix(2).allSatisfy { $0.kind == .detail })

        // Before Accessibility is granted there is one thing to do, and no shortcut to change yet.
        precondition(titles(.needsAccessibility).prefix(3) == [
            "Accessibility Access Needed", "Turn on Listo to use the shortcut and to paste",
            "Open Accessibility Settings…",
        ])
        precondition(titles(.needsMicrophone).prefix(3) == [
            "Microphone Access Needed", "Turn on Listo to dictate", "Open Microphone Settings…",
        ])
        // The instruction and the command that acts on it are set apart.
        precondition(rows(.needsAccessibility)[2].kind == .separator && rows(.needsMicrophone)[2].kind == .separator)
        precondition(row(.needsAccessibility, .openAccessibilitySettings)?.kind == .action(.openAccessibilitySettings, enabled: true))
        precondition(row(.needsAccessibility, .changeShortcut) == nil)
        precondition(row(.needsMicrophone, .openMicrophoneSettings) != nil)

        // A Claude Code problem names itself, says what is wrong in the engine's words, and
        // offers the one command that fixes it. It is not a failed dictation: it stays.
        let signedOut = DictationStatus.setup(.needsSignIn, "Sign in to Claude Code with your Claude.ai account.")
        precondition(titles(signedOut).prefix(3) == [
            "Sign In to Claude Code", "Sign in to Claude Code with your Claude.ai\naccount.", "Sign In…",
        ])
        precondition(row(signedOut, .fix(.needsSignIn))?.kind == .action(.fix(.needsSignIn), enabled: true))
        precondition(titles(.setup(.needsClaude, "x")).prefix(3) == ["Claude Code Is Not Installed", "x", "Install Claude Code…"])
        precondition(titles(.setup(.needsUpdate, "x"))[2] == "Update Claude Code…")
        precondition(titles(.setup(.needsAttention, "x"))[2] == "Open Claude Code…")
        precondition(!signedOut.isProblem && signedOut.isResting && signedOut.lingers == nil)
        precondition(MenuModel.item(signedOut, shortcut: "Fn").tooltip
                        == "Sign in to Claude Code with your Claude.ai account. Click for details.")
        // The shortcut can still be changed, and the setup window is always one click away.
        precondition(row(signedOut, .changeShortcut)?.kind == .action(.changeShortcut, enabled: true))
        for status in everything + [signedOut] {
            precondition(row(status, .showSetup)?.kind == .action(.showSetup, enabled: true))
        }
        // Every problem that has a name has a fix, and only those.
        for problem in Problem.allCases {
            precondition((problem.headline == nil) == (problem == .failed) && (problem.fix == nil) == (problem == .failed))
        }

        // The first line always says what is happening now, and names the key that ends it.
        precondition(titles(.starting).first == "Starting Dictation…")
        precondition(titles(.recording(locked: false)).prefix(2) == ["Recording", "Release Fn to finish and paste"])
        precondition(titles(.recording(locked: true)).prefix(2) == [
            "Recording Hands-Free", "Press Fn to finish and paste, or Esc to discard",
        ])
        // While transcribing nothing is promised that may not happen: it may be pasted or copied.
        precondition(titles(.transcribing).prefix(2) == ["Transcribing…", "Your transcript is on its way"])
        precondition(titles(.failed("The helper quit.")).prefix(2) == ["Dictation Failed", "The helper quit."])
        precondition(titles(.noSpeech).prefix(2) == ["No Speech Was Heard", "Nothing was pasted"])
        precondition(titles(.notReady).prefix(2) == ["Stopped Before Recording Started", "Keep holding Fn until the waveform appears"])
        precondition(titles(.pasted(alsoCopied: false)).prefix(2) == ["Transcript Pasted", "Hold Fn to dictate again"])
        precondition(titles(.copied).prefix(2) == ["Transcript Copied", "Press ⌘V to paste it"])
        precondition(titles(.discarding).first == "Discarding…")

        // What is happening is a headline; what to do about it is a detail. Neither looks like
        // a command, and every busy or finished state opens with a headline.
        for status in everything where status != .idle {
            precondition(rows(status).first?.kind == .headline)
        }
        precondition(rows(.failed("The helper quit."))[1].kind == .detail)

        // An open menu follows the dictation without moving a command from under the pointer:
        // every state a dictation passes through has the same rows of the same kinds in the same
        // places, with only the two lines of information differing in style.
        func shape(_ status: DictationStatus) -> [String] {
            rows(status).map {
                switch $0.kind {
                case .headline, .detail: return "information"
                case .separator: return "separator"
                case .submenu: return "submenu \($0.title)"
                case .action(let command, _), .toggle(let command, _): return "\(command)"
                }
            }
        }
        for status in everything where status != .needsAccessibility && status != .needsMicrophone {
            precondition(shape(status) == shape(.idle))
        }

        // A long failure is wrapped rather than stretching the menu; a short one is left alone.
        precondition(MenuModel.wrapped("The helper quit.", width: 44) == "The helper quit.")
        let long = "Sign in with your Claude.ai account using claude auth login in Terminal."
        precondition(titles(.failed(long))[1] == "Sign in with your Claude.ai account using\nclaude auth login in Terminal.")
        precondition(MenuModel.item(.failed("The helper quit."), shortcut: "Fn").tooltip
                        == "Dictation failed: The helper quit.")

        // The how-to lines never show while they would be wrong.
        for busy in [DictationStatus.starting, .recording(locked: false), .recording(locked: true), .transcribing, .discarding] {
            precondition(!titles(busy).contains("Hold Fn to dictate"))
        }

        for status in everything {
            // Change Shortcut is enabled exactly when choosing it would do something: whenever
            // no dictation is under way, including while a cancelled one is still being discarded.
            if let change = row(status, .changeShortcut) {
                let busy = [DictationStatus.starting, .recording(locked: false), .recording(locked: true),
                            .transcribing, .discarding].contains(status)
                precondition(change.kind == .action(.changeShortcut, enabled: !busy))
            }
            // Toggles show their current value and Quit is always last.
            precondition(row(status, .toggleSounds)?.kind == .toggle(.toggleSounds, on: true))
            precondition(row(status, .toggleAlsoCopy)?.kind == .toggle(.toggleAlsoCopy, on: false))
            precondition(row(status, .toggleHeadsetQuality)?.kind == .toggle(.toggleHeadsetQuality, on: true))
            precondition(row(status, .toggleOpenAtLogin)?.kind == .toggle(.toggleOpenAtLogin, on: false))
            precondition(rows(status).last?.kind == .action(.quit, enabled: true))
            // No two separators touch, and none starts the menu.
            let kinds = rows(status).map(\.kind)
            precondition(kinds.first != .separator)
            precondition(!zip(kinds, kinds.dropFirst()).contains { $0 == .separator && $1 == .separator })
            // Every state has its own tooltip, and every tooltip is a sentence.
            precondition(MenuModel.item(status, shortcut: "Fn").tooltip.last.map { ".…".contains($0) } == true)
        }
        precondition(!DictationStatus.transcribing.isResting && DictationStatus.noSpeech.isResting)
        precondition(!DictationStatus.discarding.isResting && !DictationStatus.needsMicrophone.isResting)
        // Only a failure waits to be read. What the capsule already reported clears by itself,
        // and so does success; nothing in progress has a timer.
        precondition(everything.filter(\.isProblem) == [.failed("Claude Code stopped unexpectedly.")])
        precondition(DictationStatus.pasted(alsoCopied: false).lingers == 2 && DictationStatus.copied.lingers == 2)
        precondition(DictationStatus.noSpeech.lingers == 4 && DictationStatus.notReady.lingers == 4)
        precondition(everything.filter { $0.lingers == nil } == [
            .needsAccessibility, .needsMicrophone, .idle, .starting, .recording(locked: false), .recording(locked: true),
            .transcribing, .discarding, .failed("Claude Code stopped unexpectedly."),
        ])
        precondition(rows(.idle, sounds: false, alsoCopy: true).contains { $0.kind == .toggle(.toggleSounds, on: false) })
        precondition(rows(.idle, sounds: false, alsoCopy: true).contains { $0.kind == .toggle(.toggleAlsoCopy, on: true) })
        // Open at Login shows what macOS has. Waiting for approval it stays checked, says so, and
        // says where to approve it; it never moves the rows around it.
        precondition(rows(.idle, openAtLogin: .on).contains { $0.kind == .toggle(.toggleOpenAtLogin, on: true) })
        let approval = MenuModel.openAtLogin(.needsApproval)
        precondition(approval.title == "Open at Login (Needs Approval)" && approval.kind == .toggle(.toggleOpenAtLogin, on: true))
        precondition(approval.help?.contains("System Settings › General › Login Items") == true)
        precondition(MenuModel.openAtLogin(.off).help != nil && MenuModel.openAtLogin(.on).help != nil)
        precondition(rows(.idle, openAtLogin: .needsApproval).firstIndex(of: approval)
                        == rows(.idle).firstIndex { $0.kind == .toggle(.toggleOpenAtLogin, on: false) })
        // It sits with the other switches, right after Copy Transcripts.
        let toggles = rows(.idle)
        precondition(toggles.firstIndex { $0.kind == .toggle(.toggleOpenAtLogin, on: false) }
                        == toggles.firstIndex { $0.kind == .toggle(.toggleAlsoCopy, on: false) }.map { $0 + 1 })
        precondition(MenuModel.microphones([], chosen: nil, headsetQuality: false)
            .contains { $0.kind == .toggle(.toggleHeadsetQuality, on: false) })

        // The signed-in account is a quiet detail of its own, between the last separator and
        // Quit, in every state. Every other row stays where it was without it.
        let ana = ClaudeAccount(email: "ana@example.com", plan: "max")!
        func signedIn(_ status: DictationStatus, _ account: ClaudeAccount? = ana) -> [MenuRow] {
            MenuModel.rows(status, shortcut: "Fn", sounds: true, alsoCopy: false, account: account)
        }
        for status in everything + [signedOut, .setup(.needsAttention, "x")] {
            let with = signedIn(status), without = rows(status)
            precondition(with.suffix(3) == [.separator, MenuRow(title: "Signed in as ana@example.com · Max", kind: .detail),
                                             MenuRow(title: "Quit Listo", kind: .action(.quit, enabled: true))])
            precondition(Array(with.dropLast(3)) == Array(without.dropLast()))
            precondition(!without.contains { $0.title.hasPrefix("Signed in as") })
        }
        precondition(titles(.idle).last == "Quit Listo")
        // With no plan named, just the email.
        precondition(MenuModel.signedIn(ClaudeAccount(email: "ana@example.com", plan: nil)!) == "Signed in as ana@example.com")
        precondition(MenuModel.signedIn(ClaudeAccount(email: "ana@example.com", plan: "")!) == "Signed in as ana@example.com")
        precondition(MenuModel.signedIn(ClaudeAccount(email: "ana@example.com", plan: "pro")!) == "Signed in as ana@example.com · Pro")
        precondition(ClaudeAccount(email: nil, plan: "max") == nil && ClaudeAccount(email: "", plan: nil) == nil)

        // The Microphone submenu: Automatic, the inputs by name, then the headphones switch.
        let mac = MenuInput(uid: "bltn", name: "MacBook Pro Microphone")
        let usb = MenuInput(uid: "usb", name: "Blue Yeti")
        precondition(microphoneTitles([mac, usb], chosen: nil) == [
            "Automatic", "Blue Yeti", "MacBook Pro Microphone", "Keep Headphones in High Quality",
        ])
        let automatic = MenuModel.microphones([mac, usb], chosen: nil, headsetQuality: true)
        precondition(automatic.first?.kind == .toggle(.chooseInput(nil), on: true))
        precondition(!automatic.contains { $0.kind == .toggle(.chooseInput("usb"), on: true) })
        let picked = MenuModel.microphones([mac, usb], chosen: usb, headsetQuality: true)
        precondition(picked.first?.kind == .toggle(.chooseInput(nil), on: false))
        precondition(picked.contains { $0.kind == .toggle(.chooseInput("usb"), on: true) })
        // Unplugged, the choice stays listed and checked, and nothing else is.
        let unplugged = MenuModel.microphones([mac], chosen: usb, headsetQuality: true)
        precondition(microphoneTitles([mac], chosen: usb) == [
            "Automatic", "MacBook Pro Microphone", "Blue Yeti (Not Connected)", "Keep Headphones in High Quality",
        ])
        precondition(unplugged.filter { if case .toggle(.chooseInput, true) = $0.kind { return true } else { return false } }
            .map(\.title) == ["Blue Yeti (Not Connected)"])
        precondition(row(.needsAccessibility, .toggleHeadsetQuality) != nil)

        // Chosen X, using Y because Z: the checkmark stays on the choice, a line atop the submenu
        // names the input really used and why, and the Microphone row names it too.
        let yeti = InputInUse(name: "Blue Yeti", reason: .lidClosed)
        let lid = MenuModel.microphones([mac, usb], chosen: mac, inUse: yeti, headsetQuality: true)
        precondition(lid.prefix(2) == [MenuRow(title: "Using Blue Yeti because the lid is closed", kind: .detail), .separator])
        precondition(lid.contains { $0.kind == .toggle(.chooseInput("bltn"), on: true) })
        precondition(!lid.contains { $0.kind == .toggle(.chooseInput("usb"), on: true) })
        // Under Automatic too: the default is the built-in mic, and the lid is closed.
        let automaticLid = MenuModel.microphones([mac, usb], chosen: nil, inUse: yeti, headsetQuality: true)
        precondition(automaticLid[2].kind == .toggle(.chooseInput(nil), on: true))
        // A call holds the default, so the chosen microphone waits. A long name wraps.
        let call = InputInUse(name: "MacBook Pro Microphone", reason: .busy)
        let busy = MenuModel.microphones([mac, usb], chosen: usb, inUse: call, headsetQuality: true)
        precondition(busy.first == MenuRow(title: "Using MacBook Pro Microphone because another\napp is recording from it",
                                           kind: .detail))
        precondition(busy.contains { $0.kind == .toggle(.chooseInput("usb"), on: true) })
        // Nothing hears with the lid closed: the submenu says so, and so does the dictation.
        let none = InputInUse(name: nil, reason: .lidClosed)
        precondition(MenuModel.inUse(none) == "The built-in microphone does not work with the lid closed")
        precondition(MenuModel.lidClosedFailure.hasPrefix(MenuModel.inUse(none) + "."))
        precondition(MenuModel.item(.failed(MenuModel.lidClosedFailure), shortcut: "Fn").tooltip
                        == "Dictation failed: The built-in microphone does not work with the lid closed. "
                            + "Connect a microphone or open the lid.")
        precondition(titles(.failed(MenuModel.lidClosedFailure))[1]
                        == "The built-in microphone does not work with\nthe lid closed. Connect a microphone or open\nthe lid.")
        // macOS would not switch microphones: the input really used, and why. With the lid closed
        // and only the built-in mic left, the dictation fails saying both.
        let refused = InputInUse(name: "AirPods", reason: .refused)
        precondition(MenuModel.inUse(refused) == "Using AirPods because macOS would not switch microphones")
        precondition(MenuModel.microphone(refused) == "Microphone (Using AirPods)")
        let refusedNone = InputInUse(name: nil, reason: .refused)
        precondition(MenuModel.inUse(refusedNone)
                        == "macOS would not switch microphones, and the built-in one does not work with the lid closed")
        precondition(MenuModel.refusedFailure.hasPrefix(MenuModel.inUse(refusedNone) + "."))
        // The Microphone row itself, in the menu: its title changes, and nothing moves.
        func using(_ status: DictationStatus, _ inUse: InputInUse?) -> [MenuRow] {
            MenuModel.rows(status, shortcut: "Fn", sounds: true, alsoCopy: false, inputs: [mac, usb], chosenInput: usb,
                           inputInUse: inUse)
        }
        func isSubmenu(_ row: MenuRow) -> Bool {
            if case .submenu = row.kind { return true } else { return false }
        }
        func microphoneRow(_ rows: [MenuRow]) -> MenuRow? { rows.first(where: isSubmenu) }
        precondition(microphoneRow(using(.idle, nil))?.title == "Microphone")
        precondition(microphoneRow(using(.idle, call))?.title == "Microphone (Using MacBook Pro Microphone)")
        precondition(microphoneRow(using(.idle, yeti))?.title == "Microphone (Using Blue Yeti)")
        precondition(microphoneRow(using(.idle, none))?.title == "Microphone (Lid Closed)")
        if case .submenu(let children) = microphoneRow(using(.recording(locked: false), call))?.kind {
            precondition(children.first?.title.hasPrefix("Using MacBook Pro Microphone because") == true)
        } else {
            preconditionFailure("The Microphone row has no submenu")
        }
        for inUse in [nil, call, yeti, none, refused, refusedNone] {
            for status in everything {
                precondition(using(status, inUse).count == using(status, nil).count)
                precondition(using(status, inUse).firstIndex(where: isSubmenu) == using(status, nil).firstIndex(where: isSubmenu))
                precondition(using(status, inUse).filter { !isSubmenu($0) } == using(status, nil).filter { !isSubmenu($0) })
            }
        }

        // Each phase of a dictation has its own status-item symbol.
        let symbols = [DictationStatus.idle, .starting, .recording(locked: false), .recording(locked: true),
                       .transcribing, .pasted(alsoCopied: false), .copied, .noSpeech, .notReady, .failed("x"),
                       .needsAccessibility, .needsMicrophone]
            .map { MenuModel.item($0, shortcut: "Fn").symbol }
        precondition(Set(symbols).count == symbols.count)
        precondition(MenuModel.item(.recording(locked: false), shortcut: "Right Command").tooltip
                        == "Recording. Release Right Command to finish and paste.")

        // The Change Shortcut dialog says what to do and how to cancel in text that never
        // changes; the echo says it is waiting, follows the keys, says why an attempt was not
        // taken, and names the choice that Done will keep.
        func echo(_ step: MenuModel.ShortcutStep) -> String { MenuModel.shortcutEcho(step, current: "Fn").text }
        func caution(_ step: MenuModel.ShortcutStep) -> Bool { MenuModel.shortcutEcho(step, current: "Fn").caution }
        precondition(MenuModel.shortcutTitle == "Hold the New Shortcut")
        precondition(MenuModel.shortcutDetail.contains("Press Esc to cancel."))
        precondition(echo(.waiting) == "Waiting for keys… Current shortcut: Fn" && !caution(.waiting))
        precondition(echo(.holding("Left Control + Right Command")) == "Left Control + Right Command — release to choose")
        precondition(echo(.refused("Left Shift")) == "Left Shift alone would start dictation while you type. Hold it with another key.")
        precondition(echo(.wrongKey) == "Use modifier keys only. Current shortcut: Fn")
        precondition(echo(.staggered) == "Hold the keys together, then release them. Current shortcut: Fn")
        precondition(caution(.refused("Left Shift")) && caution(.wrongKey) && caution(.staggered))
        precondition(echo(.picked("Left Control")) == "New shortcut: Left Control. Click Done to keep it, or hold other keys.")
        precondition(echo(.picked("Fn")) == "Fn is already the shortcut. Hold other keys to change it.")
        precondition(!caution(.picked("Left Control")) && !caution(.holding("Fn")))

        print("Menu model tests passed.")
    }
}
