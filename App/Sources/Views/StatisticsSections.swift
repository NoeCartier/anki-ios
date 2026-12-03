// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import AnkiKit
import Charts
import SwiftUI

struct StatisticsSections: View {
    let snapshot: StatisticsSnapshot
    let range: StatisticsRange
    let allowsColumns: Bool
    let detailsOnly: Bool
    let openDeck: (Int64) -> Void
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @State private var inactive: Inactive = .separate

    private enum Inactive: String, CaseIterable {
        case separate = "Separate slices", group = "Group by study stage", hide = "Exclude inactive"
    }
    @State private var selectedCategory: Int? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var donutHeight = 92.0
    @State private var dueChart: DueChart = .daily
    @State private var dueRange: StatisticsRange?
    @State private var hourlyChart: HourlyChart = .reviews
    @State private var memoryChart: MemoryChart = .stability
    @State private var intervalChart: IntervalChart = .histogram
    @State private var addedMode: AddedMode = .created

    private enum AddedMode: String, CaseIterable {
        case created = "Cards added", introduced = "First studied"
    }

    private enum DueChart: String, CaseIterable {
        case daily = "Daily", cumulative = "Cumulative"
    }

    private enum HourlyChart: String, CaseIterable {
        case reviews = "Reviews", success = "Success", time = "Answer time"
    }

    private enum IntervalChart: String, CaseIterable {
        case histogram = "Histogram", cumulative = "Cumulative"
    }

    private enum MemoryChart: String, CaseIterable {
        case stability = "Stability", difficulty = "Difficulty", retrievability = "Retrievability", ease = "Ease"
    }

    private var graphs: Anki_Stats_GraphsResponse { snapshot.graphs }
    private var forecast: [Int32: UInt32] { graphs.futureDue.futureDue }
    private var distribution: [StatisticsPoint] {
        let categories = graphs.cardCounts.excludingInactive
        let counts = inactive == .group ? graphs.cardCounts.includingInactive : categories
        let labels = ["New", "Learning", "Relearning", "Young", "Mature", "Suspended", "Buried"]
        let values = [counts.newCards, counts.learn, counts.relearn, counts.young, counts.mature,
                      counts.suspended, counts.buried]
        return zip(labels, values).prefix(inactive == .hide ? 5 : 7).enumerated().map {
            StatisticsPoint(x: $0.offset, series: $0.element.0, value: Double($0.element.1))
        }
    }

    var body: some View {
        let columns = allowsColumns && !dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.adaptive(minimum: 340), spacing: 18, alignment: .top)]
            : [GridItem(.flexible(), alignment: .top)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            if detailsOnly {
                collectionDetails
                StatisticsDeckComparison(decks: snapshot.decks, fsrs: graphs.fsrs, openDeck: openDeck)
                StatisticsInsights(snapshot: snapshot)
            } else {
                today
                futureDue
                StatisticsCalendar(snapshot: snapshot)
                StatisticsHistory(snapshot: snapshot, range: range)
                cards
                intervals
                memory
                retention
                hourly
                buttons
                added
            }
        }
    }

    private var collectionDetails: some View {
        let days = graphs.reviews.count.keys.filter { $0 <= 0 }.map(Int.init).sorted()
        let visible = days.filter { range.rawValue == 0 || $0 > -range.rawValue }
        let reviews = visible.reduce(0) { $0 + graphs.reviews.count[Int32($1), default: .init()].total }
        let millis = visible.reduce(0) { $0 + graphs.reviews.time[Int32($1), default: .init()].total }
        let calendarDays = max(1, range.rawValue == 0 ? 1 - (days.first ?? 0) : range.rawValue)
        let streaks = Self.streaks(days)
        return StatisticsSection("Study Activity") {
            Text(range.title).font(.caption).foregroundStyle(.secondary)
            StatisticsGrid {
                StatisticsMetric("Notes", snapshot.notes)
                StatisticsMetric("Decks", snapshot.deckCount)
                StatisticsMetric("Mean daily study time", StatisticsFormat.duration(millis / calendarDays))
                StatisticsMetric("Mean daily reviews", (Double(reviews) / Double(calendarDays))
                    .formatted(.number.precision(.fractionLength(0...1))))
                StatisticsMetric("Active study days", visible.count)
                StatisticsMetric("Current streak (days)", streaks.current)
                StatisticsMetric("Longest streak (days)", streaks.longest)
            }
            Text("Daily averages include days without reviews. Streaks use all available history.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private static func streaks(_ days: [Int]) -> (current: Int, longest: Int) {
        var run = 0
        var longest = 0
        var previous: Int?
        for day in days {
            run = previous == day - 1 ? run + 1 : 1
            longest = max(longest, run)
            previous = day
        }
        return ((previous ?? -2) >= -1 ? run : 0, longest)
    }

    private var today: some View {
        let today = graphs.today
        let count = Int(today.answerCount)
        return StatisticsSection("Today") {
            StatisticsGrid {
                StatisticsMetric("Reviews", count)
                StatisticsMetric("Unique cards studied", snapshot.uniqueToday)
                StatisticsMetric("New cards introduced", snapshot.introductions[0, default: 0])
                StatisticsMetric("Study time", StatisticsFormat.duration(Int(today.answerMillis)))
                StatisticsMetric("Answer success", fraction(Int(today.correctCount), count))
            }
            if dynamicTypeSize.isAccessibilitySize {
                StatisticsGrid {
                    StatisticsMetric("Again", count - Int(today.correctCount))
                    StatisticsMetric("Mean answer", count > 0
                        ? StatisticsFormat.answerDuration(Int(today.answerMillis) / count) : "N/A")
                    StatisticsMetric("Learning", Int(today.learnCount))
                    StatisticsMetric("Review", Int(today.reviewCount))
                    StatisticsMetric("Relearning", Int(today.relearnCount))
                    StatisticsMetric("Filtered", Int(today.earlyReviewCount))
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                    GridRow {
                        Text("Again")
                        Text((count - Int(today.correctCount)).formatted()).monospacedDigit()
                        Text("Mean answer")
                        Text(count > 0 ? StatisticsFormat.answerDuration(Int(today.answerMillis) / count) : "N/A")
                            .monospacedDigit()
                    }
                    GridRow {
                        Text("Learning")
                        Text(today.learnCount.formatted()).monospacedDigit()
                        Text("Review")
                        Text(today.reviewCount.formatted()).monospacedDigit()
                    }
                    GridRow {
                        Text("Relearning")
                        Text(today.relearnCount.formatted()).monospacedDigit()
                        Text("Filtered")
                        Text(today.earlyReviewCount.formatted()).monospacedDigit()
                    }
                }
                .font(.caption)
            }
            Text("Rollover at \(snapshot.nextDay.formatted(.dateTime.hour().minute())).")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var overdue: Int {
        forecast.reduce(0) { $0 + ($1.key < 0 ? Int($1.value) : 0) }
    }

    private func upcoming(_ days: Int) -> Int {
        (1...days).reduce(0) { $0 + Int(forecast[Int32($1), default: 0]) }
    }

    private var futureDue: some View {
        var cumulative = 0
        let effectiveRange = dueRange ?? range
        let horizon = effectiveRange == .all ? 365 : effectiveRange.rawValue
        let laterDays = effectiveRange == .all ? forecast.keys.filter { Int($0) > horizon }.map(Int.init).sorted() : []
        let days = Array(1...horizon) + laterDays
        var daily: [StatisticsPoint] = []
        var running: [StatisticsPoint] = []
        for day in days {
            let count = Int(forecast[Int32(day), default: 0])
            cumulative += count
            daily.append(StatisticsPoint(x: day, series: "Scheduled reviews", value: Double(count)))
            running.append(StatisticsPoint(x: day, series: "Cumulative reviews", value: Double(cumulative)))
        }
        return StatisticsSection("Future Due") {
            Text("Forecast assumes no additional new cards and no failed reviews. Cumulative totals exclude today and the overdue backlog.")
                .font(.footnote).foregroundStyle(.secondary)
            Picker("Forecast range", selection: Binding(get: { effectiveRange }, set: { dueRange = $0 })) {
                ForEach(StatisticsRange.allCases, id: \.self) { option in
                    Text(option == .all ? "All scheduled" : "Next \(option.rawValue) days").tag(option)
                }
            }
            .pickerStyle(.menu)
            .tint(.primary)
            .font(.caption)
            chartPicker("Forecast chart", selection: $dueChart)
            if dueChart == .daily {
                StatisticsChart(title: "Daily scheduled reviews", points: daily, label: dayLabel, selectionLabel: fullDayLabel, height: 118)
            } else {
                StatisticsChart(title: "Cumulative forecast", points: running, line: true, stepped: true,
                                label: dayLabel, selectionLabel: fullDayLabel, height: 118)
            }
            StatisticsGrid {
                StatisticsMetric("Due today", Int(forecast[0, default: 0]))
                StatisticsMetric("Tomorrow", upcoming(1))
                StatisticsMetric("Next 7 days", upcoming(7))
                StatisticsMetric("Next 30 days", upcoming(30))
                StatisticsMetric("Next 90 days", upcoming(90))
                StatisticsMetric("Overdue backlog", overdue)
                StatisticsMetric("Estimated daily load", Int(graphs.futureDue.dailyLoad))
            }
        }
        .onChange(of: range) { _, _ in dueRange = nil }
    }

    private var cards: some View {
        let total = distribution.reduce(0.0) { $0 + $1.value }
        let nonzero = distribution.filter { $0.value > 0 }
        let selection = selectedCategory.flatMap { angle in
            var end = 0
            return nonzero.first { category in
                end += Int(category.value)
                return angle <= end
            }
        }
        return StatisticsSection("Card Counts") {
            Picker("Suspended and buried cards", selection: $inactive) {
                ForEach(Inactive.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            .tint(.primary)
            .onChange(of: inactive) { _, _ in selectedCategory = nil }
            if total > 0 {
                Chart(nonzero) { point in
                    SectorMark(angle: .value("Cards", Int(point.value)), innerRadius: .ratio(0.62),
                               angularInset: 1)
                        .foregroundStyle(categoryColor(point.x))
                        .opacity(selection == nil || selection?.x == point.x ? 1 : 0.4)
                        .accessibilityLabel(Text(point.series))
                        .accessibilityValue(Text(categoryValue(point, total: total)))
                }
                .chartAngleSelection(value: $selectedCategory)
                .frame(maxWidth: 200)
                .chartLegend(.hidden)
                .frame(height: donutHeight)
                if let selection {
                    StatisticsMetric(selection.series, categoryValue(selection, total: total))
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                GridRow {
                    Text("State").bold()
                    Text("Count").bold().gridColumnAlignment(.trailing)
                    Text("Share").bold().gridColumnAlignment(.trailing)
                }
                ForEach(distribution) { point in
                    GridRow {
                        HStack(spacing: 5) {
                            Circle().fill(categoryColor(point.x)).frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text(point.series)
                        }
                        Text(Int(point.value).formatted())
                        Text(fraction(Int(point.value), Int(total)))
                    }
                }
                GridRow {
                    Text("Total").bold()
                    Text(Int(total).formatted()).bold()
                    Text(fraction(Int(total), Int(total))).bold()
                }
            }
            .font(.caption)
            .monospacedDigit()
        }
    }

    private func categoryColor(_ index: Int) -> Color {
        [.blue, .orange, .pink, .teal, .green, .gray, .purple][index]
    }

    private func categoryValue(_ point: StatisticsPoint, total: Double) -> String {
        "\(Int(point.value).formatted()) · \(fraction(Int(point.value), Int(total)))"
    }

    private var intervals: some View {
        let histogram = graphs.intervals.intervals
        let summary = intervalSummary(histogram)
        var cumulative = 0
        let running = histogram.keys.sorted().map { key in
            cumulative += Int(histogram[key, default: 0])
            return StatisticsPoint(x: Int(key), series: "Cards at or below interval", value: Double(cumulative))
        }
        return StatisticsSection("Review Intervals") {
            chartPicker("Interval chart", selection: $intervalChart)
            if intervalChart == .histogram {
                histogramChart("Interval histogram", histogram, label: intervalLabel, selectionLabel: exactDays)
            } else {
                StatisticsChart(title: "Cumulative intervals", points: running, line: true,
                                label: intervalLabel, selectionLabel: exactDays)
            }
            StatisticsGrid {
                StatisticsMetric("Mean interval", summary.average.map(StatisticsFormat.interval) ?? "N/A")
                StatisticsMetric("Median interval", summary.median.map(StatisticsFormat.interval) ?? "N/A")
                StatisticsMetric("Under 21 days", histogram.filter { $0.key < 21 }.values.reduce(0) { $0 + Int($1) })
                StatisticsMetric("21 days or longer", histogram.filter { $0.key >= 21 }.values.reduce(0) { $0 + Int($1) })
            }
        }
    }

    private func intervalSummary(_ values: [UInt32: UInt32]) -> (average: Double?, median: Double?) {
        let count = values.values.reduce(0) { $0 + Int($1) }
        guard count > 0 else { return (nil, nil) }
        let weighted = values.reduce(0.0) { $0 + Double($1.key) * Double($1.value) }
        var start = 0
        var median = 0.0
        for key in values.keys.sorted() {
            let end = start + Int(values[key, default: 0])
            for rank in [(count - 1) / 2, count / 2] where start <= rank && rank < end {
                median += Double(key) / 2
            }
            start = end
        }
        return (weighted / Double(count), median)
    }

    private var memory: some View {
        let recall = graphs.retrievability
        let hasRecall = graphs.fsrs && !recall.retrievability.isEmpty
        let hasEase = !graphs.eases.eases.isEmpty
        let availableCharts: [MemoryChart] = (hasRecall ? [.stability, .difficulty, .retrievability] : [])
            + (hasEase ? [.ease] : [])
        let chart = availableCharts.contains(memoryChart) ? memoryChart : (availableCharts.first ?? .ease)
        return StatisticsSection(graphs.fsrs ? "FSRS Memory" : "Card Ease") {
            if graphs.fsrs {
                Text("Retrievability is a predicted probability. Retention uses observed answers.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if availableCharts.count > 1 {
                Picker("Memory chart", selection: Binding(get: { chart }, set: { memoryChart = $0 })) {
                    ForEach(availableCharts, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .tint(.primary)
            }
            switch chart {
            case .stability:
                histogramChart("Memory stability", graphs.stability.intervals,
                               label: intervalLabel, selectionLabel: exactDays)
            case .difficulty:
                histogramChart("Memory difficulty", graphs.difficulty.eases, label: percentBin)
            case .retrievability:
                histogramChart("Current retrievability", recall.retrievability, label: percentBin)
            case .ease:
                histogramChart("Ease factor distribution", graphs.eases.eases,
                               label: { StatisticsFormat.rate(Double($0) / 100) })
            }
            StatisticsGrid {
                if hasEase, chart == .ease {
                    StatisticsMetric("Median ease", StatisticsFormat.rate(Double(graphs.eases.average) / 100))
                }
                if hasRecall {
                    StatisticsMetric("Mean predicted recall", StatisticsFormat.rate(Double(recall.average) / 100))
                    StatisticsMetric("Estimated remembered cards", estimate(recall.sumByCard))
                    StatisticsMetric("Estimated remembered notes", estimate(recall.sumByNote))
                    StatisticsMetric("Cards with recall estimates", recall.retrievability.values.reduce(0) { $0 + Int($1) })
                }
                if graphs.fsrs {
                    StatisticsMetric("Desired retention", snapshot.desiredRetention.isEmpty ? "N/A" :
                        snapshot.desiredRetention.map { StatisticsFormat.rate($0) }.joined(separator: ", "))
                    StatisticsMetric("Observed retention (30 days)", StatisticsFormat.rate(snapshot.retention[3].overall.rate))
                }
            }
        }
    }

    private var retention: some View {
        let periods = ["Today", "Yesterday", "Last Week", "Last Month", "Last Year"]
        return StatisticsSection("Retention") {
            Text("First qualifying answer per card each study day.")
                .font(.caption).foregroundStyle(.secondary)
            if dynamicTypeSize.isAccessibilitySize {
                ForEach(periods.indices, id: \.self) { i in
                    let value = snapshot.retention[i]
                    Text(periods[i]).font(.subheadline.bold())
                    StatisticsGrid {
                        StatisticsMetric("Young", retentionRate(value.young))
                        StatisticsMetric("Mature", retentionRate(value.mature))
                        StatisticsMetric("Total", retentionRate(value.overall))
                        StatisticsMetric("Count", value.overall.count)
                    }
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 5) {
                    GridRow {
                        ForEach(["Period", "Young", "Mature", "Total", "Count"], id: \.self) { label in
                            Text(label).fontWeight(.semibold)
                        }
                    }
                    ForEach(periods.indices, id: \.self) { i in
                        let value = snapshot.retention[i]
                        GridRow {
                            Text(periods[i])
                            retentionCell("Young", value.young, period: periods[i])
                            retentionCell("Mature", value.mature, period: periods[i])
                            retentionCell("Total", value.overall, period: periods[i])
                            Text(value.overall.count.formatted())
                                .accessibilityLabel("\(periods[i]), \(value.overall.count) qualifying answers")
                        }
                    }
                }
                .font(.caption2)
                .monospacedDigit()
            }
        }
    }

    private var buttons: some View {
        let source = graphs.buttons
        let values = switch range {
        case .month: source.oneMonth
        case .quarter: source.threeMonths
        case .year: source.oneYear
        case .all: source.allTime
        }
        return StatisticsSection("Answer Buttons") {
            let groups = [("Learning", values.learning), ("Young", values.young), ("Mature", values.mature)]
            if dynamicTypeSize.isAccessibilitySize {
                ForEach(groups.indices, id: \.self) { i in
                    buttonGroup(groups[i].0, groups[i].1)
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 7, verticalSpacing: 5) {
                    GridRow {
                        Text("Answer").bold()
                        Text("Learning").bold()
                        Text("Young").bold()
                        Text("Mature").bold()
                    }
                    ForEach(0..<4) { index in
                        GridRow {
                            Text(["Again", "Hard", "Good", "Easy"][index])
                            ForEach(groups.indices, id: \.self) { i in
                                let counts = groups[i].1
                                let total = counts.reduce(0) { $0 + Int($1) }
                                let count = counts.indices.contains(index) ? Int(counts[index]) : 0
                                Text("\(count.formatted()) · \(fraction(count, total))")
                            }
                        }
                    }
                    GridRow {
                        Text("Success").bold()
                        ForEach(groups.indices, id: \.self) { i in
                            let counts = groups[i].1
                            let total = counts.reduce(0) { $0 + Int($1) }
                            Text(fraction(total - Int(counts.first ?? 0), total)).bold()
                        }
                    }
                }
                .font(.caption2)
                .monospacedDigit()
            }
        }
    }

    private func buttonGroup(_ title: String, _ counts: [UInt32]) -> some View {
        let total = counts.reduce(0) { $0 + Int($1) }
        let failed = Int(counts.first ?? 0)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            StatisticsGrid {
                ForEach(Array(counts.prefix(4).indices), id: \.self) { index in
                    let count = counts[index]
                    let label = ["Again", "Hard", "Good", "Easy"][index]
                    StatisticsMetric(label, "\(count.formatted()) · \(fraction(Int(count), total))")
                }
                StatisticsMetric("Success rate", fraction(total - failed, total))
            }
        }
    }

    private var hourly: some View {
        let values = snapshot.hours[range.rawValue] ?? []
        let reviewed = values.enumerated().filter { $0.element.count > 0 }
        let counts = values.enumerated().map {
            StatisticsPoint(x: $0.offset, series: "Reviews", value: Double($0.element.count))
        }
        let rates = reviewed.compactMap { hour, bucket in
            bucket.rate.map { StatisticsPoint(x: hour, series: "Success rate", value: $0) }
        }
        let times = reviewed.map { hour, bucket in
            StatisticsPoint(x: hour, series: "Mean answer time", value: Double(bucket.milliseconds) / Double(bucket.count))
        }
        return StatisticsSection("Hourly Breakdown") {
            Text("Hours use the device’s local time zone. Filtered reviews are excluded.")
                .font(.footnote).foregroundStyle(.secondary)
            chartPicker("Hourly chart", selection: $hourlyChart)
            switch hourlyChart {
            case .reviews:
                StatisticsChart(title: "Reviews by hour", points: counts, label: hourLabel, height: 92)
            case .success:
                StatisticsChart(title: "Success rate by hour", points: rates, label: hourLabel,
                                axisValue: { StatisticsFormat.rate($0) }, height: 92, value: { StatisticsFormat.rate($0) })
            case .time:
                StatisticsChart(title: "Mean answer time by hour", points: times, label: hourLabel,
                                axisValue: { StatisticsFormat.answerDuration(Int($0)) }, height: 92,
                                value: { StatisticsFormat.answerDuration(Int($0)) })
            }
        }
    }

    private func chartPicker<Option>(_ title: String, selection: Binding<Option>) -> some View
    where Option: CaseIterable & RawRepresentable & Hashable, Option.RawValue == String {
        let picker = Picker(title, selection: selection) {
            ForEach(Array(Option.allCases), id: \.self) { Text($0.rawValue).tag($0) }
        }
        return Group {
            if dynamicTypeSize > .large {
                picker.pickerStyle(.menu).tint(.primary)
            } else {
                picker.pickerStyle(.segmented)
            }
        }
    }

    private func retentionRate(_ value: StatisticsAnswers) -> String {
        value.rate.map { StatisticsFormat.rate($0) } ?? "N/A"
    }

    private func retentionCell(_ name: String, _ value: StatisticsAnswers, period: String) -> some View {
        Text(retentionRate(value))
            .accessibilityLabel("\(period), \(name), \(retentionRate(value)), \(value.count) qualifying answers")
    }

    private var added: some View {
        let isCreated = addedMode == .created
        let counts = isCreated ? graphs.added.added.map { (Int($0.key), Int($0.value)) }
            : snapshot.introductions.map { ($0.key, $0.value) }
        let visible = counts.filter { day, _ in day <= 0 && (range == .all || day > -range.rawValue) }
        let calendarDays = range.rawValue == 0 ? 1 - (visible.map { $0.0 }.min() ?? 0) : range.rawValue
        let grouped = Dictionary(grouping: visible) { day, _ in
            let date = snapshot.date(day: day, calendar: calendar)
            let component: Calendar.Component = range == .all ? .month : (range == .year ? .weekOfYear : .day)
            let start = calendar.dateInterval(of: component, for: date)?.start ?? date
            return calendar.dateComponents([.day], from: calendar.startOfDay(for: snapshot.date(day: 0, calendar: calendar)),
                                           to: start).day ?? day
        }
        let points = grouped.keys.sorted().map {
            StatisticsPoint(x: $0, series: addedMode.rawValue,
                            value: Double(grouped[$0, default: []].reduce(0) { $0 + $1.1 }))
        }
        let total = visible.reduce(0) { $0 + $1.1 }
        return StatisticsSection("Added") {
            chartPicker("Added chart", selection: $addedMode)
            Text(isCreated ? "When cards were added to the collection." : "When cards first received a qualifying learning answer.")
                .font(.caption).foregroundStyle(.secondary)
            StatisticsChart(title: addedMode.rawValue, points: points, label: dayLabel, selectionLabel: fullDayLabel, height: 96)
            StatisticsGrid {
                StatisticsMetric(isCreated ? "Cards added" : "First studied", total)
                StatisticsMetric("Daily average", (Double(total) / Double(max(1, calendarDays)))
                    .formatted(.number.precision(.fractionLength(0...1))))
            }
        }
    }

    private func histogramChart(_ title: String, _ values: [UInt32: UInt32],
                                label: @escaping (Int) -> String, selectionLabel: ((Int) -> String)? = nil) -> some View {
        StatisticsChart(title: title, points: values.keys.sorted().map {
            StatisticsPoint(x: Int($0), series: "Cards", value: Double(values[$0, default: 0]))
        }, label: label, selectionLabel: selectionLabel, height: 96)
    }

    private func estimate(_ value: Float) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))
    }

    private func dayLabel(_ day: Int) -> String {
        snapshot.date(day: day, calendar: calendar).formatted(.dateTime.month(.abbreviated).day())
    }

    private func fullDayLabel(_ day: Int) -> String {
        snapshot.date(day: day, calendar: calendar).formatted(date: .complete, time: .omitted)
    }

    private func exactDays(_ days: Int) -> String { "\(days.formatted()) days" }

    private func intervalLabel(_ day: Int) -> String { StatisticsFormat.interval(Double(day)) }

    private func percentBin(_ value: Int) -> String {
        "\(StatisticsFormat.rate(Double(value) / 100))–\(StatisticsFormat.rate(Double(value + 1) / 100))"
    }

    private func hourLabel(_ hour: Int) -> String {
        var local = calendar
        local.timeZone = timeZone
        // Noon as a reference avoids crossing the DST transition on the current day.
        let reference = Date(timeIntervalSince1970: 1_705_276_800)
        return local.date(bySettingHour: hour, minute: 0, second: 0, of: reference)?
            .formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated))) ?? hour.formatted()
    }

    private func fraction(_ numerator: Int, _ denominator: Int) -> String {
        StatisticsFormat.rate(denominator == 0 ? nil : Double(numerator) / Double(denominator))
    }
}

extension Anki_Stats_GraphsResponse.ReviewCountsAndTimes.Reviews {
    var total: Int { Int(learn) + Int(young) + Int(mature) + Int(relearn) + Int(filtered) }
}
