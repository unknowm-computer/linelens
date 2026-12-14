import XCTest
import LineLensCore
@testable import LineLens

final class ResultRecognitionOptionsTests: XCTestCase {
    private var windowChoice: WindowChoice {
        WindowChoice(id: 42, processID: -1, application: "Test", title: "Unavailable test window",
                     frame: CGRect(x: 100, y: 100, width: 400, height: 300))
    }

    @MainActor
    private func windowSelectionModel() -> AppModel {
        // Keep these state tests independent of real windows and screen permissions.
        let model = AppModel(capture: ScreenCaptureService(accessProbe: {}, windowInfoProvider: { _, _ in [] }))
        model.settings = AppSettings()
        return model
    }

    @MainActor
    func testWindowCaptureSelectionOverridesDefaultsWithoutSavingAndStopResetsIt() {
        let original = AppSettings.load()
        defer { original.save() }
        let model = windowSelectionModel()
        defer { model.stop() }
        for mode in WindowCaptureMode.allCases {
            model.stop()
            model.settings.windowCaptureMode = mode == .direct ? .screenRegion : .direct
            let defaults = model.settings
            let saved = UserDefaults.standard.data(forKey: "settings")
            model.selectWindow(windowChoice, crop: false, captureMode: mode)
            XCTAssertEqual(model.resultOptions.windowCaptureMode, mode)
            XCTAssertEqual(model.recognitionSettings.windowCaptureMode, mode)
            XCTAssertEqual(model.usesWindowScreenRegion, mode == .screenRegion)
            XCTAssertEqual(model.settings, defaults)
            XCTAssertEqual(UserDefaults.standard.data(forKey: "settings"), saved)
            XCTAssertEqual(AppModel().recognitionSettings.windowCaptureMode, defaults.windowCaptureMode)
            model.togglePause()
            XCTAssertEqual(model.recognitionSettings.windowCaptureMode, mode)
            model.stop()
            XCTAssertNil(model.resultOptions.windowCaptureMode)
            XCTAssertEqual(model.recognitionSettings, defaults)
            XCTAssertEqual(UserDefaults.standard.data(forKey: "settings"), saved)
        }
    }

    @MainActor
    func testWindowCaptureDefaultChoiceFollowsSettingsAndDoesNotResetOtherOverrides() {
        let original = AppSettings.load()
        defer { original.save() }
        let model = windowSelectionModel()
        defer { model.stop() }
        model.setResultTargetLanguage("ja")
        model.setResultOverlayStyle(.inPlace)
        model.selectWindow(windowChoice, crop: false, captureMode: .screenRegion)
        model.settings.windowCaptureMode = .screenRegion
        model.settings.windowCaptureMode = .direct
        XCTAssertEqual(model.recognitionSettings.windowCaptureMode, .screenRegion,
                       "An explicit session choice must survive changes to the saved default")
        let saved = UserDefaults.standard.data(forKey: "settings")
        model.selectWindow(windowChoice, crop: false, captureMode: nil)
        XCTAssertEqual(model.recognitionSettings.windowCaptureMode, .direct)
        XCTAssertNil(model.resultOptions.windowCaptureMode)
        XCTAssertEqual(model.recognitionSettings.targetLanguage, "ja")
        XCTAssertEqual(model.recognitionSettings.overlayStyle, .inPlace)
        XCTAssertEqual(UserDefaults.standard.data(forKey: "settings"), saved)
        model.settings.windowCaptureMode = .screenRegion
        XCTAssertEqual(model.recognitionSettings.windowCaptureMode, .screenRegion)
    }

    @MainActor
    func testCancelledInnerCropDoesNotCommitPendingCaptureMode() async throws {
        let original = AppSettings.load()
        defer { original.save() }
        let model = windowSelectionModel()
        defer { model.stop() }
        model.selectWindow(windowChoice, crop: false, captureMode: .screenRegion)
        let target = model.target
        let saved = UserDefaults.standard.data(forKey: "settings")
        model.selectWindow(windowChoice, crop: true, captureMode: .direct)
        XCTAssertTrue(model.isSelecting)
        XCTAssertEqual(model.resultOptions.windowCaptureMode, .screenRegion)
        model.cancelSelection()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(model.isSelecting)
        XCTAssertEqual(model.target, target)
        XCTAssertEqual(model.recognitionSettings.windowCaptureMode, .screenRegion)
        XCTAssertEqual(UserDefaults.standard.data(forKey: "settings"), saved)
    }

    @MainActor
    private func model() -> AppModel {
        let model = AppModel()
        model.settings = AppSettings()
        model.ocrLanguages = ["en-US", "ja-JP", "ko-KR"]
        model.translation.supportedLanguages = ["en", "ja", "ko"]
        return model
    }

    @MainActor
    func testResultChoicesDoNotWriteDefaultsOrLeakIntoAnotherSession() {
        let original = AppSettings.load()
        defer { original.save() }
        let model = model()
        defer { model.stop() }
        let defaults = model.settings
        let saved = UserDefaults.standard.data(forKey: "settings")
        model.setResultRecognitionSource(.ocr)
        model.setRecognitionLanguage("ja")
        model.setResultTargetLanguage("en")
        model.setResultOverlayStyle(.inPlace)
        model.setResultDownloadedTranslationLanguagesOnly(true)
        XCTAssertEqual(model.recognitionSettings.recognitionSource, .ocr)
        XCTAssertEqual(model.recognitionSettings.ocrLanguage, "ja-JP")
        XCTAssertEqual(model.recognitionSettings.sourceLanguage, "ja")
        XCTAssertEqual(model.recognitionSettings.targetLanguage, "en")
        XCTAssertEqual(model.recognitionSettings.overlayStyle, .inPlace)
        XCTAssertTrue(model.recognitionSettings.downloadedTranslationLanguagesOnly)
        XCTAssertEqual(model.settings, defaults)
        XCTAssertEqual(AppSettings.load(), defaults)
        XCTAssertEqual(UserDefaults.standard.data(forKey: "settings"), saved)
        XCTAssertEqual(AppModel().recognitionSettings, defaults)
        XCTAssertFalse(model.isRefreshMonitoringActive)
        XCTAssertFalse(model.isInputMonitoringActive)
    }

    func testLegacyOverlayColorsPreserveSupportedModesAndOtherSettings() throws {
        let settings: [(String, OverlayTextColor)] = [
            (#"{"mode":"custom","red":0,"green":0,"blue":0}"#, .automatic),
            (#"{"mode":"custom","foreground":{"red":255,"green":200,"blue":0},"background":{"red":0,"green":0,"blue":0}}"#, .automatic),
            (#"{"mode":"highContrast","red":255,"green":255,"blue":255}"#, .highContrast),
            (#"{"mode":"automatic"}"#, .automatic),
        ]
        for (oldValue, expected) in settings {
            let data = Data(#"{"overlayTextColor":\#(oldValue),"targetLanguage":"ja"}"#.utf8)
            let migrated = try JSONDecoder().decode(AppSettings.self, from: data)
            XCTAssertEqual(migrated.targetLanguage, "ja")
            XCTAssertEqual(migrated.overlayTextColor, expected)
            let saved = try JSONEncoder().encode(migrated)
            XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: saved), migrated)
        }
    }

    @MainActor
    func testOverlayColorRespectsSavedDefaultsAndSessionOverrides() throws {
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"targetLanguage":"ja"}"#.utf8))
        XCTAssertEqual(legacy.overlayTextColor, .automatic)
        XCTAssertEqual(OverlayTextColor.allCases, [.automatic, .highContrast])

        let original = AppSettings.load()
        defer { original.save() }
        let model = model()
        model.settings.overlayTextColor = .highContrast
        model.setResultOverlayTextColor(.automatic)
        XCTAssertEqual(model.recognitionSettings.overlayTextColor, .automatic)
        XCTAssertEqual(AppSettings.load().overlayTextColor, .highContrast)
        model.setResultOverlayTextColor(nil)
        XCTAssertEqual(model.recognitionSettings.overlayTextColor, .highContrast)
        model.setResultOverlayTextColor(.highContrast)
        model.settings.overlayTextColor = .automatic
        XCTAssertEqual(model.recognitionSettings.overlayTextColor, .highContrast)
        model.stop()
        XCTAssertNil(model.resultOptions.overlayTextColor)
        XCTAssertEqual(model.recognitionSettings.overlayTextColor, .automatic)
        XCTAssertEqual(AppSettings.load().overlayTextColor, .automatic)
    }

    @MainActor
    func testResultOverlayStyleReturnsToLatestDefault() {
        let original = AppSettings.load()
        defer { original.save() }
        let model = model()
        defer { model.stop() }
        model.setResultOverlayStyle(.inPlace)
        model.settings.overlayStyle = .below
        XCTAssertEqual(model.recognitionSettings.overlayStyle, .inPlace)
        XCTAssertEqual(AppSettings.load().overlayStyle, .below)
        let saved = UserDefaults.standard.data(forKey: "settings")
        model.setResultOverlayStyle(nil)
        XCTAssertEqual(model.recognitionSettings.overlayStyle, .below)
        XCTAssertEqual(UserDefaults.standard.data(forKey: "settings"), saved)
    }

    @MainActor
    func testResetFollowsLatestDefaultsAndLanguageResetKeepsSourceChoice() {
        let original = AppSettings.load()
        defer { original.save() }
        let model = model()
        defer { model.stop() }
        model.setResultRecognitionSource(.automatic)
        model.setRecognitionLanguage("ja")
        model.setResultTargetLanguage("en")
        model.setResultDownloadedTranslationLanguagesOnly(false)
        var defaults = model.settings
        defaults.recognitionSource = .ocr
        defaults.ocrLanguage = "ko-KR"
        defaults.sourceLanguage = "ko"
        defaults.targetLanguage = "ja"
        defaults.downloadedTranslationLanguagesOnly = true
        model.settings = defaults
        XCTAssertEqual(model.recognitionSettings.recognitionSource, .automatic, "An explicit choice remains local even if the default changes")
        XCTAssertEqual(model.recognitionSettings.sourceLanguage, "ja")
        XCTAssertEqual(model.recognitionSettings.targetLanguage, "en")
        XCTAssertFalse(model.recognitionSettings.downloadedTranslationLanguagesOnly)
        model.resetResultLanguages()
        XCTAssertFalse(model.resultOptions.hasLanguageOverrides)
        XCTAssertEqual(model.recognitionSettings.ocrLanguage, "ko-KR")
        XCTAssertEqual(model.recognitionSettings.sourceLanguage, "ko")
        XCTAssertEqual(model.recognitionSettings.targetLanguage, "ja")
        XCTAssertTrue(model.recognitionSettings.downloadedTranslationLanguagesOnly)
        XCTAssertEqual(model.recognitionSettings.recognitionSource, .automatic)
        model.setResultRecognitionSource(nil)
        XCTAssertEqual(model.recognitionSettings, defaults)
        XCTAssertEqual(AppSettings.load(), defaults)
    }

    @MainActor
    func testInheritedChoicesFollowDefaultsAndStopClearsEveryOverride() {
        let original = AppSettings.load()
        defer { original.save() }
        let model = model()
        model.settings.recognitionSource = .ocr
        XCTAssertEqual(model.recognitionSettings.recognitionSource, .ocr)
        model.setResultRecognitionSource(.automatic)
        model.setRecognitionLanguage("en")
        model.setResultTargetLanguage("ja")
        model.setResultOverlayStyle(.inPlace)
        model.setResultDownloadedTranslationLanguagesOnly(true)
        let saved = UserDefaults.standard.data(forKey: "settings")
        model.stop()
        XCTAssertEqual(model.resultOptions, ResultRecognitionOptions())
        XCTAssertEqual(model.recognitionSettings, model.settings)
        XCTAssertEqual(UserDefaults.standard.data(forKey: "settings"), saved)
    }

    @MainActor
    func testTemporaryChangesPreservePauseAndSelectionWithoutStartingCapture() {
        let original = AppSettings.load()
        defer { original.save() }
        let model = model()
        defer { model.stop() }
        model.target = .window(id: 0, processID: 0, title: "Unavailable test window", crop: nil)
        model.isPaused = true
        model.setResultRecognitionSource(.ocr)
        model.setRecognitionLanguage("ja")
        XCTAssertTrue(model.isPaused)
        XCTAssertTrue(model.hasTarget)
        XCTAssertFalse(model.isRefreshMonitoringActive)
        XCTAssertFalse(model.isOverlayMonitoringActive)
        model.isPaused = false
        model.isSelecting = true
        model.setResultRecognitionSource(.automatic)
        model.setRecognitionLanguage("en")
        XCTAssertTrue(model.isSelecting)
        XCTAssertTrue(model.hasTarget)
        XCTAssertFalse(model.isRefreshMonitoringActive)
        XCTAssertFalse(model.isInputMonitoringActive)
        XCTAssertEqual(model.settings, AppSettings())
    }

    @MainActor
    func testTranslationJobUsesTemporaryLanguagesAndResetReturnsToDefaults() async {
        let original = AppSettings.load()
        defer { original.save() }
        let model = model()
        defer { model.stop() }
        model.setRecognitionLanguage("en")
        model.setResultTargetLanguage("ja")
        model.target = .window(id: 0, processID: 0, title: "Unavailable test window", crop: nil)
        model.blocks = [TextBlock(source: "Open application settings", rect: .zero, confidence: 1)]
        model.translateCurrentBlocks()
        XCTAssertEqual(model.translation.configuration?.source?.languageCode?.identifier, "en")
        XCTAssertEqual(model.translation.configuration?.target?.languageCode?.identifier, "ja")
        XCTAssertEqual(model.settings.targetLanguage, "ko")
        model.resetResultLanguages()
        XCTAssertNil(model.translation.configuration, "Resetting OCR language must wait for fresh recognition")
        model.translateCurrentBlocks()
        await waitForTranslationConfiguration(model.translation)
        XCTAssertEqual(model.translation.configuration?.target?.languageCode?.identifier, "ko")
        XCTAssertEqual(model.settings.sourceLanguage, "auto")
    }
}
