import SwiftUI

@main
struct WiFiLocatorApp: App {
    @StateObject private var appModel = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appModel)
                .frame(minWidth: 980, minHeight: 640)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Scan") {
                Button("Scan Wi‑Fi & Locate") {
                    Task { await appModel.scanAndLocate() }
                }
                .keyboardShortcut("r", modifiers: [.command])
                Button("Settings…") {
                    appModel.showSettings = true
                }
                .keyboardShortcut(",", modifiers: [.command])
            }
        }
    }
}
