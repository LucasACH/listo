import AppKit

/// Runs against a private pasteboard, never the user's own clipboard.
@main
struct ClipboardBorrowTests {
    static let pasteboard = NSPasteboard.withUniqueName()
    static let custom = NSPasteboard.PasteboardType("com.example.listo-test")

    /// The user's clipboard before dictating: text plus a type only some app understands.
    static func copyOriginal() {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString("original", forType: .string)
        item.setData(Data([1, 2, 3]), forType: custom)
        pasteboard.writeObjects([item])
    }

    static func showsOriginal() -> Bool {
        pasteboard.pasteboardItems?.count == 1
            && pasteboard.string(forType: .string) == "original"
            && pasteboard.data(forType: custom) == Data([1, 2, 3])
    }

    /// What the user sees on the clipboard, with no transcript marked transient left behind.
    static func shows(_ text: String) -> Bool {
        pasteboard.string(forType: .string) == text
            && !(pasteboard.types ?? []).contains(.init("org.nspasteboard.TransientType"))
    }

    static func main() {
        defer { pasteboard.releaseGlobally() }

        // One paste: the transcript is served, then the clipboard comes back.
        copyOriginal()
        let only = Clipboard.borrow(for: "first", on: pasteboard)!
        precondition(pasteboard.string(forType: .string) == "first")
        only()
        precondition(showsOriginal())

        // Back to back: the second paste comes before the first restore. Whichever restore runs
        // last, the user's clipboard comes back, not the first transcript.
        copyOriginal()
        var first = Clipboard.borrow(for: "first", on: pasteboard)!
        var second = Clipboard.borrow(for: "second", on: pasteboard)!
        precondition(pasteboard.string(forType: .string) == "second")
        first()
        precondition(pasteboard.string(forType: .string) == "second")
        second()
        precondition(showsOriginal())
        copyOriginal()
        first = Clipboard.borrow(for: "first", on: pasteboard)!
        second = Clipboard.borrow(for: "second", on: pasteboard)!
        let third = Clipboard.borrow(for: "third", on: pasteboard)!
        third()
        first()
        second()
        precondition(showsOriginal())

        // The user copies between the two pastes: that copy is what comes back.
        copyOriginal()
        first = Clipboard.borrow(for: "first", on: pasteboard)!
        pasteboard.clearContents()
        pasteboard.setString("copied", forType: .string)
        second = Clipboard.borrow(for: "second", on: pasteboard)!
        first()
        second()
        precondition(shows("copied"))

        // The user copies after the last paste: no restore takes it back.
        copyOriginal()
        first = Clipboard.borrow(for: "first", on: pasteboard)!
        pasteboard.clearContents()
        pasteboard.setString("copied", forType: .string)
        first()
        precondition(shows("copied"))

        // A transcript copied to keep, while a paste is in flight, survives that paste's restore,
        // and a later paste puts it back as the user's clipboard.
        copyOriginal()
        first = Clipboard.borrow(for: "first", on: pasteboard)!
        precondition(Clipboard.copy("kept", to: pasteboard))
        first()
        precondition(shows("kept"))
        second = Clipboard.borrow(for: "second", on: pasteboard)!
        second()
        precondition(shows("kept"))

        // The second paste fails, as deliver handles it: restore at once, then copy to keep.
        copyOriginal()
        first = Clipboard.borrow(for: "first", on: pasteboard)!
        second = Clipboard.borrow(for: "second", on: pasteboard)!
        second()
        precondition(showsOriginal())
        precondition(Clipboard.copy("second", to: pasteboard))
        first()
        precondition(shows("second"))

        // An empty clipboard comes back empty, with no transcript left on it.
        pasteboard.clearContents()
        first = Clipboard.borrow(for: "first", on: pasteboard)!
        second = Clipboard.borrow(for: "second", on: pasteboard)!
        first()
        second()
        precondition(pasteboard.pasteboardItems?.isEmpty ?? true)

        // Reading the transcript restores the clipboard on its own, shortly after.
        copyOriginal()
        first = Clipboard.borrow(for: "first", on: pasteboard)!
        precondition(pasteboard.string(forType: .string) == "first")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        precondition(showsOriginal())
        first()
        precondition(showsOriginal())

        // Quitting with a paste in flight: the clipboard comes back at once, and the restores
        // still to run change nothing, not even after the user copies again.
        copyOriginal()
        first = Clipboard.borrow(for: "first", on: pasteboard)!
        second = Clipboard.borrow(for: "second", on: pasteboard)!
        Clipboard.restoreOutstanding()
        precondition(showsOriginal())
        let restored = pasteboard.changeCount
        first()
        second()
        Clipboard.restoreOutstanding()
        precondition(showsOriginal() && pasteboard.changeCount == restored)

        // Quitting just after the app read the transcript, before the restore that read set off.
        copyOriginal()
        first = Clipboard.borrow(for: "first", on: pasteboard)!
        precondition(pasteboard.string(forType: .string) == "first")
        Clipboard.restoreOutstanding()
        precondition(showsOriginal())
        pasteboard.clearContents()
        pasteboard.setString("copied", forType: .string)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        first()
        precondition(shows("copied"))

        // Quitting after the user copied over the transcript leaves that copy alone.
        copyOriginal()
        first = Clipboard.borrow(for: "first", on: pasteboard)!
        pasteboard.clearContents()
        pasteboard.setString("copied", forType: .string)
        Clipboard.restoreOutstanding()
        precondition(shows("copied"))
        first()
        precondition(shows("copied"))

        // Quitting with nothing borrowed touches nothing.
        copyOriginal()
        let untouched = pasteboard.changeCount
        Clipboard.restoreOutstanding()
        precondition(showsOriginal() && pasteboard.changeCount == untouched)
        print("ClipboardBorrowTests passed")
    }
}
