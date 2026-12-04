/// The Claude.ai account Claude Code is signed in to, as `claude auth status` reports it. It is
/// the user's own, shown only in their own menu: never logged, never sent anywhere.
struct ClaudeAccount: Equatable {
    let email: String
    /// The subscription, such as "max" or "pro", when Claude Code names one.
    let plan: String?

    /// Reads it from the auth status, or from the engine's ready event, which carries the same fields.
    init?(email: Any?, plan: Any?) {
        guard let email = email as? String, !email.isEmpty else { return nil }
        self.email = email
        self.plan = (plan as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}
