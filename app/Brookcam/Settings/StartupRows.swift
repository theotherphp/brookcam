import ServiceManagement
import SwiftUI

/// "Open Brookcam when the Mac starts", backed by SMAppService so it shows up
/// in System Settings › General › Login Items and stays in step with it.
struct LoginItemRow: View {
    @State private var status = SMAppService.mainApp.status
    @State private var error: String?

    var body: some View {
        Group {
            Toggle("Open Brookcam when the Mac starts", isOn: Binding(
                get: { status == .enabled || status == .requiresApproval },
                set: { setEnabled($0) }))
            if status == .requiresApproval {
                HStack {
                    Label("macOS needs you to allow this in Login Items.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            if let error {
                Text(error).foregroundStyle(.red)
            }
        }
        .onAppear { status = SMAppService.mainApp.status }
    }

    private func setEnabled(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            error = nil
        } catch {
            self.error = "Couldn't change Login Items: \(error.localizedDescription)"
        }
        status = SMAppService.mainApp.status
    }
}

/// Without automatic login nobody is logged in after a power cut, so no login
/// item runs and the stream stays down until someone logs in.
struct AutoLoginRow: View {
    @State private var autoLoginUser = AutoLogin.user

    var body: some View {
        Group {
            if autoLoginUser == NSUserName() {
                Label("Automatic login is on for \(NSUserName())", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Automatic login is off for this user. Without it, Brookcam won't start after a power cut until someone logs in.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Open Users & Groups…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension")!)
                    }
                }
            }
        }
        .onAppear { autoLoginUser = AutoLogin.user }
    }
}

enum AutoLogin {
    /// The account macOS logs in automatically at boot, if any. The file is
    /// world-readable; it has no entry when automatic login is off.
    static var user: String? {
        NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.loginwindow.plist")?["autoLoginUser"] as? String
    }
}
