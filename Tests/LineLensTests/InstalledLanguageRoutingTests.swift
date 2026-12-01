import LineLensCore
import NaturalLanguage
import XCTest
@testable import LineLens

final class InstalledLanguageRoutingTests: XCTestCase {
    private let english = "You can use this guide to install the application on your device."
    private let indonesian = "Silakan unduh aplikasi ini untuk memasangnya di komputer Anda."
    private let korean = "설치 메뉴에서 장치를 추가하세요."

    private func block(_ text: String) -> TextBlock {
        TextBlock(source: text, rect: .zero, confidence: 1)
    }

    private func code(_ language: String?) -> String? {
        language.flatMap { Locale.Language(identifier: $0).languageCode?.identifier }
    }

    func testInstalledEnglishResolvesTailscaleMenuAndItsNeighborsOnPartialRefresh() {
        let screen = [english, "Install Tailscale", "Quickstart", "Install Tailscale on macOS"].map(block)
        let sources = TranslationLanguageRouting().sources(for: [screen[1], screen[2]], requested: "auto",
            target: "ko", context: nil, screenBlocks: screen, preferredLanguages: ["en-US", "ko"])
        XCTAssertEqual(sources.map(code), ["en", "en"])
    }

    func testAnIsolatedAmbiguousLabelReconsidersItsSourceWhenPreferencesChange() {
        let label = "Install Tailscale"
        let input = [block(label)]
        let router = TranslationLanguageRouting()
        let baseline = router.sources(for: input, requested: "auto", target: "ko", context: nil,
            screenBlocks: nil, preferredLanguages: [])
        XCTAssertEqual(baseline, [NLLanguageRecognizer.dominantLanguage(for: label)?.rawValue])
        let preferred = router.sources(for: input, requested: "auto", target: "ko", context: nil,
            screenBlocks: nil, preferredLanguages: ["en", "ko"])
        XCTAssertEqual(preferred.map(code), ["en"])
    }

    func testClearUninstalledLanguagesKeepTheirOwnModelsOnAnEnglishScreen() {
        let screen = [english, indonesian, "これは日本語で書かれた記事です。", korean, "128"].map(block)
        let sources = TranslationLanguageRouting().sources(for: screen, requested: "auto", target: "ko",
            context: english, screenBlocks: screen, preferredLanguages: ["en", "ko"])
        XCTAssertEqual(sources.map(code), ["en", "id", "ja", nil, nil])
    }

    func testExplicitSourceCanSelectAnUninstalledLanguage() {
        let input = ["Install Tailscale", korean, "128"].map(block)
        let sources = TranslationLanguageRouting().sources(for: input, requested: "id", target: "ko",
            context: english, screenBlocks: input, preferredLanguages: ["en", "ko"])
        XCTAssertEqual(sources, ["id", nil, nil])
    }
}
