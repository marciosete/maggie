import GameController
import UIKit

/// What the text system has typed into the terminal since the last key that moved on,
/// such as Return or an arrow, so dictation and input methods can revise it.
///
/// A terminal takes keys, not edits: an edit here comes back as the backspaces and text
/// that make the line on the Mac match, on the understanding that the terminal's cursor
/// sits at the end of what was typed. Marked text, an input method's composition, isn't
/// sent until it's committed. Offsets are UTF-16, as UIKit's ranges are.
struct TerminalTextDocument: Equatable {
    /// What to send for an edit: delete this many characters back, then type `text`.
    struct Edit: Equatable {
        var backspaces = 0
        var text = ""

        var isEmpty: Bool { backspaces == 0 && text.isEmpty }
    }

    private(set) var text = ""
    private(set) var selection = NSRange(location: 0, length: 0)
    private(set) var marked: NSRange?

    var length: Int { (text as NSString).length }
    var isEmpty: Bool { text.isEmpty }

    /// What has been sent: everything but the marked text.
    var committed: String {
        guard let marked else { return text }
        return (text as NSString).replacingCharacters(in: marked, with: "")
    }

    func text(in range: NSRange) -> String {
        (text as NSString).substring(with: clamp(range))
    }

    mutating func select(_ range: NSRange) {
        selection = clamp(range)
    }

    /// Typing: replaces the marked text, or else the selection, and commits.
    mutating func insert(_ string: String) -> Edit {
        let range = marked ?? selection
        return change { document in
            document.marked = nil
            document.splice(range, with: string)
        }
    }

    /// An edit the text system makes itself, as dictation does when it corrects a word.
    mutating func replace(_ range: NSRange, with string: String) -> Edit {
        let range = clamp(range)
        return change { document in
            if let marked = document.marked {
                // An edit before the composition moves it; one into it ends it.
                if NSMaxRange(range) <= marked.location {
                    let delta = (string as NSString).length - range.length
                    document.marked = NSRange(location: marked.location + delta, length: marked.length)
                } else {
                    document.marked = nil
                }
            }
            document.splice(range, with: string)
        }
    }

    /// An input method's composition, kept here until it's committed.
    mutating func setMarked(_ string: String, selectedRange: NSRange) -> Edit {
        let range = marked ?? selection
        return change { document in
            document.splice(range, with: string)
            let length = (string as NSString).length
            document.marked = length > 0 ? NSRange(location: range.location, length: length) : nil
            let inside = NSIntersectionRange(NSRange(location: 0, length: length), selectedRange)
            document.selection = NSRange(location: range.location + inside.location, length: inside.length)
        }
    }

    mutating func unmark() -> Edit {
        change { $0.marked = nil }
    }

    /// Delete: the selection, or the character before the caret. Nil when there's
    /// nothing here to delete, so the delete goes to the terminal as it is.
    mutating func deleteBackward() -> Edit? {
        if selection.length > 0 {
            let range = selection
            return change { $0.splice(range, with: "") }
        }
        guard selection.location > 0 else { return isEmpty ? nil : Edit() }
        let range = (text as NSString).rangeOfComposedCharacterSequence(at: selection.location - 1)
        return change { $0.splice(range, with: "") }
    }

    mutating func reset() {
        self = TerminalTextDocument()
    }

    private mutating func splice(_ range: NSRange, with string: String) {
        let range = clamp(range)
        text = (text as NSString).replacingCharacters(in: range, with: string)
        selection = NSRange(location: range.location + (string as NSString).length, length: 0)
    }

    /// Makes the change and returns what turns the old committed text into the new.
    private mutating func change(_ body: (inout TerminalTextDocument) -> Void) -> Edit {
        let before = Array(committed)
        body(&self)
        let after = Array(committed)
        var common = 0
        while common < before.count, common < after.count, before[common] == after[common] { common += 1 }
        return Edit(backspaces: before.count - common, text: String(after[common...]))
    }

    private func clamp(_ range: NSRange) -> NSRange {
        let length = self.length
        let location = min(max(0, range.location), length)
        return NSRange(location: location, length: min(max(0, range.length), length - location))
    }
}

final class TerminalTextPosition: UITextPosition {
    let offset: Int

    init(_ offset: Int) {
        self.offset = offset
    }
}

final class TerminalTextRange: UITextRange {
    let range: NSRange

    init(_ range: NSRange) {
        self.range = range
    }

    convenience init(from: Int, to: Int) {
        self.init(NSRange(location: min(from, to), length: abs(to - from)))
    }

    override var start: UITextPosition { TerminalTextPosition(range.location) }
    override var end: UITextPosition { TerminalTextPosition(NSMaxRange(range)) }
    override var isEmpty: Bool { range.length == 0 }
}

/// Repeats a hardware key while it's held, as the Mac does. UIKit tells a view like the
/// terminal of a press once and doesn't repeat it, so holding Backspace deleted one
/// character and holding Space typed one, which never starts Claude Code's hold-to-talk.
///
/// The key counts as held from its press until UIKit says it ended or, where the Game
/// Controller framework sees the keyboard, until that sees the key come up: that also
/// catches a key the text system took without a press reaching the view, and a press
/// UIKit cancels while the key is still down.
@MainActor
final class HeldKeyRepeater {
    /// Whether the key is down now, or nil when that can't be told.
    typealias KeyState = @MainActor (UIKeyboardHIDUsage) -> Bool?

    private struct Held {
        let usage: UIKeyboardHIDUsage
        let press: UIPress?
        let timer: Timer
        var seenDown: Bool
        var repeated = false
    }

    private let delay: TimeInterval
    private let interval: TimeInterval
    private let keyState: KeyState
    private var held: Held?

    /// The Mac's default repeat starts after about 0.4 s. Claude Code takes a held
    /// Space for talking once it sees five spaces each within 120 ms of the last, and
    /// stops listening 200 ms after the last, so the interval leaves room for the link.
    init(delay: TimeInterval = 0.4, interval: TimeInterval = 0.04, keyState: @escaping KeyState = HeldKeyRepeater.physicalKeyState) {
        self.delay = delay
        self.interval = interval
        self.keyState = keyState
    }

    /// The key being repeated, once it has repeated at least once.
    func isRepeating(_ usage: UIKeyboardHIDUsage) -> Bool {
        held?.usage == usage && held?.repeated == true
    }

    func isHolding(_ usage: UIKeyboardHIDUsage) -> Bool {
        held?.usage == usage
    }

    /// Starts repeating `action` for a key just pressed. Without a press, as when the
    /// text system typed the key, it repeats only if the keyboard says the key is down.
    func start(_ usage: UIKeyboardHIDUsage, press: UIPress?, action: @escaping @MainActor () -> Void) {
        stop()
        let seenDown = keyState(usage) == true
        guard press != nil || seenDown else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.stillHeld(usage) else { return }
                self.held?.repeated = true
                action()
            }
        }
        timer.fireDate = Date(timeIntervalSinceNow: delay)
        RunLoop.main.add(timer, forMode: .common)
        held = Held(usage: usage, press: press, timer: timer, seenDown: seenDown)
    }

    /// A press ended or was cancelled: the repeat stops, unless the keyboard still has
    /// the key down.
    func ended(_ press: UIPress) {
        guard let held, held.press === press else { return }
        if held.seenDown, keyState(held.usage) == true { return }
        stop()
    }

    func stop() {
        held?.timer.invalidate()
        held = nil
    }

    private func stillHeld(_ usage: UIKeyboardHIDUsage) -> Bool {
        guard var held, held.usage == usage else { return false }
        if let down = keyState(usage) {
            if down {
                held.seenDown = true
                self.held = held
            } else if held.seenDown || held.press == nil {
                stop()
                return false
            }
        } else if held.press == nil {
            stop()
            return false
        }
        return true
    }

    private static var watching: NSObjectProtocol?

    /// Has the Game Controller framework follow the hardware keyboard, which it does
    /// once something asks for it.
    static func watchKeyboard() {
        guard watching == nil else { return }
        watching = NotificationCenter.default.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { _ in }
        _ = GCKeyboard.coalesced
    }

    /// The hardware keyboard's own state, through the Game Controller framework.
    static func physicalKeyState(_ usage: UIKeyboardHIDUsage) -> Bool? {
        guard let input = GCKeyboard.coalesced?.keyboardInput,
              let button = input.button(forKeyCode: GCKeyCode(rawValue: usage.rawValue)) else { return nil }
        return button.isPressed
    }
}

// MARK: - The text system

/// The terminal takes text as a text view does, so dictation and input methods work:
/// UIKit hands them a `UITextInput`, not just keys. The document is what was typed since
/// the last key that moved on (`TerminalTextDocument`).
extension TerminalView: UITextInput {
    func text(in range: UITextRange) -> String? {
        guard let range = range as? TerminalTextRange else { return nil }
        return document.text(in: range.range)
    }

    func replace(_ range: UITextRange, withText text: String) {
        guard let range = range as? TerminalTextRange else { return }
        apply(document.replace(range.range, with: text))
    }

    var selectedTextRange: UITextRange? {
        get { TerminalTextRange(document.selection) }
        set {
            guard let range = newValue as? TerminalTextRange else { return }
            document.select(range.range)
        }
    }

    var markedTextRange: UITextRange? {
        document.marked.map(TerminalTextRange.init)
    }

    var markedTextStyle: [NSAttributedString.Key: Any]? {
        get { nil }
        set {}
    }

    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        apply(document.setMarked(markedText ?? "", selectedRange: selectedRange))
    }

    func unmarkText() {
        apply(document.unmark())
    }

    var beginningOfDocument: UITextPosition { TerminalTextPosition(0) }
    var endOfDocument: UITextPosition { TerminalTextPosition(document.length) }

    func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
        guard let from = fromPosition as? TerminalTextPosition, let to = toPosition as? TerminalTextPosition else { return nil }
        return TerminalTextRange(from: from.offset, to: to.offset)
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        guard let position = position as? TerminalTextPosition else { return nil }
        let moved = position.offset + offset
        return (0...document.length).contains(moved) ? TerminalTextPosition(moved) : nil
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        switch direction {
        case .left, .up: self.position(from: position, offset: -offset)
        case .right, .down: self.position(from: position, offset: offset)
        @unknown default: nil
        }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        let lhs = (position as? TerminalTextPosition)?.offset ?? 0
        let rhs = (other as? TerminalTextPosition)?.offset ?? 0
        return lhs < rhs ? .orderedAscending : lhs > rhs ? .orderedDescending : .orderedSame
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        ((toPosition as? TerminalTextPosition)?.offset ?? 0) - ((from as? TerminalTextPosition)?.offset ?? 0)
    }

    var tokenizer: UITextInputTokenizer { textTokenizer }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        switch direction {
        case .left, .up: range.start
        case .right, .down: range.end
        @unknown default: nil
        }
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        guard let position = position as? TerminalTextPosition else { return nil }
        switch direction {
        case .left, .up: return TerminalTextRange(from: 0, to: position.offset)
        case .right, .down: return TerminalTextRange(from: position.offset, to: document.length)
        @unknown default: return nil
        }
    }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection {
        .leftToRight
    }

    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    // The text sits at the terminal's cursor, where dictation and input methods show
    // what they're doing.

    func firstRect(for range: UITextRange) -> CGRect { cursorRect }

    func caretRect(for position: UITextPosition) -> CGRect {
        CGRect(x: cursorRect.minX, y: cursorRect.minY, width: 2, height: cursorRect.height)
    }

    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }

    func closestPosition(to point: CGPoint) -> UITextPosition? { endOfDocument }

    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { range.end }

    func characterRange(at point: CGPoint) -> UITextRange? { nil }

    /// Dictation offers alternatives for what it heard; the best one is typed.
    func insertText(_ text: String, alternatives: [String], style: UITextAlternativeStyle) {
        insertText(text)
    }
}
