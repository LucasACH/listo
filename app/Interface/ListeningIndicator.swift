import AppKit

private let pillHeight: CGFloat = 32
private let listeningWidth: CGFloat = 104
// A locked recording widens the capsule to fit a cross and a tick.
private let lockedWidth: CGFloat = 148
// Processing and the result need room for one mark only.
private let compactWidth: CGFloat = 56
// Clear space around the capsule for the spring to move in. It is transparent, so clicks pass through.
private let inset: CGFloat = 8
private let barCount = 13
private let barWidth: CGFloat = 3
private let barGap: CGFloat = 3
// A live microphone never draws less than a short bar, so silence is a row of ticks.
private let restHeight: CGFloat = 4
private let maxHeight: CGFloat = 18
// Three dots wait in the small capsule until the microphone is live.
private let dotCount = 3
private let dotSize: CGFloat = 6
private let dotGap: CGFloat = 5
// With no sound at all for this long after going live, the bars turn grey: listening, but
// hearing nothing. A pause after speech is not that, and stays orange.
private let quietAfter = 2.0
// How long the capsule shakes when a dictation ends without a transcript.
private let shakeLength = 0.36

/// Scales by `factor` about the centre of a box of `size`.
private func scaling(_ factor: CGFloat, about size: CGSize) -> CGAffineTransform {
    CGAffineTransform(a: factor, b: 0, c: 0, d: factor,
                      tx: size.width / 2 * (1 - factor), ty: size.height / 2 * (1 - factor))
}

/// The centre of item `index` in a row of `count` items `size` wide and `gap` apart, centred in `width`.
private func rowCentre(_ index: Int, of count: Int, size: CGFloat, gap: CGFloat, in width: CGFloat) -> CGFloat {
    (width - CGFloat(count) * (size + gap) + gap) / 2 + CGFloat(index) * (size + gap) + size / 2
}

/// Anthropic's palette. The orange is the accent; the other two back the capsule when the system
/// asks for no transparency.
private enum Palette {
    static let orange = NSColor(srgbRed: 217 / 255, green: 119 / 255, blue: 87 / 255, alpha: 1)
    /// The same hue, darkened until it stands out on the light fill. Only for Increase Contrast.
    static let deepOrange = NSColor(srgbRed: 181 / 255, green: 83 / 255, blue: 47 / 255, alpha: 1)
    static let dark = NSColor(srgbRed: 20 / 255, green: 20 / 255, blue: 19 / 255, alpha: 1)
    static let light = NSColor(srgbRed: 250 / 255, green: 249 / 255, blue: 245 / 255, alpha: 1)
}

/// A value that settles on its target like a system spring, with next to no overshoot.
private struct Spring {
    var value: CGFloat
    var target: CGFloat
    private var velocity: CGFloat = 0

    init(_ value: CGFloat) {
        self.value = value
        target = value
    }

    mutating func snap() {
        value = target
        velocity = 0
    }

    /// Waits at `start`, ready to spring to the target once released.
    mutating func hold(at start: CGFloat) {
        value = start
        velocity = 0
    }

    mutating func step(_ elapsed: Double) {
        // Stiffness 300 and damping 30 at mass 1: a damping ratio of 0.87, settled in about 0.3 s.
        let steps = max(1, Int((elapsed / 0.004).rounded(.up)))
        let slice = CGFloat(elapsed) / CGFloat(steps)
        for _ in 0..<steps {
            velocity += (300 * (target - value) - 30 * velocity) * slice
            value += velocity * slice
        }
    }
}

/// A round button drawn in the capsule's own colours. It is still an NSButton: it tracks the
/// mouse, fires on mouse-up inside, dims while pressed or disabled, and is a button to VoiceOver.
private final class CapsuleButton: NSButton {
    var fill = NSColor.clear { didSet { needsDisplay = true } }
    var tint = NSColor.labelColor { didSet { needsDisplay = true } }
    private let symbol: NSImage?

    init(symbol name: String, label: String, help: String) {
        symbol = NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .bold))
        super.init(frame: NSRect(x: 0, y: 0, width: pillHeight, height: pillHeight))
        isBordered = false
        title = ""
        toolTip = help
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    // The panel never becomes key, so every click is a first click.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let strength: CGFloat = !isEnabled ? 0.35 : isHighlighted ? 0.6 : 1
        fill.withAlphaComponent(fill.alphaComponent * strength).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 6, dy: 6)).fill()
        guard let image = symbol?.withSymbolConfiguration(.init(paletteColors: [tint])) else { return }
        let size = image.size
        image.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                              width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: strength, respectFlipped: true, hints: nil)
    }
}

/// Tells its owner when light or dark mode changes under it.
private final class CapsuleView: NSVisualEffectView {
    var onAppearance: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearance?()
    }
}

/// The floating capsule. One shape per state, so a glance is enough:
/// a small capsule with three dots while the microphone starts, a wide one with an orange
/// waveform while it listens, a small one with the system spinner while the transcript is made,
/// and the same small one with a mark for how it ended. A locked recording is the widest, with a
/// cross and a tick at its ends from the first moment. It never takes focus.
final class ListeningIndicator: NSObject {
    enum Outcome {
        case pasted, copied, cancelled, noSpeech, notReady, failed
    }

    private enum Mode: Equatable {
        case starting, listening, processing, result(Outcome)

        var isResult: Bool {
            if case .result = self { return true }
            return false
        }
    }

    /// Each cue is the sound file of the same name in the app's resources.
    private enum Cue: String, CaseIterable {
        case begin = "begin_record", end = "end_record", fail = "failed"
    }

    /// What the capsule shows, each part fading in and out on its own.
    private enum Part: Int, CaseIterable {
        case wave, buttons, spinner, mark, dots
    }

    /// How visible each part is, from 0 to 1.
    private struct Fades {
        private var values = [CGFloat](repeating: 0, count: Part.allCases.count)

        subscript(part: Part) -> CGFloat {
            get { values[part.rawValue] }
            set { values[part.rawValue] = newValue }
        }
    }

    /// The system's accessibility display options, read when the capsule appears and when they change.
    struct Options {
        var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        var increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    /// Called with true for the tick and false for the cross.
    var onChoice: ((Bool) -> Void)?

    private let panel: NSPanel
    private let capsule = CapsuleView()
    private let content = NSView()
    private let wave = CALayer()
    private let bars = (0..<barCount).map { _ in CALayer() }
    private let dots = (0..<dotCount).map { _ in CALayer() }
    private let discard = CapsuleButton(symbol: "xmark", label: "Discard Recording", help: "Discard (Esc)")
    private let paste = CapsuleButton(symbol: "checkmark", label: "Finish and Paste", help: "Finish and paste")
    private let spinner = NSProgressIndicator()
    private let mark = NSImageView()
    private let sounds = Dictionary(uniqueKeysWithValues: Cue.allCases.compactMap { cue in
        Bundle.main.url(forResource: cue.rawValue, withExtension: "wav")
            .flatMap { NSSound(contentsOf: $0, byReference: true) }
            .map { (cue, $0) }
    })

    private var options = Options()
    private var mode = Mode.starting
    private var locked = false
    private var generation = 0
    private var timer: Timer?
    private var lastStep = 0.0
    private var shown = 0.0

    // Everything that moves is stepped once per frame from these, so a state can change at any
    // moment, mid-animation, and the capsule carries on from where it is.
    private var visible = false
    // How far the window is through its fade. It eases out on the way in and in on the way out.
    private var presence: CGFloat = 0
    private var opacity: CGFloat { visible ? 1 - (1 - presence) * (1 - presence) : presence * presence }
    private var scale = Spring(1)
    private var width = Spring(compactWidth)
    private var markScale = Spring(1)
    private var shake = 0.0
    private var target = 0.0
    private var level = 0.0
    private var levelAt = 0.0
    private var liveAt = 0.0
    private var heard = false
    private var quiet = false
    // The fail cue and the shake wait for the mark they belong to.
    private var failPending = false
    private var heights = Array(repeating: restHeight, count: barCount)
    private var fades = Fades()

    // Taller in the middle, tapering toward the ends, with a slow ripple so speech looks alive.
    private let envelope = (0..<barCount).map {
        0.4 + 0.6 * pow(cos((Double($0) / Double(barCount - 1) - 0.5) * .pi), 1.4)
    }
    private let speeds = (0..<barCount).map { 6.5 + Double(($0 * 7) % 5) * 1.1 }
    private let phases = (0..<barCount).map { Double($0) * 1.7 }

    override init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: lockedWidth + inset * 2, height: pillHeight + inset * 2),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The system draws the shadow, shaped to the capsule, the same as for its own HUDs.
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        let root = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
        root.wantsLayer = true
        panel.contentView = root
        panel.setAccessibilityLabel("Dictation")

        // The system HUD material, in the system's light or dark appearance.
        capsule.material = .hudWindow
        capsule.state = .active
        capsule.blendingMode = .behindWindow
        let radius = pillHeight / 2
        let shape = NSImage(size: NSSize(width: pillHeight + 1, height: pillHeight), flipped: false) {
            NSBezierPath(roundedRect: $0, xRadius: radius, yRadius: radius).fill()
            return true
        }
        shape.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        shape.resizingMode = .stretch
        capsule.maskImage = shape
        capsule.onAppearance = { [unowned self] in restyle() }
        root.addSubview(capsule)

        // Everything drawn on the capsule sits above the material, not inside it, so it keeps
        // its own colours whatever is behind, and whether or not the material is there at all.
        content.wantsLayer = true
        content.layer?.cornerRadius = radius
        content.layer?.masksToBounds = true
        root.addSubview(content)

        content.layer?.addSublayer(wave)
        for bar in bars {
            bar.cornerRadius = barWidth / 2
            bar.bounds = CGRect(x: 0, y: 0, width: barWidth, height: restHeight)
            wave.addSublayer(bar)
        }
        for dot in dots {
            dot.cornerRadius = dotSize / 2
            dot.bounds = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
            content.layer?.addSublayer(dot)
        }

        for (button, action) in [(discard, #selector(discardPressed)), (paste, #selector(pastePressed))] {
            button.target = self
            button.action = action
            content.addSubview(button)
        }

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.sizeToFit()
        mark.imageScaling = .scaleNone
        mark.wantsLayer = true
        mark.frame = NSRect(x: 0, y: 0, width: pillHeight, height: pillHeight)
        content.addSubview(spinner)
        content.addSubview(mark)

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(optionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    // MARK: States

    /// Appears at once with three dots; `listen()` follows when the microphone is live.
    /// `shortcut` is the name of the key that finishes a locked recording.
    func show(locked: Bool, shortcut: String) {
        let pointer = NSEvent.mouseLocation
        guard let area = (NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main)?.visibleFrame
        else { return }
        generation += 1
        self.locked = locked
        mode = .starting
        target = 0
        level = 0
        shake = 0
        quiet = false
        failPending = false
        shown = CACurrentMediaTime()
        paste.toolTip = "Finish and paste (\(shortcut))"
        paste.isEnabled = false
        readOptions()
        scale.target = 1
        // Always on the screen the pointer is on, also when the last capsule has not left yet.
        panel.setFrameOrigin(NSPoint(x: (area.midX - panel.frame.width / 2).rounded(), y: area.minY + 20 - inset))
        if !visible, presence == 0 {
            // A fresh appearance: nothing to carry over from the last one.
            heights = Array(repeating: restHeight, count: barCount)
            fades = Fades()
            fades[.buttons] = locked ? 1 : 0
            fades[.dots] = 1
            width.target = locked ? lockedWidth : compactWidth
            width.snap()
            scale.hold(at: options.reduceMotion ? 1 : 0.92)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        } else if !visible {
            // Still fading out from the last dictation: turn around from where it is.
            presence = 1 - (1 - opacity).squareRoot()
        }
        visible = true
        // Nothing is spoken from here until the recording ends: VoiceOver would talk into the
        // microphone. The begin cue says when to speak.
        panel.setAccessibilityLabel(locked ? "Hands-free dictation starting" : "Dictation starting")
        run()
    }

    /// The microphone is live: the capsule widens and the dots give way to the orange waveform.
    /// The begin cue says so aloud; VoiceOver stays silent while the microphone is open.
    func listen() {
        guard visible, mode == .starting else { return }
        mode = .listening
        levelAt = CACurrentMediaTime()
        liveAt = levelAt
        heard = false
        paste.isEnabled = true
        restyle()
        play(.begin)
        panel.setAccessibilityLabel(locked ? "Listening, hands-free" : "Listening")
    }

    func update(level: Double) {
        guard mode == .listening else { return }
        target = level
        levelAt = CACurrentMediaTime()
        if level > 0 { heard = true }
    }

    /// The recording was accepted and the transcript is on its way.
    func process() {
        guard visible, mode == .starting || mode == .listening else { return }
        mode = .processing
        target = 0
        spinner.startAnimation(nil)
        play(.end)
        panel.setAccessibilityLabel("Transcribing")
        // The helper keeps the microphone open a moment after the release; VoiceOver waits
        // until it has closed, so the word cannot end up in the transcript.
        let processing = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
            if generation == processing, mode == .processing { announce("Transcribing") }
        }
    }

    /// Ends the capsule's turn. A cancel or a paste leaves at once; anything else shows its mark first.
    func finish(_ outcome: Outcome) {
        guard visible else { return }
        generation += 1
        target = 0
        let symbol: String, said: String, stay: Double
        switch outcome {
        // The text arriving is a paste's own confirmation.
        case .cancelled, .pasted:
            dismiss()
            announce(outcome == .pasted ? "Transcript pasted" : "Dictation discarded")
            return
        // Nothing appeared at the cursor, so this one stays long enough to be noticed.
        case .copied: (symbol, said, stay) = ("doc.on.clipboard", "Transcript copied, not pasted", 1.5)
        case .noSpeech: (symbol, said, stay) = ("waveform.slash", "No speech heard", 1.0)
        case .notReady: (symbol, said, stay) = ("mic.badge.xmark", "Released before recording started. Nothing was recorded", 1.2)
        case .failed: (symbol, said, stay) = ("exclamationmark.triangle.fill", "Dictation failed", 1.2)
        }
        mode = .result(outcome)
        mark.image = (NSImage(systemSymbolName: symbol, accessibilityDescription: said)
            ?? NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: said))?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        restyle()
        failPending = outcome != .copied
        announce(said)
        let finishing = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + stay) { [self] in
            if generation == finishing { dismiss() }
        }
    }

    private func dismiss() {
        guard visible else { return }
        let showing = opacity
        visible = false
        presence = showing.squareRoot()
        if !options.reduceMotion { scale.target = 0.96 }
    }

    @objc private func discardPressed() { onChoice?(false) }
    @objc private func pastePressed() { onChoice?(true) }

    private func play(_ cue: Cue) {
        guard Settings.playsSounds, let sound = sounds[cue] else { return }
        // One cue at a time: whatever is still ringing gives way to the newer one.
        sounds.values.forEach { $0.stop() }
        sound.play()
    }

    private func announce(_ text: String) {
        panel.setAccessibilityLabel(text)
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    // MARK: Appearance

    @objc private func optionsChanged() {
        if panel.isVisible { readOptions() }
    }

    private func readOptions() {
        options = Options()
        if options.reduceMotion { shake = 0 }
        restyle()
    }

    /// Resolves every colour for the current appearance and accessibility options.
    private func restyle(animated: Bool = false) {
        capsule.effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = capsule.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let contrast = options.increaseContrast
            let accent = contrast && !dark ? Palette.deepOrange : Palette.orange
            let layer = content.layer
            // Without transparency the material would turn flat grey; the palette is the better fill.
            layer?.backgroundColor = options.reduceTransparency ? (dark ? Palette.dark : Palette.light).cgColor : nil
            layer?.borderWidth = contrast ? 1 : 0.5
            layer?.borderColor = (contrast ? NSColor.labelColor : NSColor.separatorColor).cgColor

            CATransaction.begin()
            CATransaction.setAnimationDuration(animated ? 0.25 : 0)
            let grey = (contrast ? NSColor.labelColor : NSColor.secondaryLabelColor).cgColor
            bars.forEach { $0.backgroundColor = quiet ? grey : accent.cgColor }
            dots.forEach { $0.backgroundColor = NSColor.labelColor.cgColor }
            CATransaction.commit()

            discard.fill = NSColor.labelColor.withAlphaComponent(contrast ? 0.3 : 0.14)
            discard.tint = .labelColor
            paste.fill = accent
            paste.tint = contrast && dark ? Palette.dark : Palette.light
            // Every mark is for something that still needs the user, so none is in the accent.
            mark.contentTintColor = contrast ? .labelColor : NSColor.labelColor.withAlphaComponent(0.7)
        }
    }

    // MARK: Frames

    private func run() {
        guard timer == nil else { return }
        lastStep = CACurrentMediaTime()
        timer = .common(after: 1 / 120, repeats: true) { [weak self] in self?.step() }
        step()
    }

    private func step() {
        let now = CACurrentMediaTime()
        let elapsed = min(now - lastStep, 1 / 20)
        lastStep = now
        let still = options.reduceMotion

        // The window fades as a whole, so the material and the shadow fade with it.
        presence = visible ? min(1, presence + CGFloat(elapsed / 0.16)) : max(0, presence - CGFloat(elapsed / 0.14))
        panel.alphaValue = opacity
        if !visible, presence == 0 {
            panel.orderOut(nil)
            spinner.stopAnimation(nil)
            timer?.invalidate()
            timer = nil
            return
        }

        // A level that stopped arriving is not a level: the bars fall back instead of freezing.
        if now - levelAt > 0.25 { target = 0 }
        let unheard = mode == .listening && !heard && now - liveAt > quietAfter
        if unheard != quiet {
            quiet = unheard
            restyle(animated: true)
            if quiet { panel.setAccessibilityLabel("Listening, no sound detected") }
        }

        let listening = mode == .listening
        let open = listening || mode == .starting
        let showing: (Part) -> Bool = { [mode, locked] part in
            switch part {
            case .wave: listening
            case .buttons: locked && open
            case .spinner: mode == .processing
            case .mark: mode.isResult
            case .dots: mode == .starting
            }
        }
        // One state's content leaves before the next arrives, so two marks never overlap. These
        // are dissolves, not movement: Reduce Motion keeps them.
        // The newcomer starts as the last of the old one goes, so the capsule is never empty.
        let leaving = Part.allCases.contains { !showing($0) && fades[$0] > 0.25 }
        // The capsule grows at once and shrinks only when what no longer fits has gone; the
        // waveform and the buttons wait until it is wide enough to hold them.
        let wanted = locked && open ? lockedWidth : listening ? listeningWidth : compactWidth
        if wanted >= width.target || !leaving { width.target = wanted }
        let fits = width.value >= wanted - 13
        for part in Part.allCases {
            if !showing(part) {
                fades[part] = max(0, fades[part] - CGFloat(elapsed / 0.08))
            } else if !leaving, part != .buttons || fits {
                fades[part] = min(1, fades[part] + CGFloat(elapsed / 0.1))
            }
        }
        // The buttons take clicks only once they are there to be clicked.
        let clickable = visible && locked && open && fades[.buttons] > 0.5
        if panel.ignoresMouseEvents == clickable { panel.ignoresMouseEvents = !clickable }
        // The mark pops in as it appears, not while it is still waiting its turn, and the shake
        // and the fail cue arrive with it.
        if fades[.mark] == 0 { markScale.hold(at: 0.6) }
        if failPending, mode.isResult, !leaving {
            failPending = false
            shake = still ? 0 : shakeLength
            play(.fail)
        }

        let widthBefore = width.value
        if still {
            scale.snap()
            width.snap()
            markScale.snap()
        } else {
            scale.step(elapsed)
            width.step(elapsed)
            markScale.step(elapsed)
        }
        shake = still ? 0 : max(0, shake - elapsed)
        let nudge = CGFloat(5 * sin((shakeLength - shake) * 52) * (shake / shakeLength))

        // Rise quickly with the voice, settle gently after it.
        level += (target - level) * (1 - pow(target > level ? 0.72 : 0.9, elapsed * 60))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let size = panel.frame.size
        panel.contentView?.layer?.setAffineTransform(scaling(scale.value, about: size))
        capsule.frame = NSRect(x: (size.width - width.value) / 2 + nudge, y: inset, width: width.value, height: pillHeight)
        content.frame = capsule.frame
        wave.frame = content.bounds
        discard.frame.origin = .zero
        paste.frame.origin = CGPoint(x: width.value - pillHeight, y: 0)
        spinner.frame.origin = CGPoint(x: ((width.value - spinner.frame.width) / 2).rounded(),
                                       y: ((pillHeight - spinner.frame.height) / 2).rounded())
        mark.frame.origin = CGPoint(x: (width.value - pillHeight) / 2, y: 0)
        wave.opacity = Float(fades[.wave])
        discard.alphaValue = fades[.buttons]
        paste.alphaValue = fades[.buttons]
        spinner.alphaValue = fades[.spinner]
        mark.alphaValue = fades[.mark]
        mark.layer?.setAffineTransform(scaling(markScale.value, about: mark.bounds.size))

        for (index, bar) in bars.enumerated() {
            // The height is the measured level and nothing else: silence is a flat row of short bars.
            let ripple = still ? 1 : 0.85 + 0.15 * sin(now * speeds[index] + phases[index])
            let amount = listening ? min(1, level * envelope[index] * ripple) : 0
            let goal = restHeight + (maxHeight - restHeight) * CGFloat(amount)
            heights[index] += (goal - heights[index]) * CGFloat(1 - pow(0.5, elapsed * 60))
            bar.position = CGPoint(x: rowCentre(index, of: barCount, size: barWidth, gap: barGap, in: width.value),
                                   y: pillHeight / 2)
            bar.bounds.size.height = heights[index]
            // Each bar comes in as the widening capsule reaches it, from the middle outward, so
            // none is ever cut by the rounded ends.
            let room = width.value / 2 - 7 - abs(bar.position.x - width.value / 2) - barWidth / 2
            bar.opacity = Float(max(0, min(1, room / 5)))
        }
        for (index, dot) in dots.enumerated() {
            dot.position = CGPoint(x: rowCentre(index, of: dotCount, size: dotSize, gap: dotGap, in: width.value),
                                   y: pillHeight / 2)
            // A glow travels along the dots while the microphone starts; they never fade away.
            let glow = still ? 0.5 : max(0, sin((now - shown) * 6 - Double(index) * 0.9))
            dot.opacity = Float(fades[.dots]) * Float(0.45 + 0.45 * glow)
        }
        CATransaction.commit()
        if abs(width.value - widthBefore) > 0.01 || nudge != 0 || presence < 1 { panel.invalidateShadow() }
    }
}
