import AppKit
import LineLensCore
import XCTest
@testable import LineLens

final class IdleResourceTests: XCTestCase {
    @MainActor
    func testIdleWindowsAreLazyAndHiddenResultsCanBeReleased() {
        let model = AppModel()
        let windows = AppWindows(model: model)
        XCTAssertFalse(windows.hasResultsHost)
        XCTAssertFalse(windows.hasSettingsHost)
        XCTAssertFalse(windows.hasWelcomeHost)
        windows.prepareForRecognition()
        XCTAssertTrue(windows.hasResultsHost)
        windows.releaseIdleResources()
        XCTAssertFalse(windows.hasResultsHost)
        windows.prepareForRecognition()
        XCTAssertTrue(windows.hasResultsHost, "The results host must be reusable after being released")
        windows.releaseIdleResources()
    }

    @MainActor
    func testHiddenHostRemainsAvailableForActiveOverlayTranslation() {
        let model = AppModel()
        let windows = AppWindows(model: model)
        model.target = .region(displayID: 0, rect: CGRect(x: 0, y: 0, width: 200, height: 100))
        windows.prepareForRecognition()
        windows.releaseIdleResources()
        XCTAssertTrue(windows.hasResultsHost)
        model.target = nil
        windows.releaseIdleResources()
        XCTAssertFalse(windows.hasResultsHost)
    }

    @MainActor
    func testIdleCleanupReleasesOverlayWindowAndRecreatesItOnDemand() throws {
        let model = AppModel()
        let windows = AppWindows(model: model)
        defer { model.target = nil; windows.releaseIdleResources() }
        let rect = CGRect(x: 20, y: 100, width: 200, height: 100)
        let target = CaptureTarget.region(displayID: 0, rect: rect)
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
            bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(bitmap.makeImage())

        model.target = target
        windows.overlay.show(rect: rect, image: image)
        let firstWindow = try XCTUnwrap(windows.overlay.window)
        windows.releaseIdleResources()
        XCTAssertTrue(windows.overlay.window === firstWindow)

        model.target = nil
        windows.releaseIdleResources()
        XCTAssertNil(windows.overlay.window)
        XCTAssertNil(firstWindow.contentView)
        XCTAssertFalse(firstWindow.isVisible)

        model.target = target
        windows.overlay.show(rect: rect, image: image)
        let recreated = try XCTUnwrap(windows.overlay.window)
        XCTAssertFalse(recreated === firstWindow)
        XCTAssertTrue(recreated.isVisible)
    }

    @MainActor
    func testStoppingDiscardsTranslationsWhilePausingKeepsThem() async {
        let model = AppModel()
        defer { model.stop() }
        model.target = .region(displayID: 0, rect: CGRect(x: 0, y: 0, width: 200, height: 100))
        var settings = AppSettings()
        settings.sourceLanguage = "en"
        let block = TextBlock(source: "Open the application settings.", rect: .zero, confidence: 1)
        let firstTranslation = "앱 설정을 엽니다."
        var cachedResult: String?
        model.translation.submit(blocks: [block], settings: settings) { cachedResult = $0[block.id] }
        await model.translation.run(checkAvailability: { _ in .installed }, prepare: {}) { requests, publish in
            for request in requests { publish(request.clientIdentifier, request.sourceText, firstTranslation) }
        }
        XCTAssertEqual(cachedResult, firstTranslation)

        model.togglePause()
        XCTAssertTrue(model.hasTarget)
        cachedResult = nil
        model.translation.submit(blocks: [block], settings: settings) { cachedResult = $0[block.id] }
        XCTAssertEqual(cachedResult, firstTranslation)
        XCTAssertFalse(model.translation.isWorking)

        model.stop()
        XCTAssertFalse(model.hasTarget)
        XCTAssertFalse(model.isOverlayMonitoringActive)
        cachedResult = nil
        model.translation.submit(blocks: [block], settings: settings) { cachedResult = $0[block.id] }
        XCTAssertNil(cachedResult)
        XCTAssertTrue(model.translation.isWorking)

        await model.translation.run(checkAvailability: { _ in .installed }, prepare: {}) { requests, publish in
            model.stop()
            for request in requests { publish(request.clientIdentifier, request.sourceText, "취소된 번역") }
        }
        model.translation.submit(blocks: [block], settings: settings) { cachedResult = $0[block.id] }
        XCTAssertNil(cachedResult, "Late responses must not repopulate the cache after stopping")
        XCTAssertTrue(model.translation.isWorking)
    }

    @MainActor
    func testManualOnlyUpdaterDoesNotInitializeUntilRequested() {
        var initializations = 0
        let updater = AppUpdater(isBundledApp: true, automaticChecks: { false }, makeController: {
            initializations += 1
            throw TestError.unavailable
        })
        updater.start()
        updater.start()
        XCTAssertEqual(initializations, 0)
        XCTAssertFalse(updater.isInitialized)
        XCTAssertTrue(updater.canCheckForUpdates)
        updater.checkForUpdates()
        XCTAssertEqual(initializations, 1)
        XCTAssertNotNil(updater.startupError)
    }

    @MainActor
    func testAutomaticUpdatePreferenceStillStartsUpdater() {
        var initializations = 0
        let updater = AppUpdater(isBundledApp: true, automaticChecks: { true }, makeController: {
            initializations += 1
            throw TestError.unavailable
        })
        updater.start()
        XCTAssertEqual(initializations, 1)
        XCTAssertTrue(updater.checksAutomatically)
        XCTAssertNotNil(updater.startupError)
    }

    private enum TestError: Error { case unavailable }

    @MainActor
    func testDevelopmentAppCannotStartDistributionUpdates() {
        var initializations = 0
        let updater = AppUpdater(isBundledApp: true, isDevelopmentBuild: true, automaticChecks: { true }, makeController: {
            initializations += 1
            throw TestError.unavailable
        })
        updater.start()
        updater.checkForUpdates()
        updater.setChecksAutomatically(true)
        XCTAssertEqual(initializations, 0)
        XCTAssertFalse(updater.canCheckForUpdates)
        XCTAssertFalse(updater.checksAutomatically)
        XCTAssertNil(updater.startupError)
    }
}
