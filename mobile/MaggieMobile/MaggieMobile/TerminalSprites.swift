import Foundation

/// Characters drawn as shapes rather than from a font, as Ghostty does on the Mac: block
/// elements and box-drawing lines fill their cells exactly, so pictures made of them,
/// like Claude Code's logo, and boxes join up with no gaps whatever the font.
enum TerminalSprites {
    /// A rectangle within a cell, in fractions of its width and height from the top left,
    /// and how opaque it is.
    struct Part: Equatable {
        var x: Float
        var y: Float
        var width: Float
        var height: Float
        var alpha: Float = 1
    }

    /// The parts of a block element (U+2580–U+259F); nil for anything else.
    static func block(_ scalar: Unicode.Scalar) -> [Part]? {
        let value = scalar.value
        guard (0x2580...0x259F).contains(value) else { return nil }
        let upperLeft = Part(x: 0, y: 0, width: 0.5, height: 0.5)
        let upperRight = Part(x: 0.5, y: 0, width: 0.5, height: 0.5)
        let lowerLeft = Part(x: 0, y: 0.5, width: 0.5, height: 0.5)
        let lowerRight = Part(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        switch value {
        case 0x2580: return [Part(x: 0, y: 0, width: 1, height: 0.5)]
        case 0x2581...0x2588:
            // Lower one eighth up to the full block.
            let eighths = Float(value - 0x2580) / 8
            return [Part(x: 0, y: 1 - eighths, width: 1, height: eighths)]
        case 0x2589...0x258F:
            // Left seven eighths down to one eighth.
            let eighths = Float(0x2590 - value) / 8
            return [Part(x: 0, y: 0, width: eighths, height: 1)]
        case 0x2590: return [Part(x: 0.5, y: 0, width: 0.5, height: 1)]
        case 0x2591: return [Part(x: 0, y: 0, width: 1, height: 1, alpha: 0.25)]
        case 0x2592: return [Part(x: 0, y: 0, width: 1, height: 1, alpha: 0.5)]
        case 0x2593: return [Part(x: 0, y: 0, width: 1, height: 1, alpha: 0.75)]
        case 0x2594: return [Part(x: 0, y: 0, width: 1, height: 0.125)]
        case 0x2595: return [Part(x: 0.875, y: 0, width: 0.125, height: 1)]
        case 0x2596: return [lowerLeft]
        case 0x2597: return [lowerRight]
        case 0x2598: return [upperLeft]
        case 0x2599: return [upperLeft, lowerLeft, lowerRight]
        case 0x259A: return [upperLeft, lowerRight]
        case 0x259B: return [upperLeft, upperRight, lowerLeft]
        case 0x259C: return [upperLeft, upperRight, lowerRight]
        case 0x259D: return [upperRight]
        case 0x259E: return [upperRight, lowerLeft]
        case 0x259F: return [upperRight, lowerLeft, lowerRight]
        default: return nil
        }
    }

    /// The arms of a box-drawing line from the cell's middle: 0 none, 1 light, 2 heavy.
    struct Arms: Equatable {
        var up: UInt8 = 0
        var down: UInt8 = 0
        var left: UInt8 = 0
        var right: UInt8 = 0
    }

    /// The arms of the box-drawing lines programs draw boxes and rules with; nil for the
    /// rest, which come from the font. Rounded corners are drawn square.
    static func arms(_ scalar: Unicode.Scalar) -> Arms? {
        switch scalar.value {
        case 0x2500: return Arms(left: 1, right: 1)
        case 0x2501: return Arms(left: 2, right: 2)
        case 0x2502: return Arms(up: 1, down: 1)
        case 0x2503: return Arms(up: 2, down: 2)
        case 0x250C, 0x256D: return Arms(down: 1, right: 1)
        case 0x250F: return Arms(down: 2, right: 2)
        case 0x2510, 0x256E: return Arms(down: 1, left: 1)
        case 0x2513: return Arms(down: 2, left: 2)
        case 0x2514, 0x2570: return Arms(up: 1, right: 1)
        case 0x2517: return Arms(up: 2, right: 2)
        case 0x2518, 0x256F: return Arms(up: 1, left: 1)
        case 0x251B: return Arms(up: 2, left: 2)
        case 0x251C: return Arms(up: 1, down: 1, right: 1)
        case 0x2523: return Arms(up: 2, down: 2, right: 2)
        case 0x2524: return Arms(up: 1, down: 1, left: 1)
        case 0x252B: return Arms(up: 2, down: 2, left: 2)
        case 0x252C: return Arms(down: 1, left: 1, right: 1)
        case 0x2533: return Arms(down: 2, left: 2, right: 2)
        case 0x2534: return Arms(up: 1, left: 1, right: 1)
        case 0x253B: return Arms(up: 2, left: 2, right: 2)
        case 0x253C: return Arms(up: 1, down: 1, left: 1, right: 1)
        case 0x254B: return Arms(up: 2, down: 2, left: 2, right: 2)
        case 0x2574: return Arms(left: 1)
        case 0x2575: return Arms(up: 1)
        case 0x2576: return Arms(right: 1)
        case 0x2577: return Arms(down: 1)
        case 0x2578: return Arms(left: 2)
        case 0x2579: return Arms(up: 2)
        case 0x257A: return Arms(right: 2)
        case 0x257B: return Arms(down: 2)
        default: return nil
        }
    }

    /// Rectangles in pixels (x, y, width, height) for `arms` in a cell at `box`, with a
    /// light line `light` pixels thick. Each arm runs from the cell's edge past its
    /// middle, so lines in neighbouring cells meet.
    static func rects(_ arms: Arms, in box: SIMD4<Float>, light: Float) -> [SIMD4<Float>] {
        let centerX = (box.x + box.z / 2).rounded(.down)
        let centerY = (box.y + box.w / 2).rounded(.down)
        func thickness(_ weight: UInt8) -> Float { weight == 2 ? light * 2 : light }
        let widest = thickness(max(arms.up, arms.down, arms.left, arms.right))
        var rects: [SIMD4<Float>] = []
        if arms.left > 0 {
            let thick = thickness(arms.left)
            rects.append(SIMD4(box.x, centerY - (thick / 2).rounded(.down), centerX - box.x + widest / 2, thick))
        }
        if arms.right > 0 {
            let thick = thickness(arms.right)
            let start = centerX - (widest / 2).rounded(.down)
            rects.append(SIMD4(start, centerY - (thick / 2).rounded(.down), box.x + box.z - start, thick))
        }
        if arms.up > 0 {
            let thick = thickness(arms.up)
            rects.append(SIMD4(centerX - (thick / 2).rounded(.down), box.y, thick, centerY - box.y + widest / 2))
        }
        if arms.down > 0 {
            let thick = thickness(arms.down)
            let start = centerY - (widest / 2).rounded(.down)
            rects.append(SIMD4(centerX - (thick / 2).rounded(.down), start, thick, box.y + box.w - start))
        }
        return rects
    }

    /// `text` asking for its text form when the program didn't ask for emoji: symbols
    /// like Claude Code's ⏺ bullet are emoji by default on iOS, but a terminal shows
    /// them as text unless they come with the emoji selector (U+FE0F), as the Mac does.
    static func textPresentation(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard !scalars.contains("\u{FE0F}"), !scalars.contains("\u{FE0E}"),
              scalars.contains(where: { $0.properties.isEmoji && !$0.properties.isEmojiPresentation && $0.value > 0x7F })
        else { return text }
        return text + "\u{FE0E}"
    }
}
