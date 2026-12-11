// AWS access key rotation app (AccessKey-Rotate).
// A window over src/rotate_host_key.py: lists every key profile (--list --json), changes each profile's
// auto rotation and period (--configure) and the daily check time (--check-time), rotates one profile (--force)
// with live progress, keeps the daily launchd check registered while some profile rotates automatically,
// and shows the log. The secret key never reaches this app.
//
// Layout (src/app):
//   App/        entry point, app delegate, menu bar commands
//   Core/       configuration, data types, formatting (no UI state)
//   Services/   running programs: Shell (whole output), Streaming (line by line)
//   ViewModel/  AppModel: the state the views show and every action they start
//   Views/      SwiftUI views, one area per file
// Build: src/app/build.sh compiles every .swift file in these folders. The script is bundled in
// Contents/Resources, so the app works from any folder and on other Macs (DMG: src/app/package.sh).
import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Screen check: with AKR_SHOW_EVERYWHERE=1 the window joins every Space (also next to
    /// full-screen apps) and comes to the front, so it is drawn and can be captured wherever the operator is working.
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["AKR_SHOW_EVERYWHERE"] == "1" else { return }
        // AKR_WINDOW_SIZE=900x640 checks the smallest window (rotation-app 8.1)
        let size = ProcessInfo.processInfo.environment["AKR_WINDOW_SIZE"]?.split(separator: "x").compactMap { Double($0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            for w in NSApp.windows where w.frame.height > 300 {
                if let size, size.count == 2 { w.setContentSize(NSSize(width: size[0], height: size[1])) }
                w.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
                w.orderFrontRegardless()
                w.makeKey()  // active window: switches and buttons are drawn in their active colors
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}

/// Menu bar "프로파일" (rotation-app 14.3).
struct ProfileCommands: Commands {
    @ObservedObject var model: AppModel
    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandMenu("프로파일") {
            Button("새 프로파일...") { model.sheet = .add }
                .keyboardShortcut("n").disabled(!model.canChange)
            Divider()
            if let p = model.current, model.ready {
                ProfileMenuItems(model: model, p: p, shortcuts: true)
            }
            Divider()
            Button("새로 고침") { Task { await model.refresh() } }
                .keyboardShortcut("r").disabled(model.loading || model.busy)
        }
    }
}

@main
struct AccessKeyRotateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    var body: some Scene {
        Window("AWS 액세스 키 교체", id: "main") { ContentView(model: model) }
            .windowResizability(.contentMinSize)
            .defaultSize(width: 1080, height: 760)
            .commands { ProfileCommands(model: model) }
    }
}
