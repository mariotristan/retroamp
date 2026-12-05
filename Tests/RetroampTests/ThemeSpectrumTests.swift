import Foundation
import Testing
@testable import Retroamp

@Suite struct ThemeTests {
    @Test func storedValueFallsBackToClassic() {
        #expect(RetroampTheme(storedValue: "dracula") == .dracula)
        #expect(RetroampTheme(storedValue: "nonsense") == .classic)
        #expect(RetroampTheme(storedValue: nil) == .classic)
    }

    @Test(arguments: RetroampTheme.allCases)
    func paletteIsReadable(_ theme: RetroampTheme) {
        let p = theme.palette
        #expect(!theme.displayName.isEmpty)
        #expect(theme.id == theme.rawValue)
        #expect(p.text.contrast(with: p.panelTop) >= 4.5)
        #expect(p.accent.contrast(with: p.well) >= 4.5)
        #expect(p.onAccent.contrast(with: p.accent) >= 4.5)
        #expect(p.warning.contrast(with: p.well) >= 3)
        let palette = Palette(theme: p)
        #expect(palette.dimScale >= 1)
        _ = (palette.background, palette.accent, palette.onAccent, palette.text, palette.warning, palette.well, palette.panelFill, palette.dim(0.5))
    }

    @Test func classicNeedsNoDimScaling() {
        #expect(abs(Palette(theme: RetroampTheme.classic.palette).dimScale - 1) < 0.01)
    }

    @Test func colorMath() {
        #expect(RGB(0xFFFFFF).contrast(with: RGB(0x000000)) > 20.9)
        #expect(RGB(0x000000).contrast(with: RGB(0xFFFFFF)) > 20.9)
        #expect(RGB(0xFFFFFF).blended(0.5, over: RGB(0x000000)) == RGB(0x808080))
        #expect(RGB(0x123456).blended(1, over: RGB(0)) == RGB(0x123456))
        let palette = RetroampTheme.classic.palette
        let opacity = palette.textOpacity(forContrast: 3)
        #expect(opacity > 0 && opacity < 1)
        #expect(palette.text.blended(opacity, over: palette.panelTop).contrast(with: palette.panelTop) >= 2.95)
    }
}

@Suite struct SpectrumAnalyzerTests {
    @Test func sineLandsInMatchingBand() {
        let analyzer = SpectrumAnalyzer()
        let frame = analyzer.analyze(sine(frequency: 1_000, amplitude: 0.5), sampleRate: 48_000, bandCount: 16)
        let loudest = frame.bands.indices.max { frame.bands[$0] < frame.bands[$1] }!
        let lower = 40 * pow(16_000 / 40, Double(loudest) / 16)
        let upper = 40 * pow(16_000 / 40, Double(loudest + 1) / 16)
        #expect((lower...upper).contains(1_000))
        #expect(abs(frame.rmsDBFS - 20 * log10(0.5 / sqrt(2))) < 0.2)
        #expect(abs(frame.peak - 0.5) < 0.01)
        #expect(frame.bands[0] < 0.2)
    }

    @Test func silenceIsFloored() {
        let frame = SpectrumAnalyzer().analyze([Float](repeating: 0, count: SpectrumAnalyzer.fftSize), sampleRate: 44_100, bandCount: 8)
        #expect(frame.bands == [Float](repeating: 0, count: 8))
        #expect(frame.rmsDBFS < -170)
        #expect(frame.peak == 0)
    }

    @Test func lowSampleRateLimitsTopBand() {
        let frame = SpectrumAnalyzer().analyze(sine(frequency: 7_000, amplitude: 1, sampleRate: 16_000), sampleRate: 16_000, bandCount: 16)
        #expect(frame.bands.last! > 0.5)
    }
}
