import AppKit
import XCTest
import LineLensCore
import LineLensVision
@testable import LineLens

enum TestOCRWorker {
    static let executable = Bundle(for: OCRServiceTests.self).bundleURL.deletingLastPathComponent()
        .appendingPathComponent("LineLensOCRWorker")
    static let shared = OCRWorkerClient(executable: executable)
}

final class OCRServiceTests: XCTestCase {
    @MainActor
    private func textImage(_ text: String, backgroundMark: Bool = false, caret: Int? = nil) throws -> CGImage {
        let image = NSImage(size: NSSize(width: 900, height: 180), flipped: false) { bounds in
            NSColor.white.setFill()
            bounds.fill()
            if backgroundMark {
                NSColor.black.setFill()
                CGRect(x: 850, y: 5, width: 3, height: 3).fill()
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 42), .foregroundColor: NSColor.black,
            ]
            (text as NSString).draw(at: CGPoint(x: 30, y: 60), withAttributes: attributes)
            if let caret {
                let x = 32 + (text as NSString).size(withAttributes: attributes).width
                let rects = [CGRect(x: x, y: 64, width: 3, height: 42),
                             CGRect(x: x, y: 61, width: 24, height: 3),
                             CGRect(x: x, y: 64, width: 24, height: 42)]
                NSColor.black.setFill()
                rects[caret].fill()
            }
            return true
        }
        return try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    @MainActor
    func testVisionRecognizesTextAndSkipsIdenticalImage() async throws {
        let service = OCRService(worker: TestOCRWorker.shared)
        let image = try textImage("Hello LineLens 123")
        let first = try await service.recognize(image, language: "en-US", previousFingerprint: nil)
        XCTAssertTrue(first.blocks?.map(\.source).joined(separator: " ").contains("Hello LineLens 123") == true)
        let second = try await service.recognize(image, language: "en-US", previousFingerprint: first.fingerprint)
        XCTAssertNil(second.blocks)
        XCTAssertEqual(first.fingerprint, second.fingerprint)
    }

    @MainActor
    func testChangedTextTriggersRecognition() async throws {
        let service = OCRService(worker: TestOCRWorker.shared)
        let first = try await service.recognize(textImage("Page 123"), language: "en-US", previousFingerprint: nil)
        let next = try await service.recognize(textImage("Page 124"), language: "en-US", previousFingerprint: first.fingerprint)
        XCTAssertNotEqual(first.fingerprint, next.fingerprint)
        XCTAssertTrue(next.blocks?.map(\.source).joined(separator: " ").contains("124") == true)
    }

    func testAutomaticRequestPrioritizesInstalledLanguagesAndExplicitLanguageStillWins() throws {
        let english = Locale.Language(identifier: "en-US")
        let automatic = try VisionOCR.recognitionRequest(language: "auto", mode: .accurate, preferredLanguages: ["ja", "ko"])
        XCTAssertTrue(automatic.automaticallyDetectsLanguage)
        XCTAssertTrue(automatic.usesLanguageCorrection)
        XCTAssertEqual(Array(automatic.recognitionLanguages.prefix(2)), [Locale.Language(identifier: "ja-JP"), Locale.Language(identifier: "ko-KR")])
        XCTAssertTrue(automatic.recognitionLanguages.contains(english), "Other scripts must remain detectable")
        let explicit = try VisionOCR.recognitionRequest(language: "en-US", mode: .accurate, preferredLanguages: ["ja", "ko"])
        XCTAssertEqual(explicit.recognitionLanguages, [english])
        XCTAssertFalse(explicit.automaticallyDetectsLanguage)
        let fast = try VisionOCR.recognitionRequest(language: "auto", mode: .fast, preferredLanguages: ["en", "ja", "ko"])
        XCTAssertEqual(fast.recognitionLanguages.first, english)
        XCTAssertEqual(fast.recognitionLevel, .fast)
        XCTAssertFalse(fast.usesLanguageCorrection)
        XCTAssertTrue(Set(fast.recognitionLanguages).isSubset(of: Set(fast.supportedRecognitionLanguages)))
    }

    @MainActor
    func testSavedOCRLanguagesRemainSelectableAndUnsupportedLanguageIsRejected() async throws {
        let supported = await OCRService(worker: TestOCRWorker.shared).supportedLanguages()
        for identifier in ["en-US", "ja-JP", "ko-KR", "zh-Hans", "zh-Hant"] {
            XCTAssertTrue(supported.contains(identifier), identifier)
            let request = try VisionOCR.recognitionRequest(language: identifier, mode: .fast)
            XCTAssertEqual(request.recognitionLanguages, [Locale.Language(identifier: identifier)])
        }
        XCTAssertThrowsError(try VisionOCR.recognitionRequest(language: "xx-ZZ", mode: .fast)) { error in
            XCTAssertTrue(error is VisionOCR.UnsupportedLanguage)
        }
    }

    @MainActor
    func testJapaneseOCRPreservesTopLeftOverlayCoordinates() async throws {
        let image = NSImage(size: CGSize(width: 900, height: 320), flipped: true) { bounds in
            NSColor.white.setFill()
            bounds.fill()
            ("今日はいい天気です" as NSString).draw(at: CGPoint(x: 30, y: 35), withAttributes: [
                .font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black,
            ])
            return true
        }
        let input = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let (lines, mode) = try await TestOCRWorker.shared.recognize(input, language: "ja-JP", mode: .fast, preferredLanguages: [])
        let line = try XCTUnwrap(lines.first { $0.text.contains("天気") })
        XCTAssertEqual(mode, .accurate)
        XCTAssertLessThan(line.rect.midY, 0.4)
        XCTAssertLessThan(line.rect.midX, 0.5)
    }

    @MainActor
    func testAutomaticVisionStillRecognizesOtherLanguagesAndRefreshesUnchangedImageWhenPriorityChanges() async throws {
        let service = OCRService(worker: TestOCRWorker.shared)
        let image = try textImage("Hello LineLens 123")
        let first = try await service.recognize(image, language: "auto", previousFingerprint: nil, preferredLanguages: ["ja", "ko"])
        XCTAssertTrue(first.blocks?.contains { $0.source.contains("Hello LineLens 123") } == true)
        let unchanged = try await service.recognize(image, language: "auto", previousFingerprint: first.fingerprint, preferredLanguages: ["ja", "ko"])
        XCTAssertNil(unchanged.blocks)
        let changedPriority = try await service.recognize(image, language: "auto", previousFingerprint: first.fingerprint, preferredLanguages: ["en"])
        XCTAssertNotNil(changedPriority.blocks, "Newly installed languages must invalidate OCR even if the pixels are identical")
        XCTAssertEqual(changedPriority.fingerprint, first.fingerprint)
    }

    @MainActor
    func testBackgroundOnlyChangePreservesRecognizedTextAndTranslation() async throws {
        let service = OCRService(worker: TestOCRWorker.shared)
        let first = try await service.recognize(textImage("Hello LineLens 123"), language: "en-US", previousFingerprint: nil)
        var previous = try XCTUnwrap(first.blocks)
        XCTAssertFalse(previous.isEmpty)
        previous[0].translation = "기존 번역"
        let next = try await service.recognize(textImage("Hello LineLens 123", backgroundMark: true),
                                              language: "en-US", previousFingerprint: first.fingerprint)
        XCTAssertNotEqual(first.fingerprint, next.fingerprint)
        let blocks = try XCTUnwrap(next.blocks)
        let stable = TextSnapshot.reconcile(blocks, previous: previous, pixelSize: CGSize(width: 900, height: 180))
        XCTAssertEqual(stable, previous)
    }

    @MainActor
    func testVisionIgnoresLearnedCursorCyclesAndStillRecognizesEditsAndDeletion() async throws {
        for mode in [OCRMode.fast, .accurate] {
            for caret in 0...2 {
                let stabilizer = OCRFrameStabilizer()
                let service = OCRService(stabilizer: stabilizer, worker: TestOCRWorker.shared)
                let off = try textImage("Hello LineLens 123")
                let on = try textImage("Hello LineLens 123", caret: caret)
                let initial = try await service.recognize(off, language: "en-US", previousFingerprint: nil, mode: mode)
                XCTAssertTrue(initial.blocks?.contains { $0.source.contains("123") } == true)
                for image in [on, off, on] {
                    try await Task.sleep(for: .milliseconds(60))
                    await stabilizer.observe(CapturedFrame(image: image, fingerprint: ImageFingerprint.make(image)))
                }
                let blinking = try await service.recognize(on, language: "en-US", previousFingerprint: initial.fingerprint, mode: mode)
                XCTAssertEqual(blinking.fingerprint, initial.fingerprint, "\(mode), caret variant \(caret)")
                XCTAssertNil(blinking.blocks, "\(mode), caret variant \(caret): a learned blink must reuse OCR instead of recognizing a caret as a character")
                let edited = try await service.recognize(textImage("Hello LineLens 128", caret: caret), language: "en-US", previousFingerprint: blinking.fingerprint, mode: mode)
                XCTAssertTrue(edited.blocks?.contains { $0.source.contains("128") } == true)
                let deleted = try await service.recognize(textImage(""), language: "en-US", previousFingerprint: edited.fingerprint, mode: mode)
                XCTAssertEqual(deleted.blocks, [])
            }
        }
    }

    @MainActor
    func testWorkerStartsOnOCRAndExitsOnlyAfterIdleTimeout() async throws {
        let worker = OCRWorkerClient(executable: TestOCRWorker.executable, idleTimeout: .milliseconds(200))
        let model = AppModel(ocrWorker: worker)
        defer { model.shutdown() }
        let service = OCRService(worker: worker)
        _ = await service.supportedLanguages()
        worker.recognitionStarted()
        XCTAssertNil(worker.processIdentifier)

        let image = try textImage("Hello LineLens 123")
        let (lines, _) = try await worker.recognize(image, language: "en-US", mode: .accurate, preferredLanguages: [])
        XCTAssertTrue(lines.contains { $0.text.contains("123") })
        let pid = try XCTUnwrap(worker.processIdentifier)

        model.stop()
        XCTAssertEqual(worker.processIdentifier, pid)
        worker.recognitionStarted()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(worker.processIdentifier, pid)

        model.stop()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(worker.processIdentifier)
        let deadline = ContinuousClock.now + .seconds(2)
        while kill(pid, 0) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(kill(pid, 0), -1, "The idle worker must exit at the OS level")
    }
}
