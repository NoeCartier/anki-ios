// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

import SwiftUI

@main
struct AnkiIOSApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        platformScene.onChange(of: scenePhase) { _, phase in
            if phase == .background { model.appDidEnterBackground() }
        }
    }

    private var platformScene: some Scene {
        #if os(macOS)
        Window("Anki", id: "main") {
            applicationContent.frame(minWidth: 640, minHeight: 420)
        }
        .defaultSize(width: 850, height: 600)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands { SidebarCommands() }
        #else
        WindowGroup { applicationContent }
        #endif
    }

    private var applicationContent: some View {
        RootView()
            .environmentObject(model)
            .onOpenURL { url in
                Task { await model.importFile(url) }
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
            AppNavigationView()
                .alert(item: $model.alert) { alert in
                    Alert(title: Text(alert.title), message: Text(alert.message))
                }
        }
    }
}
