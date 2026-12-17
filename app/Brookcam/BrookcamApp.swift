import SwiftUI

@main
struct BrookcamApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Brookcam", id: "main") {
            MainView()
                .environment(model)
                .task {
                    await model.checkEncoder()
                    #if DEBUG
                    await model.probeLocalNetworkIfAsked()
                    #endif
                }
        }
        .defaultSize(width: 1100, height: 780)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
