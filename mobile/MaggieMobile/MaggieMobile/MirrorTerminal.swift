import Foundation
import GhosttyVt

/// A copy of a Mac session's terminal, kept by libghostty-vt, Ghostty's own engine:
/// rebuilt from the Mac's snapshot, then fed the same bytes the Mac's terminal gets.
/// It never answers the programs on the Mac; the Mac's own terminal does.
@MainActor
final class MirrorTerminal {
    nonisolated(unsafe) private var terminal: GhosttyTerminal?
    nonisolated(unsafe) private var renderState: GhosttyRenderState?
    nonisolated(unsafe) private var rowIterator: GhosttyRenderStateRowIterator?
    nonisolated(unsafe) private var rowCells: GhosttyRenderStateRowCells?
    nonisolated(unsafe) private var encoder: GhosttyKeyEncoder?
    nonisolated(unsafe) private var keyEvent: GhosttyKeyEvent?

    init(columns: UInt16 = 80, rows: UInt16 = 24) {
        ghostty_terminal_new(nil, &terminal, columns, rows)
        ghostty_render_state_new(nil, &renderState)
        ghostty_render_state_row_iterator_new(nil, &rowIterator)
        ghostty_render_state_row_cells_new(nil, &rowCells)
        ghostty_key_encoder_new(nil, &encoder)
        ghostty_key_event_new(nil, &keyEvent)
    }

    deinit {
        ghostty_key_event_free(keyEvent)
        ghostty_key_encoder_free(encoder)
        ghostty_render_state_row_cells_free(rowCells)
        ghostty_render_state_row_iterator_free(rowIterator)
        ghostty_render_state_free(renderState)
        ghostty_terminal_free(terminal)
    }

    // MARK: Feeding

    /// Replaces the terminal with a fresh one of the Mac's size, written with the Mac's
    /// snapshot: its screen as VT sequences. False for an empty size, leaving the
    /// terminal as it was.
    @discardableResult
    func restore(columns: UInt16, rows: UInt16, vt: Data) -> Bool {
        guard columns > 0, rows > 0 else { return false }
        var fresh: GhosttyTerminal?
        guard ghostty_terminal_new(nil, &fresh, columns, rows) == GHOSTTY_SUCCESS, let fresh else { return false }
        ghostty_terminal_free(terminal)
        terminal = fresh
        write(vt)
        return true
    }

    func write(_ data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            ghostty_terminal_vt_write(terminal, base, raw.count)
        }
    }

    func write(_ text: String) {
        write(Data(text.utf8))
    }

    func resize(columns: UInt16, rows: UInt16) {
        guard columns > 0, rows > 0, columns != self.columns || rows != self.rows else { return }
        ghostty_terminal_resize(terminal, columns, rows, 1, 1)
    }

    // MARK: Reading

    var columns: UInt16 { value(GHOSTTY_TERMINAL_DATA_COLS, default: 0) }
    var rows: UInt16 { value(GHOSTTY_TERMINAL_DATA_ROWS, default: 0) }

    var isAlternateScreen: Bool {
        value(GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, default: GHOSTTY_TERMINAL_SCREEN_PRIMARY) == GHOSTTY_TERMINAL_SCREEN_ALTERNATE
    }

    var bracketedPaste: Bool { mode(2004) }

    /// How the program asked for mouse events, if it did: any of the tracking modes
    /// (X10, normal, button, any), in SGR encoding (1006) or the old one.
    var mouseTracking: TerminalScroll.Mouse? {
        guard mode(9) || mode(1000) || mode(1002) || mode(1003) else { return nil }
        return mode(1006) ? .sgr : .legacy
    }

    /// Whether a DEC private mode is set, such as 2004 for bracketed paste.
    func mode(_ number: UInt16, ansi: Bool = false) -> Bool {
        var config = GhosttyTerminalModeConfig()
        config.mode = ghostty_mode_new(number, ansi)
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &config) == GHOSTTY_SUCCESS else { return false }
        return config.value
    }

    /// Where the viewport is in the scrollback, in rows.
    var scrollbar: (total: Int, offset: Int, length: Int) {
        let bar: GhosttyTerminalScrollbar = value(GHOSTTY_TERMINAL_DATA_SCROLLBAR, default: GhosttyTerminalScrollbar())
        return (Int(bar.total), Int(bar.offset), Int(bar.len))
    }

    var isAtBottom: Bool { value(GHOSTTY_TERMINAL_DATA_VIEWPORT_ACTIVE, default: true) }

    /// Scrolls through the scrollback; negative goes up.
    func scroll(by rows: Int) {
        var scroll = GhosttyTerminalScrollViewport()
        scroll.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA
        scroll.value.delta = rows
        ghostty_terminal_scroll_viewport(terminal, scroll)
    }

    func scrollToBottom() {
        var scroll = GhosttyTerminalScrollViewport()
        scroll.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM
        ghostty_terminal_scroll_viewport(terminal, scroll)
    }

    /// The whole screen as plain text, trailing space trimmed.
    func plainText() -> String {
        // A new formatter writes plain text, trimmed.
        var formatter: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &formatter, terminal) == GHOSTTY_SUCCESS else { return "" }
        defer { ghostty_formatter_free(formatter) }
        var pointer: UnsafeMutablePointer<UInt8>?
        var length = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &pointer, &length) == GHOSTTY_SUCCESS, let pointer else { return "" }
        defer { ghostty_free(nil, pointer, length) }
        return String(decoding: UnsafeBufferPointer(start: pointer, count: length), as: UTF8.self)
    }

    private func value<T>(_ key: GhosttyTerminalData, default fallback: T) -> T {
        var out = fallback
        guard ghostty_terminal_get(terminal, key, &out) == GHOSTTY_SUCCESS else { return fallback }
        return out
    }

    // MARK: Drawing

    /// What the viewport shows now, for drawing. Nil when nothing changed since the last
    /// call, unless `force`.
    func screen(force: Bool = false) -> TerminalScreen? {
        guard ghostty_render_state_update(renderState, terminal) == GHOSTTY_SUCCESS else { return nil }
        var dirty = GHOSTTY_RENDER_STATE_DIRTY_FALSE
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_DIRTY, &dirty)
        guard force || dirty != GHOSTTY_RENDER_STATE_DIRTY_FALSE else { return nil }
        defer { ghostty_render_state_clean(renderState) }

        var colors = GhosttyRenderStateColors()
        colors.size = MemoryLayout<GhosttyRenderStateColors>.size
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors)
        var cursor = GhosttyRenderStateCursor()
        cursor.size = MemoryLayout<GhosttyRenderStateCursor>.size
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor)
        var columns: UInt16 = 0
        var rows: UInt16 = 0
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_COLS, &columns)
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_ROWS, &rows)

        var screen = TerminalScreen(
            columns: Int(columns),
            rows: Int(rows),
            foreground: RGB(colors.foreground),
            background: RGB(colors.background),
            cursor: cursor.visible && cursor.viewport_has_value
                ? TerminalScreen.Cursor(x: Int(cursor.viewport_x), y: Int(cursor.viewport_y), style: .init(cursor.visual_style))
                : nil,
            cells: [])
        screen.cells.reserveCapacity(screen.columns * screen.rows)

        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &rowIterator)
        var text = [UInt8](repeating: 0, count: 64)
        while ghostty_render_state_row_iterator_next(rowIterator) {
            ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &rowCells)
            var x = 0
            while ghostty_render_state_row_cells_next(rowCells) {
                screen.cells.append(cell(&text, defaults: screen))
                x += 1
            }
            // Keep the grid rectangular whatever a row reports.
            while x < screen.columns {
                screen.cells.append(.blank)
                x += 1
            }
            if x > screen.columns { screen.cells.removeLast(x - screen.columns) }
        }
        while screen.cells.count < screen.columns * screen.rows { screen.cells.append(.blank) }
        return screen
    }

    private func cell(_ buffer: inout [UInt8], defaults: TerminalScreen) -> TerminalScreen.Cell {
        var style = GhosttyStyle()
        ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style)

        var raw = GhosttyCell()
        ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw)
        var wide = GHOSTTY_CELL_WIDE_NARROW
        ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide)

        var text = ""
        var length: UInt32 = 0
        ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN, &length)
        if length > 0 {
            buffer.withUnsafeMutableBufferPointer { bytes in
                var utf8 = GhosttyBuffer(ptr: bytes.baseAddress, cap: bytes.count, len: 0)
                if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8, &utf8) == GHOSTTY_SUCCESS {
                    text = String(decoding: UnsafeBufferPointer(start: bytes.baseAddress, count: utf8.len), as: UTF8.self)
                }
            }
        }

        var foreground: RGB?
        var color = GhosttyColorRgb()
        if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &color) == GHOSTTY_SUCCESS {
            foreground = RGB(color)
        }
        var background: RGB?
        if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &color) == GHOSTTY_SUCCESS {
            background = RGB(color)
        }
        if style.has(.inverse) {
            let swapped = foreground ?? defaults.foreground
            foreground = background ?? defaults.background
            background = swapped
        }

        var flags: TerminalScreen.Cell.Flags = []
        if style.has(.bold) { flags.insert(.bold) }
        if style.has(.italic) { flags.insert(.italic) }
        if style.has(.faint) { flags.insert(.faint) }
        if style.has(.underline) { flags.insert(.underline) }
        if style.has(.strikethrough) { flags.insert(.strikethrough) }
        if style.has(.invisible) { text = "" }
        if wide == GHOSTTY_CELL_WIDE_WIDE { flags.insert(.wide) }
        if wide == GHOSTTY_CELL_WIDE_SPACER_TAIL || wide == GHOSTTY_CELL_WIDE_SPACER_HEAD { flags.insert(.spacer) }

        return TerminalScreen.Cell(text: text, foreground: foreground, background: background, flags: flags)
    }

    // MARK: Input

    /// The bytes the Mac's terminal expects for a key, as its modes ask: arrows in
    /// application mode after DECCKM, the Kitty keyboard protocol when on, and so on.
    func encode(key: TerminalKey, modifiers: TerminalModifiers = []) -> Data {
        ghostty_key_encoder_set_from_terminal(encoder, terminal)
        ghostty_key_event_set_action(keyEvent, GHOSTTY_KEY_ACTION_PRESS)
        ghostty_key_event_set_mods(keyEvent, Self.mods(modifiers))

        var utf8: [UInt8] = []
        switch key {
        case .character(let character):
            let lower = Character(character.lowercased())
            ghostty_key_event_set_key(keyEvent, Self.characterKeys[lower] ?? GHOSTTY_KEY_UNIDENTIFIED)
            utf8 = Array(String(character).utf8)
            if let scalar = lower.unicodeScalars.first {
                ghostty_key_event_set_unshifted_codepoint(keyEvent, scalar.value)
            }
        default:
            ghostty_key_event_set_key(keyEvent, Self.ghosttyKey(key))
            ghostty_key_event_set_unshifted_codepoint(keyEvent, 0)
        }

        return utf8.withUnsafeBufferPointer { text -> Data in
            // The event borrows the text, so it is cleared before the text goes away.
            ghostty_key_event_set_utf8(keyEvent, GhosttyString(ptr: text.baseAddress, len: text.count))
            defer { ghostty_key_event_set_utf8(keyEvent, GhosttyString()) }
            var out = [UInt8](repeating: 0, count: 128)
            var length = 0
            guard ghostty_key_encoder_encode(encoder, keyEvent, &out, out.count, &length) == GHOSTTY_SUCCESS else { return Data() }
            return Data(out.prefix(length))
        }
    }

    /// Pasted text, bracketed when the program asked for it, with unsafe control
    /// characters made harmless.
    func encodePaste(_ text: String) -> Data {
        var data = Array(text.utf8CString.dropLast())
        var out = [UInt8](repeating: 0, count: data.count * 2 + 16)
        var written = 0
        let bracketed = bracketedPaste
        var result = ghostty_paste_encode(&data, data.count, bracketed, &out, out.count, &written)
        if result == GHOSTTY_OUT_OF_SPACE {
            data = Array(text.utf8CString.dropLast())
            out = [UInt8](repeating: 0, count: written)
            result = ghostty_paste_encode(&data, data.count, bracketed, &out, out.count, &written)
        }
        guard result == GHOSTTY_SUCCESS else { return Data(text.utf8) }
        return Data(out.prefix(written))
    }

    private static func mods(_ modifiers: TerminalModifiers) -> GhosttyMods {
        var mods: GhosttyMods = 0
        if modifiers.contains(.shift) { mods |= GhosttyMods(GHOSTTY_MODS_SHIFT) }
        if modifiers.contains(.control) { mods |= GhosttyMods(GHOSTTY_MODS_CTRL) }
        if modifiers.contains(.option) { mods |= GhosttyMods(GHOSTTY_MODS_ALT) }
        if modifiers.contains(.command) { mods |= GhosttyMods(GHOSTTY_MODS_SUPER) }
        return mods
    }

    private static func ghosttyKey(_ key: TerminalKey) -> GhosttyKey {
        switch key {
        case .up: return GHOSTTY_KEY_ARROW_UP
        case .down: return GHOSTTY_KEY_ARROW_DOWN
        case .left: return GHOSTTY_KEY_ARROW_LEFT
        case .right: return GHOSTTY_KEY_ARROW_RIGHT
        case .home: return GHOSTTY_KEY_HOME
        case .end: return GHOSTTY_KEY_END
        case .pageUp: return GHOSTTY_KEY_PAGE_UP
        case .pageDown: return GHOSTTY_KEY_PAGE_DOWN
        case .insert: return GHOSTTY_KEY_INSERT
        case .delete: return GHOSTTY_KEY_DELETE
        case .tab: return GHOSTTY_KEY_TAB
        case .enter: return GHOSTTY_KEY_ENTER
        case .escape: return GHOSTTY_KEY_ESCAPE
        case .backspace: return GHOSTTY_KEY_BACKSPACE
        case .function(let number):
            let keys = [GHOSTTY_KEY_F1, GHOSTTY_KEY_F2, GHOSTTY_KEY_F3, GHOSTTY_KEY_F4, GHOSTTY_KEY_F5, GHOSTTY_KEY_F6,
                        GHOSTTY_KEY_F7, GHOSTTY_KEY_F8, GHOSTTY_KEY_F9, GHOSTTY_KEY_F10, GHOSTTY_KEY_F11, GHOSTTY_KEY_F12]
            return keys.indices.contains(number - 1) ? keys[number - 1] : GHOSTTY_KEY_UNIDENTIFIED
        case .character: return GHOSTTY_KEY_UNIDENTIFIED
        }
    }

    /// The physical keys for characters, so Ctrl and Alt combinations encode as a
    /// keyboard would send them.
    private static let characterKeys: [Character: GhosttyKey] = [
        "a": GHOSTTY_KEY_A, "b": GHOSTTY_KEY_B, "c": GHOSTTY_KEY_C, "d": GHOSTTY_KEY_D, "e": GHOSTTY_KEY_E,
        "f": GHOSTTY_KEY_F, "g": GHOSTTY_KEY_G, "h": GHOSTTY_KEY_H, "i": GHOSTTY_KEY_I, "j": GHOSTTY_KEY_J,
        "k": GHOSTTY_KEY_K, "l": GHOSTTY_KEY_L, "m": GHOSTTY_KEY_M, "n": GHOSTTY_KEY_N, "o": GHOSTTY_KEY_O,
        "p": GHOSTTY_KEY_P, "q": GHOSTTY_KEY_Q, "r": GHOSTTY_KEY_R, "s": GHOSTTY_KEY_S, "t": GHOSTTY_KEY_T,
        "u": GHOSTTY_KEY_U, "v": GHOSTTY_KEY_V, "w": GHOSTTY_KEY_W, "x": GHOSTTY_KEY_X, "y": GHOSTTY_KEY_Y,
        "z": GHOSTTY_KEY_Z,
        "0": GHOSTTY_KEY_DIGIT_0, "1": GHOSTTY_KEY_DIGIT_1, "2": GHOSTTY_KEY_DIGIT_2, "3": GHOSTTY_KEY_DIGIT_3,
        "4": GHOSTTY_KEY_DIGIT_4, "5": GHOSTTY_KEY_DIGIT_5, "6": GHOSTTY_KEY_DIGIT_6, "7": GHOSTTY_KEY_DIGIT_7,
        "8": GHOSTTY_KEY_DIGIT_8, "9": GHOSTTY_KEY_DIGIT_9,
        " ": GHOSTTY_KEY_SPACE, "-": GHOSTTY_KEY_MINUS, "=": GHOSTTY_KEY_EQUAL, "[": GHOSTTY_KEY_BRACKET_LEFT,
        "]": GHOSTTY_KEY_BRACKET_RIGHT, "\\": GHOSTTY_KEY_BACKSLASH, ";": GHOSTTY_KEY_SEMICOLON,
        "'": GHOSTTY_KEY_QUOTE, "`": GHOSTTY_KEY_BACKQUOTE, ",": GHOSTTY_KEY_COMMA, ".": GHOSTTY_KEY_PERIOD,
        "/": GHOSTTY_KEY_SLASH,
    ]
}

private extension GhosttyStyle {
    /// The bits of `GhosttyStyleFlags` in ghostty/vt/style.h, whose macros Swift doesn't
    /// import.
    enum Flag: GhosttyStyleFlags {
        case bold = 0x01
        case italic = 0x02
        case faint = 0x04
        case inverse = 0x10
        case invisible = 0x20
        case strikethrough = 0x40

        /// Any underline style: the three bits that hold which.
        case underline = 0x700
    }

    func has(_ flag: Flag) -> Bool { flags & flag.rawValue != 0 }
}

/// A color as the terminal resolved it.
struct RGB: Equatable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8

    init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(_ color: GhosttyColorRgb) {
        self.init(red: color.r, green: color.g, blue: color.b)
    }
}

/// The viewport at one moment: a grid of cells, row by row, and the cursor.
struct TerminalScreen: Equatable {
    struct Cell: Equatable {
        struct Flags: OptionSet, Equatable {
            let rawValue: UInt8
            static let bold = Flags(rawValue: 1 << 0)
            static let italic = Flags(rawValue: 1 << 1)
            static let faint = Flags(rawValue: 1 << 2)
            static let underline = Flags(rawValue: 1 << 3)
            static let strikethrough = Flags(rawValue: 1 << 4)

            /// The first half of a wide character.
            static let wide = Flags(rawValue: 1 << 5)

            /// The second half of a wide character, or the gap a wrapped one left.
            static let spacer = Flags(rawValue: 1 << 6)
        }

        var text: String
        var foreground: RGB?
        var background: RGB?
        var flags: Flags

        static let blank = Cell(text: "", foreground: nil, background: nil, flags: [])
    }

    struct Cursor: Equatable {
        enum Style: Equatable {
            case block, hollowBlock, bar, underline

            init(_ style: GhosttyCursorStyle) {
                switch style {
                case GHOSTTY_CURSOR_STYLE_BAR: self = .bar
                case GHOSTTY_CURSOR_STYLE_UNDERLINE: self = .underline
                case GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW: self = .hollowBlock
                default: self = .block
                }
            }
        }

        var x: Int
        var y: Int
        var style: Style
    }

    var columns: Int
    var rows: Int
    var foreground: RGB
    var background: RGB
    var cursor: Cursor?
    var cells: [Cell]

    func cell(x: Int, y: Int) -> Cell {
        let index = y * columns + x
        return cells.indices.contains(index) ? cells[index] : .blank
    }

    /// The text of the cells from `start` to `end` (inclusive, in reading order), one
    /// line per row, trailing spaces trimmed.
    func text(from start: (x: Int, y: Int), to end: (x: Int, y: Int)) -> String {
        let (first, last) = (start.y, start.x) <= (end.y, end.x) ? (start, end) : (end, start)
        var lines: [String] = []
        for y in first.y...last.y where y < rows {
            let from = y == first.y ? first.x : 0
            let to = y == last.y ? last.x : columns - 1
            var line = ""
            for x in from...max(from, to) where x < columns {
                let cell = cell(x: x, y: y)
                guard !cell.flags.contains(.spacer) else { continue }
                line += cell.text.isEmpty ? " " : cell.text
            }
            while line.hasSuffix(" ") { line.removeLast() }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}
