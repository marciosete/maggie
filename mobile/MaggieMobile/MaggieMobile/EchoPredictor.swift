import Foundation

/// Whether typed characters show before the Mac echoes them.
enum PredictiveTyping: String, CaseIterable, Identifiable {
    /// Only on a slow link, as mosh does: home Wi-Fi feels the same as without.
    case auto
    case on
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Auto"
        case .on: return "On"
        case .off: return "Off"
        }
    }
}

/// Mosh-style local echo: what is typed shows at once, underlined, where the Mac's
/// terminal will put it, and goes away as the real echo arrives in its place.
///
/// It only guesses where guessing is safe: printable characters and Backspace on the
/// primary screen, never after Ctrl or in a paste, and never past the end of the line.
/// A session must first show that it echoes (a guess confirmed), so a password prompt,
/// which doesn't, never shows what is typed. Any guess the Mac contradicts drops them
/// all and the session has to prove itself again.
struct EchoPredictor: Equatable {
    struct Prediction: Equatable {
        let x: Int
        let y: Int

        /// Nil for a Backspace: the cell shows blank.
        let character: Character?
        let typedAt: Date
    }

    /// The round trip above which Auto shows guesses.
    static let threshold: TimeInterval = 0.06

    /// A guess the Mac hasn't confirmed by then is taken as wrong.
    static let patience: TimeInterval = 2

    var mode: PredictiveTyping = .auto
    private(set) var predictions: [Prediction] = []

    /// The session has echoed a guess back, so guesses may show.
    private(set) var trusted = false

    /// Where the next guess goes, once guessing.
    private var cursor: (x: Int, y: Int)?

    static func == (lhs: EchoPredictor, rhs: EchoPredictor) -> Bool {
        lhs.mode == rhs.mode && lhs.predictions == rhs.predictions && lhs.trusted == rhs.trusted
    }

    /// Whether guesses are on for a link with this round trip.
    func isActive(roundTrip: TimeInterval?) -> Bool {
        switch mode {
        case .off: return false
        case .on: return true
        case .auto: return (roundTrip ?? 0) > Self.threshold
        }
    }

    /// The guesses to draw now: none until the session is trusted.
    var visible: [Prediction] { trusted ? predictions : [] }

    /// Something was typed. `screen` is what the device shows; `allowed` says whether
    /// guessing is on at all (the round trip, the primary screen, no paste).
    mutating func typed(_ text: String, on screen: TerminalScreen?, allowed: Bool, now: Date = Date()) {
        guard allowed, let screen, let start = cursor ?? screen.cursor.map({ ($0.x, $0.y) }) else {
            reset()
            return
        }
        var position = start
        for character in text {
            // Only plain printable characters, and none that end the line.
            guard character.isPrintableForEcho, position.x < screen.columns - 1 else {
                reset()
                return
            }
            predictions.append(Prediction(x: position.x, y: position.y, character: character, typedAt: now))
            position.x += 1
        }
        cursor = position
    }

    /// Backspace was typed: a pending guess goes, or the cell before the cursor clears.
    mutating func backspace(on screen: TerminalScreen?, allowed: Bool, now: Date = Date()) {
        guard allowed, let screen, let position = cursor ?? screen.cursor.map({ ($0.x, $0.y) }), position.x > 0 else {
            reset()
            return
        }
        if let last = predictions.last, last.character != nil, last.x == position.x - 1, last.y == position.y {
            predictions.removeLast()
        } else {
            predictions.append(Prediction(x: position.x - 1, y: position.y, character: nil, typedAt: now))
        }
        cursor = (position.x - 1, position.y)
    }

    /// Any other key: what it does can't be guessed, so guessing starts over. Trust stays.
    mutating func reset() {
        predictions = []
        cursor = nil
    }

    /// Checks the guesses against what the Mac's terminal now shows: those that came
    /// true go, and one the Mac contradicted drops them all and the trust with them.
    mutating func reconcile(with screen: TerminalScreen, now: Date = Date()) {
        guard !predictions.isEmpty else {
            cursor = nil
            return
        }
        guard let real = screen.cursor else {
            reset()
            return
        }

        while let first = predictions.first {
            let shown = screen.cell(x: first.x, y: first.y).text
            let confirmed: Bool
            if let character = first.character {
                confirmed = shown == String(character)
            } else {
                confirmed = shown.isEmpty || shown == " "
            }
            // The cursor has passed the guess's cell: it is final, right or wrong.
            let passed = real.y > first.y || (real.y == first.y && real.x > first.x) || (first.character == nil && real.y == first.y && real.x <= first.x)

            if confirmed && passed {
                predictions.removeFirst()
                trusted = true
            } else if passed || now.timeIntervalSince(first.typedAt) > Self.patience {
                trusted = false
                reset()
                return
            } else {
                break
            }
        }
        if predictions.isEmpty { cursor = nil }
    }
}

extension Character {
    /// Printable ASCII, the characters a shell or an agent's prompt echo as typed.
    var isPrintableForEcho: Bool {
        guard let scalar = unicodeScalars.first, unicodeScalars.count == 1 else { return false }
        return scalar.value >= 0x20 && scalar.value < 0x7F
    }
}
