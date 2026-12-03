// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import Foundation
@testable import AnkiKit
import XCTest

final class StatisticsTests: XCTestCase {
    private var collection: AnkiCollection!
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        collection = try AnkiCollection(paths: CollectionPaths(folder: folder),
                                        backend: AnkiBackend(preferredLanguages: ["en"]))
        try collection.open()
    }

    override func tearDownWithError() throws {
        try collection.close()
        try FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func addNote(_ front: String, deck: Int64 = 1, reversed: Bool = false) async throws -> Int64 {
        try await collection.run { backend in
            let name = reversed ? "Basic (and reversed card)" : "Basic"
            let type = try XCTUnwrap(backend.getNotetypeNames().first { $0.name == name })
            var draft = try backend.noteDraft(notetypeID: type.id, deckID: deck)
            draft.fields = [front, "back"]
            return try backend.add(draft)
        }
    }

    func testEmptyAndNestedDecksWithSiblingCardsAndInactiveQueues() async throws {
        let empty = try await collection.statistics(scope: .init())
        XCTAssertEqual(empty.notes, 0)
        XCTAssertEqual(empty.uniqueToday, 0)
        XCTAssertEqual(empty.graphs.today.answerCount, 0)
        XCTAssertTrue(empty.graphs.reviews.count.isEmpty)
        XCTAssertEqual(empty.retention[3].overall.count, 0)

        let parent = try await collection.run { try $0.createDeck(named: "Languages") }
        let child = try await collection.run { try $0.createDeck(named: "Languages::French") }
        try await addNote("chat", deck: child, reversed: true)
        try await collection.run { backend in
            let cards = try backend.searchCards(search: "did:\(child)", order: .init())
            XCTAssertEqual(cards.count, 2)
            let first = try XCTUnwrap(cards.first)
            let last = try XCTUnwrap(cards.last)
            try backend.buryOrSuspendCards(cardIds: [first], noteIds: [], mode: .suspend)
            try backend.buryOrSuspendCards(cardIds: [last], noteIds: [], mode: .buryUser)
        }

        let exact = try await collection.statistics(scope: .init(deckID: parent, includesSubdecks: false))
        XCTAssertEqual(exact.notes, 0)
        let subtree = try await collection.statistics(scope: .init(deckID: parent))
        XCTAssertEqual(subtree.deckCount, 2)
        XCTAssertEqual(subtree.notes, 1)
        XCTAssertEqual(subtree.graphs.cardCounts.excludingInactive.suspended, 1)
        XCTAssertEqual(subtree.graphs.cardCounts.excludingInactive.buried, 1)
        XCTAssertEqual(subtree.graphs.cardCounts.includingInactive.newCards, 2)
        XCTAssertEqual(subtree.decks.first { $0.id == child }?.cards, 2)

        let desktopGraph = try await collection.run { try $0.graphs(search: "deck:Languages", days: 0) }
        XCTAssertEqual(subtree.graphs.cardCounts, desktopGraph.cardCounts)
        XCTAssertEqual(subtree.graphs.futureDue, desktopGraph.futureDue)
    }

    func testReviewRefreshAndFSRS() async throws {
        try await addNote("review me")
        try await collection.run { backend in
            var opts = try backend.simpleDeckOptions(deckID: 1)
            opts.fsrsEnabled = false
            try backend.saveSimpleDeckOptions(opts, deckID: 1)
        }
        let before = try await collection.statistics(scope: .init())
        XCTAssertFalse(before.graphs.fsrs)
        XCTAssertTrue(before.graphs.retrievability.retrievability.isEmpty)

        try await collection.run { backend in
            var opts = try backend.simpleDeckOptions(deckID: 1)
            opts.fsrsEnabled = true
            try backend.saveSimpleDeckOptions(opts, deckID: 1)
            let session = StudySession(backend: backend)
            let card = try XCTUnwrap(session.nextCard())
            try session.answer(card, rating: .easy)
        }
        let after = try await collection.statistics(scope: .init())
        XCTAssertTrue(after.graphs.fsrs)
        XCTAssertEqual(after.graphs.today.answerCount, 1)
        XCTAssertEqual(after.uniqueToday, 1)
        XCTAssertEqual(after.introductions[0], 1)
        XCTAssertEqual(after.graphs.retrievability.retrievability.values.reduce(0, +), 1)
        XCTAssertEqual(after.desiredRetention.count, 1)
        XCTAssertNotNil(after.decks.first { $0.id == 1 }?.retrievability)

        // Reading the stats SQL must preserve the backend's undo state.
        try await collection.run { backend in
            XCTAssertNotNil(try StudySession(backend: backend).undo())
        }
        let undone = try await collection.statistics(scope: .init())
        XCTAssertEqual(undone.graphs.today.answerCount, 0)
    }

    func testHistoryDateFilteringAndAggregation() {
        var graphs = Anki_Stats_GraphsResponse()
        var day = Anki_Stats_GraphsResponse.ReviewCountsAndTimes.Reviews()
        day.young = 2
        graphs.reviews.count = [-29: day, -30: day, 0: day]
        day.young = 1800
        graphs.reviews.time = [-29: day, -30: day, 0: day]
        let end = Date(timeIntervalSince1970: 1_744_012_800)
        let data = StatisticsSnapshot(graphs: graphs, nextDay: end, decks: [], deckCount: 0,
                                      notes: 0, uniqueToday: 0, introductions: [-30: 1, 0: 1],
                                      hours: [:], retention: [], desiredRetention: [])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let daily = data.historyBuckets(days: 30, component: .day, calendar: calendar)
        XCTAssertEqual(daily.count, 30)
        XCTAssertEqual(daily.values.reduce(0) { $0 + $1.reviews[1] }, 4)
        XCTAssertEqual(daily.values.reduce(0) { $0 + $1.time[1] }, 3600)
        XCTAssertEqual(daily.values.reduce(0) { $0 + $1.introductions }, 1)
        let weekly = data.historyBuckets(days: 30, component: .weekOfYear, calendar: calendar)
        XCTAssertLessThan(weekly.count, daily.count)
        XCTAssertEqual(weekly.values.reduce(0) { $0 + $1.reviews[1] }, 4)
        let monthly = data.historyBuckets(days: 0, component: .month, calendar: calendar)
        XCTAssertEqual(monthly.values.reduce(0) { $0 + $1.reviews[1] }, 6)
        XCTAssertEqual(monthly.values.reduce(0) { $0 + $1.introductions }, 2)
    }

    func testRefreshAfterImportAndCancelledQueuedRead() async throws {
        let collection = try XCTUnwrap(self.collection)
        try await addNote("original")
        let package = folder.appendingPathComponent("original.colpkg")
        try await collection.run { _ in try collection.exportCollectionPackage(to: package) }
        try await addNote("temporary")
        let changed = try await collection.statistics(scope: .init())
        XCTAssertEqual(changed.notes, 2)

        let entered = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let importTask = Task {
            try await collection.run { _ in
                entered.continuation.yield(())
                entered.continuation.finish()
                _ = release.wait(timeout: .now() + 10)
                try collection.importCollectionPackage(package)
            }
        }
        for await _ in entered.stream { break }
        let stale = Task { try await collection.statistics(scope: .init(deckID: 1)) }
        stale.cancel()
        let fresh = Task { try await collection.statistics(scope: .init()) }
        release.signal()
        try await importTask.value
        do {
            _ = try await stale.value
            XCTFail("Cancelled statistics request completed")
        } catch is CancellationError {
            // Expected while the collection is busy.
        }
        let refreshed = try await fresh.value
        XCTAssertEqual(refreshed.notes, 1)
    }
}
