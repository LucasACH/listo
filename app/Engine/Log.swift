import Foundation

/// A small log in ~/Library/Logs/Listo, for the question "why did it not work on my Mac?".
/// It records what failed, and facts about what Claude Code's screen showed (which known parts of
/// it were there, and how big), never its text: the prompt on that screen holds what was just
/// dictated. The one exception is the screen of a Claude Code that is still starting up, before
/// anything has been dictated into it. Never a transcript, and never an email address: Claude
/// Code's startup screens and its auth status can show the account's.
/// Callers keep to this; nothing here can tell dictated words from any others.
enum Log {
    /// LISTO_LOG_DIR moves it, so that tests leave the real log alone.
    static let directory = ProcessInfo.processInfo.environment["LISTO_LOG_DIR"]
        ?? NSHomeDirectory() + "/Library/Logs/Listo"
    static let path = directory + "/listo.log"
    private static let limit = 512 * 1024
    private static let lock = NSLock()

    static func write(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        let manager = FileManager.default
        try? manager.createDirectory(atPath: directory, withIntermediateDirectories: true)
        if let size = (try? manager.attributesOfItem(atPath: path))?[.size] as? Int, size > limit {
            try? manager.removeItem(atPath: path + ".1")
            try? manager.moveItem(atPath: path, toPath: path + ".1")
        }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = Data("\(stamp) [\(getpid())] \(redacted(message))\n".utf8)
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            manager.createFile(atPath: path, contents: line)
        }
    }

    /// The message with every email address in it replaced.
    static func redacted(_ message: String) -> String {
        message.replacingOccurrences(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
                                     with: "<email>", options: .regularExpression)
    }
}
