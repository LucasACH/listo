import Carbon.HIToolbox
import os

/// What the shortcut's event tap decides by itself, on its own thread, for every key and click:
/// whether to keep the event from other apps. The main thread sets it as a dictation starts and
/// ends; the tap only reads it, so its answer never waits on anything but this lock, which is
/// never held for more than a read or a write.
final class ShortcutGate: @unchecked Sendable {
    private struct State {
        var discarding = false
        var open = true
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Whether Esc now discards a dictation, and so is kept from the app in front.
    var escapeDiscards: Bool {
        get { state.withLock { $0.discarding } }
        set { state.withLock { $0.discarding = newValue } }
    }

    /// False once the tap is being taken down: from then on every event passes untouched, and
    /// nothing the tap saw is acted on.
    var isOpen: Bool { state.withLock { $0.open } }

    func close() {
        state.withLock { $0.open = false }
    }

    /// Whether to keep this event from other apps. Only Esc during a dictation is ever kept.
    func swallows(_ type: CGEventType, keyCode: Int) -> Bool {
        guard type == .keyDown, keyCode == kVK_Escape else { return false }
        return state.withLock { $0.open && $0.discarding }
    }
}

/// When macOS turns the tap off for answering too slowly, it is turned back on, but not for
/// ever: a tap that keeps timing out is holding up every key and click on the Mac each time, so
/// after a few in a short while it is taken down and the shortcut stops instead.
struct TapTimeouts {
    static let limit = 3
    static let window = 60.0

    private var recent = [Double]()

    /// Counts a timeout at `time`, and returns whether the tap may be turned back on.
    mutating func allowsRetry(at time: Double) -> Bool {
        recent = recent.filter { time - $0 < Self.window } + [time]
        return recent.count < Self.limit
    }
}
