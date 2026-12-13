import CoreText
import Metal
import UIKit

/// Draws a terminal grid with Metal, the way Ghostty does on the Mac: Core Text
/// rasterizes each glyph once into a texture atlas, and every frame is one instanced
/// draw of quads, in order: backgrounds, selection, glyphs, lines, cursor, overlays.
final class TerminalRenderer {
    /// One quad, in pixels from the top left.
    struct Quad: Equatable {
        enum Kind: UInt32 {
            /// A solid rectangle.
            case solid = 0

            /// A glyph's coverage from the atlas, in `color`.
            case glyph = 1

            /// A glyph with its own colors from the atlas, such as an emoji.
            case colorGlyph = 2
        }

        var rect: SIMD4<Float>
        var color: SIMD4<Float>
        var uv = SIMD4<Float>(repeating: 0)

        /// Stored as the shader's 32-bit `uint`: a Swift enum is a single byte in
        /// memory, which would leave the other three to chance.
        private var rawKind: UInt32

        var kind: Kind { Kind(rawValue: rawKind) ?? .solid }

        init(rect: SIMD4<Float>, color: SIMD4<Float>, uv: SIMD4<Float> = SIMD4(repeating: 0), kind: Kind = .solid) {
            self.rect = rect
            self.color = color
            self.uv = uv
            self.rawKind = kind.rawValue
        }
    }

    /// The cell grid in pixels.
    struct Metrics: Equatable {
        var font: UIFont
        var cellWidth: CGFloat
        var cellHeight: CGFloat
        var ascent: CGFloat
        var scale: CGFloat
    }

    /// What is laid over the grid: things typed but not echoed yet, and the selection.
    struct Overlay {
        var selection: (start: (x: Int, y: Int), end: (x: Int, y: Int))?
        var selectionColor = RGB(red: 80, green: 140, blue: 255)
        var predictions: [EchoPredictor.Prediction] = []
        var cursorFocused = true
        var panX: CGFloat = 0

        /// How far the grid is moved up, in points, to keep its bottom rows in sight.
        var panY: CGFloat = 0

        /// A thin bar on the right while scrolled back, in points.
        var scrollIndicator: CGRect?
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    let atlas: GlyphAtlas

    init?(device: MTLDevice? = MTLCreateSystemDefaultDevice(), pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        guard let library = try? device.makeLibrary(source: Self.shaders, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "quad_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "quad_fragment")
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = pixelFormat
        // Premultiplied alpha, as the fragment function outputs.
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor),
              let atlas = GlyphAtlas(device: device) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.atlas = atlas
    }

    /// Draws `screen` into `texture`, cleared to the terminal's background, and calls
    /// `present` with the command buffer before it's committed.
    func render(
        _ screen: TerminalScreen?,
        overlay: Overlay,
        metrics: Metrics,
        to texture: MTLTexture,
        present: ((MTLCommandBuffer) -> Void)? = nil,
    ) {
        let background = screen?.background ?? RGB(red: 0, green: 0, blue: 0)
        var quads = screen.map { self.quads(for: $0, overlay: overlay, metrics: metrics) } ?? []
        if quads.isEmpty == false, atlas.overflowed {
            // The atlas filled up mid-frame and was emptied: lay the frame out again.
            quads = screen.map { self.quads(for: $0, overlay: overlay, metrics: metrics) } ?? []
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(background.red) / 255,
            green: Double(background.green) / 255,
            blue: Double(background.blue) / 255,
            alpha: 1,
        )
        guard let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        if !quads.isEmpty {
            var viewport = SIMD2<Float>(Float(texture.width), Float(texture.height))
            encoder.setRenderPipelineState(pipeline)
            let length = quads.count * MemoryLayout<Quad>.stride
            if length <= 4096 {
                quads.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: length, index: 0) }
            } else if let buffer = device.makeBuffer(bytes: quads, length: length, options: .storageModeShared) {
                encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            }
            encoder.setVertexBytes(&viewport, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
            encoder.setFragmentTexture(atlas.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: quads.count)
        }
        encoder.endEncoding()
        present?(commands)
        commands.commit()
    }

    /// Draws into a new texture and waits, for tests and snapshots. The pixels are
    /// BGRA, row by row from the top.
    func image(of screen: TerminalScreen?, overlay: Overlay = Overlay(), metrics: Metrics, width: Int, height: Int) -> (texture: MTLTexture, pixels: [UInt8])? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let length = width * height * 4
        guard let texture = device.makeTexture(descriptor: descriptor),
              let readback = device.makeBuffer(length: length, options: .storageModeShared) else { return nil }
        var finished: MTLCommandBuffer?
        render(screen, overlay: overlay, metrics: metrics, to: texture) { commands in
            // Private textures can't be read on the CPU: copy the frame out first.
            let blit = commands.makeBlitCommandEncoder()
            blit?.copy(
                from: texture,
                sourceSlice: 0,
                sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: width, height: height, depth: 1),
                to: readback,
                destinationOffset: 0,
                destinationBytesPerRow: width * 4,
                destinationBytesPerImage: length,
            )
            blit?.endEncoding()
            finished = commands
        }
        finished?.waitUntilCompleted()
        let pixels = [UInt8](UnsafeRawBufferPointer(start: readback.contents(), count: length))
        return (texture, pixels)
    }

    // MARK: Layout

    /// The quads for one frame, in drawing order.
    func quads(for screen: TerminalScreen, overlay: Overlay, metrics: Metrics) -> [Quad] {
        atlas.overflowed = false
        let scale = metrics.scale
        let cellWidth = metrics.cellWidth * scale
        let cellHeight = metrics.cellHeight * scale
        let panX = overlay.panX * scale
        let panY = overlay.panY * scale
        func rect(x: Int, y: Int, width: Int = 1) -> SIMD4<Float> {
            SIMD4(Float(CGFloat(x) * cellWidth - panX), Float(CGFloat(y) * cellHeight - panY), Float(CGFloat(width) * cellWidth), Float(cellHeight))
        }

        var backgrounds: [Quad] = []
        var glyphs: [Quad] = []
        var lines: [Quad] = []
        let lineHeight = Float(max(1, (scale).rounded()))

        for y in 0..<screen.rows {
            // Backgrounds, in runs of one color.
            var x = 0
            while x < screen.columns {
                let color = screen.cell(x: x, y: y).background
                var end = x + 1
                while end < screen.columns, screen.cell(x: end, y: y).background == color { end += 1 }
                if let color { backgrounds.append(Quad(rect: rect(x: x, y: y, width: end - x), color: color.simd())) }
                x = end
            }

            for x in 0..<screen.columns {
                let cell = screen.cell(x: x, y: y)
                guard !cell.flags.contains(.spacer) else { continue }
                let wide = cell.flags.contains(.wide) ? 2 : 1
                var color = (cell.foreground ?? screen.foreground).simd()
                if cell.flags.contains(.faint) { color.w = 0.6 }
                let box = rect(x: x, y: y, width: wide)
                if let sprite = Self.sprite(cell.text, in: box, color: color) {
                    glyphs += sprite
                } else if !cell.text.isEmpty, cell.text != " ",
                   let glyph = atlas.glyph(cell.text, bold: cell.flags.contains(.bold), italic: cell.flags.contains(.italic), cells: wide, metrics: metrics) {
                    glyphs.append(Quad(
                        rect: SIMD4(box.x - glyph.padding, box.y, box.z + 2 * glyph.padding, box.w),
                        color: color,
                        uv: glyph.uv,
                        kind: glyph.colored ? .colorGlyph : .glyph,
                    ))
                }
                if cell.flags.contains(.underline) {
                    lines.append(Quad(rect: SIMD4(box.x, box.y + box.w - 2 * lineHeight, box.z, lineHeight), color: color))
                }
                if cell.flags.contains(.strikethrough) {
                    lines.append(Quad(rect: SIMD4(box.x, box.y + box.w / 2, box.z, lineHeight), color: color))
                }
            }
        }

        var selection: [Quad] = []
        if let range = overlay.selection {
            let (first, last) = (range.start.y, range.start.x) <= (range.end.y, range.end.x) ? (range.start, range.end) : (range.end, range.start)
            for y in max(0, first.y)...min(screen.rows - 1, last.y) {
                let from = y == first.y ? first.x : 0
                let to = y == last.y ? last.x : screen.columns - 1
                guard to >= from else { continue }
                selection.append(Quad(rect: rect(x: from, y: y, width: to - from + 1), color: overlay.selectionColor.simd(alpha: 0.35)))
            }
        }

        var cursor: [Quad] = []
        if let position = screen.cursor, position.y < screen.rows, position.x < screen.columns {
            let wide = screen.cell(x: position.x, y: position.y).flags.contains(.wide) ? 2 : 1
            let box = rect(x: position.x, y: position.y, width: wide)
            let color = screen.foreground.simd()
            let thick = 2 * lineHeight
            switch position.style {
            case .block:
                cursor.append(Quad(rect: box, color: screen.foreground.simd(alpha: overlay.cursorFocused ? 0.5 : 0.25)))
            case .hollowBlock:
                cursor += [
                    Quad(rect: SIMD4(box.x, box.y, box.z, lineHeight), color: color),
                    Quad(rect: SIMD4(box.x, box.y + box.w - lineHeight, box.z, lineHeight), color: color),
                    Quad(rect: SIMD4(box.x, box.y, lineHeight, box.w), color: color),
                    Quad(rect: SIMD4(box.x + box.z - lineHeight, box.y, lineHeight, box.w), color: color),
                ]
            case .bar:
                cursor.append(Quad(rect: SIMD4(box.x, box.y, thick, box.w), color: color))
            case .underline:
                cursor.append(Quad(rect: SIMD4(box.x, box.y + box.w - thick, box.z, thick), color: color))
            }
        }

        // Typed characters the Mac hasn't echoed yet, underlined, over what is there.
        var predictions: [Quad] = []
        let guessed = overlay.predictions.filter { $0.y < screen.rows && $0.x < screen.columns }
        for prediction in guessed {
            let box = rect(x: prediction.x, y: prediction.y)
            predictions.append(Quad(rect: box, color: (screen.cell(x: prediction.x, y: prediction.y).background ?? screen.background).simd()))
            guard let character = prediction.character else { continue }
            let color = screen.foreground.simd(alpha: 0.8)
            if let glyph = atlas.glyph(String(character), bold: false, italic: false, cells: 1, metrics: metrics) {
                predictions.append(Quad(rect: SIMD4(box.x - glyph.padding, box.y, box.z + 2 * glyph.padding, box.w), color: color, uv: glyph.uv, kind: glyph.colored ? .colorGlyph : .glyph))
            }
            predictions.append(Quad(rect: SIMD4(box.x, box.y + box.w - 2 * lineHeight, box.z, lineHeight), color: color))
        }
        if let last = guessed.last {
            let box = rect(x: last.character == nil ? last.x : last.x + 1, y: last.y)
            predictions.append(Quad(rect: SIMD4(box.x, box.y + box.w - 2 * lineHeight, box.z, 2 * lineHeight), color: screen.foreground.simd(alpha: 0.5)))
        }

        var indicator: [Quad] = []
        if let bar = overlay.scrollIndicator {
            indicator.append(Quad(
                rect: SIMD4(Float(bar.minX * scale), Float(bar.minY * scale), Float(bar.width * scale), Float(bar.height * scale)),
                color: SIMD4(0.55, 0.55, 0.58, 0.8),
            ))
        }

        return backgrounds + selection + glyphs + lines + cursor + predictions + indicator
    }

    /// A block element or box-drawing line as solid quads filling `box` exactly, with
    /// edges on whole pixels so neighbouring cells meet; nil for other text.
    static func sprite(_ text: String, in box: SIMD4<Float>, color: SIMD4<Float>) -> [Quad]? {
        let scalars = text.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return nil }
        if let parts = TerminalSprites.block(scalar) {
            return parts.map { part in
                let left = (box.x + part.x * box.z).rounded()
                let top = (box.y + part.y * box.w).rounded()
                let right = (box.x + (part.x + part.width) * box.z).rounded()
                let bottom = (box.y + (part.y + part.height) * box.w).rounded()
                var shaded = color
                shaded.w *= part.alpha
                return Quad(rect: SIMD4(left, top, right - left, bottom - top), color: shaded)
            }
        }
        if let arms = TerminalSprites.arms(scalar) {
            let light = max(1, (box.w * 0.06).rounded())
            let snapped = SIMD4(box.x.rounded(), box.y.rounded(), (box.x + box.z).rounded() - box.x.rounded(), (box.y + box.w).rounded() - box.y.rounded())
            return TerminalSprites.rects(arms, in: snapped, light: light).map { Quad(rect: $0, color: color) }
        }
        return nil
    }

    // MARK: Shaders

    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;

    struct Quad {
        float4 rect;
        float4 color;
        float4 uv;
        uint kind;
    };

    struct Varyings {
        float4 position [[position]];
        float4 color;
        float2 uv;
        uint kind [[flat]];
    };

    vertex Varyings quad_vertex(
        uint vid [[vertex_id]],
        uint iid [[instance_id]],
        const device Quad *quads [[buffer(0)]],
        constant float2 &viewport [[buffer(1)]]
    ) {
        Quad q = quads[iid];
        float2 corner = float2(vid & 1, vid >> 1);
        float2 pixel = q.rect.xy + corner * q.rect.zw;
        Varyings out;
        out.position = float4(pixel.x / viewport.x * 2 - 1, 1 - pixel.y / viewport.y * 2, 0, 1);
        out.color = q.color;
        out.uv = q.uv.xy + corner * q.uv.zw;
        out.kind = q.kind;
        return out;
    }

    fragment float4 quad_fragment(Varyings in [[stage_in]], texture2d<float> atlas [[texture(0)]]) {
        constexpr sampler nearest(coord::pixel, filter::nearest);
        if (in.kind == 0) {
            return float4(in.color.rgb * in.color.a, in.color.a);
        }
        float4 texel = atlas.sample(nearest, in.uv);
        if (in.kind == 2) {
            return texel * in.color.a;
        }
        float coverage = texel.a * in.color.a;
        return float4(in.color.rgb * coverage, coverage);
    }
    """
}

/// Glyphs rasterized by Core Text into one texture, packed in shelves. When it fills,
/// it's emptied and the frame laid out again.
final class GlyphAtlas {
    struct Glyph {
        /// Where it is in the atlas, in pixels: x, y, width, height.
        var uv: SIMD4<Float>

        /// The room left either side of its cells for glyphs that overhang them.
        var padding: Float
        var colored: Bool
    }

    let texture: MTLTexture
    let size: Int

    /// Set when the atlas was emptied during the current frame's layout.
    var overflowed = false

    private var glyphs: [Key: Glyph] = [:]
    private var shelfX = 0
    private var shelfY = 0
    private var shelfHeight = 0
    private var metricsKey: Metrics?

    private struct Key: Hashable {
        var text: String
        var bold: Bool
        var italic: Bool
        var cells: Int
    }

    private struct Metrics: Equatable {
        var fontSize: CGFloat
        var cellWidth: CGFloat
        var cellHeight: CGFloat
        var scale: CGFloat
    }

    init?(device: MTLDevice, size: Int = 2048) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        self.texture = texture
        self.size = size
    }

    var count: Int { glyphs.count }

    func glyph(_ text: String, bold: Bool, italic: Bool, cells: Int, metrics: TerminalRenderer.Metrics) -> Glyph? {
        let current = Metrics(fontSize: metrics.font.pointSize, cellWidth: metrics.cellWidth, cellHeight: metrics.cellHeight, scale: metrics.scale)
        if current != metricsKey {
            // A new font size: every glyph is drawn again.
            reset()
            metricsKey = current
        }
        let key = Key(text: text, bold: bold, italic: italic, cells: cells)
        if let glyph = glyphs[key] { return glyph }

        let scale = metrics.scale
        let padding = Int(ceil(metrics.cellWidth * scale / 2))
        let width = Int(ceil(metrics.cellWidth * scale * CGFloat(cells))) + 2 * padding
        let height = Int(ceil(metrics.cellHeight * scale))
        guard width <= size, height <= size else { return nil }
        guard let origin = place(width: width, height: height) else {
            reset()
            overflowed = true
            guard let origin = place(width: width, height: height) else { return nil }
            return rasterize(key, at: origin, width: width, height: height, padding: padding, metrics: metrics)
        }
        return rasterize(key, at: origin, width: width, height: height, padding: padding, metrics: metrics)
    }

    private func reset() {
        glyphs.removeAll()
        shelfX = 0
        shelfY = 0
        shelfHeight = 0
    }

    private func place(width: Int, height: Int) -> (x: Int, y: Int)? {
        if shelfX + width > size {
            shelfY += shelfHeight
            shelfX = 0
            shelfHeight = 0
        }
        guard shelfY + height <= size else { return nil }
        let origin = (shelfX, shelfY)
        shelfX += width
        shelfHeight = max(shelfHeight, height)
        return origin
    }

    private func rasterize(_ key: Key, at origin: (x: Int, y: Int), width: Int, height: Int, padding: Int, metrics: TerminalRenderer.Metrics) -> Glyph {
        var font = metrics.font
        var traits: UIFontDescriptor.SymbolicTraits = []
        if key.bold { traits.insert(.traitBold) }
        if key.italic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
            font = UIFont(descriptor: descriptor, size: font.pointSize)
        }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ) else { return }
            context.scaleBy(x: metrics.scale, y: metrics.scale)
            context.setShouldAntialias(true)
            context.setShouldSmoothFonts(false)
            let attributed = NSAttributedString(string: TerminalSprites.textPresentation(key.text), attributes: [
                .font: font,
                .foregroundColor: UIColor.white,
            ])
            let line = CTLineCreateWithAttributedString(attributed)
            // Core Graphics counts up from the bottom: the baseline sits `ascent` below
            // the cell's top.
            let baseline = metrics.cellHeight - metrics.ascent
            context.textPosition = CGPoint(x: CGFloat(padding) / metrics.scale, y: baseline)
            CTLineDraw(line, context)
        }

        // Text drawn in white stays gray; anything else has colors of its own.
        var colored = false
        for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] > 0 {
            if pixels[index] != pixels[index + 1] || pixels[index + 1] != pixels[index + 2] {
                colored = true
                break
            }
        }
        texture.replace(region: MTLRegionMake2D(origin.x, origin.y, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)

        let glyph = Glyph(
            uv: SIMD4(Float(origin.x), Float(origin.y), Float(width), Float(height)),
            padding: Float(padding),
            colored: colored,
        )
        glyphs[key] = glyph
        return glyph
    }
}

extension RGB {
    /// Components from 0 to 1, not premultiplied.
    func simd(alpha: Float = 1) -> SIMD4<Float> {
        SIMD4(Float(red) / 255, Float(green) / 255, Float(blue) / 255, alpha)
    }
}
