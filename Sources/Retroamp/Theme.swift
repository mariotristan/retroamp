import SwiftUI

/// sRGB color stored as 0xRRGGBB so palettes can be contrast-checked without SwiftUI.
struct RGB: Equatable, Sendable {
    let hex: UInt32

    init(_ hex: UInt32) { self.hex = hex }

    var components: (r: Double, g: Double, b: Double) {
        (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    var color: Color {
        let c = components
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b)
    }

    /// WCAG 2.x relative luminance.
    var luminance: Double {
        func linear(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let c = components
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    func contrast(with other: RGB) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

struct ThemePalette: Equatable, Sendable {
    /// Window background.
    let background: RGB
    /// Panel gradient, top-leading to bottom-trailing.
    let panelTop: RGB
    let panelMid: RGB
    let panelBottom: RGB
    /// Display/LED color for titles, meters, highlights and the primary button.
    let accent: RGB
    /// Text and icons drawn on top of `accent`.
    let onAccent: RGB
    /// Base foreground; secondary text uses it at reduced opacity.
    let text: RGB
    /// Errors and permission warnings.
    let warning: RGB
    /// Recessed display wells and bevel shadows.
    let well: RGB
    var selectionTint: RGB? = nil
    var successTint: RGB? = nil
    var errorTint: RGB? = nil

    var selection: RGB { selectionTint ?? accent }
    var onSelection: RGB { selectionTint == nil ? onAccent : selection.contrastingText }
    var success: RGB { successTint ?? accent }
    var error: RGB { errorTint ?? warning }
}

enum BuiltInTheme: String, CaseIterable, Identifiable, Sendable {
    case classic
    case dracula
    case catppuccinMocha
    case nord
    case gruvboxDark
    case tokyoNight
    case oneDark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classic: "Retroamp Classic"
        case .dracula: "Dracula"
        case .catppuccinMocha: "Catppuccin Mocha"
        case .nord: "Nord"
        case .gruvboxDark: "Gruvbox Dark"
        case .tokyoNight: "Tokyo Night"
        case .oneDark: "One Dark"
        }
    }

    var palette: ThemePalette {
        switch self {
        case .classic:
            ThemePalette(background: RGB(0x090B0D), panelTop: RGB(0x292B29), panelMid: RGB(0x131617),
                         panelBottom: RGB(0x0E1011), accent: RGB(0xB3F53D), onAccent: RGB(0x000000),
                         text: RGB(0xFFFFFF), warning: RGB(0xFF9F0A), well: RGB(0x000000))
        case .dracula:
            // Background #282A36, a darkened Current Line (#44475A) for accent contrast, Foreground #F8F8F2, Purple #BD93F9, Orange #FFB86C.
            ThemePalette(background: RGB(0x191A21), panelTop: RGB(0x343746), panelMid: RGB(0x282A36),
                         panelBottom: RGB(0x21222C), accent: RGB(0xBD93F9), onAccent: RGB(0x191A21),
                         text: RGB(0xF8F8F2), warning: RGB(0xFFB86C), well: RGB(0x0F1015))
        case .catppuccinMocha:
            // Crust, Surface0, Base, Mantle, Green, Text, Peach.
            ThemePalette(background: RGB(0x11111B), panelTop: RGB(0x313244), panelMid: RGB(0x1E1E2E),
                         panelBottom: RGB(0x181825), accent: RGB(0xA6E3A1), onAccent: RGB(0x11111B),
                         text: RGB(0xCDD6F4), warning: RGB(0xFAB387), well: RGB(0x0B0B12))
        case .nord:
            // Polar Night nord0–nord1, Frost nord8, Snow Storm nord6, Aurora nord13 (Nord's warning color).
            ThemePalette(background: RGB(0x242933), panelTop: RGB(0x3B4252), panelMid: RGB(0x2E3440),
                         panelBottom: RGB(0x2A2F3A), accent: RGB(0x88C0D0), onAccent: RGB(0x2E3440),
                         text: RGB(0xECEFF4), warning: RGB(0xEBCB8B), well: RGB(0x1B1F27))
        case .gruvboxDark:
            // bg0_h, bg1, bg0, bg0_h, bright yellow, fg1, bright orange.
            ThemePalette(background: RGB(0x1D2021), panelTop: RGB(0x3C3836), panelMid: RGB(0x282828),
                         panelBottom: RGB(0x1D2021), accent: RGB(0xFABD2F), onAccent: RGB(0x1D2021),
                         text: RGB(0xEBDBB2), warning: RGB(0xFE8019), well: RGB(0x111213))
        case .tokyoNight:
            // Night background, blue, foreground, orange.
            ThemePalette(background: RGB(0x16161E), panelTop: RGB(0x292E42), panelMid: RGB(0x1A1B26),
                         panelBottom: RGB(0x16161E), accent: RGB(0x7AA2F7), onAccent: RGB(0x16161E),
                         text: RGB(0xC0CAF5), warning: RGB(0xFF9E64), well: RGB(0x0D0D13))
        case .oneDark:
            // Atom One Dark: background, green, foreground, yellow (used for warnings).
            ThemePalette(background: RGB(0x1E2127), panelTop: RGB(0x333842), panelMid: RGB(0x282C34),
                         panelBottom: RGB(0x21252B), accent: RGB(0x98C379), onAccent: RGB(0x1E2127),
                         text: RGB(0xDCDFE4), warning: RGB(0xE5C07B), well: RGB(0x121418))
        }
    }
}

extension ThemePalette {
    /// Smallest opacity at which `text` reaches `target` contrast over the lightest panel shade.
    func textOpacity(forContrast target: Double) -> Double {
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if text.blended(mid, over: panelTop).contrast(with: panelTop) >= target { high = mid } else { low = mid }
        }
        return high
    }
}

extension RGB {
    init(hexString: String) {
        precondition(hexString.count == 7 && hexString.hasPrefix("#"), "Invalid catalog color")
        guard let value = UInt32(hexString.dropFirst(), radix: 16) else {
            preconditionFailure("Invalid catalog color")
        }
        self.init(value)
    }

    var contrastingText: RGB {
        let black = RGB(0), white = RGB(0xFFFFFF)
        return contrast(with: black) >= contrast(with: white) ? black : white
    }

    func blended(_ alpha: Double, over background: RGB) -> RGB {
        let f = components, b = background.components
        func channel(_ x: Double, _ y: Double) -> UInt32 { UInt32(((x * alpha + y * (1 - alpha)) * 255).rounded()) }
        return RGB(channel(f.r, b.r) << 16 | channel(f.g, b.g) << 8 | channel(f.b, b.b))
    }
}

struct Palette: Equatable {
    let theme: ThemePalette
    /// Multiplier that keeps dimmed secondary text as legible as in the Classic theme.
    let dimScale: Double

    init(theme: ThemePalette) {
        self.theme = theme
        let reference = RetroampTheme.classic.palette
        let referenceOpacity = 0.38
        let target = reference.text.blended(referenceOpacity, over: reference.panelTop).contrast(with: reference.panelTop)
        dimScale = max(1, theme.textOpacity(forContrast: target) / referenceOpacity)
    }

    /// Secondary foreground at Classic-equivalent legibility; `opacity` is the Classic value.
    func dim(_ opacity: Double) -> Color {
        text.opacity(min(1, opacity * dimScale))
    }

    var background: Color { theme.background.color }
    var accent: Color { theme.accent.color }
    var onAccent: Color { theme.onAccent.color }
    var text: Color { theme.text.color }
    var warning: Color { theme.warning.color }
    var well: Color { theme.well.color }
    var selection: Color { theme.selection.color }
    var onSelection: Color { theme.onSelection.color }
    var success: Color { theme.success.color }
    var error: Color { theme.error.color }

    var panelFill: LinearGradient {
        LinearGradient(colors: [theme.panelTop.color, theme.panelMid.color, theme.panelBottom.color],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette(theme: RetroampTheme.classic.palette)
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}
