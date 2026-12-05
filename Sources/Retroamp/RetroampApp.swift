import SwiftUI

@main
struct RetroampApp: App {
    @AppStorage(RetroampTheme.storageKey) private var themeID = RetroampTheme.classic.rawValue

    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 600, minHeight: 580)
                .preferredColorScheme(.dark)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandMenu("Theme") {
                Picker("Theme", selection: $themeID) {
                    ForEach(RetroampTheme.allCases) { option in
                        Text(option.displayName).tag(option.rawValue)
                    }
                }
                .pickerStyle(.inline)
            }
        }
    }
}
