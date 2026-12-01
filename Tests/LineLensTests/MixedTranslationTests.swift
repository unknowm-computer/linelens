import XCTest
import SwiftUI
import LineLensCore
@preconcurrency import Translation
@testable import LineLens

@MainActor
final class MixedTranslationTests: XCTestCase {
    private let english = "You can change the screen resolution in the application settings."
    private let japanese = "画面に表示する文字の大きさを設定から変更できます。"
    private let korean = "설정에서 화면의 밝기를 조절할 수 있습니다."

    private func block(_ source: String) -> TextBlock {
        TextBlock(source: source, rect: .zero, confidence: 1)
    }

    func testShortBrandsDoNotDetermineLanguageOfJapaneseNewsMenu() {
        let input = [japanese, "ebookjapan", "Yahoo!検索", "LINE 占い", "PayPayカード",
                     "ID新規取得", "投資家情報", "張雨軒容疑者", "主要", "NEW", "IT", japanese].map(block)
        let sources = TranslationLanguageRouting().sources(for: input, requested: "auto", target: "ko",
                                                          context: nil, screenBlocks: input)
        XCTAssertEqual(sources, Array(repeating: "ja", count: input.count))
    }

    func testDistinctForeignArticlesKeepOwnLanguageOnJapaneseNewsPage() {
        let chinese = "这家公司今天公布了新的研究报告，详细介绍了经济发展的最新趋势。"
        let input = [japanese, "PayPayカード", english, chinese, korean].map(block)
        let sources = TranslationLanguageRouting().sources(for: input, requested: "auto", target: "ko",
                                                          context: japanese, screenBlocks: input)
        XCTAssertEqual(sources.prefix(3), ["ja", "ja", "en"])
        XCTAssertEqual(sources[3].flatMap { Locale.Language(identifier: $0).languageCode?.identifier }, "zh")
        XCTAssertNil(sources[4])
    }

    func testGroupsPublishByBlockIDAndCacheBySourceLanguage() async {
        let engine = TranslationEngine()
        let input = [english, korean, japanese, "128"].map(block)
        var output: [UUID: String] = [:]
        var finishes = 0
        engine.didFinish = { finishes += 1 }
        engine.submit(blocks: input, settings: AppSettings(), preferredLanguages: ["en", "ja", "ko"]) { output = $0 }
        for (language, original) in [("en", english), ("ja", japanese)] {
            XCTAssertTrue(engine.isWorking)
            XCTAssertEqual(engine.configuration?.source?.languageCode?.identifier, language)
            XCTAssertEqual(finishes, 0)
            await engine.run(checkAvailability: { _ in .installed }, prepare: { XCTFail("Installed model") },
                translate: { requests, publish in
                    XCTAssertEqual(requests.map(\.sourceText), [original])
                    for request in requests { publish(request.clientIdentifier, request.sourceText, "번역 " + language) }
                })
            XCTAssertEqual(output[input[0].id], "번역 en")
        }
        XCTAssertEqual(finishes, 1)
        XCTAssertFalse(engine.isWorking)
        XCTAssertEqual(output, [input[0].id: "번역 en", input[1].id: korean, input[2].id: "번역 ja", input[3].id: "128"])

        let next = [japanese, english].map(block)
        engine.submit(blocks: next, settings: AppSettings(), preferredLanguages: ["en", "ja", "ko"]) { output = $0 }
        XCTAssertNil(engine.configuration)
        XCTAssertEqual(output, [next[0].id: "번역 ja", next[1].id: "번역 en"])
    }

    func testMissingModelLeavesItsOriginalVisibleAndOtherTranslationAvailable() async {
        let model = AppModel()
        let input = [japanese, english].map(block)
        model.blocks = input
        model.translation.submit(blocks: input, settings: AppSettings(), preferredLanguages: ["en", "ko"]) { values in
            for index in model.blocks.indices {
                if let value = values[model.blocks[index].id] { model.blocks[index].translation = value }
            }
        }
        await model.translation.run(checkAvailability: { _ in .supported }, prepare: { XCTFail("Automatic download") },
            translate: { _, _ in XCTFail("No model installed") })
        await model.translation.run(checkAvailability: { _ in .installed }, prepare: { XCTFail("Unexpected download") },
            translate: { requests, publish in
                XCTAssertEqual(requests.map(\.sourceText), [self.english])
                for request in requests { publish(request.clientIdentifier, request.sourceText, "영어 번역문") }
            })
        XCTAssertFalse(model.translation.isWorking)
        XCTAssertEqual(model.translation.downloadOffers.map(\.source), ["ja"])
        XCTAssertEqual(model.overlayBlocks.map(\.translation), [japanese, "영어 번역문"])
        XCTAssertNil(model.blocks[0].translation)
        model.translation.cancel()
        XCTAssertTrue(model.translation.unavailableBlockIDs.isEmpty)
    }

    func testUserCanRetryEitherMissingModelWithoutDownloadingTheOther() async {
        let engine = TranslationEngine()
        let input = [english, japanese].map(block)
        var output: [UUID: String] = [:]
        engine.submit(blocks: input, settings: AppSettings(), preferredLanguages: []) { output = $0 }
        for _ in input {
            await engine.run(checkAvailability: { _ in .supported }, prepare: { XCTFail("Unrequested download") },
                             translate: { _, _ in XCTFail("Missing model") })
        }
        XCTAssertEqual(Set(engine.downloadOffers.map(\.source)), ["en", "ja"])
        guard let offer = engine.downloadOffers.first(where: { $0.source == "ja" }) else { return }
        engine.requestLanguageDownload(offer)
        var preparations = 0
        await engine.run(checkAvailability: { pair in
            XCTAssertEqual(pair.source, "ja")
            return .supported
        }, prepare: { preparations += 1 }, translate: { requests, publish in
            for request in requests { publish(request.clientIdentifier, request.sourceText, "일본어 번역문") }
        })
        XCTAssertEqual(preparations, 1)
        XCTAssertEqual(output[input[1].id], "일본어 번역문")
        XCTAssertEqual(engine.downloadOffers.map(\.source), ["en"])
        XCTAssertEqual(engine.unavailableBlockIDs, [input[0].id])
    }

    func testCancelledMixedBatchCannotStartNextLanguageOrPublishLateResponse() async {
        let engine = TranslationEngine()
        let input = [english, japanese].map(block)
        var output: [UUID: String] = [:]
        engine.submit(blocks: input, settings: AppSettings(), preferredLanguages: ["en", "ja", "ko"]) { output = $0 }
        await engine.run(checkAvailability: { _ in .installed }, prepare: {}, translate: { requests, publish in
            engine.cancel()
            for request in requests { publish(request.clientIdentifier, request.sourceText, "취소된 결과") }
        })
        XCTAssertNil(engine.configuration)
        XCTAssertFalse(engine.isWorking)
        XCTAssertNil(output[input[0].id])
    }

    func testUnsupportedPairDoesNotPreventNextGroupFromFinishing() async {
        let engine = TranslationEngine()
        let input = [japanese, english].map(block)
        var output: [UUID: String] = [:]
        engine.submit(blocks: input, settings: AppSettings(), preferredLanguages: ["en", "ko"]) { output = $0 }
        await engine.run(checkAvailability: { _ in .unsupported }, prepare: {}, translate: { _, _ in
            XCTFail("Unsupported pair reached translation")
        })
        await engine.run(checkAvailability: { _ in .installed }, prepare: {}, translate: { requests, publish in
            for request in requests { publish(request.clientIdentifier, request.sourceText, "영어 번역문") }
        })
        XCTAssertEqual(output, [input[1].id: "영어 번역문"])
        XCTAssertEqual(engine.unavailableBlockIDs, [input[0].id])
        XCTAssertNotNil(engine.message)
        XCTAssertTrue(engine.downloadOffers.isEmpty)
    }

    func testExplicitSourceKeepsOneSessionForMixedScreen() async {
        let engine = TranslationEngine()
        var settings = AppSettings()
        settings.sourceLanguage = "ja"
        let input = [english, japanese].map(block)
        engine.submit(blocks: input, settings: settings) { _ in }
        await engine.run(checkAvailability: { pair in
            XCTAssertEqual(pair.source, "ja")
            return .installed
        }, prepare: {}, translate: { requests, publish in
            XCTAssertEqual(requests.map(\.sourceText), input.map(\.source))
            for request in requests { publish(request.clientIdentifier, request.sourceText, "번역문") }
        })
        XCTAssertFalse(engine.isWorking)
    }

    func testChangingShortEnglishLabelUsesNearbyAlreadyTranslatedParagraph() async {
        let engine = TranslationEngine()
        let label = block("Page 124")
        let screen = [block(japanese), block(japanese), block(japanese), block(english), label]
        engine.submit(blocks: [label], settings: AppSettings(), screenBlocks: screen, preferredLanguages: ["en", "ja", "ko"]) { _ in }
        XCTAssertEqual(engine.configuration?.source?.languageCode?.identifier, "en")
        await engine.run(checkAvailability: { _ in .installed }, prepare: {}, translate: { requests, publish in
            XCTAssertEqual(requests.map(\.sourceText), [label.source])
            for request in requests { publish(request.clientIdentifier, request.sourceText, "124페이지") }
        })
        XCTAssertFalse(engine.isWorking)
    }

    func testResultsViewRunsBothInstalledSessionsForMixedScreen() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Installed sessions require macOS 26") }
        let target = Locale.Language(identifier: "ko")
        let availability = LanguageAvailability()
        for language in ["en", "ja"] {
            guard await availability.status(from: Locale.Language(identifier: language), to: target) == .installed else {
                throw XCTSkip("Local \(language) → ko model unavailable")
            }
        }
        let model = AppModel()
        let input = [english, japanese, korean].map(block)
        model.blocks = input
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentViewController = NSHostingController(rootView: ResultsView(model: model))
        panel.alphaValue = 0
        panel.orderBack(nil)
        defer { panel.orderOut(nil); model.translation.cancel() }
        let finished = expectation(description: "Results view completes both language pairs")
        model.translation.didFinish = { finished.fulfill() }
        var output: [UUID: String] = [:]
        model.translation.submit(blocks: input, settings: AppSettings()) { output = $0 }
        await fulfillment(of: [finished], timeout: 35)
        XCTAssertNil(model.translation.configuration)
        XCTAssertEqual(output[input[2].id], korean)
        for original in input.prefix(2) {
            let translation = try XCTUnwrap(output[original.id])
            XCTAssertTrue(translation.contains { $0 >= "가" && $0 <= "힣" }, translation)
        }
    }
}
