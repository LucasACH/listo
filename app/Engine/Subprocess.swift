import Foundation

/// Runs a short command to its end and keeps what it printed.
enum Subprocess {
    struct Result {
        /// The exit status; -1 if it could not start, -2 if it ran out of time.
        let status: Int32
        let output: String
        let error: String
    }

    static func run(_ command: [String], environment: [String: String], timeout: Double,
                    directory: String? = nil) -> Result {
        let process = Process()
        let output = Pipe(), error = Pipe()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = error
        if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        guard (try? process.run()) != nil else { return Result(status: -1, output: "", error: "could not start") }
        // Both pipes are drained while the command runs, so a chatty one cannot fill a pipe and stall.
        var printed = Data(), complained = Data()
        let done = DispatchGroup()
        for (pipe, keep) in [(output, 0), (error, 1)] {
            done.enter()
            DispatchQueue.global().async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if keep == 0 { printed = data } else { complained = data }
                done.leave()
            }
        }
        // A daemon the command leaves behind (the tmux server) can keep the pipes open after it
        // exits, so the wait is for the command first and the pipes only briefly after.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            return Result(status: -2, output: "", error: "timed out")
        }
        if done.wait(timeout: .now() + 1) == .timedOut {
            return Result(status: process.terminationStatus, output: "", error: "")
        }
        return Result(status: process.terminationStatus,
                      output: String(decoding: printed, as: UTF8.self),
                      error: String(decoding: complained, as: UTF8.self))
    }
}
