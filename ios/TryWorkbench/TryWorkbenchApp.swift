import SwiftUI

@main
struct TryWorkbenchApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            WorkspaceRoot()
                .environmentObject(model)
                .preferredColorScheme(.light)
                .tint(Studio.accent)
        }
    }
}

private struct WorkspaceRoot: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var settings = false

    var body: some View {
        Group {
            if let api = model.api {
                TabView(selection: $model.tab) {
                    NavigationStack {
                        FittingScreen(api: api, openSettings: { settings = true })
                    }
                    .tabItem { Label("试穿", systemImage: "tshirt") }
                    .tag(AppModel.Tab.fitting)

                    NavigationStack {
                        ProductsScreen(api: api)
                    }
                    .tabItem { Label("商品库", systemImage: "square.grid.2x2") }
                    .tag(AppModel.Tab.products)

                    NavigationStack {
                        HistoryScreen(api: api)
                    }
                    .tabItem { Label("历史", systemImage: "clock.arrow.circlepath") }
                    .tag(AppModel.Tab.history)
                }
                .id(model.sessionID)
                .task(id: scenePhase) {
                    if scenePhase == .active { await model.poll() }
                }
                .sheet(isPresented: $settings) {
                    ConnectScreen(isSettings: true)
                }
            } else {
                ConnectScreen(isSettings: false)
            }
        }
        .task { await model.restore() }
        .alert("试穿工作台", isPresented: Binding(
            get: { model.notice != nil },
            set: { if !$0 { model.notice = nil } }
        )) {
            Button("知道了", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
    }
}
