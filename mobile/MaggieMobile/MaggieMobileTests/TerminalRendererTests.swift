import Testing
import UIKit
@testable import Maggie

/// Draws real frames with Metal off screen and reads the pixels back.
@MainActor
struct TerminalRendererTests {
    private let metrics = TerminalRenderer.Metrics(
        font: .monospacedSystemFont(ofSize: 20, weight: .regular),
        cellWidth: 12,
        cellHeight: 24,
        ascent: UIFont.monospacedSystemFont(ofSize: 20, weight: .regular).ascender,
        scale: 2,
    )

    private func screen(_ vt: String, columns: UInt16 = 10, rows: UInt16 = 3) -> TerminalScreen? {
        let terminal = MirrorTerminal(columns: columns, rows: rows)
        terminal.write(vt)
        return terminal.screen(force: true)
    }

    /// The pixel at a point in a 2x frame, as (red, green, blue); the texture is BGRA.
    private func pixel(_ pixels: [UInt8], width: Int, x: Int, y: Int) -> (Int, Int, Int) {
        let index = (y * width + x) * 4
        return (Int(pixels[index + 2]), Int(pixels[index + 1]), Int(pixels[index]))
    }

    /// The brightest pixel in one cell.
    private func brightest(_ pixels: [UInt8], width: Int, cellX: Int, cellY: Int) -> Int {
        var best = 0
        for y in (cellY * 48)..<((cellY + 1) * 48) {
            for x in (cellX * 24)..<((cellX + 1) * 24) {
                let (red, green, blue) = pixel(pixels, width: width, x: x, y: y)
                best = max(best, red + green + blue)
            }
        }
        return best
    }

    @Test func drawsBackgroundsAndGlyphs() throws {
        let renderer = try #require(TerminalRenderer())
        let screen = try #require(screen("\u{1b}[?25lM\u{1b}[48;2;200;0;0m \u{1b}[0m"))
        let (_, pixels) = try #require(renderer.image(of: screen, metrics: metrics, width: 240, height: 144))

        // The red background fills its whole cell.
        let red = pixel(pixels, width: 240, x: 24 + 12, y: 24)
        #expect(red.0 > 150 && red.1 < 60 && red.2 < 60, "\(red)")

        // The M is drawn in the foreground; an empty cell isn't.
        #expect(brightest(pixels, width: 240, cellX: 0, cellY: 0) > 300)
        #expect(brightest(pixels, width: 240, cellX: 5, cellY: 1) == brightest(pixels, width: 240, cellX: 6, cellY: 2))
    }

    /// Every cell's underline is drawn: the shader reads each quad's kind as 32 bits.
    @Test func anUnderlineRunsUnderEveryCell() throws {
        let renderer = try #require(TerminalRenderer())
        let screen = try #require(screen("\u{1b}[?25l\u{1b}[4mabcdefghij"))
        let (_, pixels) = try #require(renderer.image(of: screen, metrics: metrics, width: 240, height: 144))
        for cell in 0..<10 {
            let (red, green, blue) = pixel(pixels, width: 240, x: cell * 24 + 12, y: 45)
            #expect(red + green + blue > 300, "cell \(cell)")
        }
    }

    /// A grid taller than the view is moved up, so its bottom rows, with the prompt, show.
    @Test func theGridCanBeMovedUp() throws {
        let renderer = try #require(TerminalRenderer())
        let screen = try #require(screen("\u{1b}[?25l\u{1b}[48;2;200;0;0m \u{1b}[0m"))
        var overlay = TerminalRenderer.Overlay()
        overlay.panY = 24
        let quads = renderer.quads(for: screen, overlay: overlay, metrics: metrics)
        // The first row's background, one cell (24pt, 48px) moved up.
        #expect(quads.first?.rect.y == -48)
    }

    @Test func glyphsAreRasterizedOnce() throws {
        let renderer = try #require(TerminalRenderer())
        let screen = try #require(screen("aaaa\r\nbbbb"))
        _ = renderer.quads(for: screen, overlay: .init(), metrics: metrics)
        #expect(renderer.atlas.count == 2)
        _ = renderer.quads(for: screen, overlay: .init(), metrics: metrics)
        #expect(renderer.atlas.count == 2)
    }

    @Test func emojiKeepTheirColors() throws {
        let renderer = try #require(TerminalRenderer())
        let screen = try #require(screen("\u{1F34E}x"))
        let quads = renderer.quads(for: screen, overlay: .init(), metrics: metrics)
        let kinds = quads.map(\.kind)
        #expect(kinds.contains(.colorGlyph))
        #expect(kinds.contains(.glyph))
    }

    @Test func styledCellsAddLines() throws {
        let renderer = try #require(TerminalRenderer())
        let plain = try #require(screen("\u{1b}[?25lab"))
        let styled = try #require(screen("\u{1b}[?25l\u{1b}[4ma\u{1b}[0m\u{1b}[9mb"))
        let plainCount = renderer.quads(for: plain, overlay: .init(), metrics: metrics).count
        #expect(renderer.quads(for: styled, overlay: .init(), metrics: metrics).count == plainCount + 2)
    }

    @Test func cursorSelectionAndPredictionsAreDrawnOverTheGrid() throws {
        let renderer = try #require(TerminalRenderer())
        let screen = try #require(screen("ab"))
        let bare = renderer.quads(for: screen, overlay: .init(), metrics: metrics)

        var overlay = TerminalRenderer.Overlay()
        overlay.selection = ((0, 0), (1, 0))
        overlay.scrollIndicator = CGRect(x: 116, y: 0, width: 3, height: 24)
        let withOverlay = renderer.quads(for: screen, overlay: overlay, metrics: metrics)
        #expect(withOverlay.count == bare.count + 2)
        // The scroll bar comes last, over everything.
        #expect(withOverlay.last?.rect == SIMD4(232, 0, 6, 48))
    }

    /// The Mac's default colors come over in the snapshot as OSC 10 and 11.
    @Test func aBlankScreenIsJustTheBackground() throws {
        let renderer = try #require(TerminalRenderer())
        let screen = try #require(screen("\u{1b}]10;rgb:ff/ff/ff\u{1b}\\\u{1b}]11;rgb:20/40/60\u{1b}\\\u{1b}[?25l"))
        let (_, pixels) = try #require(renderer.image(of: screen, metrics: metrics, width: 240, height: 144))
        let color = pixel(pixels, width: 240, x: 100, y: 100)
        #expect(color == (0x20, 0x40, 0x60), "\(color)")
    }
}
