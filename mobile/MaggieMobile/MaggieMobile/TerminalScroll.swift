import Foundation

/// A finger's scroll, turned into what the Mac's scroll wheel would send the program:
/// mouse wheel events to one that asked for the mouse, such as Claude Code; arrow keys
/// on the alternate screen otherwise, as Ghostty's alternate scroll does for less or
/// man. With neither, the scrollback here moves instead.
enum TerminalScroll {
    enum Mouse: Equatable {
        /// `ESC [ < b ; x ; y M` (mode 1006).
        case sgr

        /// `ESC [ M` and three bytes, for programs that didn't ask for SGR.
        case legacy
    }

    /// The bytes for `rows` wheel steps, up when positive, at a 0-based `cell`; nil when
    /// the scrollback should move instead.
    static func events(
        rows: Int,
        at cell: (x: Int, y: Int),
        mouse: Mouse?,
        alternateScreen: Bool,
        arrows: (_ up: Bool) -> Data
    ) -> Data? {
        let up = rows > 0
        let count = abs(rows)
        if let mouse {
            let one = wheel(up: up, at: cell, mouse: mouse)
            return (0..<count).reduce(into: Data()) { all, _ in all += one }
        }
        guard alternateScreen else { return nil }
        let key = arrows(up)
        return (0..<count).reduce(into: Data()) { all, _ in all += key }
    }

    /// One wheel step: button 64 up, 65 down.
    static func wheel(up: Bool, at cell: (x: Int, y: Int), mouse: Mouse) -> Data {
        let button = up ? 64 : 65
        let x = cell.x + 1
        let y = cell.y + 1
        switch mouse {
        case .sgr:
            return Data("\u{1b}[<\(button);\(x);\(y)M".utf8)
        case .legacy:
            // Each value travels as one byte offset by 32; coordinates past 223 can't.
            return Data([0x1B, 0x5B, 0x4D, UInt8(32 + button), UInt8(min(255, 32 + x)), UInt8(min(255, 32 + y))])
        }
    }
}
