import XCTest
@testable import LineLensCore

final class TextLayoutTests: XCTestCase {
    func testWrappedLinesBecomeSentenceInReadingOrder() {
        let second = TextLine(text: "on the next line.", rect: CGRect(x: 0.1, y: 0.16, width: 0.5, height: 0.05), confidence: 0.8)
        let first = TextLine(text: "A sentence continued", rect: CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.05), confidence: 0.95)
        let blocks = TextLayout.paragraphs(from: [second, first])
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks.first?.source, "A sentence continued on the next line.")
        XCTAssertEqual(blocks.first?.lines, [first, second])
        XCTAssertEqual(blocks.first?.confidence, 0.8)
        XCTAssertEqual(blocks.first!.rect.height, 0.11, accuracy: 0.0001)
    }

    func testWrappedJapaneseJoinsAtScriptAndPunctuationBoundaries() {
        let lines = ["「設定", "を開く。", "続けますか？", "はい」"].enumerated().map { index, text in
            TextLine(text: text, rect: CGRect(x: 0.1, y: 0.1 + Double(index) * 0.06, width: 0.5, height: 0.05), confidence: 1)
        }
        XCTAssertEqual(TextLayout.paragraphs(from: lines).map(\.source), ["「設定を開く。続けますか？はい」"])
    }

    func testWrappedKoreanAndLatinWordsKeepSpaces() {
        let lines = ["설정", "화면에서", "LineLens ", "열기"].enumerated().map { index, text in
            TextLine(text: text, rect: CGRect(x: 0.1, y: 0.1 + Double(index) * 0.06, width: 0.5, height: 0.05), confidence: 1)
        }
        XCTAssertEqual(TextLayout.paragraphs(from: lines).map(\.source), ["설정 화면에서 LineLens 열기"])
    }

    func testKanaJoinsWrappedGameValuesAndAcronyms() {
        for (first, second, expected) in [
            ("残り", "3秒", "残り3秒"),
            ("HP", "を回復", "HPを回復"),
            ("Press", "ボタン", "Press ボタン"),
            ("HP", "회복", "HP 회복"),
        ] {
            let lines = [
                TextLine(text: first, rect: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.05), confidence: 1),
                TextLine(text: second, rect: CGRect(x: 0.1, y: 0.16, width: 0.4, height: 0.05), confidence: 1),
            ]
            XCTAssertEqual(TextLayout.paragraphs(from: lines).map(\.source), [expected])
        }
    }

    func testCenteredLinesMergeWithinTheirOwnColumn() {
        let left = TextLine(text: "Open application", rect: CGRect(x: 0.05, y: 0.1, width: 0.38, height: 0.05), confidence: 1)
        let right = TextLine(text: "Choose a display", rect: CGRect(x: 0.55, y: 0.1, width: 0.38, height: 0.05), confidence: 1)
        let leftEnd = TextLine(text: "settings", rect: CGRect(x: 0.17, y: 0.16, width: 0.15, height: 0.05), confidence: 1)
        let rightEnd = TextLine(text: "mode", rect: CGRect(x: 0.66, y: 0.16, width: 0.16, height: 0.05), confidence: 1)
        let newParagraph = TextLine(text: "Next", rect: CGRect(x: 0.16, y: 0.37, width: 0.16, height: 0.05), confidence: 1)
        let blocks = TextLayout.paragraphs(from: [rightEnd, newParagraph, left, leftEnd, right])
        XCTAssertEqual(blocks.map(\.source), ["Open application settings", "Choose a display mode", "Next"])
    }

    func testRightAlignedDialogueMergesWithoutIncludingNearbyText() {
        let first = TextLine(text: "ゲームの設定を", rect: CGRect(x: 0.4, y: 0.10, width: 0.45, height: 0.05), confidence: 1)
        let second = TextLine(text: "開く", rect: CGRect(x: 0.73, y: 0.16, width: 0.125, height: 0.05), confidence: 1)
        let otherColumn = TextLine(text: "Menu", rect: CGRect(x: 0.1, y: 0.16, width: 0.12, height: 0.05), confidence: 1)
        let nextBubble = TextLine(text: "Next", rect: CGRect(x: 0.65, y: 0.27, width: 0.2, height: 0.05), confidence: 1)
        let blocks = TextLayout.paragraphs(from: [nextBubble, otherColumn, second, first])
        XCTAssertEqual(blocks.map(\.source), ["ゲームの設定を開く", "Menu", "Next"])
        XCTAssertEqual(blocks.first?.lines, [first, second])
    }

    func testRightAlignedTableAmountsAndDifferentFontSizesStaySeparate() {
        let total = TextLine(text: "€1,234.50", rect: CGRect(x: 0.5, y: 0.10, width: 0.35, height: 0.05), confidence: 1)
        let fee = TextLine(text: "€5", rect: CGRect(x: 0.75, y: 0.16, width: 0.1, height: 0.05), confidence: 1)
        let note = TextLine(text: "incl. tax", rect: CGRect(x: 0.63, y: 0.22, width: 0.22, height: 0.03), confidence: 1)
        XCTAssertEqual(TextLayout.paragraphs(from: [total, fee, note]).map(\.source), ["€1,234.50", "€5", "incl. tax"])
    }

    func testBulletedHeadlinesEachStartANewItemAndCanWrap() {
        let lines = ["・最初のニュース", "  ・新しい発表を", "伝えました", "※補足です"].enumerated().map { index, text in
            TextLine(text: text, rect: CGRect(x: 0.25, y: Double(index) * 0.026, width: 0.19, height: 0.018), confidence: 1)
        }
        let groups = TextLayout.paragraphs(from: lines).map(\.lines)
        XCTAssertEqual(groups, [[lines[0]], [lines[1], lines[2]], [lines[3]]])
    }

    func testShortCenteredOrRightAlignedHeadingStaysSeparateFromWiderBody() {
        for center in [true, false] {
            let heading = TextLine(text: "利用環境", rect: CGRect(x: center ? 0.45 : 0.6, y: 0.25, width: 0.1, height: 0.016), confidence: 1)
            let body = TextLine(text: "ご利用いただける端末の説明です", rect: CGRect(x: center ? 0.325 : 0.35, y: 0.268, width: 0.35, height: 0.016), confidence: 1)
            XCTAssertEqual(TextLayout.paragraphs(from: [heading, body]).map(\.lines), [[heading], [body]])
        }
    }

    func testCenteredLinkRowsKeepSeparateTranslationBounds() {
        let rows = [
            ("会社情報 ・ 採用案内", 0.258),
            ("会社規約-免責事項・問い合わせ", 0.203),
            ("個人情報保護-企業方針－投資家情報", 0.255),
        ].enumerated().map { index, row in
            TextLine(text: row.0, rect: CGRect(x: 0.75 - row.1 / 2, y: 0.37 + Double(index) * 0.020,
                                              width: row.1, height: 0.016), confidence: 1)
        }
        XCTAssertEqual(TextLayout.paragraphs(from: rows).map(\.rect), rows.map(\.rect))
    }

    func testSeparateParagraphsAndColumnsStaySeparate() {
        let lines = [
            TextLine(text: "Left column", rect: CGRect(x: 0.05, y: 0.1, width: 0.3, height: 0.05), confidence: 1),
            TextLine(text: "Right column", rect: CGRect(x: 0.6, y: 0.1, width: 0.3, height: 0.05), confidence: 1),
            TextLine(text: "Next paragraph", rect: CGRect(x: 0.05, y: 0.35, width: 0.3, height: 0.05), confidence: 1),
        ]
        XCTAssertEqual(TextLayout.paragraphs(from: lines).map(\.source), ["Left column", "Right column", "Next paragraph"])
    }

    func testEmptyLinesAreIgnored() {
        XCTAssertTrue(TextLayout.paragraphs(from: [TextLine(text: "  \n", rect: .zero, confidence: 1)]).isEmpty)
    }
    func testHeadingAndDescriptionDoNotMerge() {
        let lines = [
            TextLine(text: "Application", rect: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.06), confidence: 1),
            TextLine(text: "Manage app settings", rect: CGRect(x: 0.1, y: 0.18, width: 0.5, height: 0.035), confidence: 1),
        ]
        XCTAssertEqual(TextLayout.paragraphs(from: lines).count, 2)
    }

}
