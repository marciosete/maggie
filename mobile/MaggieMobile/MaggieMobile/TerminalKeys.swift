import UIKit

/// A key the terminal encodes itself, beyond typed text.
enum TerminalKey: Equatable {
    case up, down, left, right
    case home, end, pageUp, pageDown
    case insert, delete
    case tab, enter, escape, backspace
    case function(Int)

    /// A character typed with modifiers, such as Ctrl-C.
    case character(Character)
}

/// Modifier keys, from a hardware keyboard or the accessory bar.
struct TerminalModifiers: OptionSet, Equatable {
    let rawValue: Int
    static let shift = TerminalModifiers(rawValue: 1 << 0)
    static let control = TerminalModifiers(rawValue: 1 << 1)
    static let option = TerminalModifiers(rawValue: 1 << 2)
    static let command = TerminalModifiers(rawValue: 1 << 3)

    init(rawValue: Int) {
        self.rawValue = rawValue
    }

    init(_ flags: UIKeyModifierFlags) {
        var modifiers: TerminalModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.alternate) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        self = modifiers
    }
}

extension TerminalKey {
    /// The key a hardware key press means, if the terminal encodes it rather than the
    /// text system. Characters only count with Control or Option held.
    init?(press key: UIKey) {
        switch key.keyCode {
        case .keyboardUpArrow: self = .up
        case .keyboardDownArrow: self = .down
        case .keyboardLeftArrow: self = .left
        case .keyboardRightArrow: self = .right
        case .keyboardHome: self = .home
        case .keyboardEnd: self = .end
        case .keyboardPageUp: self = .pageUp
        case .keyboardPageDown: self = .pageDown
        case .keyboardInsert: self = .insert
        case .keyboardDeleteForward: self = .delete
        case .keyboardTab: self = .tab
        case .keyboardReturnOrEnter, .keypadEnter: self = .enter
        case .keyboardEscape: self = .escape
        case .keyboardDeleteOrBackspace: self = .backspace
        case .keyboardF1: self = .function(1)
        case .keyboardF2: self = .function(2)
        case .keyboardF3: self = .function(3)
        case .keyboardF4: self = .function(4)
        case .keyboardF5: self = .function(5)
        case .keyboardF6: self = .function(6)
        case .keyboardF7: self = .function(7)
        case .keyboardF8: self = .function(8)
        case .keyboardF9: self = .function(9)
        case .keyboardF10: self = .function(10)
        case .keyboardF11: self = .function(11)
        case .keyboardF12: self = .function(12)
        default:
            let modifiers = TerminalModifiers(key.modifierFlags)
            guard !modifiers.isDisjoint(with: [.control, .option]), !modifiers.contains(.command),
                  let character = key.charactersIgnoringModifiers.first else { return nil }
            self = .character(character)
        }
    }
}
