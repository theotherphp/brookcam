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
                    await model.checkYouTube()
                    #if DEBUG
                    Task { await model.selfTestYouTubeIfAsked() }
                    #endif
                    await model.monitorCamera()
                }
        }
        .defaultSize(width: 1100, height: 780)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
