import Foundation

/// The line protocol between the app and its engine process: requests on standard input, one
/// JSON event per line on standard output.
enum Channel {
    static func emit(_ state: String, _ fields: [String: Any] = [:]) {
        // The engine has no run loop to drain what JSONSerialization autoreleases, and a capture
        // emits a level every 80 ms.
        autoreleasepool { send(state, fields) }
    }

    private static func send(_ state: String, _ fields: [String: Any]) {
        var event = fields
        event["state"] = state
        guard var line = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]) else { return }
        line.append(UInt8(ascii: "\n"))
        line.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = write(STDOUT_FILENO, bytes.baseAddress! + sent, bytes.count - sent)
                if count <= 0 { break }
                sent += count
            }
        }
    }
}

/// The app closed the engine's standard input: it has quit, or wants the engine to.
struct EndOfInput: Error {}

/// Requests from the app, read on a thread of their own so a capture can poll for them.
final class Commands {
    private var pending = [String]()
    private var closed = false
    private let changed = NSCondition()

    init() {
        Thread.detachNewThread { [self] in
            // This thread runs for the engine's life: drain what each request autoreleases.
            while let line = readLine() {
                let request = autoreleasepool { line.trimmingCharacters(in: .whitespacesAndNewlines) }
                changed.lock()
                pending.append(request)
                changed.signal()
                changed.unlock()
            }
            changed.lock()
            closed = true
            changed.signal()
            changed.unlock()
        }
    }

    /// The next request, or "" when none arrives in time. With no timeout it waits for one.
    func receive(timeout: Double? = nil) throws -> String {
        changed.lock()
        defer { changed.unlock() }
        let limit = timeout.map { Date(timeIntervalSinceNow: $0) }
        while pending.isEmpty && !closed {
            if let limit {
                if !changed.wait(until: limit) { break }
            } else {
                changed.wait()
            }
        }
        if !pending.isEmpty { return pending.removeFirst() }
        if closed { throw EndOfInput() }
        return ""
    }

    /// Sleeps without consuming a request, so a queued "start" is never lost.
    func wait(_ timeout: Double) throws {
        changed.lock()
        defer { changed.unlock() }
        let limit = Date(timeIntervalSinceNow: timeout)
        while !(closed && pending.isEmpty) {
            if !changed.wait(until: limit) { return }
        }
        throw EndOfInput()
    }
}
