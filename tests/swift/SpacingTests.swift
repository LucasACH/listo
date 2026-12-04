@main
struct SpacingTests {
    static func main() {
        // After a sentence or a word, the next dictation starts with a space.
        precondition(Spacing.joined("Next one.", after: ".") == " Next one.")
        precondition(Spacing.joined("next", after: "d") == " next")
        precondition(Spacing.joined("Next", after: "!") == " Next")
        // At the start of a field, or where the app does not say, nothing changes.
        precondition(Spacing.joined("Hello.", after: nil) == "Hello.")
        // Whitespace or an opening bracket or quote already separates it.
        precondition(Spacing.joined("Next", after: " ") == "Next")
        precondition(Spacing.joined("Next", after: "\n") == "Next")
        precondition(Spacing.joined("aside", after: "(") == "aside")
        precondition(Spacing.joined("quote", after: "“") == "quote")
        // Punctuation that closes something attaches to what came before.
        precondition(Spacing.joined(", then more.", after: "d") == ", then more.")
        precondition(Spacing.joined(".", after: "d") == ".")
        precondition(Spacing.joined(" already spaced", after: "d") == " already spaced")
        precondition(Spacing.joined("", after: "d") == "")
        print("SpacingTests passed")
    }
}
