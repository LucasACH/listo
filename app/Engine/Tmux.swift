import Foundation

/// A tmux control-mode client. A command costs microseconds instead of a process spawn.
final class TmuxClient {
    /// tmux answers in microseconds. Silence this long means the server is gone.
    private static let replyTimeout = 5.0

    private let process = Process()
    private let input: FileHandle
    private let output: Int32
    private var buffer = Data()

    init(tmux: [String], environment: [String: String]) throws {
        let commands = Pipe()
        let replies = Pipe()
        process.executableURL = URL(fileURLWithPath: tmux[0])
        process.arguments = Array(tmux.dropFirst()) + ["-C", "attach"]
        process.environment = environment
        process.standardInput = commands
        process.standardOutput = replies
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw SessionLost()
        }
        input = commands.fileHandleForWriting
        output = replies.fileHandleForReading.fileDescriptor
        // Keep the reading end alive for as long as the client.
        self.replies = replies
        // Do not stream every redraw to this client.
        _ = try? run("refresh-client", "-f", "no-output")
    }

    private let replies: Pipe

    private func line(_ deadline: Double) throws -> Data {
        while true {
            if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                return line
            }
            let remaining = deadline - monotonic()
            guard remaining > 0 else { throw SessionLost() }
            var descriptor = pollfd(fd: output, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32((remaining * 1000).rounded(.up)))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { throw SessionLost() }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let count = read(output, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw SessionLost() }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }

    /// Runs one tmux command and returns what it printed.
    @discardableResult
    func run(_ arguments: String...) throws -> String {
        try run(arguments)
    }

    @discardableResult
    func run(_ arguments: [String]) throws -> String {
        let command = arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            .joined(separator: " ") + "\n"
        do {
            try input.write(contentsOf: Data(command.utf8))
        } catch {
            throw SessionLost()
        }
        let deadline = monotonic() + Self.replyTimeout
        let space = UInt8(ascii: " ")
        // Replies from this client carry flag 1. Skip notifications and the attach reply.
        var number = Data()
        while true {
            let fields = try line(deadline).split(separator: space, omittingEmptySubsequences: false)
            guard let first = fields.first else { continue }
            if first.elementsEqual(Data("%exit".utf8)) { throw SessionLost() }
            if first.elementsEqual(Data("%begin".utf8)), fields.count == 4, fields[3].elementsEqual(Data("1".utf8)) {
                number = Data(fields[2])
                break
            }
        }
        var reply = [Data]()
        while true {
            let line = try line(deadline)
            let fields = line.split(separator: space, omittingEmptySubsequences: false)
            if fields.count == 4, fields[2].elementsEqual(number) {
                let failed = fields[0].elementsEqual(Data("%error".utf8))
                if failed || fields[0].elementsEqual(Data("%end".utf8)) {
                    let text = String(decoding: Data(reply.joined(separator: Data("\n".utf8))), as: UTF8.self)
                    if failed { throw TmuxError(message: text) }
                    return text
                }
            }
            reply.append(line)
        }
    }

    func close() {
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
    }
}
