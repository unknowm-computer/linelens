import AppKit
import XCTest
import LineLensCore
@testable import LineLens

final class OverlayImageRendererTests: XCTestCase {
    @MainActor
    func testCoverPatchDoesNotRestoreOriginalPixelsOverANeighborInAParagraphGap() async throws {
        let size = CGSize(width: 360, height: 160)
        let source = try contrastFixture(background: .white, foreground: .black)
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> TextLine {
            TextLine(text: text, rect: CGRect(x: x / size.width, y: y / size.height,
                width: width / size.width, height: 24 / size.height), confidence: 1)
        }
        let top = line("Long first line", 12, 18, 272)
        let bottom = line("Short line", 210, 48, 74)
        let side = line("Original", 64, 48, 110)
        var paragraph = TextBlock(source: "Long first line Short line", rect: top.rect.union(bottom.rect),
            confidence: 1, lines: [top, bottom])
        var neighbor = TextBlock(source: side.text, rect: side.rect, confidence: 1, lines: [side])
        neighbor.translation = "옆"
        let renderer = OverlayImageRenderer()
        let region = CaptureGeometry.resolve(side.rect, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        for style in [OverlayStyle.cover, .inPlace] {
            for translation in ["단락", String(repeating: "문단의 번역이 두 줄 이상 이어집니다. ", count: 5)] {
                paragraph.translation = translation
                let patches = try await renderer.renderPatches(image: source, pointSize: size, blocks: [neighbor, paragraph], style: style)
                XCTAssertEqual(patches.count, 2)
                let expected = try XCTUnwrap(OverlaySnapshotComposer.compose(source: source, patches: [patches[0]]))
                let actual = try XCTUnwrap(OverlaySnapshotComposer.compose(source: source, patches: patches))
                XCTAssertEqual(ImageFingerprint.make(try XCTUnwrap(actual.cropping(to: region))),
                               ImageFingerprint.make(try XCTUnwrap(expected.cropping(to: region))))
            }
        }
    }

    @MainActor
    func testBelowCaptionsAvoidPendingSourceAndKeepTheirPlaceDuringPartialTranslation() async throws {
        let image = try fixture()
        let size = CGSize(width: 350, height: 190)
        let bounds = CGRect(origin: .zero, size: size)
        let renderer = OverlayImageRenderer()
        var first = TextBlock(source: "A", rect: CGRect(x: 0.04, y: 0.15, width: 0.14, height: 0.1), confidence: 1)
        var second = TextBlock(source: "B", rect: CGRect(x: 0.24, y: 0.15, width: 0.14, height: 0.1), confidence: 1)
        second.translation = "두 번째"
        let pending = TextBlock(source: "C", rect: CGRect(x: 0.02, y: 0.26, width: 0.96, height: 0.09), confidence: 1)
        let initial = try await renderer.renderPatches(image: image, pointSize: size, blocks: [first, second, pending], style: .below)
        let existing = try XCTUnwrap(initial.first)
        first.translation = "첫 번째"
        let blocks = [first, second, pending]
        let patches = try await renderer.renderPatches(image: image, pointSize: size, blocks: blocks, style: .below)
        XCTAssertEqual(patches.first(where: { $0.id == second.id })?.rect, existing.rect)
        guard patches.count == 2 else { return XCTFail("Both translated captions have room") }
        XCTAssertTrue(patches[0].rect.intersection(patches[1].rect).isEmpty)
        for patch in patches {
            let rect = CaptureGeometry.resolve(patch.rect, in: bounds)
            XCTAssertTrue(bounds.contains(rect))
            for block in blocks {
                XCTAssertTrue(rect.intersection(CaptureGeometry.resolve(block.rect, in: bounds)).isEmpty)
            }
        }
        let snapshot = try await renderer.render(image: image, pointSize: size, blocks: blocks, style: .below)
        let expected = try XCTUnwrap(OverlaySnapshotComposer.compose(source: image, patches: patches, includeSource: false))
        XCTAssertEqual(ImageFingerprint.make(try XCTUnwrap(snapshot)), ImageFingerprint.make(expected))
    }

    @MainActor
    func testBelowCaptionLeavesSourceVisibleWhenOnlyTitleBarHasFreeSpace() async throws {
        let image = try fixture()
        var block = TextBlock(source: "Page", rect: CGRect(x: 0, y: 0.2, width: 1, height: 0.8), confidence: 1)
        block.translation = "페이지"
        let renderer = OverlayImageRenderer()
        let size = CGSize(width: 350, height: 190)
        let unmasked = try await renderer.renderPatches(image: image, pointSize: size, blocks: [block], style: .below)
        XCTAssertEqual(unmasked.count, 1)
        let patches = try await renderer.renderPatches(image: image, pointSize: size, blocks: [block], style: .below, topInset: 32)
        XCTAssertTrue(patches.isEmpty)
    }

    @MainActor
    private func contrastFixture(background: NSColor, foreground: NSColor) throws -> CGImage {
        let image = NSImage(size: NSSize(width: 360, height: 160), flipped: true) { bounds in
            background.setFill()
            bounds.fill()
            ("Original" as NSString).draw(at: CGPoint(x: 32, y: 40), withAttributes: [
                .font: NSFont.systemFont(ofSize: 40), .foregroundColor: foreground,
            ])
            return true
        }
        return try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    @MainActor
    func testHighContrastChoosesBlackAndWhiteAccordingToTheSurroundings() async throws {
        let cases: [(name: String, background: NSColor, foreground: NSColor, expected: UInt8)] = [
            ("dark-gray", NSColor(srgbRed: 48 / 255, green: 48 / 255, blue: 48 / 255, alpha: 1), .black, 255),
            ("light-gray", NSColor(srgbRed: 210 / 255, green: 210 / 255, blue: 210 / 255, alpha: 1), .white, 0),
            ("dark-blue", NSColor(srgbRed: 0, green: 40 / 255, blue: 110 / 255, alpha: 1), .black, 255),
            ("mid-gray", NSColor(srgbRed: 130 / 255, green: 130 / 255, blue: 130 / 255, alpha: 1),
             NSColor(srgbRed: 130 / 255, green: 130 / 255, blue: 130 / 255, alpha: 1), 0),
        ]
        for item in cases {
            let source = try contrastFixture(background: item.background, foreground: item.foreground)
            for style in [OverlayStyle.cover, .inPlace] {
                var block = TextBlock(source: "Original", rect: CGRect(x: 32.0 / 360, y: 40.0 / 160,
                    width: 280.0 / 360, height: 60.0 / 160), confidence: 1)
                block.translation = "Readable"
                block.fontSizeHint = 36
                let patches = try await OverlayImageRenderer().renderPatches(image: source,
                    pointSize: CGSize(width: 360, height: 160), blocks: [block], style: style, textColor: .highContrast)
                let patch = try XCTUnwrap(patches.first)
                let pixels = try XCTUnwrap(ImagePixels(patch.image))
                let readablePixels = stride(from: 0, to: pixels.bytes.count, by: 4).filter { offset in
                    pixels.bytes[offset + 3] == 255 && (0..<3).allSatisfy {
                        abs(Int(pixels.bytes[offset + $0]) - Int(item.expected)) <= 8
                    }
                }.count
                XCTAssertGreaterThan(readablePixels, 100, "\(item.name), \(style): translation needs high-contrast glyphs")
                let result = try XCTUnwrap(OverlaySnapshotComposer.compose(source: source, patches: patches))
                let directory = URL(fileURLWithPath: "/tmp/linelens-overlay-qa", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])?
                    .write(to: directory.appendingPathComponent("contrast-\(item.name)-\(style.rawValue).png"))
            }
        }
    }

    @MainActor
    func testAutomaticAdjustsBackgroundBeforeChangingSourceInkInEveryStyle() async throws {
        let size = CGSize(width: 360, height: 160)
        var block = TextBlock(source: "Original", rect: CGRect(x: 32 / 360.0, y: 0.25, width: 280 / 360.0, height: 0.375), confidence: 1)
        block.translation = "Readable"
        block.fontSizeHint = 36
        let renderer = OverlayImageRenderer()
        let cases: [(ink: [Int], background: [Int], fill: [Int])] = [
            ([255, 220, 40], [255, 255, 255], [0, 0, 0]),
            ([25, 40, 150], [30, 30, 30], [255, 255, 255]),
            ([255, 220, 40], [24, 24, 24], [24, 24, 24]),
            ([120, 120, 120], [160, 160, 160], [0, 0, 0]),
        ]
        func color(_ rgb: [Int]) -> NSColor {
            NSColor(srgbRed: CGFloat(rgb[0]) / 255, green: CGFloat(rgb[1]) / 255, blue: CGFloat(rgb[2]) / 255, alpha: 1)
        }
        for sample in cases {
            let source = try contrastFixture(background: color(sample.background), foreground: color(sample.ink))
            for style in OverlayStyle.allCases {
                let patches = try await renderer.renderPatches(image: source, pointSize: size, blocks: [block], style: style)
                let pixels = try XCTUnwrap(ImagePixels(XCTUnwrap(patches.first).image))
                func count(_ rgb: [Int], tolerance: Int) -> Int {
                    stride(from: 0, to: pixels.bytes.count, by: 4).filter { offset in
                        pixels.bytes[offset + 3] == 255 && (0..<3).allSatisfy {
                            abs(Int(pixels.bytes[offset + $0]) - rgb[$0]) <= tolerance
                        }
                    }.count
                }
                XCTAssertGreaterThan(count(sample.ink, tolerance: 8), 2, "\(style) source ink \(sample)")
                XCTAssertGreaterThan(count(sample.fill, tolerance: 2), pixels.width * pixels.height / 2,
                                     "\(style) automatic background \(sample)")
            }
        }
    }

    @MainActor
    func testAutomaticFallsBackToHighContrastWithoutDistinctInk() async throws {
        let size = CGSize(width: 360, height: 160)
        var block = TextBlock(source: "Original", rect: CGRect(x: 0.09, y: 0.25, width: 0.77, height: 0.375), confidence: 1)
        block.translation = "Readable"
        let renderer = OverlayImageRenderer()
        for level: CGFloat in [0.1, 0.9] {
            let background = NSColor(srgbRed: level, green: level, blue: level, alpha: 1)
            let source = try contrastFixture(background: background, foreground: background)
            for style in OverlayStyle.allCases {
                let auto = try await renderer.renderPatches(image: source, pointSize: size, blocks: [block], style: style)
                let high = try await renderer.renderPatches(image: source, pointSize: size, blocks: [block],
                                                            style: style, textColor: .highContrast)
                let expected = try XCTUnwrap(high.first?.image)
                XCTAssertEqual(ImageFingerprint.make(try XCTUnwrap(auto.first?.image)), ImageFingerprint.make(expected))
                let pixels = try XCTUnwrap(ImagePixels(expected))
                let fill: UInt8 = level < 0.5 ? 0 : 255
                let filled = stride(from: 0, to: pixels.bytes.count, by: 4).filter { i in
                    pixels.bytes[i + 3] == 255 && (0..<3).allSatisfy { pixels.bytes[i + $0] == fill }
                }.count
                XCTAssertGreaterThan(filled, pixels.width * pixels.height / 2, "\(style), level=\(level)")
            }
        }
    }

    @MainActor
    func testReadableColoredTextKeepsItsColor() async throws {
        let foreground = NSColor(srgbRed: 1, green: 220 / 255, blue: 40 / 255, alpha: 1)
        let source = try contrastFixture(background: NSColor(srgbRed: 24 / 255, green: 24 / 255,
            blue: 24 / 255, alpha: 1), foreground: foreground)
        var block = TextBlock(source: "Original", rect: CGRect(x: 32.0 / 360, y: 40.0 / 160,
            width: 280.0 / 360, height: 60.0 / 160), confidence: 1)
        block.translation = "Readable"
        block.fontSizeHint = 36
        for style in [OverlayStyle.cover, .inPlace] {
            let patches = try await OverlayImageRenderer().renderPatches(image: source,
                pointSize: CGSize(width: 360, height: 160), blocks: [block], style: style)
            let pixels = try XCTUnwrap(ImagePixels(XCTUnwrap(patches.first).image))
            let coloredPixels = stride(from: 0, to: pixels.bytes.count, by: 4).filter { offset in
                pixels.bytes[offset + 3] == 255 && pixels.bytes[offset] > 240
                    && abs(Int(pixels.bytes[offset + 1]) - 220) <= 12
                    && abs(Int(pixels.bytes[offset + 2]) - 40) <= 12
            }.count
            XCTAssertGreaterThan(coloredPixels, 100, "\(style): preserve the readable original color")
        }
    }

    @MainActor
    private func fixture(dark: Bool = false) throws -> CGImage {
        let image = NSImage(size: NSSize(width: 700, height: 380), flipped: true) { bounds in
            (dark ? NSColor(calibratedWhite: 0.15, alpha: 1) : NSColor.white).setFill()
            bounds.fill()
            NSColor.systemBlue.setFill()
            CGRect(x: 24, y: 145, width: 280, height: 3).fill()
            let color: NSColor = dark ? .white : .black
            ("Application Settings" as NSString).draw(at: CGPoint(x: 24, y: 32), withAttributes: [
                .font: NSFont.systemFont(ofSize: 26), .foregroundColor: color,
            ])
            ("Prevent the computer from sleeping while the app is running." as NSString)
                .draw(at: CGPoint(x: 24, y: 100), withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: color])
            ("Keep in menu bar" as NSString).draw(at: CGPoint(x: 24, y: 200), withAttributes: [
                .font: NSFont.systemFont(ofSize: 20), .foregroundColor: color,
            ])
            return true
        }
        return try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    @MainActor
    func testLightAndDarkBackgroundsPreservePixelsOutsideTextAndRemoveEnglish() async throws {
        for dark in [false, true] {
            let source = try fixture(dark: dark)
            let ocr = OCRService(worker: TestOCRWorker.shared)
            let recognizedSource = try await ocr.recognize(source, language: "en-US", previousFingerprint: nil)
            var blocks = try XCTUnwrap(recognizedSource.blocks)
            XCTAssertEqual(blocks.count, 3)
            for index in blocks.indices {
                let text = blocks[index].source
                blocks[index].translation = text.contains("Application") ? "앱 설정" : text.contains("Prevent") ? "앱 실행 중 잠자기 방지" : "메뉴 막대에 유지"
                XCTAssertFalse(blocks[index].lines.isEmpty)
            }
            let renderer = OverlayImageRenderer()
            let rendered = try await renderer.render(image: source, pointSize: CGSize(width: 700, height: 380), blocks: blocks, style: .cover)
            let overlay = try XCTUnwrap(rendered)
            let result = try flatten(overlay, over: source)
            XCTAssertEqual(result.width, source.width)
            XCTAssertEqual(result.height, source.height)
            let before = try XCTUnwrap(ImagePixels(source))
            let after = try XCTUnwrap(ImagePixels(result))
            let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
            let masks = blocks.flatMap(\.lines).map { CaptureGeometry.resolve($0.rect, in: bounds).insetBy(dx: -4, dy: -4) }
            var changed = 0
            var unexpected = 0
            for y in 0..<source.height {
                for x in 0..<source.width {
                    let offset = (y * source.width + x) * 4
                    if before.bytes[offset..<(offset + 4)] != after.bytes[offset..<(offset + 4)] {
                        changed += 1
                        if !masks.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) { unexpected += 1 }
                    }
                }
            }
            XCTAssertEqual(unexpected, 0, "Pixels outside OCR line boxes must remain unchanged")
            XCTAssertGreaterThan(changed, 500)
            let recognized = try await ocr.recognize(result, language: "auto", previousFingerprint: nil)
            let text = recognized.blocks?.map(\.source).joined(separator: " ") ?? ""
            XCTAssertFalse(text.contains("Application"))
            XCTAssertFalse(text.contains("Prevent"))
            XCTAssertTrue(text.contains("설정"), text)
            let directory = URL(fileURLWithPath: "/tmp/linelens-overlay-qa", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])?
                .write(to: directory.appendingPathComponent(dark ? "dark.png" : "light.png"))
        }
    }

    @MainActor
    func testUntranslatedImageRetainsOrientationColorsAndPixelsAtRetinaScale() async throws {
        let source = try fixture()
        let rendered = try await OverlayImageRenderer().render(image: source,
            pointSize: CGSize(width: 350, height: 190), blocks: [], style: .cover)
        let result = try XCTUnwrap(rendered)
        XCTAssertTrue(try XCTUnwrap(ImagePixels(result)).bytes.enumerated().allSatisfy { $0.offset % 4 != 3 || $0.element == 255 })
        XCTAssertEqual(ImageFingerprint.make(source), ImageFingerprint.make(result))
    }

    @MainActor
    func testOverlayDoesNotReceiveMouseEventsOrBecomeKey() async throws {
        let controller = TranslationOverlayController()
        controller.show(rect: CGRect(x: 20, y: 40, width: 700, height: 380), image: try fixture())
        defer { controller.clear() }
        let window = try XCTUnwrap(controller.window)
        XCTAssertTrue(window.ignoresMouseEvents)
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.canBecomeMain)
    }
    @MainActor
    func testLongTranslationStaysInsideItsTextAreaAtRetinaScale() async throws {
        let source = try fixture()
        let recognition = try await OCRService(worker: TestOCRWorker.shared).recognize(source, language: "en-US", previousFingerprint: nil)
        var blocks = try XCTUnwrap(recognition.blocks)
        for index in blocks.indices { blocks[index].translation = String(repeating: "아주 긴 번역문입니다. ", count: 30) }
        let rendered = try await OverlayImageRenderer().render(image: source, pointSize: CGSize(width: 700, height: 380), blocks: blocks, style: .cover)
        let result = try flatten(XCTUnwrap(rendered), over: source)
        let before = try XCTUnwrap(ImagePixels(source))
        let after = try XCTUnwrap(ImagePixels(result))
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let masks = blocks.map { CaptureGeometry.resolve($0.rect, in: bounds).insetBy(dx: -4, dy: -4) }
        var unexpected = 0
        for y in 0..<source.height {
            for x in 0..<source.width where !masks.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) {
                let offset = (y * source.width + x) * 4
                if before.bytes[offset..<(offset + 4)] != after.bytes[offset..<(offset + 4)] { unexpected += 1 }
            }
        }
        XCTAssertEqual(unexpected, 0)
    }

    @MainActor
    func testFrameSignatureDetectsAColorChangeAndExistingSettingsStillDecode() throws {
        let red = NSImage(size: NSSize(width: 10, height: 10), flipped: true) { bounds in
            NSColor.red.setFill(); bounds.fill(); return true
        }
        let green = NSImage(size: NSSize(width: 10, height: 10), flipped: true) { bounds in
            NSColor.green.setFill(); bounds.fill(); return true
        }
        let redImage = try XCTUnwrap(red.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let greenImage = try XCTUnwrap(green.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertNotEqual(ImageFingerprint.make(redImage), ImageFingerprint.make(greenImage))
        var previous = AppSettings()
        previous.presentation = .both
        previous.translationEnabled = false
        let restored = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(previous))
        XCTAssertEqual(restored, previous)
    }

    private func flatten(_ overlay: CGImage, over source: CGImage) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: source.width, height: source.height,
            bitsPerComponent: 8, bytesPerRow: source.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        context.draw(source, in: bounds)
        context.draw(overlay, in: bounds)
        return try XCTUnwrap(context.makeImage())
    }

}
