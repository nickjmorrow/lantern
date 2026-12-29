import LightsKit
import SharedUI
import SwiftUI

@main
struct LightsApp: App {
    @State private var model = AppModel()

    init() {
        // No theme of this app's own in SharedUI yet: Midnight Sun, the package default, until a look is picked.
        SharedTheme.appDefault = .midnightSun
        #if os(macOS) && DEBUG
        if !TestCopy.active { LiveReload.start() }
        #elseif os(macOS)
        LiveReload.start()
        #endif
    }

    var body: some SwiftUI.Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .sharedTheme(.midnightSun)
        }
        #if os(macOS)
        .defaultSize(width: 460, height: 820)
        #endif
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Home", systemImage: "house", value: "home") {
                NavigationStack(path: $model.path) {
                    HomeView()
                        .navigationDestination(for: String.self) { RoomView(groupID: $0) }
                }
            }
            Tab("Automations", systemImage: "clock", value: "automations") {
                NavigationStack { AutomationsView() }
            }
        }
        .tint(ThemeColor.accent)
        .sheet(item: $model.sheet) { sheet in
            NavigationStack {
                switch sheet {
                case .settings: ServerView()
                case let .light(id): LightView(lightID: id)
                case let .newScene(groupID): SceneEditor(groupID: groupID, scene: nil)
                case let .editScene(scene): SceneEditor(groupID: scene.groupId, scene: scene)
                case let .automation(draft, id): AutomationEditor(draft: draft, id: id)
                }
            }
            .themedSheet(detents: [.large])
            #if os(macOS)
                .frame(minWidth: 420, minHeight: 560)
            #endif
        }
        .task(id: model.connectionID) { await model.follow() }
        .onChange(of: phase) { if phase == .active, model.link != .live { model.connectionID += 1 } }
        .onChange(of: model.home == nil) { model.openLaunchRoute() }
        #if os(macOS)
            .frame(minWidth: 420, minHeight: 600)
        #endif
        #if os(macOS) && DEBUG
        .background { if TestCopy.active { TestCopyWindow() } }
        #endif
    }
}

/// What is wrong, above the content: the server can't be reached, the bridge isn't answering, or a change was refused.
struct StatusNotices: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if case let .failed(why) = model.link {
            Notice("Can't reach the lights server", message: why, tone: .danger, actionTitle: "Server", action: { model.sheet = .settings })
        } else if let home = model.home, !home.bridgeOnline {
            Notice("The bridge isn't answering", message: "The lights are shown as they were last seen.", tone: .warning)
        }
        if let error = model.actionError {
            Notice("That didn't go through", message: error, tone: .danger, onDismiss: { model.actionError = nil })
        }
    }
}
