import Carbon.HIToolbox

struct PushToTalkHold {
    enum Action {
        case arm, disarm, finish
    }

    private enum State {
        case idle, waiting, active, blocked
    }

    private var state = State.idle

    mutating func modifiersChanged(triggerDown: Bool, alone: Bool) -> Action? {
        guard triggerDown else {
            let action = interrupt()
            state = .idle
            return action
        }
        if state == .idle {
            state = alone ? .waiting : .blocked
            return alone ? .arm : nil
        }
        return alone ? nil : interrupt()
    }

    mutating func thresholdReached() -> Bool {
        guard state == .waiting else { return false }
        state = .active
        return true
    }

    mutating func interrupt() -> Action? {
        switch state {
        case .waiting:
            state = .blocked
            return .disarm
        case .active:
            state = .blocked
            return .finish
        case .idle, .blocked:
            return nil
        }
    }
}

/// A shortcut is the exact set of modifier keys to hold, left and right told apart.
struct PushToTalkShortcut {
    // The Globe key on newer keyboards reports this instead of kVK_Function.
    private static let globe = 179
    // Each key's own bit in the event flags (NX_DEVICE…KEYMASK) says whether that exact key is down.
    // Fn has none, so it is followed through its own events.
    private static let modifiers: [Int: (bit: UInt64, name: String)] = [
        kVK_Function: (0, "Fn"),
        kVK_Control: (0x1, "Left Control"), kVK_RightControl: (0x2000, "Right Control"),
        kVK_Option: (0x20, "Left Option"), kVK_RightOption: (0x40, "Right Option"),
        kVK_Shift: (0x2, "Left Shift"), kVK_RightShift: (0x4, "Right Shift"),
        kVK_Command: (0x8, "Left Command"), kVK_RightCommand: (0x10, "Right Command"),
    ]

    private(set) var keys: Set<Int>
    private(set) var triggerDown = false
    private var hold = PushToTalkHold()
    private var fnDown = false

    /// Why the last attempt at picking a shortcut was not taken.
    enum Refusal: Equatable {
        /// A key that cannot be a shortcut alone.
        case alone(String)
        /// A key that is not a modifier was pressed.
        case otherKey
        /// A key was added after another had been let go: those keys were never held together.
        case staggered
    }

    // The most keys held together so far while the user picks a new shortcut.
    private var learning: Set<Int>?
    private var learningHeld = Set<Int>()
    private var releasing = false
    // A refused attempt is ignored until every key is up again.
    private var spoiled = false
    /// Stays until the next key is tried.
    private(set) var refusal: Refusal?

    var isLearning: Bool { learning != nil }
    var name: String { Self.name(of: keys) }
    /// The keys held so far while picking, or nil before the first one.
    var learningName: String? { learning.flatMap { $0.isEmpty ? nil : Self.name(of: $0) } }

    private static func name(of keys: Set<Int>) -> String {
        keys.compactMap { modifiers[$0]?.name }.sorted().joined(separator: " + ")
    }

    init(keys: Set<Int> = [kVK_Function]) {
        self.keys = keys
    }

    mutating func learn() {
        hold = PushToTalkHold()
        fnDown = false
        learning = []
        learningHeld = []
        releasing = false
        spoiled = false
        refusal = nil
    }

    /// Whether a modifier key is one of the shortcut's own.
    func uses(keyCode: Int) -> Bool {
        keys.contains(keyCode == Self.globe ? kVK_Function : keyCode)
    }

    mutating func modifiersChanged(keyCode: Int, flags: CGEventFlags) -> PushToTalkHold.Action? {
        if keyCode == kVK_Function || keyCode == Self.globe {
            fnDown = flags.contains(.maskSecondaryFn)
        } else if !flags.contains(.maskSecondaryFn) {
            // A missed Fn release cannot stay latched: any later event without the flag clears it.
            fnDown = false
        }
        var held = Set(Self.modifiers.filter { flags.rawValue & $0.value.bit != 0 }.keys)
        if fnDown {
            held.insert(kVK_Function)
        }

        if let pressed = learning {
            defer { learningHeld = held }
            if spoiled {
                if held.isEmpty { spoiled = false }
            } else if held.isEmpty {
                releasing = false
                if pressed.count == 1, pressed.isSubset(of: [kVK_Shift, kVK_RightShift]) {
                    // Shift alone is held all the time while typing; every capital would start a dictation.
                    refusal = .alone(Self.name(of: pressed))
                    learning = []
                } else if !pressed.isEmpty {
                    keys = pressed
                    learning = nil
                }
            } else if held.isSuperset(of: learningHeld), !releasing {
                // Keys are still going down: the shortcut is exactly what is held now.
                refusal = nil
                learning = held
            } else if held.isSubset(of: learningHeld) {
                releasing = true
            } else {
                spoil(.staggered)
            }
            return nil
        }
        triggerDown = held.isSuperset(of: keys)
        return hold.modifiersChanged(triggerDown: triggerDown, alone: held == keys)
    }

    mutating func reset() -> PushToTalkHold.Action? {
        fnDown = false
        triggerDown = false
        learning = nil
        return hold.modifiersChanged(triggerDown: false, alone: false)
    }

    /// Another key or a click. Picking a shortcut ignores these.
    mutating func interrupt() -> PushToTalkHold.Action? {
        isLearning ? nil : hold.interrupt()
    }

    /// A key that is not a modifier was pressed while picking: whatever is held is not taken.
    mutating func keyPressedWhileLearning() {
        if isLearning { spoil(.otherKey) }
    }

    private mutating func spoil(_ reason: Refusal) {
        learning = []
        releasing = false
        refusal = reason
        spoiled = !learningHeld.isEmpty
    }

    mutating func thresholdReached() -> Bool {
        hold.thresholdReached()
    }
}

/// Decides what each press means: a hold, the two quick presses that lock a recording on, the
/// press that ends a locked recording, or Esc. It owns the timing and no side effects.
struct DictationGesture {
    /// What the app is doing when the event arrives.
    enum Capture {
        case idle, starting, recording, busy
    }

    enum Effect: Equatable {
        /// Start, or stop, the timer that calls `holdReached` after `holdThreshold`.
        case awaitHold, cancelHold
        case start(locked: Bool)
        /// Stop and transcribe. `paste` is false when another key ended the hold: copy instead.
        case finish(paste: Bool)
        case discard
        /// The hold ended before the microphone was live: discard, and say nothing was recorded.
        case missed
    }

    static let holdThreshold = 0.2
    /// The longest gap between the first release and the second press of a double press.
    static let doublePress = 0.4
    /// A hold let go sooner than this, before the microphone was live, was a slow tap and leaves
    /// quietly. Measured from the press itself.
    static let shortestHold = 0.35

    private(set) var locked = false
    private var lastTap = -Double.infinity
    private var pressBegan = 0.0
    // Whether the press now down began with nothing going on, so its release can count as a tap.
    private var fresh = false
    // A hold that reached its threshold while the last dictation was still finishing. It starts
    // as soon as that one is done, if the shortcut is still down.
    private var waiting = false

    /// `released` says the action came from letting go of the shortcut, not from another key.
    mutating func handle(_ action: PushToTalkHold.Action, released: Bool, capture: Capture,
                         secureInput: Bool, at time: Double) -> [Effect] {
        switch action {
        case .arm:
            fresh = capture == .idle && !locked
            if locked {
                locked = false
                switch capture {
                case .recording: return [.finish(paste: true)]
                // Pressed to finish before the microphone was live: nothing to paste, and it says so.
                case .starting: return [.missed]
                case .idle, .busy: return []
                }
            }
            if capture == .idle, !secureInput, time - lastTap < Self.doublePress {
                locked = true
                lastTap = -.infinity
                return [.start(locked: true)]
            }
            pressBegan = time
            return [.awaitHold]
        case .disarm:
            // A quick press and release on its own is the first half of a double press.
            // The press that ended a recording is not: its release may come after the transcript.
            lastTap = released && fresh && capture == .idle ? time : -.infinity
            fresh = false
            return [.cancelHold]
        case .finish:
            waiting = false
            switch capture {
            // Once the waveform and the begin cue have said "recording", the recording is kept.
            case .recording: return [.finish(paste: released)]
            // Let go after long enough to have spoken, but the microphone never came up: say so.
            // Another key ending the hold is not that: the shortcut was being used as a modifier.
            case .starting where released && time - pressBegan >= Self.shortestHold: return [.missed]
            case .starting: return [.discard]
            case .idle, .busy: return []
            }
        }
    }

    /// The hold timer fired with the shortcut still down.
    mutating func holdReached(capture: Capture) -> [Effect] {
        waiting = capture == .busy
        return capture == .idle ? [.start(locked: false)] : []
    }

    /// The last dictation is over. A hold that has been waiting for it starts now.
    mutating func freed() -> [Effect] {
        guard waiting else { return [] }
        waiting = false
        return [.start(locked: false)]
    }

    /// Esc discards any recording, held or locked.
    mutating func escape(capture: Capture) -> [Effect] {
        guard capture == .starting || capture == .recording else { return [] }
        locked = false
        return [.discard]
    }

    /// Any other key, modifier or click between two presses means they are not a double press.
    mutating func otherInput() {
        lastTap = -.infinity
    }

    /// The capture ended for a reason of its own (the cross, an error).
    mutating func ended() {
        locked = false
    }
}
