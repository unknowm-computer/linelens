import AppKit
import LineLensCore

/// CPU pixel analysis and AppKit drawing run synchronously on this actor, away from
/// UI events. No NSView, window or shared graphics context crosses the actor boundary.
struct OverlayPatch: Sendable {
    let id: UUID
    let rect: CGRect
    let image: CGImage
}

actor OverlayImageRenderer {
    private struct PatchKey: Hashable {
        let source: String
        let translation: String
        let style: String
        let textColor: OverlayTextColor
        let fingerprint: UInt64
        let width: Int
        let height: Int
        let geometry: [Double]
        let fontSize: Double
    }
    private let patchCache = LRUCache<PatchKey, CGImage>(capacity: 256)
    private var captionLayout = BelowCaptionLayout()
    private var completedText: (pixels: ImagePixels, blocks: [TextBlock])?
    private(set) var renderedPatchCount = 0
    private(set) var cacheHitCount = 0

    func renderPatches(image: CGImage, pointSize: CGSize, blocks: [TextBlock], style: OverlayStyle,
                       textColor: OverlayTextColor = .automatic, pixels: ImagePixels? = nil,
                       topInset: CGFloat = 0) throws -> [OverlayPatch] {
        var patches: [OverlayPatch] = []
        let pixelBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let bounds = CGRect(origin: .zero, size: pointSize)
        guard pointSize.width > 0, pointSize.height > 0 else { return [] }
        let sourcePixels = pixels ?? ImagePixels(image)
        var displayed = blocks
        if let completedText, let sourcePixels {
            for index in displayed.indices where displayed[index].translation == nil {
                let candidate = displayed[index]
                if let old = completedText.blocks.first(where: {
                    $0.translation != nil && OCRTextStability.overlapsText($0.rect, candidate.rect)
                        && ($0.source == candidate.source || candidate.source.dropLast() == $0.source)
                        && OCRTextStability.preservesGlyphs($0, before: completedText.pixels, after: sourcePixels)
                }) {
                    // A caret can be read as an appended character. Keep the
                    // confirmed translation while that candidate is translated.
                    displayed[index].translation = old.translation
                }
            }
        }
        if blocks.allSatisfy({ $0.translation != nil }), let sourcePixels {
            completedText = (sourcePixels, blocks)
        }
        let captions = style == .below ? try captionLayout.frames(for: displayed, in: bounds, topInset: topInset) : [:]
        let sx = pixelBounds.width / pointSize.width, sy = pixelBounds.height / pointSize.height
        for block in displayed {
            try Task.checkCancellation()
            let translated = block.translation?.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = translated.flatMap { $0.isEmpty ? nil : $0 } ?? (style == .cover ? "…" : "")
            guard !text.isEmpty, text != block.source else { continue }
            let source = CaptureGeometry.resolve(block.rect, in: bounds).intersection(bounds)
            guard !source.isNull, source.width > 1, source.height > 1 else { continue }
            if style == .below && captions[block.id] == nil { continue }

            // All styles sample the original text, including captions drawn in a different place.
            let cropRect = CGRect(x: source.minX * sx, y: source.minY * sy, width: source.width * sx, height: source.height * sy)
                .insetBy(dx: -sx, dy: -sy).integral.intersection(pixelBounds)
            guard let crop = image.cropping(to: cropRect), let samples = ImagePixels(crop) else { continue }
            let cropBounds = CGRect(x: cropRect.minX / sx, y: cropRect.minY / sy,
                                    width: cropRect.width / sx, height: cropRect.height / sy)
            let lines = block.lines.isEmpty ? [block.rect] : block.lines.map(\.rect)
            let lineRects = lines.map {
                CaptureGeometry.resolve($0, in: bounds).intersection(cropBounds)
                    .offsetBy(dx: -cropBounds.minX, dy: -cropBounds.minY)
            }.filter { !$0.isEmpty }
            guard !lineRects.isEmpty else { continue }

            let rect = captions[block.id] ?? cropBounds
            let width = style == .below ? max(1, Int(ceil(rect.width * sx))) : crop.width
            let height = style == .below ? max(1, Int(ceil(rect.height * sy))) : crop.height
            let label = style == .below ? CGRect(origin: .zero, size: rect.size).insetBy(dx: 4, dy: 4)
                : labelFrame(for: block, source: source, among: displayed, in: bounds)
                    .offsetBy(dx: -rect.minX, dy: -rect.minY)
            let geometry = [Double(rect.width), Double(rect.height), Double(label.minX), Double(label.minY),
                            Double(label.width), Double(label.height)] + lineRects.flatMap {
                [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)]
            }
            let key = PatchKey(source: block.source, translation: text, style: style.rawValue, textColor: textColor,
                fingerprint: samples.fingerprint, width: width, height: height, geometry: geometry,
                fontSize: Double(block.fontSizeHint ?? -1))
            let rendered: CGImage
            if let cached = patchCache.value(forKey: key) { rendered = cached; cacheHitCount += 1 }
            else {
                let appearance = samples.appearance(around: lineRects, pointSize: cropBounds.size, mode: textColor)
                guard let result = renderPatch(width: width, height: height, pointSize: rect.size, text: text,
                    label: label, lines: lineRects, fontSizeHint: block.fontSizeHint, style: style,
                    appearance: appearance) else { continue }
                rendered = result
                cache(result, for: key)
            }
            let normalized = CGRect(x: rect.minX / bounds.width, y: rect.minY / bounds.height,
                                    width: rect.width / bounds.width, height: rect.height / bounds.height)
            patches.append(OverlayPatch(id: block.id, rect: normalized, image: rendered))
        }
        return patches
    }

    private func cache(_ image: CGImage, for key: PatchKey) {
        patchCache.insert(image, forKey: key)
        renderedPatchCount += 1
    }

    private func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    func render(image: CGImage, pointSize: CGSize, blocks: [TextBlock], style: OverlayStyle,
                textColor: OverlayTextColor = .automatic, topInset: CGFloat = 0) throws -> CGImage? {
        try Task.checkCancellation()
        guard pointSize.width > 0, pointSize.height > 0 else { return nil }
        let patches = try renderPatches(image: image, pointSize: pointSize, blocks: blocks, style: style,
                                        textColor: textColor, topInset: topInset)
        try Task.checkCancellation()
        return OverlaySnapshotComposer.compose(source: image, patches: patches, includeSource: style == .cover)
    }

    /// The enclosing rectangle of wrapped lines can contain a separate label
    /// beside a short line. Keep that label clear even if it is still untranslated.
    private func labelFrame(for block: TextBlock, source: CGRect, among blocks: [TextBlock], in bounds: CGRect) -> CGRect {
        var frame = source.insetBy(dx: -1, dy: -1).intersection(bounds)
        guard block.lines.count > 1 else { return frame }
        for other in blocks where other.id != block.id && block.rect.intersects(other.rect) {
            let obstacles = other.lines.isEmpty ? [other.rect] : other.lines.map(\.rect)
            for obstacle in obstacles where !block.lines.contains(where: { !$0.rect.intersection(obstacle).isEmpty }) {
                let padded = CaptureGeometry.resolve(obstacle, in: bounds).insetBy(dx: -1, dy: -1)
                let hit = frame.intersection(padded)
                guard !hit.isEmpty else { continue }
                let spaces = [
                    CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: hit.minY - frame.minY),
                    CGRect(x: frame.minX, y: hit.maxY, width: frame.width, height: frame.maxY - hit.maxY),
                    CGRect(x: frame.minX, y: frame.minY, width: hit.minX - frame.minX, height: frame.height),
                    CGRect(x: hit.maxX, y: frame.minY, width: frame.maxX - hit.maxX, height: frame.height),
                ]
                // Anchor the translation to at least one of its own lines.
                let usable = spaces.filter { space in
                    space.height >= 9 && block.lines.contains {
                        let line = CaptureGeometry.resolve($0.rect, in: bounds)
                        return space.contains(CGPoint(x: line.midX, y: line.midY))
                    }
                }
                guard let best = usable.max(by: { $0.width * $0.height < $1.width * $1.height }) else {
                    // Each gap obstacle is disjoint from every original line.
                    // A single line remains safe even if earlier cuts used up the free space.
                    let widest = block.lines.max { $0.rect.width < $1.rect.width }!
                    return CaptureGeometry.resolve(widest.rect, in: bounds).intersection(bounds)
                }
                frame = best
            }
        }
        return frame
    }

    private func renderPatch(width: Int, height: Int, pointSize: CGSize, text: String, label: CGRect,
                             lines: [CGRect], fontSizeHint: CGFloat?, style: OverlayStyle,
                             appearance: (background: NSColor, foreground: NSColor)) -> CGImage? {
        guard let context = makeContext(width: width, height: height) else { return nil }
        // Leave unused paragraph gaps transparent so neighboring translations remain visible.
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / pointSize.width, y: -CGFloat(height) / pointSize.height)
        let bounds = CGRect(origin: .zero, size: pointSize)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }

        if style == .below {
            appearance.background.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
            drawFitted(text, in: label, preferredSize: 12, color: appearance.foreground)
        } else {
            context.setFillColor(appearance.background.cgColor)
            for line in lines {
                context.fill(line.insetBy(dx: -1, dy: -1).intersection(bounds))
            }
            let lineHeight = lines.map(\.height).sorted()[lines.count / 2]
            let preferredSize = max(9, min(48, fontSizeHint ?? lineHeight * 1.1))
            drawFitted(text, in: label.intersection(bounds), preferredSize: preferredSize,
                       color: appearance.foreground, background: appearance.background.cgColor)
        }
        return context.makeImage()
    }

    private func drawFitted(_ text: String, in rect: CGRect, preferredSize: CGFloat, color: NSColor, background: CGColor? = nil) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        var size = preferredSize
        var attributes: [NSAttributedString.Key: Any] = [:]
        var measured = CGRect.zero
        repeat {
            attributes = [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color, .paragraphStyle: paragraph]
            measured = (text as NSString).boundingRect(with: CGSize(width: rect.width, height: 10_000),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
            if ceil(measured.height) <= rect.height && ceil(measured.width) <= rect.width || size <= 9 { break }
            size = max(9, size - 0.5)
        } while true
        // Constrain drawing to the original text area rather than covering adjacent controls.
        let drawRect = CGRect(x: rect.minX, y: rect.minY + max(0, (rect.height - ceil(measured.height)) / 2),
                              width: rect.width, height: rect.height)
        let context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        context?.clip(to: rect)
        if let background, let context {
            // The transparent patch covers the source lines and the space used by the translation.
            let label = CGRect(origin: drawRect.origin, size: CGSize(width: ceil(measured.width), height: ceil(measured.height)))
            context.setFillColor(background)
            context.fill(label.insetBy(dx: -1, dy: -1))
        }
        (text as NSString).draw(with: drawRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], attributes: attributes)
        context?.restoreGState()
    }

}

private struct SampleColor {
    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat

    static let black = SampleColor(red: 0, green: 0, blue: 0)
    static let white = SampleColor(red: 255, green: 255, blue: 255)

    var color: NSColor { NSColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: 1) }
    var bucket: Int { (Int(red) / 16) << 8 | (Int(green) / 16) << 4 | Int(blue) / 16 }
    func distance(to other: SampleColor) -> CGFloat {
        abs(red - other.red) + abs(green - other.green) + abs(blue - other.blue)
    }

    var relativeLuminance: CGFloat {
        // Decode sRGB before comparing lightness; RGB distance alone can select
        // black outlines as the foreground on an already dark background.
        func linear(_ channel: CGFloat) -> CGFloat {
            let value = channel / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    func contrastRatio(to other: SampleColor) -> CGFloat {
        let first = relativeLuminance, second = other.relativeLuminance
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    var contrastingNeutral: SampleColor {
        let luminance = relativeLuminance
        return (luminance + 0.05) / 0.05 > 1.05 / (luminance + 0.05) ? .black : .white
    }
}

private extension ImagePixels {
    func sample(x: Int, y: Int) -> SampleColor {
        let offset = (min(height - 1, max(0, y)) * width + min(width - 1, max(0, x))) * 4
        return SampleColor(red: CGFloat(bytes[offset]), green: CGFloat(bytes[offset + 1]), blue: CGFloat(bytes[offset + 2]))
    }

    func appearance(around lines: [CGRect], pointSize: CGSize,
                    mode: OverlayTextColor) -> (background: NSColor, foreground: NSColor) {
        let scaleX = CGFloat(width) / pointSize.width
        let scaleY = CGFloat(height) / pointSize.height
        let rects = lines.map { CGRect(x: $0.minX * scaleX, y: $0.minY * scaleY,
                                      width: $0.width * scaleX, height: $0.height * scaleY) }
        var surrounding: [SampleColor] = []
        var inside: [SampleColor] = []
        for rect in rects {
            let x0 = max(0, Int(rect.minX)), x1 = min(width - 1, Int(ceil(rect.maxX)) - 1)
            let y0 = max(0, Int(rect.minY)), y1 = min(height - 1, Int(ceil(rect.maxY)) - 1)
            guard x0 <= x1, y0 <= y1 else { continue }
            let margin = max(2, Int(ceil(scaleY * 2)))
            let step = max(1, (x1 - x0) / 200)
            for x in stride(from: x0, through: x1, by: step) {
                for y in [max(0, y0 - margin), min(height - 1, y1 + margin)] {
                    if !rects.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) {
                        surrounding.append(sample(x: x, y: y))
                    }
                }
            }
            for y in stride(from: y0, through: y1, by: max(1, (y1 - y0) / 40)) {
                surrounding.append(sample(x: x0 - 3, y: y))
                surrounding.append(sample(x: x1 + 3, y: y))
                if mode == .automatic {
                    for x in stride(from: x0, through: x1, by: step) { inside.append(sample(x: x, y: y)) }
                }
            }
        }
        let background = dominant(surrounding) ?? .black
        if mode == .automatic, let ink = sourceInk(inside, against: background) {
            // Retain the original ink even when it was hard to read. Black or white
            // always provides at least 4.5:1 against a solid sRGB foreground.
            let fill = ink.contrastRatio(to: background) >= 4.5 ? background : ink.contrastingNeutral
            return (fill.color, ink.color)
        }
        let ink = background.contrastingNeutral
        return (ink.contrastingNeutral.color, ink.color)
    }

    private func sourceInk(_ inside: [SampleColor], against background: SampleColor) -> SampleColor? {
        let candidates = inside.filter { $0.distance(to: background) > 75 }
        // A solid panel, isolated specks and busy textures are poor evidence of a glyph.
        guard candidates.count * 3 < inside.count * 2 else { return nil }
        let minimum = max(4, inside.count / 250, candidates.count / 6)
        return dominant(candidates, minimum: minimum)
    }

    private func dominant(_ colors: [SampleColor], minimum: Int = 1) -> SampleColor? {
        let groups = Dictionary(grouping: colors, by: \.bucket)
        // Keep ties deterministic across renders to avoid flashing between colors.
        guard let group = groups.max(by: {
            ($0.value.count, $0.key) < ($1.value.count, $1.key)
        })?.value, group.count >= minimum else { return nil }
        let count = CGFloat(group.count)
        return SampleColor(red: (group.reduce(0) { $0 + $1.red } / count).rounded(),
                           green: (group.reduce(0) { $0 + $1.green } / count).rounded(),
                           blue: (group.reduce(0) { $0 + $1.blue } / count).rounded())
    }
}


/// Snapshot export/debugging only. Live presentation sends source + small cached
/// patches to separate Core Animation layers without composing a full CGImage.
enum OverlaySnapshotComposer {
    static func compose(source: CGImage, patches: [OverlayPatch], includeSource: Bool = true) -> CGImage? {
        guard let context = CGContext(data: nil, width: source.width, height: source.height,
            bitsPerComponent: 8, bytesPerRow: source.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        if includeSource { context.draw(source, in: bounds) }
        else { context.clear(bounds) }
        for patch in patches {
            let rect = CaptureGeometry.resolve(patch.rect, in: bounds)
            context.draw(patch.image, in: CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height))
        }
        return context.makeImage()
    }
}
