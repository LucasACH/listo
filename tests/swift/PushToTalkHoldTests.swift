import Carbon.HIToolbox

@main
struct PushToTalkHoldTests {
    static func main() {
        var hold = PushToTalkHold()
        precondition(hold.modifiersChanged(triggerDown: true, alone: true) == .arm)
        precondition(hold.modifiersChanged(triggerDown: false, alone: false) == .disarm)
        precondition(!hold.thresholdReached())

        precondition(hold.modifiersChanged(triggerDown: true, alone: true) == .arm)
        precondition(hold.interrupt() == .disarm)
        precondition(hold.modifiersChanged(triggerDown: true, alone: true) == nil)
        precondition(!hold.thresholdReached())
        precondition(hold.modifiersChanged(triggerDown: false, alone: false) == nil)

        precondition(hold.modifiersChanged(triggerDown: true, alone: false) == nil)
        precondition(hold.modifiersChanged(triggerDown: true, alone: true) == nil)
        precondition(!hold.thresholdReached())
        precondition(hold.modifiersChanged(triggerDown: false, alone: false) == nil)

        precondition(hold.modifiersChanged(triggerDown: true, alone: true) == .arm)
        precondition(hold.modifiersChanged(triggerDown: true, alone: true) == nil)
        precondition(hold.thresholdReached())
        precondition(!hold.thresholdReached())
        precondition(hold.modifiersChanged(triggerDown: false, alone: false) == .finish)
        precondition(hold.modifiersChanged(triggerDown: false, alone: false) == nil)

        precondition(hold.modifiersChanged(triggerDown: true, alone: true) == .arm)
        precondition(hold.thresholdReached())
        precondition(hold.interrupt() == .finish)
        precondition(hold.modifiersChanged(triggerDown: false, alone: false) == nil)
        precondition(hold.modifiersChanged(triggerDown: true, alone: true) == .arm)
        precondition(hold.thresholdReached())
        precondition(hold.modifiersChanged(triggerDown: true, alone: false) == .finish)
        precondition(hold.modifiersChanged(triggerDown: false, alone: false) == nil)

        // Real keyboard events carry a bit per physical key next to the shared modifier flag.
        let fn = CGEventFlags.maskSecondaryFn
        let leftControl = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x1)
        let leftOption = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)
        let leftShift = CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x2)
        let leftCommand = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x8)
        let rightCommand = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10)

        var shortcut = PushToTalkShortcut()
        precondition(shortcut.name == "Fn")
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: fn) == .arm)
        precondition(shortcut.thresholdReached())
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: []) == .finish)

        precondition(shortcut.modifiersChanged(keyCode: 179, flags: fn) == .arm)
        precondition(shortcut.modifiersChanged(keyCode: 179, flags: []) == .disarm)

        // Other keys that set the Fn flag, and other modifiers on their own, never trigger.
        precondition(shortcut.modifiersChanged(keyCode: kVK_UpArrow, flags: fn) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: leftControl) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: [leftControl, fn]) == nil)
        precondition(!shortcut.thresholdReached())
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: fn) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: []) == nil)

        // Picking a shortcut takes every key held until all are released, and triggers nothing meanwhile.
        shortcut.learn()
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: leftControl) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Option, flags: [leftControl, leftOption]) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Option, flags: leftControl) == nil)
        precondition(shortcut.isLearning && shortcut.learningName == "Left Control + Left Option")
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: []) == nil)
        precondition(!shortcut.isLearning)
        precondition(shortcut.keys == [kVK_Control, kVK_Option])
        precondition(shortcut.name == "Left Control + Left Option")

        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: fn) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: []) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: leftControl) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Option, flags: [leftControl, leftOption]) == .arm)
        precondition(shortcut.thresholdReached())
        precondition(shortcut.modifiersChanged(keyCode: kVK_Option, flags: leftControl) == .finish)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: []) == nil)

        // An extra modifier spoils the chord until everything is released.
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: leftControl) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Command, flags: [leftControl, leftCommand]) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Option, flags: [leftControl, leftOption, leftCommand]) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Command, flags: [leftControl, leftOption]) == nil)
        precondition(!shortcut.thresholdReached())
        precondition(shortcut.reset() == nil)

        // Left and right keys are different keys, and the right one is not fooled by the left.
        shortcut = PushToTalkShortcut(keys: [kVK_RightCommand])
        precondition(shortcut.name == "Right Command")
        precondition(shortcut.modifiersChanged(keyCode: kVK_Command, flags: leftCommand) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Command, flags: []) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_RightCommand, flags: rightCommand) == .arm)
        precondition(shortcut.thresholdReached())
        precondition(shortcut.modifiersChanged(keyCode: kVK_Command, flags: [leftCommand, rightCommand]) == .finish)
        precondition(shortcut.modifiersChanged(keyCode: kVK_RightCommand, flags: leftCommand) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Command, flags: []) == nil)

        // Fn joins a chord like any other key.
        shortcut.learn()
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: leftControl) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: [leftControl, fn]) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: leftControl) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: []) == nil)
        precondition(shortcut.keys == [kVK_Control, kVK_Function])

        // A shortcut is only keys that were down together. A key added after another was let go
        // spoils the attempt until everything is up; then picking carries on, nothing saved.
        shortcut.learn()
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: leftControl) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Option, flags: [leftControl, leftOption]) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: leftOption) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Shift, flags: [leftOption, leftShift]) == nil)
        precondition(shortcut.refusal == .staggered && shortcut.learningName == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Option, flags: leftShift) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Shift, flags: []) == nil)
        precondition(shortcut.isLearning && shortcut.refusal == .staggered && shortcut.keys == [kVK_Control, kVK_Function])
        // So does one key swapped for another in a single event (a release that was missed).
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: leftControl) == nil)
        precondition(shortcut.refusal == nil && shortcut.learningName == "Left Control")
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: fn) == nil)
        precondition(shortcut.refusal == .staggered)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: []) == nil)
        precondition(shortcut.isLearning && shortcut.keys == [kVK_Control, kVK_Function])

        // A key that is not a modifier spoils what is held: Control, a letter, Control up saves
        // nothing. With nothing held it only says so. The next attempt is taken as usual.
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: leftControl) == nil)
        shortcut.keyPressedWhileLearning()
        precondition(shortcut.refusal == .otherKey && shortcut.learningName == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: []) == nil)
        precondition(shortcut.isLearning && shortcut.keys == [kVK_Control, kVK_Function])
        shortcut.keyPressedWhileLearning()
        precondition(shortcut.isLearning && shortcut.refusal == .otherKey)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Command, flags: leftCommand) == nil)
        shortcut.keyPressedWhileLearning()
        precondition(shortcut.modifiersChanged(keyCode: kVK_Command, flags: []) == nil)
        precondition(shortcut.isLearning)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: leftControl) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: [leftControl, fn]) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: leftControl) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: []) == nil)
        precondition(!shortcut.isLearning && shortcut.keys == [kVK_Control, kVK_Function])
        var idle = PushToTalkShortcut()
        idle.keyPressedWhileLearning()
        precondition(idle.refusal == nil && !idle.isLearning)

        // Other keys and clicks leave picking alone.
        shortcut.learn()
        precondition(shortcut.learningName == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Shift, flags: leftShift) == nil)
        precondition(shortcut.learningName == "Left Shift")
        precondition(shortcut.interrupt() == nil)
        precondition(shortcut.isLearning && shortcut.keys == [kVK_Control, kVK_Function])

        // Shift alone is refused, since typing holds it all day; picking carries on, and Shift
        // with another key, or any other key alone, is taken.
        shortcut.learn()
        precondition(shortcut.modifiersChanged(keyCode: kVK_Shift, flags: leftShift) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Shift, flags: []) == nil)
        precondition(shortcut.isLearning && shortcut.refusal == .alone("Left Shift") && shortcut.learningName == nil)
        precondition(shortcut.keys == [kVK_Control, kVK_Function])
        precondition(shortcut.modifiersChanged(keyCode: kVK_Shift, flags: leftShift) == nil)
        precondition(shortcut.refusal == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: [leftShift, leftControl]) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: []) == nil)
        precondition(!shortcut.isLearning && shortcut.name == "Left Control + Left Shift")
        shortcut.learn()
        precondition(shortcut.modifiersChanged(keyCode: kVK_RightCommand, flags: rightCommand) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_RightCommand, flags: []) == nil)
        precondition(!shortcut.isLearning && shortcut.name == "Right Command" && shortcut.refusal == nil)

        // The shortcut knows its own keys, so any other modifier can break a double press.
        precondition(shortcut.uses(keyCode: kVK_RightCommand) && !shortcut.uses(keyCode: kVK_Command))
        precondition(PushToTalkShortcut().uses(keyCode: 179) && !PushToTalkShortcut().uses(keyCode: kVK_Shift))

        // A missed Fn release is cleared by the next event that lacks the Fn flag.
        shortcut = PushToTalkShortcut()
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: fn) == .arm)
        precondition(shortcut.thresholdReached())
        precondition(shortcut.modifiersChanged(keyCode: kVK_Shift, flags: leftShift) == .finish)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Shift, flags: []) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: fn) == .arm)

        // One key of a chord can be pressed again while the others stay down. A double press
        // of a chord relies on this, so it is the rule, pinned here.
        shortcut = PushToTalkShortcut(keys: [kVK_Control, kVK_Option])
        precondition(shortcut.modifiersChanged(keyCode: kVK_Control, flags: leftControl) == nil)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Option, flags: [leftControl, leftOption]) == .arm)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Option, flags: leftControl) == .disarm)
        precondition(shortcut.modifiersChanged(keyCode: kVK_Option, flags: [leftControl, leftOption]) == .arm)
        precondition(shortcut.reset() == .disarm)

        // A reset while a hold is live finishes it, so a disabled event tap cannot strand a recording.
        shortcut = PushToTalkShortcut()
        precondition(shortcut.modifiersChanged(keyCode: kVK_Function, flags: fn) == .arm)
        precondition(shortcut.thresholdReached())
        precondition(shortcut.reset() == .finish)

        gestureTests()
        print("Push-to-talk tests passed.")
    }

    static func gestureTests() {
        typealias Effect = DictationGesture.Effect
        func press(_ gesture: inout DictationGesture, _ action: PushToTalkHold.Action, released: Bool = true,
                   _ capture: DictationGesture.Capture, secure: Bool = false, at time: Double) -> [Effect] {
            gesture.handle(action, released: released, capture: capture, secureInput: secure, at: time)
        }

        // A hold: the timer starts on press, recording starts at the threshold, release pastes.
        var gesture = DictationGesture()
        precondition(press(&gesture, .arm, .idle, at: 10) == [.awaitHold])
        precondition(gesture.holdReached(capture: .idle) == [.start(locked: false)])
        precondition(!gesture.locked)
        precondition(press(&gesture, .finish, .recording, at: 12) == [.finish(paste: true)])

        // Another key ends a hold without pasting; the transcript is copied instead.
        precondition(press(&gesture, .arm, .idle, at: 20) == [.awaitHold])
        precondition(gesture.holdReached(capture: .idle) == [.start(locked: false)])
        precondition(press(&gesture, .finish, released: false, .recording, at: 22) == [.finish(paste: false)])

        // Let go before the microphone is live and within 0.35 s of the press: a slow tap,
        // discarded quietly. Right at 0.35 s and after, it is reported instead of dropped.
        func startingHold(_ gesture: inout DictationGesture, at time: Double) {
            precondition(press(&gesture, .arm, .idle, at: time) == [.awaitHold])
            precondition(gesture.holdReached(capture: .idle) == [.start(locked: false)])
        }
        startingHold(&gesture, at: 30)
        precondition(press(&gesture, .finish, .starting, at: 30.34) == [.discard])
        startingHold(&gesture, at: 32)
        precondition(press(&gesture, .finish, .starting, at: 32.35) == [.missed])
        startingHold(&gesture, at: 34)
        precondition(press(&gesture, .finish, .starting, at: 36) == [.missed])
        // Another key ending the hold before the microphone is live is the shortcut used as a
        // modifier (Globe-E, Fn-Delete): quiet, however long it was held.
        startingHold(&gesture, at: 38)
        precondition(press(&gesture, .finish, released: false, .starting, at: 39) == [.discard])
        // Once the microphone is live the recording is kept, however short.
        startingHold(&gesture, at: 40)
        precondition(press(&gesture, .finish, .recording, at: 40.25) == [.finish(paste: true)])

        // A hold that reaches its threshold while the last dictation is still finishing waits
        // for it and starts the moment it is done.
        precondition(press(&gesture, .arm, .busy, at: 50) == [.awaitHold])
        precondition(gesture.holdReached(capture: .busy) == [])
        precondition(gesture.freed() == [.start(locked: false)])
        precondition(gesture.freed() == [])
        precondition(press(&gesture, .finish, .recording, at: 52) == [.finish(paste: true)])
        // Let go, or interrupted, before then: nothing starts later on its own.
        precondition(press(&gesture, .arm, .busy, at: 54) == [.awaitHold])
        precondition(gesture.holdReached(capture: .busy) == [])
        precondition(press(&gesture, .finish, .busy, at: 54.5) == [])
        precondition(gesture.freed() == [])
        // Nothing waits when nothing was held.
        precondition(gesture.holdReached(capture: .idle) == [.start(locked: false)])
        precondition(gesture.freed() == [])
        precondition(press(&gesture, .finish, .recording, at: 57) == [.finish(paste: true)])

        // Two quick presses lock; the next press pastes.
        precondition(press(&gesture, .arm, .idle, at: 60) == [.awaitHold])
        precondition(press(&gesture, .disarm, .idle, at: 60.1) == [.cancelHold])
        precondition(press(&gesture, .arm, .idle, at: 60.3) == [.start(locked: true)])
        precondition(gesture.locked)
        precondition(press(&gesture, .disarm, .starting, at: 60.4) == [.cancelHold])
        precondition(press(&gesture, .arm, .recording, at: 65) == [.finish(paste: true)])
        precondition(!gesture.locked)
        // That last press is not the first half of another double press.
        precondition(press(&gesture, .disarm, .busy, at: 65.1) == [.cancelHold])
        precondition(press(&gesture, .arm, .idle, at: 65.3) == [.awaitHold])
        precondition(press(&gesture, .disarm, .idle, at: 65.4) == [.cancelHold])

        // Nor is it when the transcript arrives before the finishing key is let go.
        precondition(press(&gesture, .arm, .idle, at: 66.9) == [.awaitHold])
        precondition(press(&gesture, .disarm, .idle, at: 67) == [.cancelHold])
        precondition(press(&gesture, .arm, .idle, at: 67.2) == [.start(locked: true)])
        precondition(press(&gesture, .disarm, .recording, at: 67.3) == [.cancelHold])
        precondition(press(&gesture, .arm, .recording, at: 68) == [.finish(paste: true)])
        precondition(press(&gesture, .disarm, .idle, at: 68.3) == [.cancelHold])
        precondition(press(&gesture, .arm, .idle, at: 68.5) == [.awaitHold])
        precondition(press(&gesture, .disarm, .idle, at: 69) == [.cancelHold])
        gesture.otherInput()
        // A press that began while the last capture was winding down is not a tap either.
        precondition(press(&gesture, .arm, .busy, at: 69.1) == [.awaitHold])
        precondition(press(&gesture, .disarm, .idle, at: 69.2) == [.cancelHold])
        precondition(press(&gesture, .arm, .idle, at: 69.4) == [.awaitHold])
        precondition(press(&gesture, .disarm, released: false, .idle, at: 69.5) == [.cancelHold])

        // Too slow, a key or click in between, or secure input: not a double press.
        precondition(press(&gesture, .arm, .idle, at: 66) == [.awaitHold])
        precondition(press(&gesture, .disarm, .idle, at: 70) == [.cancelHold])
        precondition(press(&gesture, .arm, .idle, at: 70.2) == [.start(locked: true)])
        gesture.ended()
        precondition(press(&gesture, .disarm, .idle, at: 80) == [.cancelHold])
        gesture.otherInput()
        precondition(press(&gesture, .arm, .idle, at: 80.2) == [.awaitHold])
        precondition(press(&gesture, .disarm, released: false, .idle, at: 80.3) == [.cancelHold])
        precondition(press(&gesture, .arm, .idle, at: 80.4) == [.awaitHold])
        precondition(press(&gesture, .disarm, .idle, at: 80.5) == [.cancelHold])
        precondition(press(&gesture, .arm, .idle, secure: true, at: 80.6) == [.awaitHold])

        // A third press before the microphone is live has nothing to paste, and says so.
        precondition(press(&gesture, .arm, .idle, at: 89.9) == [.awaitHold])
        precondition(press(&gesture, .disarm, .idle, at: 90) == [.cancelHold])
        precondition(press(&gesture, .arm, .idle, at: 90.2) == [.start(locked: true)])
        precondition(press(&gesture, .arm, .starting, at: 90.4) == [.missed])
        precondition(!gesture.locked)

        // Esc discards a held recording and a locked one, and is nothing otherwise.
        precondition(gesture.escape(capture: .idle) == [])
        precondition(gesture.escape(capture: .busy) == [])
        precondition(gesture.escape(capture: .starting) == [.discard])
        precondition(gesture.escape(capture: .recording) == [.discard])
        precondition(press(&gesture, .arm, .idle, at: 99.9) == [.awaitHold])
        precondition(press(&gesture, .disarm, .idle, at: 100) == [.cancelHold])
        precondition(press(&gesture, .arm, .idle, at: 100.2) == [.start(locked: true)])
        precondition(gesture.escape(capture: .recording) == [.discard])
        precondition(!gesture.locked)
    }
}
