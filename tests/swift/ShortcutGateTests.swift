import Carbon.HIToolbox
import Dispatch

@main
struct ShortcutGateTests {
    static func main() {
        let gate = ShortcutGate()
        // Nothing is kept while no dictation is under way.
        precondition(gate.isOpen)
        precondition(!gate.escapeDiscards)
        precondition(!gate.swallows(.keyDown, keyCode: kVK_Escape))

        // During one, Esc is kept, and only Esc going down.
        gate.escapeDiscards = true
        precondition(gate.swallows(.keyDown, keyCode: kVK_Escape))
        precondition(!gate.swallows(.keyUp, keyCode: kVK_Escape))
        precondition(!gate.swallows(.flagsChanged, keyCode: kVK_Escape))
        precondition(!gate.swallows(.keyDown, keyCode: kVK_ANSI_A))
        precondition(!gate.swallows(.keyDown, keyCode: kVK_Return))
        precondition(!gate.swallows(.leftMouseDown, keyCode: 0))
        precondition(!gate.swallows(.tapDisabledByTimeout, keyCode: kVK_Escape))
        precondition(!gate.swallows(.tapDisabledByUserInput, keyCode: kVK_Escape))

        gate.escapeDiscards = false
        precondition(!gate.swallows(.keyDown, keyCode: kVK_Escape))

        // A gate being taken down lets everything through, whatever the main thread says after.
        gate.escapeDiscards = true
        gate.close()
        precondition(!gate.isOpen)
        precondition(!gate.swallows(.keyDown, keyCode: kVK_Escape))
        gate.escapeDiscards = true
        precondition(!gate.swallows(.keyDown, keyCode: kVK_Escape))
        gate.close()
        precondition(!gate.isOpen)

        // The tap's thread reads while the main thread writes: every answer is one the state allowed.
        let shared = ShortcutGate()
        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            for step in 0..<20_000 {
                if worker == 0 {
                    shared.escapeDiscards = step % 2 == 0
                } else {
                    precondition(!shared.swallows(.keyDown, keyCode: kVK_ANSI_A))
                    _ = shared.swallows(.keyDown, keyCode: kVK_Escape)
                }
            }
        }
        shared.escapeDiscards = true
        precondition(shared.swallows(.keyDown, keyCode: kVK_Escape))

        // A tap that times out now and then is turned back on; one that keeps timing out is not.
        var timeouts = TapTimeouts()
        precondition(timeouts.allowsRetry(at: 100))
        precondition(timeouts.allowsRetry(at: 130))
        precondition(!timeouts.allowsRetry(at: 150))
        precondition(!timeouts.allowsRetry(at: 155))

        // Spread out over more than the window, they never add up.
        var rare = TapTimeouts()
        for minute in 0..<10 {
            precondition(rare.allowsRetry(at: Double(minute) * TapTimeouts.window))
        }
        // Only the last window counts: the third within one is the limit.
        var pair = TapTimeouts()
        precondition(pair.allowsRetry(at: 0))
        precondition(pair.allowsRetry(at: 59))
        precondition(pair.allowsRetry(at: 119))
        precondition(pair.allowsRetry(at: 120))
        precondition(!pair.allowsRetry(at: 121))
        print("Shortcut gate tests passed.")
    }
}
