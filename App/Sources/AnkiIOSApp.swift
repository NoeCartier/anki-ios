// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import SwiftUI

@main
struct AnkiIOSApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                // "Open in…" / tapping an .apkg in Files or Safari.
                .onOpenURL { url in
                    Task { await model.importFile(url) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.appDidEnterBackground() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let error = model.loadError {
            ContentUnavailableView(
                "Collection could not be opened",
                systemImage: "exclamationmark.triangle",
                description: Text(error)
            )
        } else {
            DeckListView()
                .alert(item: $model.alert) { alert in
                    Alert(title: Text(alert.title), message: Text(alert.message))
                }
        }
    }
}
