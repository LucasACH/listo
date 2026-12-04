import ApplicationServices

@main
struct FocusTests {
    static func main() {
        let original = AXUIElementCreateApplication(100)
        let same = AXUIElementCreateApplication(100)
        let different = AXUIElementCreateApplication(101)
        precondition(Focus.matches(original, same))
        precondition(!Focus.matches(original, different))
        precondition(!Focus.matches(original, nil))

        precondition(Focus.canInsert(role: kAXTextFieldRole, subrole: nil, secureInput: false))
        precondition(Focus.canInsert(role: kAXTextAreaRole, subrole: nil, secureInput: false))
        precondition(!Focus.canInsert(role: nil, subrole: nil, secureInput: false))
        precondition(!Focus.canInsert(role: kAXStaticTextRole, subrole: nil, secureInput: false))
        precondition(!Focus.canInsert(role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole,
                                      secureInput: false))
        precondition(!Focus.canInsert(role: kAXTextFieldRole, subrole: nil, secureInput: true))
        precondition(!Focus.canInsert(role: kAXTextFieldRole, subrole: "AXSearchField", secureInput: true))
        print("FocusTests passed")
    }
}
