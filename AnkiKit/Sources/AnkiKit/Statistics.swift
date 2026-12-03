// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import Foundation

public struct StatisticsScope: Hashable, Sendable {
    public var deckID: Int64?
    public var includesSubdecks: Bool

    public init(deckID: Int64? = nil, includesSubdecks: Bool = true) {
        self.deckID = deckID
        self.includesSubdecks = includesSubdecks
    }
}

public struct StatisticsAnswers: Sendable {
    public var count = 0
    public var passed = 0
    public var milliseconds = 0

    public var rate: Double? { count == 0 ? nil : Double(passed) / Double(count) }

    mutating func add(_ other: Self) {
        count += other.count
        passed += other.passed
        milliseconds += other.milliseconds
    }
}

public struct StatisticsRetention: Sendable {
    public var young = StatisticsAnswers()
    public var mature = StatisticsAnswers()

    public var overall: StatisticsAnswers {
        var result = young
        result.add(mature)
        return result
    }
}

public struct StatisticsDeck: Identifiable, Sendable {
    public let id: Int64
    public let name: String
    public var notes = 0
    public var cards = 0
    public var new = 0
    public var mature = 0
    public var overdue = 0
    public var upcoming = 0
    public var answers = StatisticsAnswers()
    public var retention = StatisticsAnswers()
    public var retrievability: Double?
}

public struct StatisticsReviewBucket: Sendable {
    public private(set) var reviews = Array(repeating: 0, count: 5)
    public private(set) var time = Array(repeating: 0, count: 5)
    public private(set) var introductions = 0

    public init() {}

    fileprivate mutating func add(reviews: [UInt32], time: [UInt32], introductions: Int) {
        for i in self.reviews.indices {
            self.reviews[i] += Int(reviews[i])
            self.time[i] += Int(time[i])
        }
        self.introductions += introductions
    }
}

public struct StatisticsSnapshot: Sendable {
    public let graphs: Anki_Stats_GraphsResponse
    public let nextDay: Date
    public let decks: [StatisticsDeck]
    public let deckCount: Int
    public let notes: Int
    public let uniqueToday: Int
    public let introductions: [Int: Int]
    public let hours: [Int: [StatisticsAnswers]]
    public let retention: [StatisticsRetention]
    public let desiredRetention: [Double]

    public static let retentionPeriods = ["Today", "Yesterday", "Last 7 days", "Last 30 days", "Last 365 days"]

    public func date(day: Int, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: day - 1, to: nextDay) ?? nextDay
    }

    public func historyBuckets(days: Int, component: Calendar.Component, calendar: Calendar) -> [Date: StatisticsReviewBucket] {
        let history = graphs.reviews
        let first = min(Int(history.count.keys.min() ?? 0), introductions.keys.min() ?? 0)
        guard !history.count.isEmpty || !introductions.isEmpty else { return [:] }
        let lower = days > 0 ? 1 - days : first
        var result: [Date: StatisticsReviewBucket] = [:]
        for day in lower...0 {
            let date = date(day: day, calendar: calendar)
            let period = calendar.dateInterval(of: component, for: date)?.start ?? date
            result[period, default: StatisticsReviewBucket()].add(
                reviews: history.count[Int32(day), default: .init()].components,
                time: history.time[Int32(day), default: .init()].components,
                introductions: introductions[day, default: 0])
        }
        return result
    }
}

private extension Anki_Stats_GraphsResponse.ReviewCountsAndTimes.Reviews {
    var components: [UInt32] { [learn, young, mature, relearn, filtered] }
}

extension AnkiCollection {
    /// History is loaded in Rust once per deck selection. Swift receives only
    /// graph buckets and SQL aggregates. Range changes can reuse this snapshot.
    public func statistics(scope: StatisticsScope) async throws -> StatisticsSnapshot {
        let cancellation = StatisticsCancellation()
        return try await withTaskCancellationHandler {
            try await run { backend in
                try cancellation.check()
                let names = try backend.getDeckNames(skipEmptyDefault: false, includeFiltered: true)
                let ids: [Int64]
                if let id = scope.deckID {
                    guard names.contains(where: { $0.id == id }) else {
                        throw BackendError(kind: .notFoundError, message: "The selected deck is no longer available.")
                    }
                    if scope.includesSubdecks {
                        ids = try backend.getDeckAndChildNames(did: id).map(\.id)
                    } else {
                        ids = [id]
                    }
                } else {
                    ids = names.map(\.id)
                }
                let search = scope.deckID == nil ? "" : "did:" + ids.map(String.init).joined(separator: ",")
                let timing = try backend.schedTimingToday()
                try cancellation.check()
                let graphs = try backend.graphs(search: search, days: 0)
                try cancellation.check()

                let database = StatisticsDatabase(backend: backend, cancellation: cancellation)
                let queries = StatisticsQueries(ids: scope.deckID == nil ? nil : ids,
                                                nextDay: timing.nextDayAt, today: timing.daysElapsed)
                let scopeCounts = try database.rows(queries.scopeCounts)
                let notes = scopeCounts.first?[0] ?? 0
                let homeDecks = try database.rows(queries.homeDecks).map { Int64($0[0]) }
                let unique = try database.rows(queries.uniqueToday).first?[0] ?? 0
                let introductions = Dictionary(uniqueKeysWithValues:
                    try database.rows(queries.introductions).map { ($0[0], $0[1]) })
                var hours = Dictionary(uniqueKeysWithValues: [30, 90, 365, 0].map {
                    ($0, Array(repeating: StatisticsAnswers(), count: 24))
                })
                let ranges = [30, 90, 365, 0]
                for row in try database.rows(queries.hourly) {
                    let answers = StatisticsAnswers(count: row[2], passed: row[3], milliseconds: row[4])
                    for range in ranges.dropFirst(row[0]) {
                        hours[range]?[row[1]].add(answers)
                    }
                }
                var retention = Array(repeating: StatisticsRetention(), count: 5)
                for row in try database.rows(queries.retention) {
                    let answers = StatisticsAnswers(count: row[2], passed: row[3])
                    if row[1] == 0 { retention[row[0]].young = answers }
                    else { retention[row[0]].mature = answers }
                }
                var decks = names.map { StatisticsDeck(id: $0.id, name: $0.name) }
                let indices = Dictionary(uniqueKeysWithValues: decks.indices.map { (decks[$0].id, $0) })
                for row in try database.rows(queries.deckCards) {
                    guard let i = indices[Int64(row[0])] else { continue }
                    decks[i].notes = row[1]
                    decks[i].cards = row[2]
                    decks[i].new = row[3]
                    decks[i].mature = row[4]
                    decks[i].overdue = row[5]
                    decks[i].upcoming = row[6]
                }
                for row in try database.rows(queries.deckAnswers) {
                    guard let i = indices[Int64(row[0])] else { continue }
                    decks[i].answers = StatisticsAnswers(count: row[1], passed: row[2], milliseconds: row[3])
                }
                for row in try database.rows(queries.deckRetention) {
                    guard let i = indices[Int64(row[0])] else { continue }
                    decks[i].retention = StatisticsAnswers(count: row[1], passed: row[2])
                }

                if graphs.fsrs {
                    let now = Int64(Date().timeIntervalSince1970)
                    for row in try database.rows(queries.deckRetrievability(now: now)) {
                        guard let i = indices[Int64(row[0])] else { continue }
                        decks[i].retrievability = Double(row[1]) / 1_000_000
                    }
                }

                var targets = Set<Double>()
                var presets: [Int64: Double] = [:]
                if graphs.fsrs {
                    for id in homeDecks {
                        try cancellation.check()
                        let deck = try backend.getDeck(did: id)
                        guard case let .normal(normal)? = deck.kind else { continue }
                        if normal.hasDesiredRetention {
                            targets.insert(Double(normal.desiredRetention))
                        } else {
                            if presets[normal.configID] == nil {
                                presets[normal.configID] = Double(try backend.getDeckConfig(dcid: normal.configID).config.desiredRetention)
                            }
                            if let target = presets[normal.configID] { targets.insert(target) }
                        }
                    }
                }
                try cancellation.check()
                return StatisticsSnapshot(graphs: graphs, nextDay: Date(timeIntervalSince1970: Double(timing.nextDayAt)),
                                          decks: decks, deckCount: ids.count, notes: notes, uniqueToday: unique,
                                          introductions: introductions, hours: hours, retention: retention,
                                          desiredRetention: targets.filter { $0.isFinite && $0 > 0 && $0 <= 1 }.sorted())
            }
        } onCancel: {
            cancellation.cancel()
        }
    }
}

private final class StatisticsCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() { lock.withLock { cancelled = true } }
    func check() throws { if isCancelled { throw CancellationError() } }
}

/// Uses the backend's existing connection because its collection lock is exclusive.
/// The SQL is private to the stats implementation and interpolates only numeric
/// IDs and scheduler cutoffs. The outer SELECT keeps Anki's DB proxy on its
/// read path, including for queries whose inner statement starts with WITH.
private struct StatisticsDatabase {
    let backend: AnkiBackend
    let cancellation: StatisticsCancellation

    private struct Request: Encodable {
        let kind = "query"
        let sql: String
        let args: [Int] = []
        let first_row_only = false
    }

    func rows(_ sql: String) throws -> [[Int]] {
        try cancellation.check()
        let input = try JSONEncoder().encode(Request(sql: "SELECT * FROM (\n\(sql)\n)"))
        let response = try backend.runDbCommand(json: input)
        try cancellation.check()
        return try JSONDecoder().decode([[Int]].self, from: response)
    }
}
