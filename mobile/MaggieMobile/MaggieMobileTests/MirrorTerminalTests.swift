import Combine
import Foundation
import Testing
@testable import Maggie

@MainActor
struct KeyboardAccessoryTests {
    @Test func theOnScreenKeyboardKeepsTheFullBar() {
        let state = KeyboardAccessoryState()
        // An on-screen keyboard with the bar on top, on a 1366-point-tall iPad.
        state.keyboardFrameChanged(CGRect(x: 0, y: 900, width: 1024, height: 466), screenHeight: 1366)
        #expect(!state.hardwareKeyboard)
        // Only the bar and the shortcut row: typing on a hardware keyboard.
        state.keyboardFrameChanged(CGRect(x: 0, y: 1270, width: 1024, height: 96), screenHeight: 1366)
        #expect(state.hardwareKeyboard)
        // A keyboard leaving the screen says nothing new.
        state.keyboardFrameChanged(CGRect(x: 0, y: 1366, width: 1024, height: 466), screenHeight: 1366)
        #expect(state.hardwareKeyboard)
    }

    @Test func controlLatchesForOneKey() {
        let state = KeyboardAccessoryState()
        state.controlLatched = true
        #expect(state.consumeControl())
        #expect(!state.consumeControl())
    }

    /// Each key typed asks for Ctrl; without it, the bar must not redraw, or the
    /// on-screen keyboard stops repeating a held delete key.
    @Test func typingWithoutControlLeavesTheBarAlone() {
        let state = KeyboardAccessoryState()
        var changes = 0
        let watch = state.objectWillChange.sink { changes += 1 }
        defer { watch.cancel() }
        for _ in 0..<5 { #expect(!state.consumeControl()) }
        #expect(changes == 0)
    }
}

@MainActor
struct MirrorTerminalTests {
    @Test func aRecordedStreamReproducesTheScreen() {
        let terminal = MirrorTerminal(columns: 20, rows: 4)
        // A prompt, a command, colored output, a carriage-return progress line, and a
        // line cleared and rewritten, as a shell and Claude print them.
        let stream = [
            "$ ls\r\n",
            "\u{1b}[34mDocs\u{1b}[0m  \u{1b}[1mREADME\u{1b}[0m\r\n",
            "50%\r100%\r\n",
            "draft\u{1b}[2K\rfinal",
        ]
        for chunk in stream { terminal.write(chunk) }
        #expect(terminal.plainText() == "$ ls\nDocs  README\n100%\nfinal")
    }

    @Test func bytesSplitAnywhereGiveTheSameScreen() {
        let whole = MirrorTerminal(columns: 30, rows: 3)
        let split = MirrorTerminal(columns: 30, rows: 3)
        let bytes = Array("\u{1b}[1;31mred bold\u{1b}[0m and ünïcødé\r\n✳ done".utf8)
        whole.write(Data(bytes))
        for byte in bytes { split.write(Data([byte])) }
        #expect(whole.plainText() == split.plainText())
        #expect(split.plainText().hasSuffix("✳ done"))
    }

    @Test func theAlternateScreenComesAndGoes() {
        let terminal = MirrorTerminal(columns: 20, rows: 3)
        terminal.write("shell\r\n")
        terminal.write("\u{1b}[?1049h\u{1b}[Hvim")
        #expect(terminal.isAlternateScreen)
        #expect(terminal.plainText() == "vim")
        terminal.write("\u{1b}[?1049l")
        #expect(!terminal.isAlternateScreen)
        #expect(terminal.plainText().hasPrefix("shell"))
    }

    @Test func arrowsFollowTheCursorKeyMode() {
        let terminal = MirrorTerminal()
        #expect(terminal.encode(key: .up) == Data("\u{1b}[A".utf8))
        #expect(terminal.encode(key: .left) == Data("\u{1b}[D".utf8))
        terminal.write("\u{1b}[?1h")
        #expect(terminal.encode(key: .up) == Data("\u{1b}OA".utf8))
        #expect(terminal.encode(key: .left) == Data("\u{1b}OD".utf8))
        terminal.write("\u{1b}[?1l")
        #expect(terminal.encode(key: .up) == Data("\u{1b}[A".utf8))
    }

    @Test func controlAndSpecialKeys() {
        let terminal = MirrorTerminal()
        #expect(terminal.encode(key: .character("c"), modifiers: .control) == Data([0x03]))
        #expect(terminal.encode(key: .enter) == Data([0x0D]))
        #expect(terminal.encode(key: .escape) == Data([0x1B]))
        #expect(terminal.encode(key: .tab) == Data([0x09]))
        #expect(terminal.encode(key: .tab, modifiers: .shift) == Data("\u{1b}[Z".utf8))
        #expect(terminal.encode(key: .backspace) == Data([0x7F]))
    }

    @Test func pasteIsBracketedWhenAsked() {
        let terminal = MirrorTerminal()
        #expect(terminal.encodePaste("echo hi") == Data("echo hi".utf8))
        terminal.write("\u{1b}[?2004h")
        #expect(terminal.bracketedPaste)
        #expect(terminal.encodePaste("echo hi") == Data("\u{1b}[200~echo hi\u{1b}[201~".utf8))
    }

    @Test func theScreenCarriesTextColorsAndCursor() throws {
        let terminal = MirrorTerminal(columns: 10, rows: 2)
        terminal.write("\u{1b}[38;2;255;0;0mR\u{1b}[0m\u{1b}[7mI\u{1b}[0m界")
        let screen = try #require(terminal.screen(force: true))
        #expect(screen.columns == 10 && screen.rows == 2)
        #expect(screen.cells.count == 20)
        #expect(screen.cell(x: 0, y: 0).text == "R")
        #expect(screen.cell(x: 0, y: 0).foreground == RGB(red: 255, green: 0, blue: 0))
        // Inverse swaps the colors.
        #expect(screen.cell(x: 1, y: 0).background == screen.foreground)
        #expect(screen.cell(x: 2, y: 0).text == "界")
        #expect(screen.cell(x: 2, y: 0).flags.contains(.wide))
        #expect(screen.cell(x: 3, y: 0).flags.contains(.spacer))
        #expect(screen.cursor?.x == 4 && screen.cursor?.y == 0)
        #expect(screen.text(from: (0, 0), to: (9, 0)) == "RI界")

        // Nothing changed, nothing to draw.
        #expect(terminal.screen() == nil)
    }

    @Test func everyTextStyleIsRead() throws {
        let styles: [(sgr: String, flags: TerminalScreen.Cell.Flags)] = [
            ("1", .bold), ("2", .faint), ("3", .italic), ("4", .underline), ("4:3", .underline),
            ("5", []), ("9", .strikethrough), ("53", []),
        ]
        for style in styles {
            let terminal = MirrorTerminal(columns: 4, rows: 1)
            terminal.write("\u{1b}[\(style.sgr)mx")
            let cell = try #require(terminal.screen(force: true)).cell(x: 0, y: 0)
            #expect(cell.text == "x")
            #expect(cell.flags == style.flags, "SGR \(style.sgr)")
        }

        let terminal = MirrorTerminal(columns: 4, rows: 1)
        terminal.write("\u{1b}[7mi\u{1b}[0;8mh")
        let screen = try #require(terminal.screen(force: true))
        #expect(screen.cell(x: 0, y: 0).foreground == screen.background)
        #expect(screen.cell(x: 0, y: 0).background == screen.foreground)
        #expect(screen.cell(x: 1, y: 0).text.isEmpty)
    }

    @Test func resizesFollowTheMac() {
        let terminal = MirrorTerminal(columns: 80, rows: 24)
        terminal.resize(columns: 120, rows: 40)
        #expect(terminal.columns == 120 && terminal.rows == 40)
    }

    @Test func anEmptySnapshotKeepsTheTerminal() {
        let terminal = MirrorTerminal(columns: 10, rows: 2)
        terminal.write("kept")
        #expect(!terminal.restore(columns: 0, rows: 0, vt: Data("\u{1b}cgone".utf8)))
        #expect(terminal.plainText() == "kept")
    }

    @Test func aSnapshotRebuildsTheTerminalAtTheMacsSize() {
        let terminal = MirrorTerminal(columns: 10, rows: 2)
        terminal.write("stale")
        let vt = Data("\u{1b}c\u{1b}[1mbold\u{1b}[0m\r\n\u{1b}[?2004hnext".utf8)
        #expect(terminal.restore(columns: 30, rows: 4, vt: vt))
        #expect(terminal.columns == 30 && terminal.rows == 4)
        #expect(terminal.plainText() == "bold\nnext")
        #expect(terminal.bracketedPaste)
    }

    @Test func scrollbackScrollsAndTypingReturns() {
        let terminal = MirrorTerminal(columns: 10, rows: 3)
        for line in 0..<20 { terminal.write("line \(line)\r\n") }
        #expect(terminal.isAtBottom)
        terminal.scroll(by: -5)
        #expect(!terminal.isAtBottom)
        #expect(terminal.scrollbar.total > terminal.scrollbar.length)
        terminal.scrollToBottom()
        #expect(terminal.isAtBottom)
    }
}
