@main
struct ClipboardTests {
    static func main() {
        var copied = [String]()
        func copy(_ text: String) -> Bool {
            copied.append(text)
            return true
        }

        let pasted = TranscriptDelivery.deliver("first", alsoCopy: false, copy: copy) { text in
            precondition(text == "first")
            precondition(copied.isEmpty)
            return " first"
        }
        precondition(pasted == .pasted(alsoCopied: false))
        precondition(copied.isEmpty)

        let kept = TranscriptDelivery.deliver("second", alsoCopy: true, copy: copy) { text in
            precondition(copied.isEmpty)
            return " " + text
        }
        precondition(kept == .pasted(alsoCopied: true))
        precondition(copied == [" second"])

        let fallback = TranscriptDelivery.deliver("third", alsoCopy: false, copy: copy) { _ in nil }
        precondition(fallback == .copied)
        precondition(copied == [" second", "third"])

        let failed = TranscriptDelivery.deliver("fourth", alsoCopy: false, copy: { _ in false }) { _ in nil }
        precondition(failed == .failed("Could not copy the transcript to the clipboard."))
        let onlyPasted = TranscriptDelivery.deliver("fifth", alsoCopy: true, copy: { _ in false }) { $0 }
        precondition(onlyPasted == .failed("Transcript pasted, but could not be copied to the clipboard."))
        print("ClipboardTests passed")
    }
}
