// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import AnkiKit
import SwiftUI

struct StatisticsHistory: View {
    let snapshot: StatisticsSnapshot
    let range: StatisticsRange
    @Environment(\.calendar) private var calendar
    @State private var aggregation: Aggregation = .daily
    @State private var rangeOverride: StatisticsRange?
    @State private var metric: Metric = .reviews

    private enum Metric: String, CaseIterable {
        case reviews = "Review count", time = "Study time"
        case cumulativeReviews = "Cumulative reviews", cumulativeTime = "Cumulative study time"
    }

    private enum Aggregation: String, CaseIterable {
        case daily = "Daily", weekly = "Weekly", monthly = "Monthly"
    }

    private var chartRange: StatisticsRange { rangeOverride ?? range }

    var body: some View {
        let series = ["Learning", "Young", "Mature", "Relearning", "Filtered"]
        let group = chartRange == .all && aggregation == .daily ? .monthly : aggregation
        let component: Calendar.Component = switch group {
        case .daily: .day
        case .weekly: .weekOfYear
        case .monthly: .month
        }
        let buckets = snapshot.historyBuckets(days: chartRange.rawValue, component: component, calendar: calendar)
        let dates = buckets.keys.sorted()
        let periods = Array(dates.indices)
        let dateLabel: (Int) -> String = { i in
            guard dates.indices.contains(i) else { return "" }
            let date = dates[i]
            return group == .monthly ? date.formatted(.dateTime.month(.abbreviated).year()) :
                date.formatted(.dateTime.month(.abbreviated).day().year())
        }
        let points = periods.flatMap { i -> [StatisticsPoint] in
            let bucket = buckets[dates[i], default: StatisticsReviewBucket()]
            if metric == .time || metric == .cumulativeTime {
                return series.indices.map {
                    StatisticsPoint(x: i, series: series[$0], value: Double(bucket.time[$0]) / 60_000)
                }
            }
            return series.indices.map {
                StatisticsPoint(x: i, series: series[$0], value: Double(bucket.reviews[$0]))
            }
        }
        let chartPoints = switch metric {
        case .cumulativeReviews: cumulative(points, series: "Reviews")
        case .cumulativeTime: cumulative(points, series: "Minutes")
        default: points
        }
        let isTime = metric == .time || metric == .cumulativeTime
        return StatisticsSection("Reviews") {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    metricPicker
                    aggregationPicker
                    rangePicker
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 0) {
                    metricPicker
                    HStack(spacing: 4) {
                        aggregationPicker
                        rangePicker
                    }
                }
            }
            .font(.caption)
            if isTime {
                Text("Study time in minutes").font(.caption2).foregroundStyle(.secondary)
            }
            StatisticsChart(title: isTime ? "\(metric.rawValue) (minutes)" : metric.rawValue,
                            points: chartPoints, line: metric == .cumulativeReviews || metric == .cumulativeTime,
                            label: { i in
                                guard dates.indices.contains(i) else { return "" }
                                return group == .monthly ? dates[i].formatted(.dateTime.month(.abbreviated).year(.twoDigits))
                                    : dates[i].formatted(.dateTime.month(.abbreviated).day())
                            }, selectionLabel: dateLabel, height: 128,
                            value: { isTime ? StatisticsFormat.duration(Int(($0 * 60_000).rounded())) : Int($0).formatted() })
                .id(metric)
            StatisticsGrid {
                StatisticsMetric("Reviews", buckets.values.reduce(0) { $0 + $1.reviews.reduce(0, +) })
                StatisticsMetric("Study time", StatisticsFormat.duration(
                    buckets.values.reduce(0) { $0 + $1.time.reduce(0, +) }))
            }
        }
        .onChange(of: range) { _, _ in rangeOverride = nil }
        .onChange(of: chartRange, initial: true) { _, range in
            switch range {
            case .month, .quarter: aggregation = .daily
            case .year: aggregation = .weekly
            case .all: aggregation = .monthly
            }
        }
    }

    private var metricPicker: some View {
        Picker("Chart", selection: $metric) {
            ForEach(Metric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.menu)
        .tint(.primary)
    }

    private var aggregationPicker: some View {
        Picker("Group by", selection: $aggregation) {
            ForEach(Aggregation.allCases.filter { chartRange != .all || $0 != .daily }, id: \.self) {
                Text($0.rawValue).tag($0)
            }
        }
        .pickerStyle(.menu)
        .tint(.primary)
    }

    private var rangePicker: some View {
        Picker("Reviews range", selection: Binding(get: { chartRange }, set: { rangeOverride = $0 })) {
            ForEach(StatisticsRange.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu)
        .tint(.primary)
    }

    private func cumulative(_ points: [StatisticsPoint], series: String) -> [StatisticsPoint] {
        var running = 0.0
        let groups = Dictionary(grouping: points, by: \.x)
        return groups.keys.sorted().map { key in
            running += groups[key, default: []].reduce(0.0) { $0 + $1.value }
            return StatisticsPoint(x: key, series: series, value: running)
        }
    }
}

struct StatisticsCalendar: View {
    let snapshot: StatisticsSnapshot
    @Environment(\.calendar) private var calendar
    @ScaledMetric(relativeTo: .caption2) private var weekdayWidth: CGFloat = 15
    @ScaledMetric(relativeTo: .caption2) private var monthWidth: CGFloat = 27
    @State private var availableWidth: CGFloat = 0
    @State private var selectedYear: Int? = nil
    @State private var selection: Date? = nil

    var body: some View {
        let counts = snapshot.graphs.reviews.count
        let times = snapshot.graphs.reviews.time
        let peak = counts.values.map(\.total).max() ?? 1
        let today = calendar.startOfDay(for: snapshot.date(day: 0, calendar: calendar))
        let currentYear = calendar.component(.year, from: today)
        let first = counts.keys.min().map {
            calendar.startOfDay(for: snapshot.date(day: Int($0), calendar: calendar))
        }
        let firstYear = min(currentYear, first.map { calendar.component(.year, from: $0) } ?? currentYear)
        let year = min(currentYear, max(firstYear, selectedYear ?? currentYear))
        let weeks = weeks(in: year)
        return StatisticsSection("Calendar") {
            let start = weeks.first?.first(where: { calendar.component(.year, from: $0) == year })
            let end = weeks.last?.last(where: { calendar.component(.year, from: $0) == year })
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    yearControls(year, firstYear: firstYear, currentYear: currentYear)
                    if let start, let end { dayPicker(today: today, start: start, end: end) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    yearControls(year, firstYear: firstYear, currentYear: currentYear)
                    if let start, let end { dayPicker(today: today, start: start, end: end) }
                }
            }
            let layout = StatisticsCalendarLayout(width: availableWidth, weekCount: weeks.count,
                                                  gutter: weekdayWidth)
            VStack(alignment: .leading, spacing: 0) {
                if layout.columns > 0 {
                    yearGrid(weeks, layout: layout, year: year, today: today, first: first,
                             counts: counts, peak: peak)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { calendarKey(peak: peak) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 4) { calendarKey(peak: peak) }
            }
            .font(.caption2).foregroundStyle(.secondary)
            if let selection {
                let day = Int32(offset(selection, from: today))
                Text(selection.formatted(date: .complete, time: .omitted)).font(.caption.weight(.semibold))
                if first.map({ selection >= $0 && selection <= today }) == true {
                    StatisticsGrid {
                        StatisticsMetric("Reviews", counts[day, default: .init()].total)
                        StatisticsMetric("Study time", StatisticsFormat.duration(times[day, default: .init()].total))
                    }
                } else {
                    Text("No history available for this date.").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func yearControls(_ year: Int, firstYear: Int, currentYear: Int) -> some View {
        HStack(spacing: 6) {
            yearButton("Previous year", symbol: "chevron.left", year: year - 1, disabled: year <= firstYear)
            Text(year.formatted(.number.grouping(.never))).font(.caption.monospacedDigit())
            yearButton("Next year", symbol: "chevron.right", year: year + 1, disabled: year >= currentYear)
        }
    }

    private func yearButton(_ title: String, symbol: String, year: Int, disabled: Bool) -> some View {
        Button {
            selectedYear = year
            selection = nil
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(minWidth: 28, minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(disabled)
        .accessibilityLabel(title)
    }

    private func dayPicker(today: Date, start: Date, end: Date) -> some View {
        DatePicker("Inspect day", selection: Binding(
            get: { selection ?? min(max(today, start), end) },
            set: { selection = calendar.startOfDay(for: $0) }
        ), in: start...end, displayedComponents: .date)
        .labelsHidden()
        .datePickerStyle(.compact)
        .accessibilityLabel("Inspect calendar day")
    }

    private typealias Reviews = Anki_Stats_GraphsResponse.ReviewCountsAndTimes.Reviews

    private func yearGrid(_ weeks: [[Date]], layout: StatisticsCalendarLayout, year: Int,
                          today: Date, first: Date?, counts: [Int32: Reviews], peak: Int) -> some View {
        let pitch = layout.cell + layout.gap
        let bandWidth = CGFloat(weeks.count) * pitch - layout.gap
        let markers = monthMarkers(weeks, year: year, pitch: pitch, bandWidth: bandWidth)
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        return VStack(alignment: .leading, spacing: 2) {
            ZStack(alignment: .leading) {
                Text(" ").font(.caption2)
                ForEach(markers, id: \.self) { index in
                    let date = index == 0 ? weeks[index].first(where: { calendar.component(.year, from: $0) == year })
                        : monthStart(in: weeks[index], year: year)
                    if let date {
                        Text(date.formatted(.dateTime.month(.abbreviated)))
                            .font(.caption2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(width: max(0, min(monthWidth, bandWidth - CGFloat(index) * pitch)), alignment: .leading)
                            .offset(x: CGFloat(index) * pitch)
                    }
                }
            }
            .frame(width: bandWidth, alignment: .leading)
            .padding(.leading, layout.gutter)
            .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: layout.gap) {
                    ForEach(0..<7) { index in
                        Group {
                            if layout.cell >= 8 || index % 2 == 0 {
                                Text(symbols[(calendar.firstWeekday - 1 + index) % symbols.count])
                                    .font(.system(size: min(10, layout.cell + 2)))
                            }
                        }
                        .frame(width: layout.gutter, height: layout.cell)
                    }
                }
                .accessibilityHidden(true)
                HStack(alignment: .top, spacing: layout.gap) {
                    ForEach(weeks.indices, id: \.self) { week in
                        VStack(spacing: layout.gap) {
                            ForEach(weeks[week], id: \.self) { date in
                                let day = offset(date, from: today)
                                let available = first.map { date >= $0 && date <= today } ?? false
                                let count = counts[Int32(day), default: .init()].total
                                if calendar.component(.year, from: date) == year {
                                    Button { selection = date } label: {
                                        RoundedRectangle(cornerRadius: layout.cell * 0.18)
                                            .fill(color(available: available, count: count, peak: peak))
                                            .overlay {
                                                if date == selection {
                                                    RoundedRectangle(cornerRadius: layout.cell * 0.18)
                                                        .strokeBorder(Color.primary, lineWidth: 1.5)
                                                }
                                            }
                                            .frame(width: layout.cell, height: layout.cell)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(Text(date.formatted(date: .complete, time: .omitted)))
                                    .accessibilityValue(Text(available ? "\(count) reviews" : "Data unavailable"))
                                    .accessibilityAddTraits(date == selection ? .isSelected : [])
                                } else {
                                    Color.clear.frame(width: layout.cell, height: layout.cell)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func monthMarkers(_ weeks: [[Date]], year: Int, pitch: CGFloat, bandWidth: CGFloat) -> [Int] {
        var markers = [0]
        var nextX = monthWidth
        for index in weeks.indices.dropFirst() {
            let x = CGFloat(index) * pitch
            if x >= nextX, x + monthWidth <= bandWidth, monthStart(in: weeks[index], year: year) != nil {
                markers.append(index)
                nextX = x + monthWidth
            }
        }
        return markers
    }

    @ViewBuilder private func calendarKey(peak: Int) -> some View {
        key("Unavailable", color: color(available: false, count: 0, peak: peak))
        key("No reviews", color: color(available: true, count: 0, peak: peak))
        key("More reviews", color: color(available: true, count: peak, peak: peak))
    }

    private func key(_ title: String, color: Color) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(title)
        }
    }

    private func offset(_ date: Date, from today: Date) -> Int {
        calendar.dateComponents([.day], from: today, to: date).day ?? 0
    }

    private func weeks(in year: Int) -> [[Date]] {
        guard let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let next = calendar.date(byAdding: .year, value: 1, to: first),
              let start = calendar.dateInterval(of: .weekOfYear, for: first)?.start else { return [] }
        var result: [[Date]] = []
        var week = start
        while week < next {
            result.append((0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: week) })
            guard let following = calendar.date(byAdding: .day, value: 7, to: week) else { break }
            week = following
        }
        return result
    }

    private func monthStart(in week: [Date], year: Int) -> Date? {
        week.first { calendar.component(.day, from: $0) == 1 && calendar.component(.year, from: $0) == year }
    }

    private func color(available: Bool, count: Int, peak: Int) -> Color {
        guard available else { return .secondary.opacity(0.1) }
        guard count > 0 else { return .secondary.opacity(0.30) }
        return .green.opacity(0.25 + 0.75 * log2(Double(count) + 1) / log2(Double(max(peak, 1)) + 1))
    }
}

/// Keep the entire year in one grid, with an upper bound for wide windows.
struct StatisticsCalendarLayout {
    let columns: Int
    let cell: CGFloat
    let gap: CGFloat
    let gutter: CGFloat

    init(width: CGFloat, weekCount: Int, gutter: CGFloat) {
        self.gutter = min(gutter, width / 4)
        let usable = max(0, width - self.gutter)
        guard usable > 0, weekCount > 0 else {
            columns = 0
            cell = 0
            gap = 0
            return
        }
        let spacingRatio: CGFloat = 0.18
        columns = weekCount
        cell = min(10, usable / (CGFloat(weekCount) + CGFloat(weekCount - 1) * spacingRatio))
        gap = cell * spacingRatio
    }
}
