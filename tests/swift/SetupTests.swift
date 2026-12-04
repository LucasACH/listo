import Foundation

@main
struct SetupTests {
    static func main() throws {
        let home = "/Users/ana"

        // Offered where a download leaves the app, never where it belongs or in a developer's checkout.
        for path in ["/private/var/folders/x/T/AppTranslocation/1234/d/Listo.app", "/Volumes/Listo/Listo.app",
                     "/Users/ana/Downloads/Listo.app", "/Users/ana/Downloads/Listo 2/Listo.app"] {
            precondition(Relocation.shouldOffer(bundlePath: path, home: home), path)
        }
        for path in ["/Applications/Listo.app", "/Users/ana/Applications/Listo.app", "/Applications/Tools/Listo.app",
                     "/Users/ana/Code/listo/Listo.app", "/Users/ana/Desktop/Listo.app", "/Users/ana/Code/listo/.build/out/Listo"] {
            precondition(!Relocation.shouldOffer(bundlePath: path, home: home), path)
        }
        precondition(Relocation.destination(home: home) { _ in true } == "/Applications")
        precondition(Relocation.destination(home: home) { _ in false } == "/Users/ana/Applications")

        // A real move: into a folder that does not exist yet, then over an older copy, with the
        // download's quarantine mark gone from the app and from what is inside it.
        let manager = FileManager.default
        let work = NSTemporaryDirectory() + "listo-setup-tests-\(getpid())"
        defer { try? manager.removeItem(atPath: work) }
        let source = work + "/Downloads/Listo.app"
        try manager.createDirectory(atPath: source + "/Contents/MacOS", withIntermediateDirectories: true)
        try "new".write(toFile: source + "/Contents/MacOS/Listo", atomically: true, encoding: .utf8)
        let mark = Array("0081;00000000;Safari;".utf8)
        for path in [source, source + "/Contents/MacOS/Listo"] {
            precondition(setxattr(path, "com.apple.quarantine", mark, mark.count, 0, 0) == 0)
        }
        let apps = work + "/Applications"
        let first = try Relocation.install(from: source, into: apps)
        precondition(first == apps + "/Listo.app")
        let installed = try String(contentsOfFile: first + "/Contents/MacOS/Listo", encoding: .utf8)
        precondition(installed == "new")
        for path in [first, first + "/Contents/MacOS/Listo"] {
            precondition(getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) < 0, "quarantine left on \(path)")
        }
        try "newer".write(toFile: source + "/Contents/MacOS/Listo", atomically: true, encoding: .utf8)
        try "stale".write(toFile: first + "/Contents/MacOS/old-file", atomically: true, encoding: .utf8)
        let second = try Relocation.install(from: source, into: apps)
        let replaced = try String(contentsOfFile: second + "/Contents/MacOS/Listo", encoding: .utf8)
        precondition(replaced == "newer")
        precondition(!manager.fileExists(atPath: second + "/Contents/MacOS/old-file"))
        let kept = try manager.contentsOfDirectory(atPath: apps)
        precondition(kept == ["Listo.app"])
        // An older download does not replace a newer installed copy; anything unreadable is replaced.
        func bundle(_ name: String, version: String?) throws -> String {
            let path = work + "/\(name)/Listo.app"
            try manager.createDirectory(atPath: path + "/Contents", withIntermediateDirectories: true)
            if let version {
                NSDictionary(dictionary: ["CFBundleVersion": version]).write(toFile: path + "/Contents/Info.plist", atomically: true)
            }
            return path
        }
        let old = try bundle("old", version: "1.9.0"), new = try bundle("new", version: "1.10.0")
        precondition(Relocation.isOlder(old, than: new))
        precondition(!Relocation.isOlder(new, than: old))
        precondition(!Relocation.isOlder(new, than: new))
        let broken = try bundle("broken", version: nil)
        precondition(!Relocation.isOlder(old, than: broken))
        precondition(!Relocation.isOlder(old, than: work + "/nowhere/Listo.app"))

        // The source is left as it was: the download is the user's to throw away.
        precondition(manager.fileExists(atPath: source + "/Contents/MacOS/Listo"))

        // Each fix is a script that /bin/bash accepts, finds Claude Code where its installers
        // put it, and runs the one command that fixes the problem.
        let workspace = "/Users/ana/Library/Application Support/Listo/it's here"
        for problem in Problem.allCases {
            let script = ClaudeFix.script(for: problem, workspace: workspace)
            precondition(script.hasPrefix("#!/bin/bash\n"))
            precondition(script.contains("export PATH='\(NSHomeDirectory())/.local/bin:"))
            let path = work + "/fix-\(problem.rawValue).command"
            try script.write(toFile: path, atomically: true, encoding: .utf8)
            let check = Process()
            check.executableURL = URL(fileURLWithPath: "/bin/bash")
            check.arguments = ["-n", path]
            try check.run()
            check.waitUntilExit()
            precondition(check.terminationStatus == 0, "bash rejects the \(problem) script")
        }
        let install = ClaudeFix.script(for: .needsClaude, workspace: workspace)
        // The installer is downloaded and checked before it runs, never piped, so a failed download cannot pass for an install.
        precondition(install.contains("curl -fsSL https://claude.ai/install.sh -o \"$file\""))
        precondition(!install.contains("| bash"))
        precondition(install.contains("install_claude && command -v claude >/dev/null || {"))
        let update = ClaudeFix.script(for: .needsUpdate, workspace: workspace)
        precondition(update.contains("install_claude && command -v claude >/dev/null || {") && !update.contains("| bash"))
        // Installing ends inside Claude Code, in Listo's own folder, so sign-in and first-run
        // questions are answered in the same sitting. The folder's quote is escaped.
        precondition(install.contains("cd '/Users/ana/Library/Application Support/Listo/it'\\''s here' && exec claude"))
        precondition(ClaudeFix.script(for: .needsSignIn, workspace: workspace).contains("claude auth login --claudeai"))
        precondition(ClaudeFix.script(for: .needsUpdate, workspace: workspace).contains("claude update"))
        precondition(ClaudeFix.script(for: .needsAttention, workspace: workspace).contains("exec claude"))

        // The install script run for real, with curl and claude stubbed so nothing touches the network
        // or the real installer. The script puts the home's .local/bin first, so the stubs go there.
        let stubHome = work + "/stub-home"
        let stubs = stubHome + "/.local/bin"
        try manager.createDirectory(atPath: stubs, withIntermediateDirectories: true)
        try manager.createDirectory(atPath: stubHome + "/workspace", withIntermediateDirectories: true)
        func stub(_ name: String, _ body: String) throws {
            let path = stubs + "/" + name
            try ("#!/bin/bash\n" + body + "\n").write(toFile: path, atomically: true, encoding: .utf8)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        struct Outcome { let status: Int32, claudeRan: Bool, installerRan: Bool }
        func runInstall(curl: String, problem: Problem) throws -> Outcome {
            for marker in ["claude-ran", "installer-ran"] { try? manager.removeItem(atPath: stubHome + "/" + marker) }
            try stub("curl", curl)
            // `claude update` fails so the update script falls back to the installer; anything else is marked.
            try stub("claude", "[ \"$1\" = update ] && exit 1; touch \"$HOME/claude-ran\"")
            let path = work + "/run-install.command"
            try ClaudeFix.script(for: problem, workspace: stubHome + "/workspace", home: stubHome)
                .write(toFile: path, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [path]
            process.environment = ["HOME": stubHome, "PATH": "/usr/bin:/bin", "TERM": "dumb", "TMPDIR": work + "/"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return Outcome(status: process.terminationStatus,
                           claudeRan: manager.fileExists(atPath: stubHome + "/claude-ran"),
                           installerRan: manager.fileExists(atPath: stubHome + "/installer-ran"))
        }
        // curl writes `body` where -o says, then exits with `status`.
        func curl(writing body: String?, status: Int) -> String {
            "while [ $# -gt 0 ]; do [ \"$1\" = -o ] && out=\"$2\"; shift; done; "
                + (body.map { "echo '\($0)' > \"$out\"; " } ?? "") + "exit \(status)"
        }
        let touch = "touch \"$HOME/installer-ran\""
        for (name, stubbed) in [("fails", curl(writing: nil, status: 22)), ("is offline", curl(writing: nil, status: 6)),
                                ("outputs nothing", curl(writing: nil, status: 0)),
                                ("is cut short", curl(writing: touch, status: 18))] {
            for problem in [Problem.needsClaude, .needsUpdate] {
                let outcome = try runInstall(curl: stubbed, problem: problem)
                precondition(outcome.status != 0, "\(problem) script exits 0 when curl \(name)")
                precondition(!outcome.installerRan, "\(problem) script runs a download that failed: curl \(name)")
                precondition(!outcome.claudeRan, "claude ran after curl \(name)")
            }
        }
        for problem in [Problem.needsClaude, .needsUpdate] {
            let good = try runInstall(curl: curl(writing: touch, status: 0), problem: problem)
            precondition(good.installerRan, "\(problem) script does not run a good download")
            precondition(good.claudeRan == (problem == .needsClaude), "\(problem) script ends in the wrong place")
            precondition(good.status == 0, "\(problem) script fails after a good download")
        }

        print("Setup tests passed.")
    }
}
