import Foundation
import Testing
@testable import Maggie

struct TerminalScrollTests {
    private let arrows: (Bool) -> Data = { up in Data((up ? "\u{1b}[A" : "\u{1b}[B").utf8) }

    @Test func aProgramThatAskedForTheMouseGetsWheelSteps() throws {
        let up = try #require(TerminalScroll.events(rows: 2, at: (4, 9), mouse: .sgr, alternateScreen: true, arrows: arrows))
        #expect(String(decoding: up, as: UTF8.self) == "\u{1b}[<64;5;10M\u{1b}[<64;5;10M")
        let down = try #require(TerminalScroll.events(rows: -1, at: (0, 0), mouse: .sgr, alternateScreen: false, arrows: arrows))
        #expect(String(decoding: down, as: UTF8.self) == "\u{1b}[<65;1;1M")
    }

    @Test func theOldMouseEncodingOffsetsEachByte() {
        #expect(Array(TerminalScroll.wheel(up: true, at: (0, 0), mouse: .legacy)) == [0x1B, 0x5B, 0x4D, 96, 33, 33])
    }

    @Test func theAlternateScreenWithoutTheMouseGetsArrows() throws {
        let events = try #require(TerminalScroll.events(rows: -3, at: (0, 0), mouse: nil, alternateScreen: true, arrows: arrows))
        #expect(String(decoding: events, as: UTF8.self) == "\u{1b}[B\u{1b}[B\u{1b}[B")
    }

    @Test func aShellScrollsItsScrollbackHere() {
        #expect(TerminalScroll.events(rows: 1, at: (0, 0), mouse: nil, alternateScreen: false, arrows: arrows) == nil)
    }

    @Test @MainActor func theMirrorKnowsWhenTheMouseIsAskedFor() {
        let terminal = MirrorTerminal(columns: 20, rows: 4)
        #expect(terminal.mouseTracking == nil)
        terminal.write("\u{1b}[?1000h")
        #expect(terminal.mouseTracking == .legacy)
        terminal.write("\u{1b}[?1006h")
        #expect(terminal.mouseTracking == .sgr)
    }

    @Test func aGridFitsWholeCells() {
        let grid = RemoteGrid(fitting: CGSize(width: 1000, height: 700), cell: CGSize(width: 9.6, height: 20))
        #expect(grid == RemoteGrid(columns: 104, rows: 35))
    }
}
