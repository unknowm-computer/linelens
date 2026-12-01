import AppKit
import LineLensCore
import XCTest
@testable import LineLens

final class ResultCopyTests: XCTestCase {
    @MainActor
    func testCombinedCopyKeepsParagraphOrderAndPendingOriginals() {
        let model = AppModel()
        XCTAssertEqual(model.bilingualText, "")
        var first = TextBlock(source: "First\nline", rect: .zero, confidence: 1)
        first.translation = "첫째\n줄"
        let pending = TextBlock(source: "Pending", rect: .zero, confidence: 1)
        var blank = TextBlock(source: "Blank", rect: .zero, confidence: 1)
        blank.translation = " \n"
        var last = TextBlock(source: "Last", rect: .zero, confidence: 1)
        last.translation = "마지막"
        model.blocks = [first, pending, blank, last]
        XCTAssertEqual(model.bilingualText, "First\nline\n첫째\n줄\n\nPending\n\nBlank\n\nLast\n마지막")
    }

    @MainActor
    func testCopyReportsSuccessAndLeavesClipboardIntactForEmptyInput() {
        let model = AppModel()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let content = "Original\n번역"
        XCTAssertTrue(model.copy(content, to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), content)
        let changeCount = pasteboard.changeCount
        XCTAssertFalse(model.copy("", to: pasteboard))
        XCTAssertFalse(model.copy(" \n\t", to: pasteboard))
        XCTAssertEqual(pasteboard.changeCount, changeCount)
        XCTAssertEqual(pasteboard.string(forType: .string), content)
    }
}
