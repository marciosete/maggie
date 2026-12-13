import Testing
import UIKit
@testable import Maggie

struct TerminalSpritesTests {
    @Test func blockElementsFillTheirShareOfTheCell() {
        #expect(TerminalSprites.block("█") == [.init(x: 0, y: 0, width: 1, height: 1)])
        #expect(TerminalSprites.block("▄") == [.init(x: 0, y: 0.5, width: 1, height: 0.5)])
        #expect(TerminalSprites.block("▌") == [.init(x: 0, y: 0, width: 0.5, height: 1)])
        #expect(TerminalSprites.block("▛")?.count == 3)
        #expect(TerminalSprites.block("a") == nil)
    }

    @Test func boxLinesMeetTheirNeighbours() throws {
        let box = SIMD4<Float>(10, 20, 10, 20)
        let across = TerminalSprites.rects(try #require(TerminalSprites.arms("─")), in: box, light: 2)
        // From the left edge to the right edge.
        #expect(across.map { $0.x }.min() == 10)
        #expect(across.map { $0.x + $0.z }.max() == 20)
        let down = TerminalSprites.rects(try #require(TerminalSprites.arms("│")), in: box, light: 2)
        #expect(down.map { $0.y }.min() == 20)
        #expect(down.map { $0.y + $0.w }.max() == 40)
    }

    @Test func symbolsAreTextUnlessTheProgramAsksForEmoji() {
        #expect(TerminalSprites.textPresentation("⏺") == "⏺\u{FE0E}")
        #expect(TerminalSprites.textPresentation("⏺\u{FE0F}") == "⏺\u{FE0F}")
        #expect(TerminalSprites.textPresentation("🍎") == "🍎")
        #expect(TerminalSprites.textPresentation("a") == "a")
        #expect(TerminalSprites.textPresentation("●") == "●")
    }

    @Test @MainActor func aFullBlockCoversItsWholeCell() throws {
        let renderer = try #require(TerminalRenderer())
        let font = UIFont.monospacedSystemFont(ofSize: 20, weight: .regular)
        let metrics = TerminalRenderer.Metrics(font: font, cellWidth: 12, cellHeight: 24, ascent: font.ascender, scale: 2)
        let terminal = MirrorTerminal(columns: 4, rows: 2)
        terminal.write("\u{1b}[?25l\u{1b}]10;rgb:ff/ff/ff\u{1b}\\\u{1b}]11;rgb:00/00/00\u{1b}\\██")
        let screen = try #require(terminal.screen(force: true))
        let (_, pixels) = try #require(renderer.image(of: screen, metrics: metrics, width: 96, height: 96))
        // Every corner of both cells, and the seam between them, is lit.
        for (x, y) in [(0, 0), (23, 0), (24, 0), (47, 47), (0, 47), (23, 47)] {
            let index = (y * 96 + x) * 4
            #expect(pixels[index + 2] > 200, "pixel \(x),\(y)")
        }
    }
}
