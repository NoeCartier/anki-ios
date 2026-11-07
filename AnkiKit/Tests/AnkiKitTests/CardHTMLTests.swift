// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

@testable import AnkiKit
import XCTest

final class CardHTMLTests: XCTestCase {
    func testPlayTagsBecomeButtons() {
        let html = "Hello [anki:play:q:0] world [anki:play:q:1]"
        let out = CardHTML.expandPlayTags(html, avTags: [.file("a.mp3"), .file("b.mp3")], showButtons: true)
        XCTAssertTrue(out.contains(#"href="playsound:q:0""#))
        XCTAssertTrue(out.contains(#"href="playsound:q:1""#))
        XCTAssertFalse(out.contains("[anki:play"))
    }

    func testPlayTagsHiddenWhenButtonsOff() {
        let out = CardHTML.expandPlayTags("x[anki:play:a:0]y", avTags: [.file("a.mp3")], showButtons: false)
        XCTAssertEqual(out, "xy")
    }

    func testVideoTagsBecomeVideoElements() {
        let out = CardHTML.expandPlayTags("[anki:play:a:0]", avTags: [.file("clip \"1\".mp4")], showButtons: false)
        XCTAssertTrue(out.hasPrefix("<video"))
        XCTAssertTrue(out.contains("clip &quot;1&quot;.mp4"))
    }

    func testParsePlayLink() {
        XCTAssertEqual(CardHTML.parsePlayLink("playsound:a:3").map { "\($0.0.rawValue)\($0.1)" }, "a3")
        XCTAssertNil(CardHTML.parsePlayLink("playsound:x:3"))
        XCTAssertNil(CardHTML.parsePlayLink("https://example.com"))
    }

    func testTypeAnswerSpecModifiers() {
        XCTAssertEqual(
            CardHTML.typeAnswerSpec(in: "Q [[type:Back]]"),
            .init(fieldName: "Back", cloze: false, combining: true)
        )
        XCTAssertEqual(
            CardHTML.typeAnswerSpec(in: "[[type:nc:cloze:Text]]"),
            .init(fieldName: "Text", cloze: true, combining: false)
        )
        XCTAssertNil(CardHTML.typeAnswerSpec(in: "no tag here"))
    }

    func testTypeAnswerReplacement() {
        let q = CardHTML.insertTypeAnswerInput("Q<br>[[type:Back]]")
        XCTAssertTrue(q.contains(#"id="typeans""#))
        XCTAssertFalse(q.contains("[[type:"))

        // Replacement text must be literal even if it contains regex metachars.
        let a = CardHTML.insertTypeAnswerComparison("A [[type:Back]]", comparison: "$1 \\0")
        XCTAssertEqual(a, #"A <div id="typeans">$1 \0</div>"#)
    }

    func testPageWrapsContentAndClasses() {
        var opts = CardHTML.PageOptions()
        opts.nightMode = true
        opts.cardOrdinal = 1
        let page = CardHTML.page(content: "Front", css: ".card{color:red}", options: opts)
        XCTAssertTrue(page.contains(#"class="card card2 nightMode night_mode""#))
        XCTAssertTrue(page.contains(".card{color:red}"))
        XCTAssertTrue(page.contains(#"<div id="qa">Front</div>"#))
        XCTAssertFalse(page.contains("mathjax"))
        XCTAssertTrue(CardHTML.page(content: #"\(x^2\)"#, css: "", options: .init()).contains("tex-chtml"))
    }

    func testStepsRoundTrip() {
        XCTAssertEqual(StepsFormatter.parse("1m 10m 1d"), [1, 10, 1440])
        XCTAssertEqual(StepsFormatter.parse("30s, 2h"), [0.5, 120])
        XCTAssertNil(StepsFormatter.parse("abc"))
        XCTAssertEqual(StepsFormatter.format([1, 10, 1440, 0.5, 120]), "1m 10m 1d 30s 2h")
    }
}
