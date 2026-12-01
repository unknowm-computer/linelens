import LineLensCore
import XCTest
@testable import LineLens

final class PeekOriginalSessionTests: XCTestCase {
    @MainActor
    func testPeekPreservesManualOverlaySessionAndLatestTranslation() {
        let model = AppModel()
        let original = model.settings
        defer { model.stop(); model.settings = original }
        var settings = AppSettings()
        settings.automaticRefresh = false
        settings.presentation = .both
        model.settings = settings
        let target = CaptureTarget.region(displayID: 0, rect: CGRect(x: 0, y: 0, width: 400, height: 200))
        model.target = target
        model.updateRecognitionMonitoring()
        var block = TextBlock(source: "Original", rect: .zero, confidence: 1)
        block.translation = "원문"
        model.blocks = [block]

        model.togglePeekOriginal()
        XCTAssertTrue(model.isOriginalPinned)
        XCTAssertEqual(model.blocks, [block])
        XCTAssertFalse(model.isPaused)
        XCTAssertEqual(model.target, target)
        XCTAssertTrue(model.isOverlayMonitoringActive)
        XCTAssertFalse(model.isRefreshMonitoringActive)

        model.blocks[0].translation = "새 번역"
        model.togglePeekOriginal()
        XCTAssertFalse(model.isOriginalPinned)
        XCTAssertEqual(model.translatedText, "새 번역")
        XCTAssertFalse(model.isCapturing)
    }

    @MainActor
    func testPeekPersistsThroughScrollAndEndsWithTheSession() {
        let model = AppModel()
        let original = model.settings
        defer { model.stop(); model.settings = original }
        model.settings = AppSettings()
        model.togglePeekOriginal()
        XCTAssertFalse(model.isOriginalPinned)
        model.target = .region(displayID: 0, rect: CGRect(x: 0, y: 0, width: 400, height: 200))
        model.togglePeekOriginal()
        model.beginScroll()
        XCTAssertTrue(model.isOriginalPinned)
        model.togglePause()
        XCTAssertFalse(model.isOriginalPinned)
        model.togglePeekOriginal()
        XCTAssertFalse(model.isOriginalPinned)

        model.isPaused = false
        model.togglePeekOriginal()
        model.settings.translationEnabled = false
        XCTAssertFalse(model.isOriginalPinned)
        XCTAssertFalse(model.canPeekOriginal)
        model.settings.presentation = .panel
        model.settings.translationEnabled = true
        model.togglePeekOriginal()
        XCTAssertFalse(model.isOriginalPinned)
        model.settings.presentation = .overlay
        model.togglePeekOriginal()
        XCTAssertTrue(model.isOriginalPinned)
        model.stop()
        XCTAssertFalse(model.isOriginalPinned)
        XCTAssertFalse(model.isOverlayMonitoringActive)
    }
}
