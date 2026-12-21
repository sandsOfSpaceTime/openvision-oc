// OpenVision OC - MarkdownTextTests.swift
// The agent's Markdown (docs/fork/DECISIONS.md 94, 99 and 100): blocks from Apple's parser,
// tappable link schemes and the address of a link that isn't, inline code's background, no images,
// line breaks kept, History's preview, blocks ready the first time a message is drawn, and parsing
// throttled while a reply grows.

import Foundation
import XCTest
@testable import OpenVision

final class MarkdownTextTests: XCTestCase {
    private func text(_ block: MarkdownBlock) -> String {
        String(block.content.characters)
    }

    private func intents(_ block: MarkdownBlock) -> [InlinePresentationIntent] {
        block.content.runs.compactMap(\.inlinePresentationIntent)
    }

    func testHeadingsParagraphsAndInlineStyles() {
        let blocks = MarkdownBlocks.parse("# Kerala\n\nSome **bold**, *italic* and `code`.\n\n## Day one")
        XCTAssertEqual(blocks.map(\.kind), [.heading(level: 1), .paragraph, .heading(level: 2)])
        XCTAssertEqual(text(blocks[0]), "Kerala")
        XCTAssertEqual(text(blocks[1]), "Some bold, italic and code.")
        let styles = intents(blocks[1])
        XCTAssertTrue(styles.contains(.stronglyEmphasized))
        XCTAssertTrue(styles.contains(.emphasized))
        XCTAssertTrue(styles.contains(.code))
        XCTAssertFalse(blocks.map(text).joined().contains("**"))
        XCTAssertFalse(blocks.map(text).joined().contains("#"))
    }

    func testListsGetMarkersAndNestedListsAreIndented() {
        let blocks = MarkdownBlocks.parse("1. One\n   - Inner\n2. Two\n\n- Dot")
        XCTAssertEqual(blocks.map(text), ["One", "Inner", "Two", "Dot"])
        XCTAssertEqual(blocks.map(\.marker), ["1.", "•", "2.", "•"])
        XCTAssertEqual(blocks.map(\.depth), [1, 2, 1, 1])
    }

    func testAListItemsSecondParagraphHasNoMarker() {
        let blocks = MarkdownBlocks.parse("- First\n\n  More of the first\n- Second")
        XCTAssertEqual(blocks.map(\.marker), ["•", "", "•"])
    }

    func testCodeBlocksAndQuotes() {
        let blocks = MarkdownBlocks.parse("```\nlet x = 1\n```\n\n> Quoted")
        XCTAssertEqual(blocks.first?.kind, .code)
        XCTAssertEqual(blocks.first.map(text), "let x = 1")
        XCTAssertEqual(blocks.last?.isQuote, true)
        XCTAssertEqual(blocks.last.map(text), "Quoted")
    }

    func testOnlyHttpHttpsAndMailtoLinksCanBeTapped() {
        let blocks = MarkdownBlocks.parse(
            "[web](https://example.com) [plain](http://example.com) [mail](mailto:a@example.com) "
                + "[phone](tel:123) [script](javascript:alert(1)) [file](file:///etc/hosts)"
        )
        let links = blocks.flatMap { $0.content.runs.compactMap(\.link) }
        XCTAssertEqual(links.map(\.scheme), ["https", "http", "mailto"])
        let shown = blocks.map(text).joined()
        XCTAssertTrue(shown.contains("phone (tel:123)"))
        XCTAssertTrue(shown.contains("script (javascript:alert(1))"))
        XCTAssertTrue(shown.contains("file (file:///etc/hosts)"))
        XCTAssertFalse(shown.contains("web ("))
    }

    func testALinkThatCantBeTappedShowsItsAddressOnce() {
        let named = MarkdownBlocks.parse("Call the [phone link](tel:+10000000000) now")
        XCTAssertEqual(named.map(text), ["Call the phone link (tel:+10000000000) now"])
        XCTAssertTrue(named.allSatisfy { block in block.content.runs.allSatisfy { $0.link == nil } })
        // A link whose text is its address isn't spelled out twice.
        XCTAssertEqual(MarkdownBlocks.parse("<tel:+10000000000>").map(text), ["tel:+10000000000"])
    }

    func testInlineCodeHasABackground() throws {
        let block = try XCTUnwrap(MarkdownBlocks.parse("Run `swift test` now").first)
        let code = block.content.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }
        XCTAssertEqual(code.map { String(block.content[$0.range].characters) }, ["swift test"])
        let background = AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self
        XCTAssertTrue(code.allSatisfy { $0[background] == MarkdownBlocks.codeBackground })
        let plain = block.content.runs.filter { $0.inlinePresentationIntent?.contains(.code) != true }
        XCTAssertTrue(plain.allSatisfy { $0[background] == nil })
    }

    func testImagesNeverLoad() {
        let blocks = MarkdownBlocks.parse("Look ![a cat](https://example.com/cat.png) here")
        XCTAssertTrue(blocks.allSatisfy { block in block.content.runs.allSatisfy { $0.imageURL == nil } })
        XCTAssertTrue(blocks.map(text).joined().contains("a cat"))
    }

    func testSingleNewlinesStayLineBreaks() throws {
        let haiku = "Grey clouds gather low\nRain drums on the tin rooftop\nThe river wakes up"
        let blocks = MarkdownBlocks.parse(haiku)
        XCTAssertEqual(blocks.count, 1)
        let lines = try XCTUnwrap(blocks.first.map(text))
            .split { $0 == "\n" || $0 == "\u{2028}" }
        XCTAssertEqual(lines, ["Grey clouds gather low", "Rain drums on the tin rooftop", "The river wakes up"])
    }

    func testFencedCodeKeepsItsLinesUntouched() {
        XCTAssertEqual(MarkdownBlocks.lineBreaksKept("```\na\nb\n```"), "```\na\nb\n```")
        XCTAssertEqual(MarkdownBlocks.lineBreaksKept("a\nb\n\nc"), "a  \nb\n\nc")
    }

    func testPlainTextHasNoMarks() {
        XCTAssertEqual(MarkdownBlocks.plainText("## Day one\n\n- **Fort Kochi** walk"), "Day one Fort Kochi walk")
    }

    func testTextThatIsNotMarkdownShowsAsIs() {
        let blocks = MarkdownBlocks.parse("Just words.")
        XCTAssertEqual(blocks.map(text), ["Just words."])
        XCTAssertEqual(blocks.first?.kind, .paragraph)
        XCTAssertNil(blocks.first?.marker)
    }

    func testHistoryPreviewStripsOnlyTheAgentsMarkdown() {
        XCTAssertEqual(HistoryMessageText.preview(Message(role: .assistant, content: "**Hi** there")), "Hi there")
        XCTAssertEqual(HistoryMessageText.preview(Message(role: .user, content: "**Hi** there")), "**Hi** there")
    }

    @MainActor
    func testAMessageHasItsBlocksTheFirstTimeItIsDrawn() {
        // Build 4.1 drew each row empty and filled it in later, which moved the list under you.
        let text = "# Day one\n\nA walk in Fort Kochi"
        XCTAssertEqual(MarkdownText.blocks(for: text, isStreaming: false, latest: nil).count, 2)
        XCTAssertEqual(MarkdownText.blocks(for: text, isStreaming: true, latest: nil).count, 2)
        // While the reply grows, its latest parse shows until the next one.
        let earlier = MarkdownBlocks.parse("# Day")
        XCTAssertEqual(MarkdownText.blocks(for: text, isStreaming: true, latest: earlier), earlier)
    }

    func testAGrowingReplyIsParsedAtMostOncePerInterval() {
        var throttle = MarkdownThrottle()
        let start = ContinuousClock.now
        XCTAssertEqual(throttle.delay(at: start), .zero)
        throttle.parsed(at: start)
        XCTAssertEqual(throttle.delay(at: start + .milliseconds(100)), MarkdownThrottle.interval - .milliseconds(100))
        XCTAssertEqual(throttle.delay(at: start + MarkdownThrottle.interval), .zero)
        XCTAssertLessThanOrEqual(MarkdownThrottle.interval, .milliseconds(500))
    }
}
