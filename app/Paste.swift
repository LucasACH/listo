import AppKit
import Carbon.HIToolbox

/// The exact editor Listo is allowed to insert a transcript into.
struct PasteTarget {
    private static let messagingTimeout: Float = 0.25
    private let pid: pid_t
    private let field: AXUIElement

    /// Why the last lookup or insertion found nowhere to put the transcript, for the log. Says
    /// what the app reported, never anything typed. Main thread only.
    private(set) static var miss: String?

    static func focused() -> Self? {
        miss = nil
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            miss = "no app in front"
            return nil
        }
        guard pid != getpid(), let field = editor(in: pid) else { return nil }
        guard field.selection != nil else {
            miss = "the focused editor reports no cursor"
            return nil
        }
        return Self(pid: pid, field: field)
    }

    private static func editor(in pid: pid_t) -> AXUIElement? {
        guard AXIsProcessTrusted() else { miss = "Accessibility is not granted"; return nil }
        guard !IsSecureEventInputEnabled() else { miss = "secure input is on"; return nil }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            miss = "another app came to the front"
            return nil
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        guard let field = app.element(kAXFocusedUIElementAttribute) else {
            miss = "the app reports no focused element"
            wake(app)
            return nil
        }
        AXUIElementSetMessagingTimeout(field, messagingTimeout)

        let role = field.value(kAXRoleAttribute) as? String
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &value)
        let subrole: String?
        switch result {
        case .success:
            guard let reported = value as? String else { return nil }
            subrole = reported
        case .noValue, .attributeUnsupported:
            // Ordinary editable fields may have no subrole.
            subrole = nil
        default:
            miss = "the focused element did not answer (\(result.rawValue))"
            return nil
        }
        var settable = DarwinBoolean(false)
        let editable = AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &settable)
            == .success && settable.boolValue
        guard Focus.canInsert(role: role, subrole: subrole, editable: editable,
                              secureInput: IsSecureEventInputEnabled()) else {
            miss = "the focused element is not an editor (\(role ?? "no role")\(subrole.map { "/" + $0 } ?? ""))"
            return nil
        }
        return field
    }

    /// Chromium and Electron apps (Dia, Chrome, Slack…) describe their web content only once an
    /// accessibility client asks them to, and until then report no focused element at all. This
    /// asks. The tree is built a moment later, so the caller looks for the editor again when the
    /// shortcut is released. Apps that do not know the attribute ignore it.
    private static func wake(_ app: AXUIElement) {
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// Replaces the selection on the recorded editor and returns the text it accepted.
    func insert(_ transcript: String) -> String? {
        Self.miss = nil
        guard let editor = Self.editor(in: pid) else { return nil }
        guard Focus.matches(field, editor) else {
            Self.miss = "focus moved to another element"
            return nil
        }
        guard let selection = editor.selection else {
            Self.miss = "the editor reports no cursor"
            return nil
        }

        let text = Spacing.joined(transcript, after: editor.character(before: selection.location))
        // Looking up spacing may take time. Confirm the target and selection again immediately
        // before addressing the editor itself.
        guard let current = Self.editor(in: pid), Focus.matches(field, current),
              let latest = current.selection, latest.location == selection.location,
              latest.length == selection.length,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              !IsSecureEventInputEnabled() else {
            if Self.miss == nil { Self.miss = "focus or the selection changed while spacing was looked up" }
            return nil
        }

        let attribute = kAXSelectedTextAttribute as CFString
        var settable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(current, attribute, &settable) == .success, settable.boolValue {
            let before = current.value(kAXValueAttribute) as? String
            if AXUIElementSetAttributeValue(current, attribute, text as CFString) == .success,
               Self.changed(current, from: before) {
                return text
            }
        }
        // Chromium and Electron fields (browsers, Slack, VS Code…) report the write as done and
        // drop it. They do take ⌘V.
        return paste(text) ? text : nil
    }

    /// Whether the field's text moved on from `before` after a write. Native fields update at
    /// once; the short wait covers apps that apply the write a moment later, so they are not
    /// pasted into twice. A field that never reports its text is taken at its word.
    private static func changed(_ field: AXUIElement, from before: String?) -> Bool {
        guard let before else { return true }
        let deadline = Date(timeIntervalSinceNow: 0.15)
        repeat {
            if (field.value(kAXValueAttribute) as? String) != before { return true }
            usleep(25_000)
        } while Date() < deadline
        return false
    }

    /// Sends ⌘V to the recorded editor, with the transcript borrowed onto the clipboard, when
    /// that editor still has focus. Says whether it did.
    private func paste(_ text: String) -> Bool {
        guard CGPreflightPostEventAccess() else {
            Self.miss = "the editor dropped the write and Listo may not send ⌘V"
            return false
        }
        guard let current = Self.editor(in: pid), Focus.matches(field, current) else {
            if Self.miss == nil { Self.miss = "the editor dropped the write and focus moved before ⌘V" }
            return false
        }
        let strokes = [true, false].compactMap {
            CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: $0)
        }
        guard strokes.count == 2, let restore = Clipboard.borrow(for: text) else {
            Self.miss = "the clipboard could not be borrowed for ⌘V"
            return false
        }
        for stroke in strokes {
            stroke.flags = .maskCommand
            stroke.postToPid(pid)
        }
        // The clipboard comes back once the app reads the transcript; this is the fallback for an
        // app that never does.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: restore)
        return true
    }
}

enum Focus {
    static func matches(_ recorded: AXUIElement, _ current: AXUIElement?) -> Bool {
        guard let current else { return false }
        return CFEqual(recorded, current)
    }

    /// Text fields and areas, and combo boxes: a web search box with suggestions (YouTube, Google…)
    /// is a combo box. Beyond those roles, an element that lets its selected text be replaced is an
    /// editor whatever it calls itself, which covers rich web editors with unusual roles.
    private static let editorRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]

    static func canInsert(role: String?, subrole: String?, editable: Bool, secureInput: Bool) -> Bool {
        guard !secureInput, subrole != kAXSecureTextFieldSubrole else { return false }
        return editable || role.map(editorRoles.contains) == true
    }
}

private extension AXUIElement {
    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success ? value : nil
    }

    func element(_ attribute: String) -> AXUIElement? {
        guard let value = value(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    var selection: CFRange? {
        guard let value = value(kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range),
              range.location >= 0, range.location != NSNotFound, range.length >= 0 else { return nil }
        return range
    }

    func character(before location: Int) -> Character? {
        guard location > 0 else { return nil }
        // Ask for the character beside the cursor. Some fields only answer with their whole value.
        var before = CFRange(location: location - 1, length: 1)
        if let wanted = AXValueCreate(.cfRange, &before) {
            var text: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                self, kAXStringForRangeParameterizedAttribute as CFString, wanted, &text) == .success,
               let last = (text as? String)?.last {
                return last
            }
        }
        guard let text = value(kAXValueAttribute) as? String else { return nil }
        let utf16 = text.utf16
        guard let end = utf16.index(utf16.startIndex, offsetBy: location, limitedBy: utf16.endIndex),
              let index = end.samePosition(in: text), index > text.startIndex else { return nil }
        return text[text.index(before: index)]
    }
}

/// A transcript pasted right after other text gets a space in between, so stopping and dictating
/// again after "Done." does not run into "Done.Next". No space goes after whitespace or an opening
/// bracket or quote, or before punctuation that closes a sentence or clause.
enum Spacing {
    private static let opening: Set<Character> = ["(", "[", "{", "\"", "'", "“", "‘", "«", "¿", "¡", "/", "@", "#"]
    private static let closing: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "”", "’", "»", "…", "%"]

    static func joined(_ text: String, after previous: Character?) -> String {
        guard let previous, let first = text.first,
              !previous.isWhitespace, !opening.contains(previous),
              !first.isWhitespace, !closing.contains(first) else { return text }
        return " " + text
    }
}

enum TranscriptDelivery {
    /// Inserts first. The clipboard is only used when the user wants a copy or insertion failed.
    static func deliver(_ transcript: String, alsoCopy: Bool, copy: (String) -> Bool = copyToClipboard,
                        insert: (String) -> String?) -> DictationStatus {
        let inserted = insert(transcript)
        if inserted != nil, !alsoCopy { return .pasted(alsoCopied: false) }

        guard copy(inserted ?? transcript) else {
            return .failed(inserted == nil ? "Could not copy the transcript to the clipboard."
                                          : "Transcript pasted, but could not be copied to the clipboard.")
        }
        return inserted == nil ? .copied : .pasted(alsoCopied: true)
    }

    private static func copyToClipboard(_ text: String) -> Bool {
        Clipboard.copy(text)
    }
}

/// The ⌘V fallback passes the transcript through the pasteboard briefly. It is marked transient
/// and concealed (nspasteboard.org convention) so clipboard managers skip it, and the user's
/// previous clipboard comes back as soon as the target app has read the transcript.
///
/// Everything here runs on the main thread, as do the timers and pasteboard callbacks that drive
/// it, so the one piece of shared state needs no lock. The pasteboard is a parameter only so tests
/// can use a private one.
enum Clipboard {
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// A pasteboard's contents as data, item by item and type by type in the owner's order. Fresh
    /// items are built from it on restore: an item already written to a pasteboard cannot be
    /// written again.
    private typealias Contents = [[(NSPasteboard.PasteboardType, Data)]]

    /// The paste whose restore is still to come: the user's own contents, and the change Listo
    /// made over them. A paste that follows before that restore inherits the user's contents
    /// rather than saving Listo's own transcript as if it were the user's, and only the latest
    /// paste restores. Once the pasteboard shows anything else, the user copied over it and the
    /// borrow is void.
    private final class Borrow {
        let pasteboard: NSPasteboard
        let saved: Contents
        let changeCount: Int
        /// Held for as long as the transcript may be asked for: the pasteboard holds it weakly.
        let source: LazyText

        init(_ pasteboard: NSPasteboard, saved: Contents, changeCount: Int, source: LazyText) {
            self.pasteboard = pasteboard
            self.saved = saved
            self.changeCount = changeCount
            self.source = source
        }
    }

    private static var outstanding: Borrow?

    /// Leaves `text` on the pasteboard for the user to keep. It replaces the user's clipboard just
    /// as it would with no paste in flight: a pending restore leaves it alone.
    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        if outstanding?.pasteboard.name == pasteboard.name { outstanding = nil }
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Writes `text` for one paste and returns a closure that restores the user's contents.
    /// The text is served on demand, so the restore also runs on its own shortly after the
    /// target app reads it; the returned closure is the fallback for an app that never reads.
    /// Restoring twice, or after a later paste took over, does nothing.
    static func borrow(for text: String, on pasteboard: NSPasteboard = .general) -> (() -> Void)? {
        dispatchPrecondition(condition: .onQueue(.main))
        let saved: Contents
        if let earlier = outstanding, earlier.pasteboard.name == pasteboard.name,
           earlier.changeCount == pasteboard.changeCount {
            saved = earlier.saved
        } else {
            saved = (pasteboard.pasteboardItems ?? []).map { item in
                item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
            }
        }
        outstanding = nil
        let source = LazyText(text)
        let item = NSPasteboardItem()
        item.setDataProvider(source, forTypes: [.string])
        item.setData(Data(), forType: transient)
        item.setData(Data(), forType: concealed)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            put(saved, on: pasteboard)
            return nil
        }
        let borrow = Borrow(pasteboard, saved: saved, changeCount: pasteboard.changeCount, source: source)
        outstanding = borrow
        let restore = { giveBack(borrow) }
        source.onRead = { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: restore) }
        return restore
    }

    /// Restores the user's contents now if a paste is still waiting to. For quitting: the saved
    /// contents live only in this process.
    static func restoreOutstanding() {
        dispatchPrecondition(condition: .onQueue(.main))
        if let borrow = outstanding { giveBack(borrow) }
    }

    /// The one place a borrow ends, so it ends once however many restores were scheduled for it.
    private static func giveBack(_ borrow: Borrow) {
        // The provider and the restore closure hold each other until now.
        defer { borrow.source.onRead = nil }
        guard outstanding === borrow else { return }
        outstanding = nil
        // Leave the pasteboard alone if the user copied over the transcript in the meantime.
        guard borrow.pasteboard.changeCount == borrow.changeCount else { return }
        put(borrow.saved, on: borrow.pasteboard)
    }

    private static func put(_ contents: Contents, on pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let items = contents.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }

    /// Hands the transcript to whichever app asks for it, and says when one did.
    private final class LazyText: NSObject, NSPasteboardItemDataProvider {
        let text: String
        var onRead: (() -> Void)?

        init(_ text: String) { self.text = text }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                        provideDataForType type: NSPasteboard.PasteboardType) {
            item.setString(text, forType: type)
            onRead?()
            onRead = nil
        }
    }
}
