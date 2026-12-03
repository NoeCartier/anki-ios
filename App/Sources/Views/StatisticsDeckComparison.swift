// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import AnkiKit
import SwiftUI

struct StatisticsDeckComparison: View {
    let decks: [StatisticsDeck]
    let fsrs: Bool
    let openDeck: (Int64) -> Void
    @State private var sort: Sort = .reviews
    @State private var expanded = false

    private enum Sort: String, CaseIterable {
        case deck = "Deck name", notes = "Notes", cards = "Cards", new = "New cards"
        case mature = "Mature cards", reviews = "Review count", time = "Study time"
        case retention = "Observed retention", retrievability = "Mean retrievability"
        case overdue = "Overdue", upcoming = "Upcoming"
    }

    var body: some View {
        StatisticsSection("Deck Comparison") {
            if decks.isEmpty {
                Text("No decks available").foregroundStyle(.secondary)
            } else {
                DisclosureGroup("Compare \(decks.count.formatted()) decks", isExpanded: $expanded) {
                    Text("Each row covers one deck. Reviews, study time, and retention cover the last 30 days. Upcoming covers tomorrow through the next 30 days.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.top, 8)
                    Picker("Sort by", selection: $sort) {
                        ForEach(Sort.allCases.filter { fsrs || $0 != .retrievability }, id: \.self) {
                            Text($0.rawValue).tag($0)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(.primary)
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(sortedDecks) { deck in
                            Divider()
                            Button { openDeck(deck.id) } label: {
                                Label(deck.name, systemImage: "chevron.right").font(.headline)
                            }
                            .accessibilityHint("Open statistics for this deck")
                            StatisticsGrid {
                                StatisticsMetric("Notes", deck.notes)
                                StatisticsMetric("Cards", deck.cards)
                                StatisticsMetric("New", deck.new)
                                StatisticsMetric("Mature", deck.mature)
                                StatisticsMetric("Reviews", deck.answers.count)
                                StatisticsMetric("Study time", StatisticsFormat.duration(deck.answers.milliseconds))
                                StatisticsMetric("Retention", "\(StatisticsFormat.rate(deck.retention.rate)) (\(deck.retention.count.formatted()))")
                                if fsrs {
                                    StatisticsMetric("Mean retrievability", StatisticsFormat.rate(deck.retrievability))
                                }
                                StatisticsMetric("Overdue", deck.overdue)
                                StatisticsMetric("Upcoming", deck.upcoming)
                            }
                        }
                    }
                }
            }
        }
    }

    private var sortedDecks: [StatisticsDeck] {
        decks.sorted { lhs, rhs in
            let a = value(lhs)
            let b = value(rhs)
            if a == b { return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
            return a > b
        }
    }

    private func value(_ deck: StatisticsDeck) -> Double {
        switch sort {
        case .deck: return 0
        case .notes: return Double(deck.notes)
        case .cards: return Double(deck.cards)
        case .new: return Double(deck.new)
        case .mature: return Double(deck.mature)
        case .reviews: return Double(deck.answers.count)
        case .time: return Double(deck.answers.milliseconds)
        case .retention: return deck.retention.rate ?? -1
        case .retrievability: return deck.retrievability ?? -1
        case .overdue: return Double(deck.overdue)
        case .upcoming: return Double(deck.upcoming)
        }
    }
}

struct StatisticsInsights: View {
    let snapshot: StatisticsSnapshot

    var body: some View {
        StatisticsSection("Learning Insights") {
            let items = observations
            if items.isEmpty {
                Text("There isn’t enough study history for a comparison yet.").foregroundStyle(.secondary)
            } else {
                ForEach(items, id: \.self) { Text($0) }
            }
        }
    }

    private var observations: [String] {
        let history = snapshot.graphs.reviews.count
        let recent = (-14 ... -1).map { history[Int32($0), default: .init()].total }
        let previous = (-28 ... -15).map { history[Int32($0), default: .init()].total }
        let recentCount = recent.reduce(0, +)
        let previousCount = previous.reduce(0, +)
        let recentDays = recent.filter { $0 > 0 }.count
        let previousDays = previous.filter { $0 > 0 }.count
        var output: [String] = []
        if history.keys.min().map({ $0 <= -28 }) == true, previousCount >= 30, recentCount >= 30 {
            let percent = Double(recentCount - previousCount) / Double(previousCount)
            let change = percent >= 0.10 ? "increased" : (percent <= -0.10 ? "decreased" : "was similar")
            output.append("Review workload \(change) over the last 14 complete study days (\(recentCount.formatted()) vs. \(previousCount.formatted()) in the previous 14 days).")
            output.append("You studied on \(recentDays) of the last 14 complete days and \(previousDays) of the preceding 14 days.")
        }
        let lastMonth = snapshot.retention[3].overall
        if snapshot.desiredRetention.count == 1, let target = snapshot.desiredRetention.first,
           lastMonth.count >= 100, let observed = lastMonth.rate {
            let relative = observed >= target ? "at or above" : "below"
            output.append("Observed 30-day retention was \(StatisticsFormat.rate(observed)) across \(lastMonth.count.formatted()) qualifying answers, \(relative) the \(StatisticsFormat.rate(target)) FSRS target.")
        }
        let waiting = snapshot.decks.filter { $0.overdue > 0 }.sorted {
            if $0.overdue == $1.overdue { return $0.id < $1.id }
            return $0.overdue > $1.overdue
        }.prefix(3)
        if !waiting.isEmpty {
            let details = waiting.map { "\($0.name) (\($0.overdue.formatted()))" }.joined(separator: ", ")
            output.append("Decks with the most overdue cards include \(details).")
        }
        let lowest = snapshot.decks.filter { $0.retention.count >= 100 }.sorted {
            let a = $0.retention.rate ?? 1
            let b = $1.retention.rate ?? 1
            return a == b ? $0.id < $1.id : a < b
        }.prefix(3)
        if !lowest.isEmpty {
            let details = lowest.map {
                "\($0.name) (\(StatisticsFormat.rate($0.retention.rate)), \($0.retention.count.formatted()) answers)"
            }.joined(separator: ", ")
            output.append("Lowest observed 30-day retention among decks with at least 100 qualifying answers was in \(details).")
        }
        let best = (snapshot.hours[0] ?? []).enumerated().filter { $0.element.count >= 100 }.max {
            ($0.element.rate ?? 0) < ($1.element.rate ?? 0)
        }
        if let best {
            let hour = String(format: "%02d:00", best.offset)
            output.append("Your highest historical hourly success rate was at \(hour), at \(StatisticsFormat.rate(best.element.rate)) across \(best.element.count.formatted()) answers.")
        }
        return output
    }
}
