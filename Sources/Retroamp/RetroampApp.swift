import SwiftUI

@main
struct RetroampApp: App {
    @AppStorage(RetroampTheme.storageKey) private var themeID = RetroampTheme.classic.rawValue

    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 600, minHeight: 580)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandMenu("Theme") {
                ThemePicker(selection: $themeID)
            }
        }
    }
}
