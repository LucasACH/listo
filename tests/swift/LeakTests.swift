import Foundation

@main
struct LeakTests {
    /// The memory macOS charges this process, as Activity Monitor shows it.
    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS, "task_info failed: \(result)")
        return info.phys_footprint
    }

    static func main() throws {
        // A capture's polls, run as the engine runs them: a plain loop on a thread with no run
        // loop and no pool around it. What they autorelease is freed only by their own pools.
        let work = NSTemporaryDirectory() + "listo-leak-tests-\(getpid())"
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: work) }
        let path = work + "/voice.log"
        FileManager.default.createFile(atPath: path, contents: Data())
        let log = try VoiceLog(path: path)
        // About 4 KB, the size of a screen Claude Code shows.
        let screen = String(repeating: "─", count: 120) + "\n❯ \n" + String(repeating: "─", count: 120)
            + "\n" + String(repeating: "word ", count: 600)

        // Each poll emits a level, which goes to standard output. It is sent to /dev/null meanwhile
        // so the test's own output stays readable.
        fflush(stdout)
        let saved = dup(STDOUT_FILENO)
        let null = open("/dev/null", O_WRONLY)
        precondition(saved >= 0 && null >= 0)
        dup2(null, STDOUT_FILENO)
        close(null)

        let polls = 20_000
        let before = footprint()
        for _ in 0..<polls {
            log.read()
            _ = Voice.promptReady(screen)
            _ = Voice.level(screen)
            Channel.emit("level", ["level": 0.5])
        }
        let grown = Int64(footprint()) - Int64(before)

        dup2(saved, STDOUT_FILENO)
        close(saved)

        // Unpooled, these polls grew by about 88 MB; pooled, by under 1 MB. The limit leaves room
        // for a noisy machine while still catching a leak of a few KB per poll.
        let megabytes = Double(grown) / 1_048_576
        let summary = String(format: "%.1f MB over %d polls", megabytes, polls)
        precondition(megabytes < 20, "A capture's polls leak: grew \(summary)")
        print("Leak tests passed (\(summary)).")
    }
}
