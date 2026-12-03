// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import AnkiKit
import Combine
import SwiftUI

enum StatisticsRange: Int, CaseIterable {
    case month = 30, quarter = 90, year = 365, all = 0

    var title: String {
        rawValue == 0 ? "All time" : "Last \(rawValue) days"
    }
}

struct StatisticsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.timeZone) private var timeZone
    @Binding var scope: StatisticsScope
    @Binding var range: StatisticsRange
    let allowsColumns: Bool
    @State private var showingDetails = false
    @State private var snapshot: StatisticsSnapshot? = nil
    @State private var deckOptions: [StatisticsDeck] = []
    @State private var failure: String? = nil
    @State private var loadedRequest: Request? = nil
    @State private var reload = 0
    @State private var paused = false

    private struct Request: Equatable {
        let scope: StatisticsScope
        let revision: Int
        let reload: Int
        let suspended: Bool
        let zone: TimeZone
    }

    var body: some View {
        let request = Request(scope: scope, revision: model.statisticsRevision, reload: reload,
                              suspended: model.isSyncing || scenePhase == .background || paused, zone: timeZone)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                Text(selectionSummary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Statistics for \(selectionSummary)")
                if model.isSyncing {
                    Label("Statistics will refresh after sync.", systemImage: "arrow.triangle.2.circlepath")
                } else if paused {
                    Button("Load statistics") { paused = false }
                } else if request == loadedRequest, let snapshot {
                    StatisticsSections(snapshot: snapshot, range: range, allowsColumns: allowsColumns,
                                       detailsOnly: false, openDeck: selectDeck)
                } else if request == loadedRequest, let failure {
                    ContentUnavailableView("Couldn’t load statistics", systemImage: "exclamationmark.triangle",
                                           description: Text(failure))
                    Button("Retry") { reload &+= 1 }
                    if scope.deckID != nil {
                        Button("Show entire collection") { scope.deckID = nil }
                    }
                } else {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Loading statistics…").font(.subheadline)
                        Spacer()
                        Button("Cancel") { paused = true }
                    }
                    .accessibilityElement(children: .contain)
                }
            }
            .padding(10)
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
        }
        .navigationDestination(isPresented: $showingDetails) {
            Group {
                if let snapshot {
                    ScrollView {
                        StatisticsSections(snapshot: snapshot, range: range, allowsColumns: allowsColumns,
                                           detailsOnly: true, openDeck: selectDeck)
                            .padding(.horizontal, 12)
                            .frame(maxWidth: 960)
                            .frame(maxWidth: .infinity)
                    }
                } else if let failure {
                    ContentUnavailableView("Couldn’t load statistics", systemImage: "exclamationmark.triangle",
                                           description: Text(failure))
                } else {
                    ProgressView("Refreshing statistics…")
                }
            }
            .navigationTitle("Collection Details")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }

        #if os(iOS)
        .background(Color(uiColor: .systemBackground))
        #endif
        .navigationTitle("Statistics")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                filtersMenu(canShowDetails: request == loadedRequest && snapshot != nil)
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable { reload &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .receive(on: RunLoop.main)) { _ in reload &+= 1 }
        .task(id: request) { await load(request) }
    }

    private func selectDeck(_ id: Int64) {
        showingDetails = false
        scope.deckID = id
        scope.includesSubdecks = false
    }

    private var selectionSummary: String {
        let deck = scope.deckID.map { id in
            deckOptions.first { $0.id == id }?.name ?? "Selected deck"
        } ?? "Entire collection"
        let selection = scope.deckID != nil && scope.includesSubdecks ? "\(deck) and subdecks" : deck
        return "\(selection) · \(range.title)"
    }

    private func filtersMenu(canShowDetails: Bool) -> some View {
        Menu {
            Picker("Deck", selection: $scope.deckID) {
                Text("Entire collection").tag(nil as Int64?)
                if let id = scope.deckID, !deckOptions.contains(where: { $0.id == id }) {
                    Text("Selected deck").tag(Optional(id))
                }
                ForEach(deckOptions) { deck in
                    Text(deck.name).tag(Optional(deck.id))
                }
            }
            if scope.deckID != nil {
                Toggle("Include subdecks", isOn: $scope.includesSubdecks)
            }
            Picker("History", selection: $range) {
                ForEach(StatisticsRange.allCases, id: \.self) { range in
                    Text(range.title).tag(range)
                }
            }
            Divider()
            Button { showingDetails = true } label: {
                Label("Collection Details", systemImage: "list.bullet")
            }
            .disabled(!canShowDetails)
        } label: {
            Label("Statistics Filters", systemImage: "line.3.horizontal.decrease")
        }
        .accessibilityValue(selectionSummary)
    }

    @MainActor
    private func load(_ request: Request) async {
        guard !Task.isCancelled else { return }
        if request == loadedRequest, let snapshot, snapshot.nextDay > Date(), !request.suspended {
            await refreshAtRollover(snapshot.nextDay)
            return
        }
        snapshot = nil
        failure = nil
        loadedRequest = nil
        guard !request.suspended else { return }
        guard let collection = model.collection else {
            loadedRequest = request
            failure = "The collection is unavailable."
            return
        }
        do {
            // Coalesce rapid filter changes before entering the collection queue.
            try await Task.sleep(for: .milliseconds(150))
            let result = try await collection.statistics(scope: request.scope)
            try Task.checkCancellation()
            guard request.scope == scope, request.revision == model.statisticsRevision,
                  request.reload == reload, !model.isSyncing else { return }
            deckOptions = result.decks
            snapshot = result
            loadedRequest = request
            await refreshAtRollover(result.nextDay)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, request.scope == scope,
                  request.revision == model.statisticsRevision, request.reload == reload,
                  !model.isSyncing else { return }
            loadedRequest = request
            failure = error.localizedDescription
        }
    }

    @MainActor
    private func refreshAtRollover(_ nextDay: Date) async {
        let delay = max(1, nextDay.timeIntervalSinceNow + 1)
        do {
            try await Task.sleep(for: .seconds(delay))
            try Task.checkCancellation()
            reload &+= 1
        } catch {
            // The page disappeared or the active request changed.
        }
    }
}

struct StatisticsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            content
            Divider().padding(.top, 3)
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StatisticsMetric: View {
    let title: String
    let value: String

    init(_ title: String, _ value: String) {
        self.title = title
        self.value = value
    }

    init(_ title: String, _ value: Int) {
        self.init(title, value.formatted())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct StatisticsGrid<Content: View>: View {
    @ScaledMetric(relativeTo: .body) private var width = 96.0
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width), alignment: .leading)],
                  alignment: .leading, spacing: 7) {
            content
        }
    }
}

enum StatisticsFormat {
    static func rate(_ value: Double?) -> String {
        value?.formatted(.percent.precision(.fractionLength(0...1))) ?? "N/A"
    }

    static func duration(_ milliseconds: Int, locale: Locale = .current) -> String {
        let style = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .narrow)
            .locale(locale)
        return Duration.milliseconds(milliseconds).formatted(style)
    }

    static func answerDuration(_ milliseconds: Int, locale: Locale = .current) -> String {
        guard milliseconds < 60_000 else { return duration(milliseconds, locale: locale) }
        let style = Duration.UnitsFormatStyle(allowedUnits: [.seconds], width: .narrow,
                                             fractionalPart: .show(length: 1, rounded: .toNearestOrAwayFromZero, increment: nil))
            .locale(locale)
        return Duration.milliseconds(milliseconds).formatted(style)
    }

    static func interval(_ days: Double) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
        if days >= 365 {
            return (days / 365).formatted(format) + " yr"
        }
        if days >= 30 { return (days / 30).formatted(format) + " mo" }
        return days.formatted(format) + " d"
    }
}
