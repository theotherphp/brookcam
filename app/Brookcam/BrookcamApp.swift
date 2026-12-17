import SwiftUI

@main
struct BrookcamApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Brookcam", id: "main") {
            MainView()
                .environment(model)
                .background(CloseGuard())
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
    /// Set when the quit wasn't a person's choice (SIGTERM), so nobody is
    /// there to answer a question.
    private var quitWithoutAsking = false

    /// A plain `kill` (SIGTERM) would end Brookcam without the normal quit,
    /// leaving ffmpeg streaming on its own. Treat it as Quit instead.
    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            self?.quitWithoutAsking = true
            NSApp.terminate(nil)
        }
        source.resume()
        sigterm = source
        Task { await AppModel.shared.launch() }
    }

    /// Closing the only window quits Brookcam (and with it the stream).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Quitting stops the live stream, so ask first: from the menu, ⌘Q, the
    /// Dock or the window's close button. Never ask when macOS is logging out,
    /// restarting or shutting down, or for a SIGTERM: on the unattended Mac
    /// mini an unanswered question would hold up a restart for updates.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AppModel.shared.isRunning, !quitWithoutAsking, !systemIsQuitting else {
            return .terminateNow
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Stop the live stream?"
        alert.addButton(withTitle: "Continue Streaming")
        let quit = alert.addButton(withTitle: "Stop Streaming and Quit")
        quit.hasDestructiveAction = true

        let reply = { (response: NSApplication.ModalResponse) in
            NSApp.reply(toApplicationShouldTerminate: response == .alertSecondButtonReturn)
        }
        if let window = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }) {
            alert.beginSheetModal(for: window, completionHandler: reply)
        } else {
            reply(alert.runModal())
        }
        return .terminateLater
    }

    /// The quit Apple Event carries a reason only when macOS sends it for a
    /// log out, restart or shut down.
    private var systemIsQuitting: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == kCoreEventClass, event.eventID == kAEQuitApplication
        else { return false }
        return event.attributeDescriptor(forKeyword: kAEQuitReason) != nil
    }

    /// Stop ffmpeg before quitting, or it would keep streaming unsupervised.
    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.shutDownStream()
    }
}

/// Routes the main window's close button (and ⌘W) through Quit, so closing
/// the window asks the same question as quitting instead of silently ending
/// the stream. It sits in front of SwiftUI's own window delegate and passes
/// everything else through to it.
private struct CloseGuard: NSViewRepresentable {
    func makeNSView(context: Context) -> GuardView { GuardView() }
    func updateNSView(_ nsView: GuardView, context: Context) {}

    final class GuardView: NSView {
        private let proxy = DelegateProxy()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, !(window.delegate is DelegateProxy) else { return }
            proxy.original = window.delegate
            window.delegate = proxy
        }
    }

    final class DelegateProxy: NSObject, NSWindowDelegate {
        nonisolated(unsafe) weak var original: NSWindowDelegate?

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard AppModel.shared.isRunning else {
                return original?.windowShouldClose?(sender) ?? true
            }
            // Quit asks first; if they choose to keep streaming, the window stays.
            DispatchQueue.main.async { NSApp.terminate(nil) }
            return false
        }

        nonisolated override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (original?.responds(to: selector) ?? false)
        }

        nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
            original
        }
    }
}
