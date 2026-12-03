// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import AnkiKit
import SwiftUI
#if os(macOS)
import UniformTypeIdentifiers
#endif
#if os(iOS)
import UIKit
#endif

private enum AppDestination: String, CaseIterable, Identifiable {
    case decks = "Decks", browse = "Browse", stats = "Stats", settings = "Settings"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .decks: "rectangle.stack"
        case .browse: "magnifyingglass"
        case .stats: "chart.bar.xaxis"
        case .settings: "gearshape"
        }
    }

    var label: some View { Label(rawValue, systemImage: symbol) }
}

enum DeckRoute: Hashable {
    case browse(String)
    case review(deckID: Int64, name: String)
}

struct AppNavigationView: View {
    @EnvironmentObject private var model: AppModel
    @State private var destination: AppDestination? = .decks
    @State private var sidebarVisibility: NavigationSplitViewVisibility = .all
    #if os(iOS)
    @State private var compactColumn: NavigationSplitViewColumn = .detail
    #endif
    @State private var deckPath: [DeckRoute] = []
    @State private var browserQuery = "deck:current"
    @State private var statisticsScope = StatisticsScope()
    @State private var statisticsRange: StatisticsRange = .year
    @State private var openingReview = false

    #if os(macOS)
    @State private var showingImport = false
    @State private var showingAddNote = false
    @State private var showingLogin = false
    #endif

    private var isReviewing: Bool {
        if case .review? = deckPath.last { return true }
        return false
    }

    private var usesSidebar: Bool {
        #if os(macOS)
        true
        #else
        UIDevice.current.userInterfaceIdiom == .pad
        #endif
    }

    var body: some View {
        Group {
            if usesSidebar {
                splitView
            } else {
                // The system resolves this tab bar for the installed OS and SDK.
                TabView(selection: tabSelection) {
                    ForEach(AppDestination.allCases) { page in
                        stack(for: page)
                            .tabItem { page.label }
                            .tag(page)
                    }
                }
            }
        }
        .task {
            await model.refresh()
            if model.settings.autoSyncOnOpen { await model.sync() }
        }
        .confirmationDialog(
            "Full sync required",
            isPresented: Binding(get: { model.fullSyncPrompt != nil }, set: { if !$0 { model.fullSyncPrompt = nil } }),
            titleVisibility: .visible,
            presenting: model.fullSyncPrompt
        ) { choice in
            if choice.canDownload {
                Button("Download and Replace This Device’s Collection", role: .destructive) {
                    Task { await model.fullSync(upload: false, choice: choice) }
                }
            }
            if choice.canUpload {
                Button("Upload and Replace the Server Collection", role: .destructive) {
                    Task { await model.fullSync(upload: true, choice: choice) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text((choice.message.isEmpty ? "" : choice.message + "\n\n")
                + "A full sync replaces the entire collection on one side, including decks, notes, cards, review history, and scheduling.")
        }
        .confirmationDialog(
            "Replace your collection?",
            isPresented: Binding(
                get: { model.pendingCollectionImport != nil },
                set: { if !$0 { model.pendingCollectionImport = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Replace Collection", role: .destructive) { Task { await model.confirmCollectionImport() } }
        } message: {
            Text("Importing a .colpkg replaces all decks, notes and review history on this device.")
        }
    }

    private var splitView: some View {
        #if os(macOS)
        NavigationSplitView(columnVisibility: $sidebarVisibility) {
            List(AppDestination.allCases, selection: desktopSelection) { page in
                page.label.tag(page)
            }
            .disabled(isReviewing)
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 150, ideal: 180, max: 280)
        } detail: {
            splitDetail
        }
        .modifier(DesktopToolbarAppearance())
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(desktopTitle)
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
            if !isReviewing {
                ToolbarItemGroup(placement: .primaryAction) {
                    desktopCollectionActions
                }
            }
        }
        .fileImporter(isPresented: $showingImport, allowedContentTypes: [.ankiPackage, .ankiCollectionPackage]) {
            if case let .success(url) = $0 { Task { await model.importFile(url) } }
        }
        .sheet(isPresented: $showingAddNote, onDismiss: { Task { await model.refresh() } }) {
            NoteEditorView(mode: .add)
                .frame(idealWidth: 475, idealHeight: 420)
        }
        .sheet(isPresented: $showingLogin) {
            SyncLoginView().frame(idealWidth: 380, idealHeight: 255)
        }
        #else
        NavigationSplitView(columnVisibility: $sidebarVisibility, preferredCompactColumn: $compactColumn) {
            mobileSidebar
        } detail: {
            splitDetail
        }
        .navigationSplitViewStyle(.balanced)
        #endif
    }

    #if os(macOS)
    // A sidebar collapse can report a nil list selection. Keep the active
    // destination and its navigation stack until the user picks another row.
    private var desktopSelection: Binding<AppDestination?> {
        Binding(get: { destination }, set: { value in
            if let value, !isReviewing { destination = value }
        })
    }

    private var desktopTitle: String {
        if destination == .decks, let route = deckPath.last {
            switch route {
            case let .review(_, name): return name
            case .browse: return "Browse"
            }
        }
        return destination?.rawValue ?? "Anki"
    }

    @ViewBuilder private var desktopCollectionActions: some View {
        Button { showingImport = true } label: { Label("Import", systemImage: "square.and.arrow.down") }
            .disabled(model.isSyncing)
        if model.isSyncing {
            Button { model.cancelSync() } label: { Label("Cancel Sync", systemImage: "xmark.circle") }
                .disabled(!model.canCancelSync)
        } else {
            Button {
                if model.credentials == nil { showingLogin = true } else { Task { await model.sync() } }
            } label: {
                Label("Sync", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(model.fullSyncPrompt != nil)
        }
        Button { showingAddNote = true } label: { Label("Add Note", systemImage: "plus") }
            .disabled(model.isSyncing)
    }
    #else
    private var mobileSidebar: some View {
        List(AppDestination.allCases, selection: $destination) { page in
            NavigationLink(value: page) { page.label }
        }
        .disabled(isReviewing)
        .listStyle(.sidebar)
    }
    #endif

    @ViewBuilder private var splitDetail: some View {
        if let page = isReviewing ? AppDestination.decks : destination {
            stack(for: page).id(page)
        } else {
            ContentUnavailableView("Choose a destination", systemImage: "sidebar.left")
        }
    }

    private var tabSelection: Binding<AppDestination> {
        Binding(get: { destination ?? .decks }, set: { destination = $0 })
    }

    @ViewBuilder private func stack(for page: AppDestination) -> some View {
        if page == .decks {
            NavigationStack(path: $deckPath) {
                DeckListView(browse: { deckPath.append(.browse($0)) }, startReview: startReview)
                    .navigationDestination(for: DeckRoute.self) { route in
                        switch route {
                        case let .browse(query):
                            DeckBrowserView(query: query)
                        case let .review(_, name):
                            if let collection = model.collection {
                                ReviewerView(collection: collection, deckName: name)
                                    #if os(iOS)
                                    .toolbar(.hidden, for: .tabBar)
                                    #endif
                            }
                        }
                    }
            }
        } else {
            NavigationStack {
                switch page {
                case .decks: EmptyView()
                case .browse: BrowserView(query: $browserQuery)
                case .stats: StatisticsView(scope: $statisticsScope, range: $statisticsRange, allowsColumns: usesSidebar)
                case .settings: SettingsView()
                }
            }
        }
    }

    private func startReview(_ row: DeckRow) {
        guard !openingReview, deckPath.isEmpty, !model.isSyncing, model.collection != nil else { return }
        openingReview = true
        Task {
            defer { openingReview = false }
            await model.selectDeck(row.id)
            guard !model.isSyncing, destination == .decks, deckPath.isEmpty else { return }
            #if os(iOS)
            compactColumn = .detail
            #endif
            deckPath.append(.review(deckID: row.id, name: row.name))
        }
    }
}


#if os(macOS)
private struct DesktopToolbarAppearance: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .toolbar(removing: .title)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            content
        }
    }
}
#endif
