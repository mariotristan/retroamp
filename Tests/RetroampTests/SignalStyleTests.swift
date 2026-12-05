import SwiftUI
import Testing
@testable import Retroamp

@Suite struct SignalStyleTests {
    @Test func unknownSelectionFallsBackWithoutAffectingValidStyles() {
        #expect(SignalStyle(storedValue: nil) == .bars)
        #expect(SignalStyle(storedValue: "unknown") == .bars)
        #expect(SignalStyle(storedValue: "wave") == .wave)
        #expect(SignalStyle(storedValue: "dots") == .dots)
        #expect(SignalStyle(storedValue: "bars") == .bars)
        #expect(SignalStyle(storedValue: "combined") == .combined)
    }

    @Test func spectrumTraceUsesBandLevelsNotElapsedTime() {
        let rect = CGRect(x: 10, y: 20, width: 200, height: 100)
        let trace = SpectrumTrace(bands: [0, 0.5, 1], isLive: true).path(in: rect)
        var points: [CGPoint] = []
        trace.forEach { element in
            switch element {
            case .move(to: let point), .line(to: let point): points.append(point)
            default: break
            }
        }
        #expect(points == [CGPoint(x: 10, y: 120), CGPoint(x: 110, y: 70), CGPoint(x: 210, y: 20)])
    }

    @Test func silentTraceDoesNotShowResidualLevels() {
        let trace = SpectrumTrace(bands: [0.8, 1, 0.5], isLive: false)
            .path(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        var points: [CGPoint] = []
        trace.forEach { element in
            switch element {
            case .move(to: let point), .line(to: let point): points.append(point)
            default: break
            }
        }
        #expect(points.map(\.y) == [100, 100, 100])
        #expect(SpectrumTrace(bands: [], isLive: true).path(in: .zero).isEmpty)
    }

    @Test func combinedLayerPointsShareMeasuredLevelsAndSilenceBaseline() {
        let plot = CGRect(x: 5, y: 3, width: 90, height: 44)
        let bands: [Float] = [0.25, 0.75, 1]
        #expect(SpectrumTrace(bands: bands, isLive: true).points(in: plot) == [
            CGPoint(x: 5, y: 36), CGPoint(x: 50, y: 14), CGPoint(x: 95, y: 3)
        ])
        #expect(SpectrumTrace(bands: bands, isLive: false).points(in: plot).allSatisfy { $0.y == plot.maxY })
    }
}
