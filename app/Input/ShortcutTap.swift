import ApplicationServices
import Foundation

/// The session-wide event tap that sees the shortcut, Esc and clicks. It can keep an event from
/// other apps, so macOS waits for its answer before any other app gets a key or a click: while
/// its callback is not answering, the whole Mac's input waits.
///
/// So the tap is serviced on a thread of its own, never the main thread, and its callback only
/// copies the event, asks the `ShortcutGate` whether to keep it, and hands the copy to the main
/// thread. Nothing it does can wait on the app, another process or the main thread being free.
///
/// Losing Accessibility is watched for on a queue of its own as well, so the tap is taken down
/// within a second (a quarter of one during a dictation) whatever the main thread is doing,
/// including while a menu or a dialog is open.
final class ShortcutTap {
    /// What the tap saw, copied out of the event on the tap's thread.
    struct Event {
        let type: CGEventType
        let keyCode: Int
        let flags: CGEventFlags
        let location: CGPoint
        /// When the tap saw it, in system uptime.
        let time: Double
    }

    enum Stop {
        /// Accessibility was taken away.
        case revoked
        /// macOS kept turning the tap off for answering too slowly.
        case timedOut
        /// The tap went away by itself.
        case failed
    }

    let gate = ShortcutGate()
    private let onEvent: (Event) -> Void
    private let onStop: (ShortcutTap, Stop) -> Void
    // Set once by `start`, before anything else can see them.
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: DispatchSourceTimer?
    private let watchQueue = DispatchQueue(label: "Listo shortcut watch", qos: .userInitiated)
    // The watch queue's alone.
    private var timeouts = TapTimeouts()
    // The main thread's alone.
    private var watchingClosely = false
    // Turning the tap on and taking it down happen under this lock, so a stop always wins.
    private let lock = NSLock()
    private var stopped = false
    private var runLoop: CFRunLoop?

    /// Creates the tap and starts its thread, or returns nil when macOS does not allow it.
    /// Events and the stop arrive on the main queue.
    static func install(onEvent: @escaping (Event) -> Void,
                        onStop: @escaping (ShortcutTap, Stop) -> Void) -> ShortcutTap? {
        let shortcutTap = ShortcutTap(onEvent: onEvent, onStop: onStop)
        return shortcutTap.start() ? shortcutTap : nil
    }

    private init(onEvent: @escaping (Event) -> Void, onStop: @escaping (ShortcutTap, Stop) -> Void) {
        self.onEvent = onEvent
        self.onStop = onStop
    }

    private func start() -> Bool {
        let mask = [CGEventType.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            .reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        // A tap that can alter events, which Accessibility allows: Esc that discards a recording
        // is kept from the app in front. Every other event passes through untouched.
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: { _, type, event, context in
            Unmanaged<ShortcutTap>.fromOpaque(context!).takeUnretainedValue().receive(type, event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        // Out of the event path until its thread is there to answer.
        CGEvent.tapEnable(tap: tap, enable: false)
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        self.tap = tap
        self.source = source
        let timer = DispatchSource.makeTimerSource(queue: watchQueue)
        timer.setEventHandler { [weak self] in self?.check() }
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        self.timer = timer
        // The thread keeps this object alive until the tap is gone, so the callback's
        // unretained pointer stays good.
        let thread = Thread { [self] in run(tap, source) }
        thread.name = "Listo shortcut tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        timer.resume()
        return true
    }

    private func run(_ tap: CFMachPort, _ source: CFRunLoopSource) {
        let loop = CFRunLoopGetCurrent()!
        CFRunLoopAddSource(loop, source, .defaultMode)
        lock.lock()
        runLoop = loop
        if !stopped { CGEvent.tapEnable(tap: tap, enable: true) }
        lock.unlock()
        // Returns when stopped, and at once when the source is gone, which is also what a port
        // that died by itself looks like.
        while CFRunLoopRunInMode(.defaultMode, 60, false) != .finished, !isStopped {}
        stop(.failed)
    }

    /// The callback, on the tap's thread. It decides from the gate alone and never waits.
    private func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // The tap is already out of the event path; whether it goes back in is decided
            // off this thread, after a check that may have to wait on macOS.
            watchQueue.async { [self] in disabled(type) }
        }
        let seen = Event(type: type, keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)),
                         flags: event.flags, location: event.location,
                         time: ProcessInfo.processInfo.systemUptime)
        let swallow = gate.swallows(type, keyCode: seen.keyCode)
        if gate.isOpen {
            DispatchQueue.main.async { [onEvent] in onEvent(seen) }
        }
        return swallow ? nil : Unmanaged.passUnretained(event)
    }

    /// Checks four times a second instead of once while `closely`: during a dictation, when a
    /// stalled tap would be noticed first.
    func watch(closely: Bool) {
        guard closely != watchingClosely else { return }
        watchingClosely = closely
        let interval = closely ? 0.25 : 1
        timer?.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(closely ? 25 : 100))
    }

    /// Checks access now, and turns the tap back on if macOS had turned it off and access is
    /// still there.
    func recheck() {
        watchQueue.async { [self] in
            check()
            enable()
        }
    }

    /// Takes the tap out of the event path for good: turned off, its port invalidated, its source
    /// removed and its thread ended. Safe from any thread, and more than once. `why` is reported
    /// to the main queue, the first time only.
    func stop(_ why: Stop? = nil) {
        gate.close()
        lock.lock()
        let first = !stopped
        stopped = true
        let loop = runLoop
        lock.unlock()
        guard first else { return }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        // Removes it from the thread's run loop, which then returns.
        if let source { CFRunLoopSourceInvalidate(source) }
        if let loop { CFRunLoopStop(loop) }
        timer?.cancel()
        if let why { DispatchQueue.main.async { [self] in onStop(self, why) } }
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    // MARK: Watch queue

    private func check() {
        if !Self.permitted() { stop(.revoked) }
    }

    private func disabled(_ type: CGEventType) {
        guard !isStopped else { return }
        let timedOut = type == .tapDisabledByTimeout
        Log.write(timedOut ? "macOS turned the shortcut tap off: it answered too slowly"
                           : "macOS turned the shortcut tap off for user input")
        // Never back on without access: a tap that cannot be served holds up all input.
        guard Self.permitted() else { return stop(.revoked) }
        if timedOut, !timeouts.allowsRetry(at: ProcessInfo.processInfo.systemUptime) {
            return stop(.timedOut)
        }
        enable()
    }

    private func enable() {
        lock.lock()
        defer { lock.unlock() }
        if !stopped, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// Whether macOS still lets this app tap events. After Listo is removed from the Accessibility
    /// list, AXIsProcessTrusted goes on answering yes for the life of the process, and a tap left
    /// running stalls every key and click. Creating a tap is the check that does not lie; this
    /// one asks for no events at all, so it is never in the event path and costs nothing.
    static func permitted() -> Bool {
        guard AXIsProcessTrusted(),
              let probe = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
                                            options: .defaultTap, eventsOfInterest: 0,
                                            callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
                                            userInfo: nil) else { return false }
        CGEvent.tapEnable(tap: probe, enable: false)
        CFMachPortInvalidate(probe)
        return true
    }
}
