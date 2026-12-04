import Foundation

/// The user's choices, kept in the app's defaults. The keys are the ones earlier versions wrote,
/// so a rebuild keeps every setting.
enum Settings {
    private static let defaults = UserDefaults.standard
    private static let keys = ["shortcut", "silent", "keepInClipboard", "useHeadsetMic", "inputUID", "inputName"]

    /// Brings over the choices made under Dictation Button, this app's earlier name and bundle ID,
    /// once. A choice already made under the new name wins.
    static func adoptEarlierName() {
        guard !defaults.bool(forKey: "adoptedEarlierName") else { return }
        defaults.set(true, forKey: "adoptedEarlierName")
        guard let earlier = UserDefaults(suiteName: "local.dictation-button.poc") else { return }
        for key in keys where defaults.object(forKey: key) == nil {
            if let value = earlier.object(forKey: key) { defaults.set(value, forKey: key) }
        }
    }

    /// Whether this is the first time Listo runs for this user. An install that already has
    /// choices of its own, or of the app's earlier name, is not new.
    static var isFirstLaunch: Bool {
        get {
            guard defaults.object(forKey: "launched") == nil else { return false }
            return defaults.object(forKey: "adoptedEarlierName") == nil
                && keys.allSatisfy { defaults.object(forKey: $0) == nil }
        }
        set { defaults.set(!newValue, forKey: "launched") }
    }

    /// Whether a dictation has ever produced words on this Mac.
    static var hasDictated: Bool {
        get { defaults.bool(forKey: "dictated") }
        set { defaults.set(newValue, forKey: "dictated") }
    }

    /// The push-to-talk shortcut's key codes, or nil for the default shortcut.
    static var shortcutKeys: Set<Int>? {
        get { (defaults.array(forKey: "shortcut") as? [Int]).map(Set.init) }
        set { defaults.set(newValue?.sorted(), forKey: "shortcut") }
    }

    static var playsSounds: Bool {
        get { !defaults.bool(forKey: "silent") }
        set { defaults.set(!newValue, forKey: "silent") }
    }

    /// Whether a transcript stays on the clipboard after it is pasted.
    static var alsoCopies: Bool {
        get { defaults.bool(forKey: "keepInClipboard") }
        set { defaults.set(newValue, forKey: "keepInClipboard") }
    }

    /// Whether Automatic keeps Bluetooth headphones out of the headset profile.
    static var keepsHeadsetQuality: Bool {
        get { !defaults.bool(forKey: "useHeadsetMic") }
        set { defaults.set(!newValue, forKey: "useHeadsetMic") }
    }

    /// The microphone picked in the menu, or nil for Automatic. The name is kept so an unplugged
    /// choice can still be shown by name.
    static var chosenInput: MenuInput? {
        get {
            defaults.string(forKey: "inputUID").map {
                MenuInput(uid: $0, name: defaults.string(forKey: "inputName") ?? "Microphone")
            }
        }
        set {
            defaults.set(newValue?.uid, forKey: "inputUID")
            defaults.set(newValue?.name, forKey: "inputName")
        }
    }
}
