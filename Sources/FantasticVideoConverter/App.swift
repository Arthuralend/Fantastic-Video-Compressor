import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ n: Notification) { Prefs.migrateFromOldName() }
    func applicationDidFinishLaunching(_ n: Notification) { NSApp.setActivationPolicy(.regular) }

    // Files/folders dropped on the Dock icon or opened via "Open With".
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in Processor.shared.add(urls) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct FantasticVideoConverterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup("Fantastic Video Converter") {
            ContentView()
                .frame(minWidth: 560, minHeight: 640)
        }
        .defaultSize(width: 640, height: 860)
        .windowResizability(.contentMinSize)
    }
}
