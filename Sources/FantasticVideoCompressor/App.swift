import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) { NSApp.setActivationPolicy(.regular) }

    // Files/folders dropped on the Dock icon or opened via "Open With".
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in Processor.shared.add(urls) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct FantasticVideoCompressorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup("Fantastic Video Compressor") {
            ContentView()
                .frame(minWidth: 520, minHeight: 520)
        }
        .windowResizability(.contentMinSize)

        Window("Предпросмотр и цвет", id: "preview") {
            PreviewView()
                .frame(minWidth: 780, minHeight: 480)
        }
    }
}
