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

        precondition(Focus.canInsert(role: kAXTextFieldRole, subrole: nil, editable: false, secureInput: false))
        precondition(Focus.canInsert(role: kAXTextAreaRole, subrole: nil, editable: false, secureInput: false))
        precondition(!Focus.canInsert(role: nil, subrole: nil, editable: false, secureInput: false))
        precondition(!Focus.canInsert(role: kAXStaticTextRole, subrole: nil, editable: false, secureInput: false))
        precondition(!Focus.canInsert(role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole, editable: true,
                                      secureInput: false))
        precondition(!Focus.canInsert(role: kAXTextFieldRole, subrole: nil, editable: false, secureInput: true))
        precondition(!Focus.canInsert(role: kAXTextFieldRole, subrole: "AXSearchField", editable: false, secureInput: true))
        // A search box with suggestions, such as YouTube's, is a combo box.
        precondition(Focus.canInsert(role: kAXComboBoxRole, subrole: nil, editable: false, secureInput: false))
        // Any element whose selected text can be replaced is an editor, whatever its role.
        precondition(Focus.canInsert(role: kAXGroupRole, subrole: nil, editable: true, secureInput: false))
        precondition(!Focus.canInsert(role: "AXWebArea", subrole: nil, editable: false, secureInput: false))
        precondition(!Focus.canInsert(role: kAXComboBoxRole, subrole: nil, editable: true, secureInput: true))
        print("FocusTests passed")
    }
}
