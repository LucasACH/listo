/// What stands between the user and dictation on Claude Code's side, named so the app can offer
/// the fix itself instead of only describing it.
enum Problem: String, Equatable, CaseIterable {
    /// Claude Code is not on this Mac, or cannot run.
    case needsClaude
    /// Claude Code is here but too old to dictate with.
    case needsUpdate
    /// Nobody is signed in to Claude Code with a Claude.ai account.
    case needsSignIn
    /// Claude Code is asking something only the user can answer before it shows a prompt.
    case needsAttention
    /// Anything else. The message says what happened.
    case failed

    /// What the menu calls the problem, or nil for one with no fix to offer.
    var headline: String? {
        switch self {
        case .needsClaude: "Claude Code Is Not Installed"
        case .needsUpdate: "Claude Code Needs an Update"
        case .needsSignIn: "Sign In to Claude Code"
        case .needsAttention: "Claude Code Needs You"
        case .failed: nil
        }
    }

    /// The command that fixes it. Each one opens Terminal with the right command already typed.
    var fix: String? {
        switch self {
        case .needsClaude: "Install Claude Code…"
        case .needsUpdate: "Update Claude Code…"
        case .needsSignIn: "Sign In…"
        case .needsAttention: "Open Claude Code…"
        case .failed: nil
        }
    }
}
