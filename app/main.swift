import AppKit

// The menu-bar app. A write to a helper that has quit must fail, not kill the app.
signal(SIGPIPE, SIG_IGN)
// The same executable is the engine that keeps Claude Code warm, when the app starts it as one.
if CommandLine.arguments.dropFirst().first == "--engine" { Engine.run() }
let app = NSApplication.shared
let listo = Listo()
app.delegate = listo
app.run()
