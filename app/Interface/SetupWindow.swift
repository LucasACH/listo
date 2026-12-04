import AppKit

/// The one window Listo has: what it needs, what is in place, and a button for whatever is not.
/// It opens on the first launch, whenever Listo is opened while it is already running (the menu
/// bar mark can be hidden behind the notch or by a full menu bar), and from the menu.
final class SetupWindow: NSObject, NSWindowDelegate {
    var onCommand: ((SetupButton.Command) -> Void)?
    var onClose: (() -> Void)?

    private var window: NSWindow?
    private var shown = [SetupStep]()
    private let stack = NSStackView()
    private let heading = NSTextField(labelWithString: "")
    private static let width: CGFloat = 440
    /// Two opaque grays, one step and two steps below the step's name. The secondary label color
    /// drew as strong as the name in these fields, so the levels are set by hand: the detail, and
    /// the quieter text (asides, finished steps, the footer), kept near 4.5:1 so it stays readable.
    /// Increase Contrast gets stronger grays, as the system colors do.
    private static let detailColor = gray(light: 0.32, dark: 0.72, lightHigh: 0.2, darkHigh: 0.85)
    private static let quietColor = gray(light: 0.44, dark: 0.62, lightHigh: 0.3, darkHigh: 0.75)

    private static func gray(light: CGFloat, dark: CGFloat, lightHigh: CGFloat, darkHigh: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua,
                                               .accessibilityHighContrastDarkAqua]) {
            case .darkAqua: NSColor(white: dark, alpha: 1)
            case .accessibilityHighContrastAqua: NSColor(white: lightHigh, alpha: 1)
            case .accessibilityHighContrastDarkAqua: NSColor(white: darkHigh, alpha: 1)
            default: NSColor(white: light, alpha: 1)
            }
        }
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show(_ steps: [SetupStep]) {
        if window == nil { build() }
        update(steps)
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    /// Redraws only when something changed, so a button under the pointer is not replaced mid-click.
    func update(_ steps: [SetupStep]) {
        guard window != nil, steps != shown else { return }
        shown = steps
        heading.stringValue = SetupModel.title(steps)
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for step in steps { stack.addArrangedSubview(row(step)) }
        window?.layoutIfNeeded()
        if let content = window?.contentView {
            window?.setContentSize(content.fittingSize)
        }
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    private func build() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Listo"
        window.isReleasedWhenClosed = false
        window.delegate = self

        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        let note = NSTextField(wrappingLabelWithString:
            "Listo lives in the menu bar. If you cannot see it there, open Listo again to get this window.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = Self.quietColor
        let done = NSButton(title: "Done", target: self, action: #selector(donePressed))
        done.keyEquivalent = "\r"
        let footer = NSStackView(views: [note, done])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 16
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        done.setContentHuggingPriority(.required, for: .horizontal)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        let column = NSStackView(views: [heading, stack, footer])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 20
        column.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 20, right: 24)
        column.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: content.topAnchor),
            column.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            column.widthAnchor.constraint(equalToConstant: Self.width),
            stack.widthAnchor.constraint(equalToConstant: Self.width - 48),
            footer.widthAnchor.constraint(equalToConstant: Self.width - 48),
        ])
        window.contentView = content
        self.window = window
    }

    private func row(_ step: SetupStep) -> NSView {
        let mark: NSView
        switch step.state {
        case .checking:
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            mark = spinner
        case .done, .todo:
            let done = step.state == .done
            let image = NSImageView(image: NSImage(
                systemSymbolName: done ? "checkmark.circle.fill" : "circle",
                accessibilityDescription: done ? "Done" : "To do") ?? NSImage())
            image.symbolConfiguration = .init(pointSize: 18, weight: .regular)
            image.contentTintColor = done ? .systemGreen : .tertiaryLabelColor
            mark = image
        }
        mark.translatesAutoresizingMaskIntoConstraints = false
        mark.widthAnchor.constraint(equalToConstant: 24).isActive = true

        // One weight of emphasis per row: the name. What is already done steps back, so the eye
        // lands on what is left.
        let done = step.state == .done
        let title = NSTextField(labelWithString: step.title)
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        title.textColor = done ? .secondaryLabelColor : .labelColor
        let detail = NSTextField(wrappingLabelWithString: step.detail)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = done ? Self.quietColor : Self.detailColor
        detail.isSelectable = true
        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        var last: NSView = detail
        if let aside = step.note {
            let note = NSTextField(wrappingLabelWithString: aside)
            note.font = .systemFont(ofSize: 11)
            note.textColor = Self.quietColor
            note.isSelectable = true
            note.widthAnchor.constraint(equalToConstant: Self.width - 48 - 34).isActive = true
            text.addArrangedSubview(note)
            text.setCustomSpacing(6, after: detail)
            last = note
        }
        if !step.buttons.isEmpty {
            let buttons = NSStackView(views: step.buttons.map { button in
                let control = CommandButton(title: button.title, target: self, action: #selector(buttonPressed))
                control.command = button.command
                control.controlSize = .small
                control.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                return control
            })
            buttons.orientation = .horizontal
            buttons.spacing = 6
            text.addArrangedSubview(buttons)
            text.setCustomSpacing(8, after: last)
        }
        let row = NSStackView(views: [mark, text])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 10
        detail.widthAnchor.constraint(equalToConstant: Self.width - 48 - 34).isActive = true
        return row
    }

    @objc private func buttonPressed(_ sender: CommandButton) {
        if let command = sender.command { onCommand?(command) }
    }

    @objc private func donePressed() {
        close()
    }

    private final class CommandButton: NSButton {
        var command: SetupButton.Command?
    }
}
