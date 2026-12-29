import XCTest
@testable import HolsterKit

final class PromptTemplateTests: XCTestCase {
    func testReplacesSelection() {
        let result = PromptTemplate.render("Check this:\n{selection}", selection: "It seem wrong.")
        XCTAssertEqual(result, "Check this:\nIt seem wrong.")
    }

    func testReplacesClipboardWhenProvided() {
        let result = PromptTemplate.render("{selection} / {clipboard}", selection: "a", clipboard: "b")
        XCTAssertEqual(result, "a / b")
    }

    func testLeavesClipboardPlaceholderWhenAbsent() {
        let result = PromptTemplate.render("{selection} / {clipboard}", selection: "a")
        XCTAssertEqual(result, "a / {clipboard}")
    }

    func testMultipleOccurrences() {
        let result = PromptTemplate.render("{selection}{selection}", selection: "x")
        XCTAssertEqual(result, "xx")
    }

    func testLanguagePlaceholder() {
        let english = PromptTemplate.render("Detected: {language}", selection: "Please review the code.")
        XCTAssertEqual(english, "Detected: English")
        let japanese = PromptTemplate.render(
            "Detected: {language}", selection: "明日の会議は午後3時から始まります。")
        XCTAssertEqual(japanese, "Detected: Japanese")
    }

    func testLanguageConditional() {
        let template = "{if language == Japanese}to English{else}to Japanese{/if}"
        XCTAssertEqual(
            PromptTemplate.render(template, selection: "明日の会議は午後3時から始まります。"),
            "to English")
        XCTAssertEqual(
            PromptTemplate.render(template, selection: "Please review the code."),
            "to Japanese")
        XCTAssertEqual(
            PromptTemplate.render("{if language == ja}ja{/if}", selection: "こんにちは、元気ですか？"),
            "ja")
    }
}
