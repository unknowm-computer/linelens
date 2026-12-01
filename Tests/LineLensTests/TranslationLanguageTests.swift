import XCTest
import LineLensCore
import Observation
@preconcurrency import Translation
@testable import LineLens

extension XCTestCase {
    @MainActor
    func waitForTranslationConfiguration(_ engine: TranslationEngine) async {
        guard engine.configuration == nil else { return }
        let configured = expectation(description: "The installed-language lookup starts a translation session")
        withObservationTracking { _ = engine.configuration } onChange: { configured.fulfill() }
        await fulfillment(of: [configured], timeout: 15)
    }
}

final class TranslationLanguageTests: XCTestCase {
    @MainActor
    func testAutomaticTranslationLoadsInstalledLanguagesWithoutAnOCRSnapshot() async {
        let engine = TranslationEngine(languagePreferences: InstalledLanguagePreferences { target, quality in
            XCTAssertEqual(target, "ko")
            XCTAssertEqual(quality, .speed)
            return ["en", "ko"]
        })
        defer { engine.cancel() }
        let block = TextBlock(source: "Install Tailscale", rect: .zero, confidence: 1)
        engine.submit(blocks: [block], settings: AppSettings()) { _ in }
        XCTAssertTrue(engine.isWorking)
        await waitForTranslationConfiguration(engine)
        XCTAssertEqual(engine.configuration?.source?.languageCode?.identifier, "en")
        XCTAssertNil(engine.downloadOffer)
    }

    @MainActor
    func testAutomaticLookupFinishesWhenEveryBlockAlreadyUsesTheTargetLanguage() async {
        let engine = TranslationEngine(languagePreferences: InstalledLanguagePreferences { _, _ in ["en", "ko"] })
        let block = TextBlock(source: "설정 화면을 확인해 주세요", rect: .zero, confidence: 1)
        let finished = expectation(description: "Pending OCR can resume after a session-free submission")
        engine.didFinish = { finished.fulfill() }
        var output: [UUID: String] = [:]
        engine.submit(blocks: [block], settings: AppSettings()) { output = $0 }
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(output[block.id], block.source)
        XCTAssertNil(engine.configuration)
        XCTAssertFalse(engine.isWorking)
    }

    private actor DelayedLookup {
        var continuation: CheckedContinuation<[String], Never>?

        func languages(started: XCTestExpectation) async -> [String] {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                started.fulfill()
            }
        }

        func finish() {
            continuation?.resume(returning: ["en", "ko"])
            continuation = nil
        }
    }

    @MainActor
    func testLatePreferenceLookupCannotReplaceAnExplicitLanguageSession() async {
        let started = expectation(description: "Automatic translation requested the installed languages")
        let delayed = DelayedLookup()
        let engine = TranslationEngine(languagePreferences: InstalledLanguagePreferences { _, _ in
            await delayed.languages(started: started)
        })
        defer { engine.cancel() }
        let block = TextBlock(source: "Install Tailscale", rect: .zero, confidence: 1)
        engine.submit(blocks: [block], settings: AppSettings()) { _ in XCTFail("Cancelled request published a result") }
        await fulfillment(of: [started], timeout: 2)
        engine.cancel()
        XCTAssertFalse(engine.isWorking)
        var manual = AppSettings()
        manual.sourceLanguage = "ja"
        engine.submit(blocks: [block], settings: manual) { _ in }
        XCTAssertEqual(engine.configuration?.source?.languageCode?.identifier, "ja")

        let changed = expectation(description: "The late load must not replace the explicit session")
        changed.isInverted = true
        withObservationTracking { _ = engine.configuration } onChange: { changed.fulfill() }
        await delayed.finish()
        await fulfillment(of: [changed], timeout: 0.1)
        XCTAssertEqual(engine.configuration?.source?.languageCode?.identifier, "ja")
    }

    func testDownloadedFilterKeepsOCRLanguagesFromPairsOutsideCurrentTranslation() async {
        let installedPairs = ["en/ko", "ja/en", "fr/it"]
        let choices = await TranslationEngine.downloadedLanguageChoices(source: "en", target: "ko",
            languages: ["de", "en", "fr", "it", "ja", "ko"], includeInstalledLanguages: true) { source, target in
                installedPairs.contains("\(source.minimalIdentifier)/\(target.minimalIdentifier)")
            }
        XCTAssertEqual(choices.sources, ["en"])
        XCTAssertEqual(choices.targets, ["ko"])
        XCTAssertEqual(choices.installed, ["en", "fr", "it", "ja", "ko"])
        let options = RecognitionLanguages.options(ocrLanguages: ["de-DE", "en-US", "fr-FR", "it-IT", "ja-JP", "ko-KR", "th-TH"],
            translationLanguages: choices.installed)
        XCTAssertEqual(options.map(\.ocrLanguage), ["en-US", "fr-FR", "it-IT", "ja-JP", "ko-KR"])
    }

    @MainActor
    func testTextCacheSurvivesScrollCancellationAndUsesNewBlockIdentifiers() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Direct installed sessions require macOS 26") }
        let source = Locale.Language(identifier: "en"), target = Locale.Language(identifier: "ko")
        guard await LanguageAvailability().status(from: source, to: target) == .installed else { throw XCTSkip("Models not installed") }
        let engine = TranslationEngine()
        var settings = AppSettings()
        settings.sourceLanguage = "en"
        let before = TextBlock(source: "Open application settings", rect: CGRect(x: 0, y: 0.2, width: 0.4, height: 0.1), confidence: 1)
        var old: [UUID: String] = [:]
        engine.submit(blocks: [before], settings: settings) { old = $0 }
        await engine.run(using: TranslationSession(installedSource: source, target: target))
        XCTAssertNotNil(old[before.id])
        engine.cancel()
        let after = TextBlock(source: before.source, rect: CGRect(x: 0.5, y: 0.7, width: 0.3, height: 0.1), confidence: 1)
        var fresh: [UUID: String] = [:]
        engine.submit(blocks: [after], settings: settings) { fresh = $0 }
        XCTAssertEqual(fresh[after.id], old[before.id])
        XCTAssertNil(fresh[before.id])
        XCTAssertNil(engine.configuration, "An exact text cache hit must not wait for another TranslationSession")
        XCTAssertFalse(engine.isWorking)
        settings.translationQuality = .quality
        engine.submit(blocks: [after], settings: settings) { _ in XCTFail("A different quality must not reuse the speed cache") }
        XCTAssertTrue(engine.isWorking)
        engine.cancel()
    }

    @MainActor
    func testAutomaticSourceUsesFullScreenContextForChangingShortLabels() {
        let context = "Application Settings. Prevent the computer from sleeping while the app is running. Page 124."
        XCTAssertEqual(TranslationEngine.resolvedSourceLanguage("auto", context: context), "en")
    }

    @MainActor
    func testExplicitLanguageIsPreservedAndEmptyContextUsesSystemDetection() {
        XCTAssertEqual(TranslationEngine.resolvedSourceLanguage("ko", context: "English text"), "ko")
        XCTAssertEqual(TranslationEngine.resolvedSourceLanguage("auto", context: ""), "auto")
    }

    @MainActor
    func testAutomaticTranslationDoesNotReopenDownloadAfterCancellation() async {
        let engine = TranslationEngine()
        var prepareCount = 0
        func recognize(_ source: String) {
            engine.submit(blocks: [TextBlock(source: source, rect: .zero, confidence: 1)],
                          settings: AppSettings(), sourceContext: "Open the application settings.", preferredLanguages: []) { _ in }
        }
        func runMissingModel() async {
            await engine.run(checkAvailability: { _ in .supported }, prepare: {
                prepareCount += 1
                throw CocoaError(.userCancelled)
            }, translate: { _, _ in
                XCTFail("Missing or cancelled models must not start translation")
                throw CancellationError()
            })
        }

        recognize("Page 12")
        await runMissingModel()
        XCTAssertEqual(prepareCount, 0)
        XCTAssertEqual(engine.downloadOffer?.source, "en")
        XCTAssertEqual(engine.downloadOffer?.target, "ko")

        engine.requestLanguageDownload()
        // A new OCR result can be queued while the system prompt is being cancelled.
        engine.didFinish = {
            engine.didFinish = nil
            recognize("Page 13")
        }
        await runMissingModel()
        XCTAssertEqual(prepareCount, 1)
        XCTAssertEqual(engine.message, "시스템 다운로드 창을 닫았습니다.")
        await runMissingModel()
        XCTAssertEqual(prepareCount, 1)
        XCTAssertFalse(engine.isWorking)
        XCTAssertNil(engine.configuration)

        engine.requestLanguageDownload()
        await runMissingModel()
        XCTAssertEqual(prepareCount, 2, "An explicit request can open the prompt again")
        engine.cancel()
        XCTAssertNil(engine.downloadOffer)
    }
    @MainActor
    func testInstalledLocalTranslationHandlesSuccessiveShortLabelChanges() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Direct installed sessions require macOS 26") }
        let source = Locale.Language(identifier: "en")
        let target = Locale.Language(identifier: "ko")
        let availability = LanguageAvailability()
        guard await availability.status(from: source, to: target) == .installed else {
            throw XCTSkip("No English/Korean model installed; this test never downloads models")
        }
        let engine = TranslationEngine()
        let session = TranslationSession(installedSource: source, target: target)
        for number in [124, 125] {
            let block = TextBlock(source: "Page \(number)", rect: .zero, confidence: 1)
            var results: [UUID: String] = [:]
            engine.submit(blocks: [block], settings: AppSettings(),
                sourceContext: "Application settings. Prevent the computer from sleeping while the app is running. Page \(number).") {
                results = $0
            }
            await waitForTranslationConfiguration(engine)
            await engine.run(using: session)
            XCTAssertNil(engine.message)
            XCTAssertTrue(results[block.id]?.contains(String(number)) == true, results.description)
        }
    }

    @MainActor
    func testInstalledBatchPublishesLabelsBeforeTheWholeBatchCompletes() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Direct installed sessions require macOS 26") }
        let source = Locale.Language(identifier: "en")
        let target = Locale.Language(identifier: "ko")
        let availability = LanguageAvailability()
        guard await availability.status(from: source, to: target) == .installed else { throw XCTSkip("Models not installed") }
        let engine = TranslationEngine()
        let blocks = ["Open application settings", "Change the window size", "Keep the computer awake"].map {
            TextBlock(source: $0, rect: .zero, confidence: 1)
        }
        var publications: [Int] = []
        engine.submit(blocks: blocks, settings: AppSettings()) { publications.append($0.count) }
        await waitForTranslationConfiguration(engine)
        await engine.run(using: TranslationSession(installedSource: source, target: target))
        XCTAssertNil(engine.message)
        XCTAssertEqual(publications.first, 1, "Do not withhold early labels behind the complete batch")
        XCTAssertEqual(publications.last, 3)
    }

    @MainActor
    func testNewOCRResultsDoNotCancelAnActiveTranslationBatch() {
        let model = AppModel()
        model.target = .region(displayID: 0, rect: CGRect(x: 0, y: 0, width: 500, height: 300))
        let first = TextBlock(source: "Open application settings", rect: .zero, confidence: 1)
        let next = TextBlock(source: "Change the window size", rect: .zero, confidence: 1)
        model.translation.submit(blocks: [first], settings: model.settings, preferredLanguages: ["en"]) { _ in }
        let configuration = model.translation.configuration
        model.blocks = [first, next]
        model.translateCurrentBlocks(clearExisting: false)
        XCTAssertTrue(model.translation.isWorking)
        XCTAssertEqual(model.translation.configuration, configuration, "Recognition must queue new labels without restarting the current batch")
        model.translation.cancel()
    }

    @MainActor
    func testTargetLanguageAndNumbersCompleteWithoutTranslationSession() {
        let engine = TranslationEngine()
        let blocks = ["30년만에 개편", "약속을 반드시 지키는군요", "123"].map {
            TextBlock(source: $0, rect: .zero, confidence: 1)
        }
        var results: [UUID: String] = [:]
        engine.submit(blocks: blocks, settings: AppSettings(), preferredLanguages: ["en", "ko"]) { results = $0 }
        XCTAssertFalse(engine.isWorking)
        XCTAssertNil(engine.configuration)
        XCTAssertNil(engine.message)
        XCTAssertEqual(results.count, blocks.count)
        for block in blocks { XCTAssertEqual(results[block.id], block.source) }
    }

    @MainActor
    func testMixedKoreanAndEnglishUsesEnglishSessionAndPreservesKorean() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Direct installed sessions require macOS 26") }
        let source = Locale.Language(identifier: "en")
        let target = Locale.Language(identifier: "ko")
        let availability = LanguageAvailability()
        guard await availability.status(from: source, to: target) == .installed else { throw XCTSkip("Models not installed") }
        let engine = TranslationEngine()
        let korean = TextBlock(source: "설정 화면을 확인해 주세요", rect: .zero, confidence: 1)
        let english = TextBlock(source: "Open application settings", rect: .zero, confidence: 1)
        var results: [UUID: String] = [:]
        engine.submit(blocks: [korean, english], settings: AppSettings(), sourceContext: korean.source) { results = $0 }
        await waitForTranslationConfiguration(engine)
        XCTAssertEqual(engine.configuration?.source?.languageCode?.identifier, "en")
        await engine.run(using: TranslationSession(installedSource: source, target: target))
        XCTAssertNil(engine.message)
        XCTAssertEqual(results[korean.id], korean.source)
        XCTAssertNotNil(results[english.id])
    }

}
