import AppKit
import AVFoundation
import Carbon.HIToolbox
import ServiceManagement

extension Timer {
    /// A timer on the main run loop in the common modes, so it still fires while a menu is open.
    @discardableResult
    static func common(after seconds: Double, repeats: Bool = false, _ work: @escaping () -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: repeats) { _ in work() }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}

final class Listo: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Phase {
        case idle, authorizing, starting, recording, finishing, cancelling
    }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    /// The menu-bar mark, at 1x and 2x. Drawn as a template, so it is white on a dark menu bar.
    private static let logo = Bundle.main.image(forResource: "listo-menubar")
    private let listeningIndicator = ListeningIndicator()
    private let microphone = MicrophoneSwitch()
    private var helper: Helper?
    private var phase = Phase.idle {
        didSet { syncShortcutTap() }
    }
    private var shortcutTap: ShortcutTap?
    // After a tap macOS kept timing out, when the next one may be installed.
    private var shortcutRetry = 0.0
    private var holdTimer: Timer?
    private var shortcut = Settings.shortcutKeys.map(PushToTalkShortcut.init(keys:)) ?? PushToTalkShortcut()
    private var gesture = DictationGesture()
    private var pasteTarget: PasteTarget?
    // The app in front when a hold began without an editor to paste into: one that had not yet
    // described its content may have one by the release.
    private var pasteApp: pid_t?
    // Whether the capture in progress began with a double press.
    private var lockedCapture = false
    // How the last dictation ended, while the status item and the menu still say so.
    private var outcome: DictationStatus?
    private var outcomeTimer: Timer?
    // Ends a start or a transcription the helper never answers.
    private var deadline: Timer?
    private var menuOpen = false
    private var shownRows = [MenuRow]()
    // The problem the open menu has shown, which closing it may therefore clear.
    private var seenProblem: DictationStatus?
    private var shortcutAlert: NSAlert?
    // The shortcut when the dialog opened, and whether keys were picked since.
    private var shortcutBefore = PushToTalkShortcut()
    private var shortcutPicked = false
    private let shortcutEcho = NSTextField(wrappingLabelWithString: "")
    private let setupWindow = SetupWindow()
    /// Where Claude Code stands. A problem stays until an engine starts cleanly.
    private var claude = ClaudeState.checking
    /// The Claude.ai account the last engine found signed in, until one finds nobody signed in.
    private var account: ClaudeAccount?
    // Until when a Claude Code problem is checked again by itself, and when it last was. The fix
    // happens in Terminal, so the app notices it is done by looking.
    private var retryUntil = 0.0
    private var lastRetry = 0.0
    // Whether the engine said that someone is signed in, rather than that it could not find out.
    private var signInConfirmed = false
    // Engines in a row that went without saying what was wrong, and whether this one has said it.
    // Nothing is tried again by itself for long when nothing explains why it keeps failing.
    private var unexplainedExits = 0
    private var explained = false
    private var offeredSetup = false

    private var status: DictationStatus {
        switch phase {
        case .authorizing, .starting: return .starting
        case .recording: return .recording(locked: lockedCapture)
        case .finishing: return .transcribing
        case .cancelling: return .discarding
        case .idle: break
        }
        if shortcutTap == nil || !AXIsProcessTrusted() { return .needsAccessibility }
        if [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) { return .needsMicrophone }
        if case .problem(let problem, let message) = claude, problem != .failed { return .setup(problem, message) }
        return outcome ?? .idle
    }

    private var capture: DictationGesture.Capture {
        switch phase {
        case .idle: .idle
        case .authorizing, .starting: .starting
        case .recording: .recording
        case .finishing, .cancelling: .busy
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if SELFTEST
        selfTest()
        #else
        launch()
        #endif
    }

    private func launch() {
        // Before anything is asked for: a permission granted to a copy in the wrong place, or to
        // one of two running copies, would be granted to the wrong one.
        if relocate() { return }
        replaceOtherCopies()
        let firstLaunch = Settings.isFirstLaunch
        Settings.adoptEarlierName()
        // The shortcut was read before the earlier name's choices were brought over: read it again,
        // so one brought over now works from this launch.
        shortcut = Settings.shortcutKeys.map(PushToTalkShortcut.init(keys:)) ?? PushToTalkShortcut()
        // Ask for everything up front, one dialog at a time: the microphone, then Accessibility,
        // which covers both the shortcut and the paste.
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            DispatchQueue.main.async {
                self.requestAccessibility()
                self.refresh()
            }
        }
        installShortcutMonitor()
        if shortcutTap == nil { NSLog("Dictation is waiting for Accessibility") }
        // The shortcut starts working as soon as access is granted, without a relaunch, menu open
        // or not. Access being revoked is watched for by the tap itself, off the main thread.
        Timer.common(after: 1, repeats: true) { [self] in
            installShortcutMonitor()
            retryClaude()
            setupWindow.update(setupSteps())
        }
        prepareItem()
        setupWindow.onCommand = { [self] in perform($0) }
        // A new user gets the window that says what Listo needs. So does anyone who starts it
        // with a permission missing: the menu bar mark alone is easy to miss.
        if firstLaunch || !AXIsProcessTrusted() || AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            showSetup()
        }
        // Coming back from System Settings is when a permission may have changed.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [self] _ in
            shortcutTap?.recheck()
            refresh()
        }
        listeningIndicator.onChoice = { [self] paste in
            gesture.ended()
            if paste, phase == .recording {
                finishRecording(paste: true)
            } else {
                cancelCapture()
            }
        }
        if let message = launchHelper() { conclude(.failed(message)) }
    }

    /// Opening Listo while it is running shows its window: the way in when the menu bar mark is
    /// hidden behind the notch or by a full menu bar.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSetup()
        return false
    }

    // MARK: Launch

    /// Offers to move a copy run from the download into Applications. Returns true if the app is
    /// about to be replaced by the moved copy, and should do nothing more.
    private func relocate() -> Bool {
        let path = Bundle.main.bundlePath
        guard Relocation.shouldOffer(bundlePath: path, home: NSHomeDirectory()) else { return false }
        let alert = NSAlert()
        alert.messageText = "Move Listo to Your Applications Folder?"
        alert.informativeText = "Listo is running from where it was downloaded. It works best, and keeps its "
            + "permissions, from the Applications folder."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        do {
            let directory = Relocation.destination(home: NSHomeDirectory()) {
                FileManager.default.isWritableFile(atPath: $0)
            }
            // An old download must not replace a newer Listo that is already installed.
            let installed = directory + "/" + (path as NSString).lastPathComponent
            if Relocation.isOlder(path, than: installed) {
                reopen(at: installed)
                return true
            }
            let moved = try Relocation.install(from: path, into: directory)
            reopen(at: moved)
            return true
        } catch {
            Log.write("Could not move to Applications: \(error)")
            let failed = NSAlert()
            failed.messageText = "Listo Could Not Move Itself"
            failed.informativeText = "Drag Listo into your Applications folder in Finder, then open it from there."
            failed.runModal()
            return false
        }
    }

    /// Starts the copy at `path` once this one has quit.
    private func reopen(at path: String = Bundle.main.bundlePath) {
        let wait = Process()
        wait.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The path is an argument, never part of the script.
        // If the copy at `path` does not open, this one comes back rather than leave nothing running.
        wait.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.1; done; "
                            + "/usr/bin/open -n \"$2\" || /usr/bin/open -n \"$3\"",
                          "sh", "\(getpid())", path, Bundle.main.bundlePath]
        try? wait.run()
        NSApp.terminate(nil)
    }

    /// Two copies would both see the shortcut and both paste. The one just opened is the one the
    /// user wants (an update, or the copy now in Applications), so the others are asked to quit.
    private func replaceOtherCopies() {
        guard let identifier = Bundle.main.bundleIdentifier else { return }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .filter { $0 != .current }
        guard !others.isEmpty else { return }
        others.forEach { $0.terminate() }
        let deadline = Date(timeIntervalSinceNow: 3)
        while others.contains(where: { !$0.isTerminated }), Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
    }

    // MARK: Setup

    private func showSetup() {
        Settings.isFirstLaunch = false
        retryUntil = ProcessInfo.processInfo.systemUptime + 600
        setupWindow.show(setupSteps())
    }

    private func setupSteps() -> [SetupStep] {
        let microphone: Permission
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphone = .granted
        case .notDetermined: microphone = .undecided
        default: microphone = .denied
        }
        // What macOS itself does with Fn. The key is absent until the user has chosen.
        let fnAction = UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int
        return SetupModel.steps(
            microphone: microphone, accessibility: AXIsProcessTrusted(), tapInstalled: shortcutTap != nil,
            claude: claude, signInConfirmed: signInConfirmed, shortcut: shortcut.name,
            fnAlone: shortcut.keys == [kVK_Function], fnAction: fnAction, dictated: Settings.hasDictated)
    }

    private func perform(_ command: SetupButton.Command) {
        switch command {
        case .allowMicrophone:
            AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.refresh() } }
        case .openMicrophoneSettings:
            openSettings("com.apple.preference.security?Privacy_Microphone")
        case .openAccessibilitySettings:
            // Asking again lists the app in Settings if it is not there yet.
            requestAccessibility()
            openSettings("com.apple.preference.security?Privacy_Accessibility")
        case .reopen:
            reopen()
        case .fix(let problem):
            fix(problem)
        case .retry:
            lastRetry = ProcessInfo.processInfo.systemUptime
            unexplainedExits = 0
            // A warm engine does not look at the sign-in again, so one that could not check it
            // is replaced by one that asks afresh.
            if claude == .ready, !signInConfirmed, phase == .idle {
                helper?.abandon()
                helper = nil
            }
            if helper == nil { launchHelper() }
            refresh()
        case .changeShortcut:
            changeShortcut()
        case .openKeyboardSettings:
            openSettings("com.apple.Keyboard-Settings.extension")
        }
    }

    private func fix(_ problem: Problem) {
        ClaudeFix.run(problem) { [weak self] opened in
            guard let self else { return }
            // Watching for the fix to land starts only once Terminal has the script.
            if opened {
                self.retryUntil = ProcessInfo.processInfo.systemUptime + 900
                return
            }
            let alert = NSAlert()
            alert.messageText = "Listo Could Not Open Terminal"
            alert.informativeText = "Open Terminal yourself and run: "
                + (problem == .needsClaude ? ClaudeFix.installer : "claude")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    /// Looks again at a Claude Code problem every few seconds for a while after the user has seen
    /// it, so installing or signing in is noticed without another click.
    private func retryClaude() {
        let now = ProcessInfo.processInfo.systemUptime
        guard helper == nil, phase == .idle, case .problem = claude, unexplainedExits < SetupModel.unexplainedRetries,
              now < retryUntil || setupWindow.isVisible, now - lastRetry >= 5 else { return }
        lastRetry = now
        launchHelper()
    }

    private func prepareItem() {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.button?.title = ""
        item.button?.setAccessibilityLabel("Listo")
        refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        shortcutTap?.stop()
        microphone.release()
        // A paste still waiting to restore the clipboard does it now: the copy is lost on exit.
        Clipboard.restoreOutstanding()
        // The engine takes its Claude Code session with it.
        helper?.terminate()
    }

    // MARK: Shortcut

    /// The tap runs on a thread of its own and answers macOS from what `syncShortcutTap` last
    /// told it, so nothing here, however slow, can hold up a key or a click elsewhere on the Mac.
    private func installShortcutMonitor() {
        guard shortcutTap == nil, AXIsProcessTrusted(),
              ProcessInfo.processInfo.systemUptime >= shortcutRetry,
              let tap = ShortcutTap.install(onEvent: { [weak self] in self?.handleHoldEvent($0) },
                                            onStop: { [weak self] in self?.shortcutTapStopped($0, why: $1) })
        else { return }
        shortcutTap = tap
        syncShortcutTap()
        NSLog("Dictation shortcuts enabled")
        refresh()
    }

    /// What the tap decides on its own thread: Esc is kept from other apps while it discards,
    /// which is while a dictation is starting or recording. The Change Shortcut dialog only opens
    /// while idle, so it always gets Esc.
    private func syncShortcutTap() {
        shortcutTap?.gate.escapeDiscards = [.authorizing, .starting, .recording].contains(phase)
        shortcutTap?.watch(closely: phase != .idle)
    }

    /// The tap is already out of the event path, taken down on its own queue; this tidies up
    /// after it on the main thread.
    private func shortcutTapStopped(_ tap: ShortcutTap, why: ShortcutTap.Stop) {
        guard shortcutTap === tap else { return }
        shortcutTap = nil
        switch why {
        case .revoked:
            NSLog("Dictation shortcuts disabled: Accessibility access was revoked")
        case .timedOut:
            // Each timeout held up every key and click for a moment: wait before trying again.
            shortcutRetry = ProcessInfo.processInfo.systemUptime + 60
            Log.write("The shortcut tap kept timing out; it is off for a minute")
        case .failed:
            Log.write("The shortcut tap stopped by itself")
        }
        // Nothing the shortcut began can be finished by it now: a press waiting to become a hold
        // never does, and the dialog picking a new shortcut closes.
        holdTimer?.invalidate()
        pasteTarget = nil
        _ = shortcut.reset()
        if shortcutAlert != nil { NSApp.abortModal() }
        // A dictation in progress ends here rather than wait on keys that can no longer be seen.
        // The release of a held shortcut never comes, so a hold is discarded, as Esc would. A
        // locked recording was meant to be kept: its words are copied, not pasted, since pasting
        // may no longer be allowed either.
        if lockedCapture, phase == .recording {
            gesture.ended()
            finishRecording(paste: false)
        } else {
            cancelCapture()
        }
        refresh()
    }

    /// On the main thread, in the order the tap saw the events, which it has already let through
    /// or kept. This decides only what they mean.
    private func handleHoldEvent(_ event: ShortcutTap.Event) {
        // Nothing the tap saw is acted on once it is being taken down.
        guard shortcutTap?.gate.isOpen == true else { return }
        let type = event.type, keyCode = event.keyCode
        // macOS turned the tap off for a moment, and the tap decides whether it comes back. A
        // release may have been missed meanwhile, so a hold in progress ends.
        let disabled = type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
        if shortcutAlert != nil {
            handleLearningEvent(type, keyCode: keyCode, flags: event.flags, disabled: disabled)
            return
        }
        let click = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(type)
        // A click on this app's own menu is a look at the status, not a reason to end a hold.
        // It still comes between two presses, so they are not a double press.
        if click, onStatusItem(event.location) || (menuOpen && onOwnMenu(event.location)) {
            gesture.otherInput()
            return
        }
        let action: PushToTalkHold.Action?
        var released = false
        if type == .flagsChanged {
            // A modifier that is not the shortcut's, tapped between two presses, breaks a double press.
            if !shortcut.uses(keyCode: keyCode) { gesture.otherInput() }
            action = shortcut.modifiersChanged(keyCode: keyCode, flags: event.flags)
            released = !shortcut.triggerDown
        } else if disabled {
            action = shortcut.reset()
        } else if type == .keyDown, keyCode == kVK_Escape,
                  case let discard = gesture.escape(capture: capture), !discard.isEmpty {
            // Esc discards, held or locked; the tap kept it from the app in front. The shortcut
            // stays spent until it is released.
            _ = shortcut.interrupt()
            apply(discard)
            return
        } else {
            gesture.otherInput()
            action = shortcut.interrupt()
        }
        if let action {
            apply(gesture.handle(action, released: released, capture: capture,
                                 secureInput: IsSecureEventInputEnabled(), at: event.time))
        }
    }

    /// The Change Shortcut dialog has the keyboard until it closes. Only modifier keys speak to
    /// it; any other key means the modifiers held with it were not the shortcut. Return with
    /// nothing held is the dialog's own.
    private func handleLearningEvent(_ type: CGEventType, keyCode: Int, flags: CGEventFlags, disabled: Bool) {
        guard shortcut.isLearning else { return }
        if type == .flagsChanged {
            _ = shortcut.modifiersChanged(keyCode: keyCode, flags: flags)
            shortcutLearningMoved()
        } else if type == .keyDown, keyCode != kVK_Escape,
                  shortcut.learningName != nil || ![kVK_Return, kVK_ANSI_KeypadEnter].contains(keyCode) {
            shortcut.keyPressedWhileLearning()
            shortcutLearningMoved()
        } else if disabled {
            _ = shortcut.reset()
            NSApp.abortModal()
        }
    }

    /// Whether a point in the event tap's coordinates (origin at the top left) is on the status item.
    private func onStatusItem(_ point: CGPoint) -> Bool {
        guard let frame = item.button?.window?.frame, let primary = NSScreen.screens.first else { return false }
        return frame.contains(NSPoint(x: point.x, y: primary.frame.maxY - point.y))
    }

    /// Whether a point in the event tap's coordinates is on this app's open menu. A click anywhere
    /// else while the menu is open is a click in another app, and ends a hold as usual.
    private func onOwnMenu(_ point: CGPoint) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] ?? []
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return windows.contains { window in
            guard window[kCGWindowOwnerPID] as? pid_t == getpid(),
                  window[kCGWindowLayer] as? Int == menuLevel,
                  let bounds = window[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return frame.contains(point)
        }
    }

    private func apply(_ effects: [DictationGesture.Effect]) {
        for effect in effects {
            switch effect {
            case .awaitHold:
                holdTimer?.invalidate()
                holdTimer = .common(after: DictationGesture.holdThreshold) { [self] in
                    guard !IsSecureEventInputEnabled(), shortcut.thresholdReached() else { return }
                    apply(gesture.holdReached(capture: capture))
                }
            case .cancelHold:
                holdTimer?.invalidate()
            case .start(let locked):
                startDictation(locked: locked)
            case .finish(let paste):
                finishRecording(paste: paste)
            case .discard:
                cancelCapture()
            case .missed:
                cancelCapture(missed: true)
            }
        }
    }

    private func requestAccessibility() {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    // MARK: Status

    /// Redraws the status item for the current state, and the menu too if it is open.
    private func refresh() {
        let display = MenuModel.item(status, shortcut: shortcut.name)
        if let button = item.button {
            // The logo comes from the bundle; a binary run outside one falls back to a symbol.
            let image = (display.symbol == MenuModel.logo ? Self.logo : nil)
                ?? NSImage(systemSymbolName: display.symbol, accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: "mic", accessibilityDescription: nil)
            image?.isTemplate = true
            button.image = image
            button.toolTip = display.tooltip
            button.setAccessibilityValue(display.tooltip)
        }
        if menuOpen, let menu = item.menu { rebuild(menu) }
    }

    /// Records how a dictation ended. A failure stays until it has been seen; the rest clear themselves.
    private func conclude(_ result: DictationStatus) {
        outcome = result
        outcomeTimer?.invalidate()
        outcomeTimer = result.lingers.map {
            Timer.common(after: $0) { [self] in
                outcome = nil
                refresh()
            }
        }
        refresh()
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        retryUntil = max(retryUntil, ProcessInfo.processInfo.systemUptime + 120)
        // Opening the menu is also a moment to notice a permission granted or taken away.
        refresh()
        rebuild(menu)
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        shownRows = []
        // A problem the menu showed has been read; one that arrived unseen stays on the status item.
        if let seenProblem, outcome == seenProblem {
            outcome = nil
            refresh()
        }
        seenProblem = nil
    }

    /// Fills the menu for the current state. While the menu is open it follows the dictation:
    /// the rows that changed are updated where they are, so no command moves or loses its highlight.
    private func rebuild(_ menu: NSMenu) {
        let status = status
        let rows = MenuModel.rows(status, shortcut: shortcut.name, sounds: Settings.playsSounds,
                                  alsoCopy: Settings.alsoCopies, headsetQuality: Settings.keepsHeadsetQuality,
                                  inputs: MicrophoneSwitch.inputs().compactMap { device in
                                      device.uid.isEmpty ? nil : MenuInput(uid: device.uid, name: device.name)
                                  },
                                  chosenInput: Settings.chosenInput, inputInUse: inputInUse(),
                                  openAtLogin: loginItem, account: account)
        if status.isProblem { seenProblem = status }
        let old = shownRows
        shownRows = rows
        guard old.count == rows.count, menu.numberOfItems == rows.count else {
            menu.removeAllItems()
            rows.forEach { menu.addItem(menuItem($0)) }
            return
        }
        for index in rows.indices where rows[index] != old[index] {
            if let item = menu.item(at: index), rows[index].kind.canReplace(old[index].kind) {
                fill(item, rows[index])
            } else {
                menu.removeItem(at: index)
                menu.insertItem(menuItem(rows[index]), at: index)
            }
        }
    }

    /// The input dictation uses when it is not the one asked for, from the same choice the
    /// dictation itself makes.
    private func inputInUse() -> InputInUse? {
        guard let choice = microphone.current(chosen: Settings.chosenInput?.uid, keepQuality: Settings.keepsHeadsetQuality),
              let reason = choice.reason else { return nil }
        switch reason {
        case .inUse: return InputInUse(name: choice.device?.name, reason: .busy)
        case .lidClosed: return InputInUse(name: choice.device?.name, reason: .lidClosed)
        case .refused: return InputInUse(name: choice.device?.name, reason: .refused)
        }
    }

    private func menuItem(_ row: MenuRow) -> NSMenuItem {
        let item: NSMenuItem
        switch row.kind {
        case .separator:
            return .separator()
        case .headline:
            if #available(macOS 14.0, *) {
                // The system's own style for a line that labels what follows.
                item = .sectionHeader(title: row.title)
            } else {
                item = NSMenuItem()
                item.isEnabled = false
            }
        case .detail:
            item = NSMenuItem()
            item.isEnabled = false
        case .action(let command, _):
            item = NSMenuItem(title: "", action: #selector(choose), keyEquivalent: command == .quit ? "q" : "")
        case .toggle:
            item = NSMenuItem(title: "", action: #selector(choose), keyEquivalent: "")
        case .submenu:
            item = NSMenuItem()
        }
        item.target = self
        fill(item, row)
        return item
    }

    private func fill(_ item: NSMenuItem, _ row: MenuRow) {
        item.title = row.title
        item.toolTip = row.help
        switch row.kind {
        case .separator:
            break
        case .headline:
            // From macOS 14 a section header draws itself.
            if #unavailable(macOS 14.0) {
                item.attributedTitle = Self.information(row.title, font: .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold))
            }
        case .detail:
            item.attributedTitle = Self.information(row.title, font: .menuFont(ofSize: NSFont.smallSystemFontSize))
        case .action(let command, let enabled):
            item.representedObject = command
            item.isEnabled = enabled
        case .toggle(let command, let on):
            item.representedObject = command
            item.state = on ? .on : .off
        case .submenu(let rows):
            let menu = NSMenu()
            menu.autoenablesItems = false
            rows.forEach { menu.addItem(menuItem($0)) }
            item.submenu = menu
        }
    }

    /// Information, not a command: its own type style, so it never reads as a command that
    /// happens to be unavailable.
    private static func information(_ title: String, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [.font: font])
    }

    @objc private func choose(_ sender: NSMenuItem) {
        switch sender.representedObject as? MenuRow.Command {
        case .openAccessibilitySettings:
            perform(.openAccessibilitySettings)
        case .openMicrophoneSettings:
            perform(.openMicrophoneSettings)
        case .fix(let problem):
            fix(problem)
        case .showSetup:
            showSetup()
        case .changeShortcut:
            changeShortcut()
        case .toggleSounds:
            Settings.playsSounds.toggle()
        case .toggleAlsoCopy:
            Settings.alsoCopies.toggle()
        case .toggleHeadsetQuality:
            Settings.keepsHeadsetQuality.toggle()
        case .toggleOpenAtLogin:
            toggleOpenAtLogin()
        case .chooseInput(nil):
            Settings.chosenInput = nil
        case .chooseInput(let uid?):
            // An unplugged choice is already the choice; it stays as it is.
            if let device = MicrophoneSwitch.inputs().first(where: { $0.uid == uid }) {
                Settings.chosenInput = MenuInput(uid: uid, name: device.name)
            }
        case .quit:
            NSApp.terminate(nil)
        case nil:
            break
        }
    }

    private func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Open at Login

    /// Read from macOS each time the menu opens, since System Settings can change it too.
    private var loginItem: LoginItem {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        default: .off
        }
    }

    /// Adds Listo to the login items or removes it. One waiting for approval can only be approved
    /// in System Settings, so that is where the menu sends you.
    private func toggleOpenAtLogin() {
        let service = SMAppService.mainApp
        switch service.status {
        case .requiresApproval:
            SMAppService.openSystemSettingsLoginItems()
            return
        case .enabled:
            do {
                try service.unregister()
            } catch {
                openAtLoginFailed(error)
            }
            return
        default:
            break
        }
        // A copy run from the disk image or Downloads would be opened at login from a place that
        // goes away, so it asks to be in Applications first.
        guard !Relocation.shouldOffer(bundlePath: Bundle.main.bundlePath, home: NSHomeDirectory()) else {
            let alert = NSAlert()
            alert.messageText = "Move Listo to Your Applications Folder First"
            alert.informativeText = "Listo is running from where it was downloaded, so it cannot open from there "
                + "at login. Drag Listo into your Applications folder in Finder, open it from there, and turn on "
                + "Open at Login again."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }
        do {
            try service.register()
        } catch {
            // Registering throws when macOS wants approval first; that is not a failure.
            guard service.status == .requiresApproval else { return openAtLoginFailed(error) }
        }
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    private func openAtLoginFailed(_ error: Error) {
        Log.write("Could not change Open at Login: \(error)")
        let alert = NSAlert()
        alert.messageText = "Listo Could Not Change Open at Login"
        alert.informativeText = error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: Change Shortcut

    /// A system dialog that waits for modifier keys. Its title and instructions stay as they
    /// are; one line under them follows the keys. Nothing is kept until Done, and it goes on
    /// listening until then, so a slip is corrected by holding the right keys.
    private func changeShortcut() {
        guard phase == .idle, shortcutAlert == nil else { return }
        // The dialog needs the keyboard; whoever had it gets it back afterwards, so the first
        // dictation with the new shortcut has somewhere to paste.
        let front = NSWorkspace.shared.frontmostApplication
        holdTimer?.invalidate()
        shortcutBefore = shortcut
        shortcutPicked = false
        shortcut.learn()
        let alert = NSAlert()
        alert.icon = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
        alert.messageText = MenuModel.shortcutTitle
        alert.informativeText = MenuModel.shortcutDetail
        // Return keeps the choice once there is one; Esc cancels, as the dialog says.
        let done = alert.addButton(withTitle: "Done")
        done.keyEquivalent = "\r"
        done.isEnabled = false
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        // Room for three lines, so the longest chord of sided keys is never cut short.
        shortcutEcho.frame = NSRect(x: 0, y: 0, width: 228, height: 48)
        shortcutEcho.alignment = .center
        shortcutEcho.maximumNumberOfLines = 3
        shortcutEcho.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        alert.accessoryView = shortcutEcho
        shortcutAlert = alert
        showShortcut(.waiting)
        NSApp.activate(ignoringOtherApps: true)
        let kept = alert.runModal() == .alertFirstButtonReturn && shortcutPicked
        shortcutAlert = nil
        if kept {
            _ = shortcut.reset()
            Settings.shortcutKeys = shortcut.keys
        } else {
            shortcut = PushToTalkShortcut(keys: shortcutBefore.keys)
        }
        // Whatever was held to pick the shortcut is not the start of a dictation.
        gesture = DictationGesture()
        refresh()
        if let front, front != NSRunningApplication.current { front.activate(options: []) }
    }

    private func showShortcut(_ step: MenuModel.ShortcutStep) {
        let echo = MenuModel.shortcutEcho(step, current: shortcutBefore.name)
        shortcutEcho.stringValue = echo.text
        // Red, not the accent: orange is what listening looks like, and this is a refusal.
        shortcutEcho.textColor = echo.caution ? .systemRed : step == .waiting ? .secondaryLabelColor : .labelColor
        shortcutAlert?.buttons.first?.isEnabled = shortcutPicked
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: echo.text])
    }

    private func shortcutLearningMoved() {
        if !shortcut.isLearning {
            // Every key is up again: that is the choice. The dialog keeps listening for another.
            shortcutPicked = true
            let picked = shortcut.name
            shortcut.learn()
            showShortcut(.picked(picked))
        } else if let held = shortcut.learningName {
            // A new attempt replaces the choice, so Done only ever keeps what the line shows.
            shortcutPicked = false
            showShortcut(.holding(held))
        } else {
            if shortcut.refusal != nil { shortcutPicked = false }
            switch shortcut.refusal {
            case .alone(let key): showShortcut(.refused(key))
            case .otherKey: showShortcut(.wrongKey)
            case .staggered: showShortcut(.staggered)
            case nil: showShortcut(shortcutPicked ? .picked(shortcut.name) : .waiting)
            }
        }
    }

    // MARK: Capture

    private func startDictation(locked: Bool) {
        pasteTarget = nil
        pasteApp = nil
        lockedCapture = locked
        outcomeTimer?.invalidate()
        outcome = nil
        listeningIndicator.show(locked: locked, shortcut: shortcut.name)

        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            beginRecording()
        } else {
            phase = .authorizing
            AVCaptureDevice.requestAccess(for: .audio) { allowed in
                DispatchQueue.main.async {
                    if self.phase == .cancelling {
                        self.resetCapture()
                    } else if allowed {
                        self.beginRecording()
                    } else {
                        // The status item and the menu now say that microphone access is needed.
                        self.listeningIndicator.finish(.failed)
                        self.resetCapture()
                    }
                }
            }
        }
        // The editor is looked up once the microphone is on its way: asking a busy app for its
        // focus can take a while, and it must not hold up the start of recording.
        if !locked, [.authorizing, .starting, .recording].contains(phase) {
            pasteTarget = PasteTarget.focused()
            pasteApp = pasteTarget != nil ? nil : NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        refresh()
    }

    private func beginRecording() {
        phase = .starting
        refresh()
        if helper == nil, let message = launchHelper() {
            fail(message)
            return
        }
        // The engine gives up on Claude Code after 10 s by itself; this covers an engine that has
        // stopped answering at all. One that is still starting Claude Code is given the time a
        // cold start can take, and says itself what is wrong if that fails.
        expect(within: claude == .ready ? 15 : Session.startupTimeout + 30,
               or: "Dictation did not start. Try again.")
        // Claude Code opens the default input at the start of every hold.
        #if !SELFTEST
        let input = microphone.engage(chosen: Settings.chosenInput?.uid, keepQuality: Settings.keepsHeadsetQuality)
        if let input, input.device == nil {
            // Only the built-in microphone, and the lid is closed, or macOS kept it as the default:
            // say so rather than record silence.
            fail(input.reason == .refused ? MenuModel.refusedFailure : MenuModel.lidClosedFailure)
            return
        }
        #endif
        send("start")
    }

    /// Explicitly ending a locked recording chooses the editor focused at that point. A hold
    /// interrupted by another key is copied.
    private func finishRecording(paste: Bool) {
        if !paste {
            pasteTarget = nil
        } else if lockedCapture {
            pasteTarget = PasteTarget.focused()
        } else if pasteTarget == nil, let pasteApp,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pasteApp {
            // The press found no editor because the app had not described it yet; it has now.
            pasteTarget = PasteTarget.focused()
        }
        pasteApp = nil
        awaitTranscript()
        send("stop")
    }

    private func awaitTranscript() {
        phase = .finishing
        // Acknowledge the release now; the helper keeps the microphone open a moment longer.
        listeningIndicator.process()
        refresh()
        // The helper allows 16 s for the transcript and its hand-off.
        expect(within: 20, or: "The transcript took too long to arrive.")
    }

    /// `missed` is a hold that ended before the microphone was live: the capsule and the menu
    /// say that nothing was recorded, where a deliberate discard just leaves.
    private func cancelCapture(missed: Bool = false) {
        guard [.authorizing, .starting, .recording].contains(phase) else { return }
        let started = phase != .authorizing
        gesture.ended()
        deadline?.invalidate()
        phase = .cancelling
        // The capsule leaves now; the helper tidies up behind it.
        listeningIndicator.finish(missed ? .notReady : .cancelled)
        if missed { conclude(.notReady) }
        refresh()
        guard started else { return }
        send("cancel")
        // A helper that never answers must not block the next dictation.
        let cancelled = helper
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
            if phase == .cancelling, helper === cancelled { cancelled?.terminate() }
        }
    }

    /// Bounds a wait for the helper. If it never answers, it is replaced and the dictation fails
    /// visibly, so the capsule cannot be left waiting for ever.
    private func expect(within seconds: Double, or message: String) {
        deadline?.invalidate()
        deadline = .common(after: seconds) { [self] in
            // Abandoning the helper first means anything it says later is ignored.
            helper?.abandon()
            helperGone()
            fail(message)
        }
    }

    private func resetCapture() {
        microphone.release()
        deadline?.invalidate()
        phase = .idle
        pasteTarget = nil
        pasteApp = nil
        gesture.ended()
        refresh()
        // A hold that began while this dictation was finishing, and is still down, starts now.
        DispatchQueue.main.async { [self] in
            if phase == .idle { apply(gesture.freed()) }
        }
    }

    // MARK: Helper

    /// Starts the helper, and returns why it could not start.
    @discardableResult
    private func launchHelper() -> String? {
        do {
            helper = try Helper(onEvent: { [weak self] in self?.handle($0) },
                                onExit: { [weak self] in self?.helperExited() })
            explained = false
            // A known problem stays on show while it is checked again, so nothing flickers.
            if case .problem = claude {} else { claude = .checking }
            return nil
        } catch {
            // Said in the window too, with a way to try again, instead of a check that never ends.
            claude = .problem(.failed, error.localizedDescription)
            return error.localizedDescription
        }
    }

    /// Never waits on the helper. One that has stopped reading is stuck: it is replaced, and the
    /// dictation ends here. A cancel it cannot hear is done by stopping it, which takes its
    /// Claude Code session and the recording along, so that ends quietly as a discard.
    private func send(_ request: String) {
        guard let helper else { return }
        switch helper.send(request) {
        case .sent:
            return
        case .notReading:
            Log.write("The engine stopped reading requests; it is replaced")
            helper.abandon()
            helperGone()
        case .gone:
            // Its exit is reported after this, and finds the dictation already over.
            break
        }
        if phase == .cancelling {
            resetCapture()
        } else {
            fail("The dictation helper stopped.")
        }
    }

    /// The engine is gone, by itself or because it was stuck. One that never said what was wrong
    /// leaves a problem that can be tried again, where setup would otherwise wait on "Checking
    /// Claude Code…" for ever. It is also replaced at the next dictation.
    private func helperGone() {
        helper = nil
        claude = claude.withoutEngine
        if !explained { unexplainedExits += 1 }
    }

    private func helperExited() {
        helperGone()
        switch phase {
        case .starting, .recording, .finishing: fail("The dictation helper quit unexpectedly.")
        case .cancelling: resetCapture()
        case .idle, .authorizing: break
        }
    }

    private func handle(_ event: HelperEvent) {
        switch event {
        case .starting:
            if claude == .ready { claude = .checking }
        case .ready(let signedIn, let confirmed):
            NSLog("Claude Code is warm and ready for dictation")
            claude = .ready
            signInConfirmed = confirmed
            account = signedIn
            refresh()
        case .recording:
            guard phase == .starting else { return }
            phase = .recording
            // A recording ends by the shortcut or at the helper's own time limit.
            deadline?.invalidate()
            listeningIndicator.listen()
            refresh()
        case .level(let level):
            // The helper continues sampling during the release grace period.
            if phase == .recording { listeningIndicator.update(level: level) }
        case .finishing:
            // The helper can end a recording on its own, at its time limit.
            guard phase == .recording else { return }
            // A locked recording the helper ended is over for the shortcut too.
            gesture.ended()
            awaitTranscript()
        case .done(let text, let warning):
            guard phase == .finishing else { return }
            #if SELFTEST
            // Words heard during a self-test go nowhere: not into the frontmost app, not onto the clipboard.
            var result = text.isEmpty ? DictationStatus.noSpeech : DictationStatus.copied
            #else
            var result = text.isEmpty ? DictationStatus.noSpeech : deliver(text)
            #endif
            // The words that came are delivered, but they may not be all of them: that is a
            // failure to the capsule and the menu, which keeps the reason until it has been read.
            if let warning, !result.isProblem {
                NSLog("%@", warning)
                result = .failed(warning)
            }
            if !text.isEmpty { Settings.hasDictated = true }
            unexplainedExits = 0
            listeningIndicator.finish(result.indicatorOutcome)
            resetCapture()
            conclude(result)
        case .cancelled:
            if phase == .cancelling { resetCapture() }
        case .error(let message, let problem):
            // A problem with Claude Code itself outlasts this dictation: it stays in the menu,
            // with its fix, until an engine starts cleanly.
            let lasting = problem != .failed || claude != .ready
            if lasting { explained = true }
            if lasting { claude = .problem(problem, message) }
            if problem == .needsSignIn { account = nil }
            switch phase {
            case .idle, .authorizing:
                // Nothing is on screen to explain it, so the status item carries the message.
                NSLog("%@", message)
                if problem == .failed { conclude(.failed(message)) } else { refresh() }
                // The first time a launch finds Claude Code missing or signed out, say so in the
                // open, where the fix is one click away.
                if lasting, !offeredSetup {
                    offeredSetup = true
                    showSetup()
                }
            case .cancelling:
                resetCapture()
            case .starting, .recording, .finishing:
                fail(message)
            }
        }
    }

    private func deliver(_ transcript: String) -> DictationStatus {
        TranscriptDelivery.deliver(transcript, alsoCopy: Settings.alsoCopies) { text in
            let inserted = pasteTarget?.insert(text)
            if inserted == nil {
                let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown app"
                Log.write("Copied rather than pasted into \(app): \(PasteTarget.miss ?? "no editor was found")")
            }
            return inserted
        }
    }

    /// A failed dictation never takes focus: the capsule shows it, and the status item and the
    /// menu keep the reason until it has been read.
    private func fail(_ message: String) {
        NSLog("%@", message)
        listeningIndicator.finish(.failed)
        resetCapture()
        conclude(.failed(message))
    }
}

private extension DictationStatus {
    /// How the capsule ends for a delivered transcript.
    var indicatorOutcome: ListeningIndicator.Outcome {
        switch self {
        case .pasted: .pasted
        case .copied: .copied
        case .noSpeech: .noSpeech
        default: .failed
        }
    }
}

private extension MenuRow.Kind {
    /// Whether a menu item showing a row of the other kind can be refilled with this one.
    func canReplace(_ old: Self) -> Bool {
        switch (self, old) {
        case (.headline, .headline), (.detail, .detail), (.toggle, .toggle), (.submenu, .submenu): true
        case (.action(let new, _), .action(let old, _)): new == old
        default: false
        }
    }
}

#if SELFTEST
// A run of the real app with no hands: scripts/selftest.sh compiles this in, never build.sh alone.
// It starts the engine as the app does, dictates for two seconds through the same code a held
// shortcut reaches, and prints what happened. It installs no keyboard tap, asks for no
// permission, pastes nothing and leaves the microphone choice alone, so it is safe to run next
// to an installed Listo.
extension Listo {
    private func report(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    private func selfTestEnd(_ status: Int32) -> Never {
        helper?.terminate()
        // The engine removes its session before it goes.
        Thread.sleep(forTimeInterval: 1.5)
        exit(status)
    }

    func selfTest() {
        Settings.playsSounds = false
        prepareItem()
        if let message = launchHelper() {
            report("engine: \(message)")
            selfTestEnd(1)
        }
        let started = ProcessInfo.processInfo.systemUptime
        var step = 0
        Timer.common(after: 0.1, repeats: true) { [self] in
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            switch step {
            case 0:
                switch claude {
                case .checking:
                    if elapsed > 90 { report("claude: no answer"); selfTestEnd(1) }
                case .problem(let problem, let message):
                    report("claude: \(problem.rawValue): \(message)")
                    report("menu: \(MenuModel.rows(.setup(problem, message), shortcut: shortcut.name, sounds: false, alsoCopy: false).map(\.title))")
                    selfTestEnd(2)
                case .ready:
                    report(String(format: "claude: ready after %.1f s", elapsed))
                    startDictation(locked: false)
                    pasteTarget = nil
                    step = 1
                }
            case 1:
                if phase == .recording {
                    report("phase: recording")
                    step = 2
                    Timer.common(after: 2) { [self] in finishRecording(paste: false) }
                } else if phase == .idle {
                    report("phase: failed to record: \(outcome.map { "\($0)" } ?? "?")")
                    selfTestEnd(3)
                }
            default:
                if phase == .idle {
                    report("outcome: \(outcome.map { "\($0)" } ?? "?")")
                    selfTestEnd([.noSpeech, .copied].contains(outcome) ? 0 : 4)
                }
            }
        }
    }
}
#endif
