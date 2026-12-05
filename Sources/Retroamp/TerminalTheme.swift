import SwiftUI

struct TerminalTheme: Equatable, Sendable {
    let key: String
    let name: String
    let slug: String
    let group: String
    let badge: String
    let dark: Bool
    let background: String
    let foreground: String
    let cursor: String
    let selection: String
    /// ANSI slots 0–7 (normal) and 8–15 (bright), in their original order.
    let ansi: [String]

    static func displayName(for name: String) -> String {
        name.split(whereSeparator: \.isWhitespace)
            .filter { $0.caseInsensitiveCompare("Slalom") != .orderedSame }
            .joined(separator: " ")
    }

    var palette: ThemePalette {
        let canvas = RGB(hexString: background)
        let text = RGB(hexString: foreground)
        let accent = RGB(hexString: cursor)
        func status(_ index: Int) -> RGB {
            let normal = RGB(hexString: ansi[index])
            let bright = RGB(hexString: ansi[index + 8])
            return normal.contrast(with: canvas) >= bright.contrast(with: canvas) ? normal : bright
        }
        return ThemePalette(
            background: canvas, panelTop: text.blended(0.06, over: canvas),
            panelMid: text.blended(0.03, over: canvas), panelBottom: canvas,
            accent: accent, onAccent: accent.contrastingText,
            text: text, warning: status(3), well: text.blended(0.025, over: canvas),
            selectionTint: RGB(hexString: selection), successTint: status(2), errorTint: status(1)
        )
    }
}

struct RetroampTheme: RawRepresentable, Equatable, Hashable, Identifiable, CaseIterable, Sendable {
    let rawValue: String

    init?(rawValue: String) {
        guard BuiltInTheme(rawValue: rawValue) != nil ||
                TerminalTheme.all.contains(where: { "terminal:\($0.key)" == rawValue }) else { return nil }
        self.rawValue = rawValue
    }

    init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .classic
    }

    private init(_ builtIn: BuiltInTheme) { rawValue = builtIn.rawValue }
    private init(_ terminal: TerminalTheme) { rawValue = "terminal:\(terminal.key)" }

    static let classic = Self(.classic)
    static let dracula = Self(.dracula)
    static let catppuccinMocha = Self(.catppuccinMocha)
    static let nord = Self(.nord)
    static let gruvboxDark = Self(.gruvboxDark)
    static let tokyoNight = Self(.tokyoNight)
    static let oneDark = Self(.oneDark)
    static let storageKey = "RetroampTheme"
    static let groups = ["Retroamp originals", "Everyday", "Just for fun", "LATAM holidays", "US holidays"]
    static let allCases = BuiltInTheme.allCases.map(Self.init) + TerminalTheme.all.map(Self.init)

    var id: String { rawValue }
    var terminal: TerminalTheme? { TerminalTheme.all.first { rawValue == "terminal:\($0.key)" } }
    var displayName: String {
        terminal.map { TerminalTheme.displayName(for: $0.name) } ?? builtIn.displayName
    }
    var badge: String { terminal?.badge ?? "" }
    var menuTitle: String { badge.isEmpty ? displayName : "\(badge) \(displayName)" }
    var group: String { terminal?.group ?? "Retroamp originals" }
    var isDark: Bool { terminal?.dark ?? true }
    var palette: ThemePalette { terminal?.palette ?? builtIn.palette }
    private var builtIn: BuiltInTheme { BuiltInTheme(rawValue: rawValue) ?? .classic }
}

struct ThemePicker: View {
    @Binding var selection: String

    var body: some View {
        ForEach(RetroampTheme.groups, id: \.self) { group in
            Menu(group) {
                ForEach(RetroampTheme.allCases.filter { $0.group == group }) { theme in
                    Button {
                        selection = theme.rawValue
                    } label: {
                        if selection == theme.rawValue {
                            Label(theme.menuTitle, systemImage: "checkmark")
                        } else {
                            Text(theme.menuTitle)
                        }
                    }
                    .accessibilityValue(selection == theme.rawValue ? "Selected" : "")
                }
            }
        }
    }
}
