// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import Charts
import SwiftUI

struct StatisticsPoint: Identifiable {
    let x: Int
    let series: String
    let value: Double
    var id: String { "\(x)-\(series)" }
}

struct StatisticsChart: View {
    let title: String
    let points: [StatisticsPoint]
    let line: Bool
    let stepped: Bool
    let label: (Int) -> String
    let selectionLabel: ((Int) -> String)?
    let axisValue: ((Double) -> String)?
    let value: (Double) -> String
    let height: CGFloat
    @ScaledMetric(relativeTo: .caption) private var heightScale: CGFloat = 1
    @State private var selected: Int? = nil

    init(title: String, points: [StatisticsPoint], line: Bool = false, stepped: Bool = false,
         label: @escaping (Int) -> String = { $0.formatted() },
         selectionLabel: ((Int) -> String)? = nil, axisValue: ((Double) -> String)? = nil, height: CGFloat = 104,
         value: @escaping (Double) -> String = { $0.formatted(.number.precision(.fractionLength(0...1))) }) {
        self.title = title
        self.points = points
        self.line = line
        self.stepped = stepped
        self.label = label
        self.selectionLabel = selectionLabel
        self.axisValue = axisValue
        self.value = value
        self.height = height
    }

    private var selection: [StatisticsPoint] {
        guard let selected,
              let nearest = points.min(by: { abs($0.x - selected) < abs($1.x - selected) })?.x else { return [] }
        return points.filter { $0.x == nearest }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if points.isEmpty {
                Text("No data available").foregroundStyle(.secondary)
            } else {
                Chart {
                    ForEach(points) { point in
                        if line {
                            LineMark(x: .value("Period", point.x), y: .value(title, point.value))
                                .interpolationMethod(stepped ? .stepEnd : .linear)
                                .foregroundStyle(by: .value("Series", point.series))
                                .accessibilityLabel(Text("\(detailLabel(point.x)), \(point.series)"))
                                .accessibilityValue(Text(value(point.value)))
                        } else {
                            BarMark(x: .value("Period", point.x), y: .value(title, point.value))
                                .foregroundStyle(by: .value("Series", point.series))
                                .accessibilityLabel(Text("\(detailLabel(point.x)), \(point.series)"))
                                .accessibilityValue(Text(value(point.value)))
                        }
                    }
                    if let first = selection.first {
                        RuleMark(x: .value("Selected period", first.x))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .chartXSelection(value: $selected)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { axis in
                        AxisGridLine()
                        if let x = axis.as(Int.self) {
                            AxisValueLabel { Text(label(x)).font(.caption2) }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { axis in
                        AxisGridLine()
                        if let axisValue, let number = axis.as(Double.self) {
                            AxisValueLabel { Text(axisValue(number)).font(.caption2) }
                        } else {
                            AxisValueLabel()
                        }
                    }
                }
                .chartLegend(Set(points.map(\.series)).count > 1 ? .visible : .hidden)
                .frame(maxWidth: 520, minHeight: height * heightScale, maxHeight: height * heightScale)
                .accessibilityLabel(Text(title))
                if let first = selection.first {
                    Text(detailLabel(first.x)).font(.caption.bold())
                    ForEach(selection) { item in
                        Text("\(item.series) · \(value(item.value))").font(.caption)
                    }
                }
            }
        }
    }

    private func detailLabel(_ x: Int) -> String { selectionLabel?(x) ?? label(x) }
}
