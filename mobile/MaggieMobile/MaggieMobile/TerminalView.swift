import SwiftUI
import UIKit

/// A mirrored session's terminal: draws the Mac's grid and sends what is typed.
///
/// At first the font scales so the Mac's columns fit the width. A pinch picks a text
/// size instead, kept for every session on this device, and asks the Mac to size the
/// session to the grid that fits here, so lines wrap at this edge; pinching all the way
/// in goes back to the Mac's width, and so does using the session on the Mac, until the
/// next pinch. While the grid is wider than the view, a sideways
/// drag pans; an up or down drag scrolls the scrollback, and a long press selects text
/// to copy. Drawn with Metal (`TerminalRenderer`), only when the terminal changed, at
/// most once a frame.
final class TerminalView: UIView, UIKeyInput, UITextInputTraits {
    var session: TerminalSession? {
        didSet {
            guard session !== oldValue else { return }
            oldValue?.fit(nil)
            keyRepeat.stop()
            resetDocument()
            screen = nil
            setNeedsRender()
            scheduleFit()
        }
    }

    /// The largest font size, in points, before fitting the Mac's columns.
    var preferredFontSize: CGFloat = 13 {
        didSet { setNeedsRender() }
    }

    let accessoryState = KeyboardAccessoryState()

    private var screen: TerminalScreen?
    private var lastRevision = -1
    private var displayLink: CADisplayLink?
    private var panX: CGFloat = 0
    private var pinchStartSize: CGFloat?
    private var scrollRemainder: CGFloat = 0
    private var selection: (start: (x: Int, y: Int), end: (x: Int, y: Int))?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        isAccessibilityElement = true
        accessibilityTraits = .allowsDirectInteraction
        accessibilityLabel = "Terminal"
        accessibilityIdentifier = "terminal-view"

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:))))

        HeldKeyRepeater.watchKeyboard()
        NotificationCenter.default.addObserver(self, selector: #selector(resignedActive), name: UIApplication.willResignActiveNotification, object: nil)
    }

    /// A key held as the app goes away never reports coming up.
    @objc private func resignedActive() {
        keyRepeat.stop()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func tick() {
        if let session {
            let revision = session.revision
            if revision != lastRevision || screen == nil {
                lastRevision = revision
                if let next = session.terminal.screen(force: screen == nil) {
                    screen = next
                    session.screenChanged(next)
                }
                // Typing changes the guesses shown even when the terminal didn't change.
                needsRender = true
            }
        }
        if needsRender { render() }
    }

    /// What the screen shows, for VoiceOver.
    override var accessibilityValue: String? {
        get {
            guard let screen, screen.rows > 0 else { return nil }
            return screen.text(from: (0, 0), to: (screen.columns - 1, screen.rows - 1))
        }
        set { super.accessibilityValue = newValue }
    }

    /// Redraws after a change made here, such as scrolling.
    private func refresh() {
        guard let session else { return }
        if let next = session.terminal.screen(force: true) { screen = next }
        setNeedsRender()
    }

    // MARK: Geometry

    private typealias Metrics = TerminalRenderer.Metrics

    private var metricsCache: (key: String, metrics: Metrics)?

    /// The text size picked by pinching, for every terminal on this device; none fits
    /// the Mac's columns to the width.
    static var textSize: CGFloat? {
        get {
            let size = UserDefaults.standard.double(forKey: "TerminalTextSize")
            return size > 0 ? size : nil
        }
        set { UserDefaults.standard.set(newValue.map(Double.init) ?? 0, forKey: "TerminalTextSize") }
    }

    /// Below this, a pinch goes back to fitting the Mac's columns.
    static let smallestTextSize: CGFloat = 7
    static let largestTextSize: CGFloat = 32

    private static let advance: CGFloat = {
        let base = UIFont.monospacedSystemFont(ofSize: 100, weight: .regular)
        return ("M" as NSString).size(withAttributes: [.font: base]).width / 100
    }()

    /// The picked text size, or the one that fits the Mac's columns to the width.
    private func metrics(columns: Int) -> Metrics {
        let advance = Self.advance
        let fitted = columns > 0 ? bounds.width / (CGFloat(columns) * advance) : preferredFontSize
        // Once the Mac takes the size back, its width fits here until the next pinch.
        let picked = session?.macTookTheSize == true ? nil : Self.textSize
        let size = picked ?? max(4, min(preferredFontSize, fitted))
        let scale = contentScaleFactor
        let key = "\(size)@\(scale)"
        if let cached = metricsCache, cached.key == key { return cached.metrics }
        let font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let metrics = Metrics(font: font, cellWidth: advance * size, cellHeight: ceil(font.lineHeight), ascent: font.ascender, scale: scale)
        metricsCache = (key, metrics)
        return metrics
    }

    private func cell(at point: CGPoint) -> (x: Int, y: Int)? {
        guard let screen else { return nil }
        let metrics = metrics(columns: screen.columns)
        let x = Int((point.x + panX) / metrics.cellWidth)
        let y = Int((point.y + panY) / metrics.cellHeight)
        return (min(max(0, x), screen.columns - 1), min(max(0, y), screen.rows - 1))
    }

    /// A grid taller than the view shows its bottom rows, where a terminal's prompt and
    /// cursor are, and lets the top go.
    private var panY: CGFloat {
        guard let screen else { return 0 }
        let height = CGFloat(screen.rows) * metrics(columns: screen.columns).cellHeight
        return max(0, height - bounds.height)
    }

    /// The terminal's cursor cell, in points, where the text system shows dictation and
    /// compositions.
    var cursorRect: CGRect {
        guard let screen, let cursor = screen.cursor else {
            return CGRect(x: 0, y: max(0, bounds.height - 1), width: 1, height: 1)
        }
        let metrics = metrics(columns: screen.columns)
        return CGRect(
            x: CGFloat(cursor.x) * metrics.cellWidth - panX,
            y: CGFloat(cursor.y) * metrics.cellHeight - panY,
            width: metrics.cellWidth,
            height: metrics.cellHeight)
    }

    // MARK: Drawing

    override static var layerClass: AnyClass { CAMetalLayer.self }

    // swiftlint:disable:next force_cast
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    /// Set when the next display link tick should draw.
    private var needsRender = true

    private func setNeedsRender() {
        needsRender = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? traitCollection.displayScale
        contentScaleFactor = scale
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        clampPan()
        setNeedsRender()
        // The keyboard and rotation change the room: ask for the grid that fits now.
        scheduleFit()
    }

    // MARK: Fitting the Mac's grid

    private var fitTimer: Timer?

    /// Asks for the grid that fits at the picked text size once things settle, so a
    /// keyboard sliding in resizes the Mac's terminal once, not on every frame.
    private func scheduleFit() {
        fitTimer?.invalidate()
        fitTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fitNow() }
        }
    }

    private func fitNow() {
        guard let session, bounds.width > 0, bounds.height > 0 else { return }
        guard !session.macTookTheSize else { return }
        guard Self.textSize != nil else {
            session.fit(nil)
            return
        }
        let metrics = metrics(columns: screen?.columns ?? 0)
        session.fit(RemoteGrid(fitting: bounds.size, cell: CGSize(width: metrics.cellWidth, height: metrics.cellHeight)))
    }

    /// What lies over the grid this frame, in points.
    private func overlay() -> TerminalRenderer.Overlay {
        var overlay = TerminalRenderer.Overlay()
        overlay.selection = selection
        overlay.selectionColor = RGB(tintColor)
        overlay.predictions = session?.predictor.visible ?? []
        overlay.cursorFocused = isFirstResponder
        overlay.panX = panX
        overlay.panY = panY
        if let terminal = session?.terminal, !terminal.isAtBottom, case let bar = terminal.scrollbar, bar.total > 0 {
            let height = max(24, bounds.height * CGFloat(bar.length) / CGFloat(bar.total))
            let top = (bounds.height - height) * CGFloat(bar.offset) / CGFloat(max(1, bar.total - bar.length))
            overlay.scrollIndicator = CGRect(x: bounds.width - 4, y: top, width: 3, height: height)
        }
        return overlay
    }

    private func render() {
        needsRender = false
        guard let renderer = Self.renderer, bounds.width > 0, bounds.height > 0 else { return }
        if metalLayer.device == nil {
            metalLayer.device = renderer.device
            metalLayer.pixelFormat = .bgra8Unorm
            metalLayer.framebufferOnly = true
            metalLayer.isOpaque = true
        }
        guard let drawable = metalLayer.nextDrawable() else { return }
        renderer.render(
            screen,
            overlay: overlay(),
            metrics: metrics(columns: screen?.columns ?? 0),
            to: drawable.texture,
        ) { $0.present(drawable) }
    }

    /// One renderer and glyph atlas for every terminal on screen.
    @MainActor private static let renderer = TerminalRenderer()

    // MARK: Gestures

    @objc private func tapped() {
        if selection != nil {
            selection = nil
            setNeedsRender()
        }
        becomeFirstResponder()
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            pinchStartSize = metrics(columns: screen?.columns ?? 0).font.pointSize
            // A pinch is this device in use again: its size wins over the Mac's.
            session?.macTookTheSize = false
        case .changed:
            guard let start = pinchStartSize else { return }
            Self.textSize = min(Self.largestTextSize, max(Self.smallestTextSize - 1, start * recognizer.scale))
            clampPan()
            setNeedsRender()
        case .ended, .cancelled:
            pinchStartSize = nil
            if let size = Self.textSize, size < Self.smallestTextSize {
                Self.textSize = nil
                panX = 0
            }
            clampPan()
            setNeedsRender()
            fitNow()
        default:
            break
        }
    }

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
        guard let screen else { return }
        let metrics = metrics(columns: screen.columns)
        let translation = recognizer.translation(in: self)
        recognizer.setTranslation(.zero, in: self)

        // Sideways moves a grid wider than the view; up and down scroll the scrollback.
        let gridWidth = CGFloat(screen.columns) * metrics.cellWidth
        if gridWidth > bounds.width, abs(translation.x) > abs(translation.y) {
            panX -= translation.x
            clampPan()
            setNeedsRender()
            return
        }
        scrollRemainder += translation.y
        let rows = Int(scrollRemainder / metrics.cellHeight)
        guard rows != 0 else { return }
        scrollRemainder -= CGFloat(rows) * metrics.cellHeight
        // A full-screen program scrolls itself, as with the Mac's scroll wheel.
        if let session, session.scrollProgram(by: rows, at: cell(at: recognizer.location(in: self)) ?? (0, 0)) {
            return
        }
        session?.terminal.scroll(by: -rows)
        refresh()
    }

    private func clampPan() {
        guard let screen else { return }
        let width = CGFloat(screen.columns) * metrics(columns: screen.columns).cellWidth
        panX = min(max(0, panX), max(0, width - bounds.width))
    }

    @objc private func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard let point = cell(at: recognizer.location(in: self)) else { return }
        switch recognizer.state {
        case .began:
            selection = (point, point)
        case .changed:
            selection?.end = point
        case .ended:
            if let selection, let screen, case let text = screen.text(from: selection.start, to: selection.end), !text.isEmpty {
                UIPasteboard.general.string = text
                UIAccessibility.post(notification: .announcement, argument: "Copied")
            }
        default:
            selection = nil
        }
        setNeedsRender()
    }

    // MARK: Keyboard

    override var canBecomeFirstResponder: Bool { true }

    var hasText: Bool { true }

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .asciiCapable
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var inlinePredictionType: UITextInlinePredictionType = .no

    @available(iOS 18.0, *)
    var writingToolsBehavior: UIWritingToolsBehavior {
        get { .none }
        set {}
    }

    /// What the text system typed since the last key that moved on (`TerminalTextInput`).
    var document = TerminalTextDocument()
    weak var inputDelegate: UITextInputDelegate?
    private(set) lazy var textTokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)

    func insertText(_ text: String) {
        guard let session else { return }
        // The text system's own repeats of a held Space would double the ones made here.
        if text == " ", keyRepeat.isRepeating(.keyboardSpacebar) { return }
        typed()
        if text == "\n" {
            session.send(key: .enter, modifiers: accessoryState.consumeControl() ? .control : [])
            resetDocument()
            return
        }
        if accessoryState.consumeControl() {
            session.send(text: text, control: true)
            resetDocument()
            return
        }
        apply(document.insert(text))
        // A hardware Space the text system typed without its press reaching this view.
        if text == " ", !keyRepeat.isHolding(.keyboardSpacebar) {
            keyRepeat.start(.keyboardSpacebar, press: nil) { [weak self] in self?.repeatHeld(text: " ") }
        }
    }

    func deleteBackward() {
        // Likewise a held hardware delete, repeated here.
        if keyRepeat.isRepeating(.keyboardDeleteOrBackspace) { return }
        typed()
        if let edit = document.deleteBackward() {
            apply(edit)
        } else {
            session?.send(key: .backspace)
        }
        if !keyRepeat.isHolding(.keyboardDeleteOrBackspace) {
            keyRepeat.start(.keyboardDeleteOrBackspace, press: nil) { [weak self] in self?.repeatHeld(.backspace) }
        }
    }

    /// Sends what turns the line on the Mac into the document's.
    func apply(_ edit: TerminalTextDocument.Edit) {
        guard !edit.isEmpty else { return }
        typed()
        for _ in 0..<edit.backspaces { session?.send(key: .backspace) }
        if !edit.text.isEmpty { session?.send(text: edit.text) }
    }

    /// Starts the document again after a key it doesn't hold, telling the text system.
    func resetDocument() {
        guard document != TerminalTextDocument() else { return }
        inputDelegate?.selectionWillChange(self)
        inputDelegate?.textWillChange(self)
        document.reset()
        inputDelegate?.textDidChange(self)
        inputDelegate?.selectionDidChange(self)
    }

    /// Typing goes back to the bottom of the scrollback, as on the Mac.
    private func typed() {
        guard let terminal = session?.terminal, !terminal.isAtBottom else { return }
        terminal.scrollToBottom()
        refresh()
    }

    /// Sends the key, with Control from the accessory bar, and returns the modifiers sent.
    @discardableResult
    func send(key: TerminalKey, modifiers: TerminalModifiers) -> TerminalModifiers {
        typed()
        resetDocument()
        var modifiers = modifiers
        if accessoryState.consumeControl() { modifiers.insert(.control) }
        session?.send(key: key, modifiers: modifiers)
        return modifiers
    }

    /// Hardware presses this view encodes itself, rather than the text system.
    private var handledPresses: Set<UIPress> = []

    var keyRepeat = HeldKeyRepeater()

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            guard let key = press.key else {
                unhandled.insert(press)
                continue
            }
            if let terminalKey = TerminalKey(press: key) {
                handledPresses.insert(press)
                let modifiers = send(key: terminalKey, modifiers: TerminalModifiers(key.modifierFlags))
                keyRepeat.start(key.keyCode, press: press) { [weak self] in self?.repeatHeld(terminalKey, modifiers: modifiers) }
                continue
            }
            unhandled.insert(press)
            // Space is typed by the text system and repeated here: held, it's Claude
            // Code's hold-to-talk. Not while an input method composes, where it picks.
            if Self.repeatsTyped(key), document.marked == nil {
                keyRepeat.start(key.keyCode, press: press) { [weak self] in self?.repeatHeld(text: " ") }
            }
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = endPresses(presses)
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = endPresses(presses)
        if !unhandled.isEmpty { super.pressesCancelled(unhandled, with: event) }
    }

    /// Forgets the presses this view handled and returns the rest, for the text system.
    private func endPresses(_ presses: Set<UIPress>) -> Set<UIPress> {
        presses.forEach(keyRepeat.ended)
        let handled = presses.intersection(handledPresses)
        handledPresses.subtract(handled)
        return presses.subtracting(handled)
    }

    /// A plain Space, with Shift at most.
    static func repeatsTyped(_ key: UIKey) -> Bool {
        key.keyCode == .keyboardSpacebar && key.modifierFlags.isDisjoint(with: [.command, .control, .alternate])
    }

    /// One repeat of a held key. What it types isn't the text system's, so the document
    /// starts again.
    private func repeatHeld(_ key: TerminalKey, modifiers: TerminalModifiers = []) {
        resetDocument()
        typed()
        session?.send(key: key, modifiers: modifiers)
    }

    private func repeatHeld(text: String) {
        resetDocument()
        typed()
        session?.send(text: text)
    }

    override func resignFirstResponder() -> Bool {
        keyRepeat.stop()
        handledPresses.removeAll()
        resetDocument()
        return super.resignFirstResponder()
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(paste(_:)) ? UIPasteboard.general.hasStrings : super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        guard let text = UIPasteboard.general.string else { return }
        typed()
        resetDocument()
        session?.paste(text)
    }

    private lazy var accessory: UIView = {
        let host = UIHostingController(rootView: KeyboardAccessoryBar(
            state: accessoryState,
            key: { [weak self] key, modifiers in self?.send(key: key, modifiers: modifiers) },
            text: { [weak self] text in
                self?.typed()
                self?.resetDocument()
                self?.session?.send(text: text, control: self?.accessoryState.consumeControl() ?? false)
            }))
        host.view.frame = CGRect(x: 0, y: 0, width: 320, height: KeyboardAccessoryState.barHeight)
        host.view.autoresizingMask = [.flexibleWidth]
        host.sizingOptions = [.intrinsicContentSize]
        return host.view
    }()

    override var inputAccessoryView: UIView? { accessory }
}

extension RGB {
    init(_ color: UIColor) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        self.init(red: UInt8(max(0, min(1, red)) * 255), green: UInt8(max(0, min(1, green)) * 255), blue: UInt8(max(0, min(1, blue)) * 255))
    }
}

extension UIColor {
    convenience init(_ rgb: RGB) {
        self.init(red: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255, blue: CGFloat(rgb.blue) / 255, alpha: 1)
    }
}

/// The terminal in SwiftUI.
struct TerminalViewRepresentable: UIViewRepresentable {
    let session: TerminalSession
    let fontSize: Double

    func makeUIView(context: Context) -> TerminalView {
        let view = TerminalView(frame: .zero)
        view.session = session
        view.preferredFontSize = fontSize
        return view
    }

    func updateUIView(_ view: TerminalView, context: Context) {
        if view.session !== session { view.session = session }
        if view.preferredFontSize != fontSize { view.preferredFontSize = fontSize }
    }
}
