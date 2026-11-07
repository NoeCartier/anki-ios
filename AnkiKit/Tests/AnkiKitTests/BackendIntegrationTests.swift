// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// End-to-end tests against the real Rust backend: these exercise the
// generated Swift API, protobuf naming and the C bridge together.

@testable import AnkiKit
import XCTest

final class BackendIntegrationTests: XCTestCase {
    private var folder: URL!
    private var col: AnkiCollection!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        col = try AnkiCollection(paths: CollectionPaths(folder: folder), backend: AnkiBackend(preferredLanguages: ["en"]))
        try col.open()
    }

    override func tearDownWithError() throws {
        try col.close()
        try? FileManager.default.removeItem(at: folder)
    }

    private func addBasicNote(front: String, back: String, deck: Int64 = 1) throws -> Int64 {
        let b = col.backend
        let basic = try XCTUnwrap(b.getNotetypeNames().first { $0.name == "Basic" })
        var draft = try b.noteDraft(notetypeID: basic.id, deckID: deck)
        draft.fields = [front, back]
        return try b.add(draft)
    }

    func testStudyFlow() throws {
        let b = col.backend
        _ = try addBasicNote(front: "capital of France?", back: "Paris")
        XCTAssertEqual(try b.deckRows().first { $0.id == 1 }?.newCount, 1)

        let session = StudySession(backend: b)
        let card = try XCTUnwrap(session.nextCard())
        XCTAssertEqual(card.counts.new, 1)
        XCTAssertEqual(card.intervalLabels.count, 4)
        XCTAssertTrue(card.rendered.questionText.contains("capital of France?"))
        XCTAssertTrue(card.rendered.answerText.contains("Paris"))

        let page = CardPageBuilder().questionPage(card.rendered)
        XCTAssertTrue(page.contains("capital of France?"))

        try session.answer(card, rating: .good)
        XCTAssertEqual(try b.searchCards(search: "is:learn", order: .init()).count, 1)

        XCTAssertNotNil(try session.undo())
        XCTAssertEqual(try b.searchCards(search: "is:new", order: .init()).count, 1)
    }

    func testTypeAnswerAndAudio() throws {
        let b = col.backend
        let nts = try b.getNotetypeNames()
        let typing = try XCTUnwrap(nts.first { $0.name.contains("type in the answer") })
        var draft = try b.noteDraft(notetypeID: typing.id, deckID: 1)
        draft.fields = ["Dog [sound:dog.mp3]", "chien"]
        try b.add(draft)

        let card = try XCTUnwrap(StudySession(backend: b).nextCard())
        XCTAssertEqual(card.rendered.typeAnswer?.fieldName, "Back")
        XCTAssertEqual(card.rendered.expectedTypedAnswer, "chien")
        XCTAssertEqual(card.rendered.questionAvTags, [.file("dog.mp3")])

        let comparison = try b.compareAnswer(expected: "chien", provided: "chein", combining: true)
        let answer = CardPageBuilder().answerPage(card.rendered, comparison: comparison)
        XCTAssertTrue(answer.contains("typeBad") || answer.contains("typeMissed"))
    }

    func testDecksAndOptions() throws {
        let b = col.backend
        let id = try b.createDeck(named: "Languages::French")
        let rows = try b.deckRows()
        XCTAssertTrue(rows.contains { $0.name == "Languages" && $0.depth == 0 && $0.hasChildren })
        XCTAssertTrue(rows.contains { $0.id == id && $0.depth == 1 })

        var opts = try b.simpleDeckOptions(deckID: id)
        opts.newPerDay = 7
        opts.learnSteps = [2, 20]
        try b.saveSimpleDeckOptions(opts, deckID: id)
        let reloaded = try b.simpleDeckOptions(deckID: id)
        XCTAssertEqual(reloaded.newPerDay, 7)
        XCTAssertEqual(reloaded.learnSteps, [2, 20])
    }

    func testBrowserSearch() throws {
        _ = try addBasicNote(front: "alpha", back: "one")
        _ = try addBasicNote(front: "beta", back: "two")
        let rows = try col.backend.searchCardRows("alpha")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.columns.first, "alpha")
        XCTAssertThrowsError(try col.backend.searchCardRows("deck:(")) { error in
            XCTAssertTrue(error is BackendError)
        }
    }

    func testExportImportRoundTrip() throws {
        _ = try addBasicNote(front: "keep me", back: "ok")
        let out = folder.appendingPathComponent("export.colpkg")
        try col.exportCollectionPackage(to: out)
        XCTAssertTrue(col.isOpen)
        XCTAssertEqual(try col.backend.searchCards(search: "keep", order: .init()).count, 1)
        _ = try addBasicNote(front: "discard me", back: "x")
        try col.importCollectionPackage(out)
        XCTAssertEqual(try col.backend.searchCards(search: "keep", order: .init()).count, 1)
        XCTAssertEqual(try col.backend.searchCards(search: "discard", order: .init()).count, 0)
    }
}
