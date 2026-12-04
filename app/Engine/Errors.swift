import Foundation

/// Setup failed. The engine cannot work until something changes.
struct DictationError: Error {
    var problem = Problem.failed
    let message: String

    init(_ message: String, _ problem: Problem = .failed) {
        self.message = message
        self.problem = problem
    }
}

/// One capture failed. The warm session can serve the next one.
struct CaptureError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// The tmux server or Claude Code is gone. The session must be replaced.
struct SessionLost: Error {}

/// tmux refused a command.
struct TmuxError: Error {
    let message: String
}

struct CaptureCancelled: Error {}

func monotonic() -> Double {
    ProcessInfo.processInfo.systemUptime
}

func pause(_ seconds: Double) {
    Thread.sleep(forTimeInterval: seconds)
}
