import SwiftUI

@main
struct BrookcamApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Brookcam", id: "main") {
            MainView()
                .environment(model)
        }
        .defaultSize(width: 1100, height: 780)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var sigterm: DispatchSourceSignal?

    /// A plain `kill` (SIGTERM) would end Brookcam without the normal quit,
    /// leaving ffmpeg streaming on its own. Treat it as Quit instead.
    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        sigterm = source
        Task { await AppModel.shared.launch() }
    }

    /// Stop ffmpeg before quitting, or it would keep streaming unsupervised.
    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.shutDownStream()
    }
}
