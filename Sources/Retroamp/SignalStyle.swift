import SwiftUI

enum SignalStyle: String, CaseIterable, Identifiable {
    case bars, wave, dots, combined

    static let storageKey = "RetroampSignalStyle"
    var id: String { rawValue }
    var displayName: String { rawValue.capitalized }

    init(storedValue: String?) {
        self = storedValue.flatMap(Self.init(rawValue:)) ?? .bars
    }
}

struct SpectrumTrace: Shape {
    let bands: [Float]
    let isLive: Bool

    func points(in rect: CGRect) -> [CGPoint] {
        bands.enumerated().map { index, band in
            let level = isLive ? CGFloat(band) : 0
            return CGPoint(
                x: rect.minX + rect.width * CGFloat(index) / CGFloat(max(1, bands.count - 1)),
                y: rect.maxY - rect.height * level
            )
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (index, point) in points(in: rect).enumerated() {
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

/// All styles visualize the same measured spectrum; wave is not a time-domain waveform.
struct SignalVisualization: View {
    let style: SignalStyle
    let bands: [Float]
    let isLive: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { geometry in
            switch style {
            case .bars:
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(Array(bands.enumerated()), id: \.offset) { _, band in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(LinearGradient(
                                colors: [palette.accent, palette.accent.opacity(0.35)],
                                startPoint: .top, endPoint: .bottom
                            ))
                            .frame(maxWidth: .infinity)
                            .frame(height: max(1, geometry.size.height * (isLive ? CGFloat(band) : 0)))
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            case .wave:
                SpectrumTrace(bands: bands, isLive: isLive)
                    .stroke(palette.accent, lineWidth: 2)
                    .padding(.vertical, 1)
            case .dots:
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(Array(bands.enumerated()), id: \.offset) { _, band in
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 4, height: 4)
                            .offset(y: -(max(0, geometry.size.height - 4) * (isLive ? CGFloat(band) : 0)))
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            case .combined:
                Canvas { context, size in
                    let gap: CGFloat = 3
                    let count = bands.count
                    let barWidth = max(0, (size.width - gap * CGFloat(max(0, count - 1))) / CGFloat(max(1, count)))
                    let plot = CGRect(x: barWidth / 2, y: 3, width: max(0, size.width - barWidth),
                                      height: max(0, size.height - 6))
                    let trace = SpectrumTrace(bands: bands, isLive: isLive)
                    let points = trace.points(in: plot)
                    for point in points {
                        let bar = Path(CGRect(x: point.x - barWidth / 2, y: point.y, width: barWidth,
                                              height: max(1, plot.maxY - point.y)))
                        context.fill(bar, with: .color(palette.accent.opacity(0.3)))
                        context.stroke(bar, with: .color(palette.accent.opacity(0.7)), lineWidth: 0.5)
                    }
                    context.stroke(trace.path(in: plot), with: .color(palette.accent), lineWidth: 2)
                    for point in points {
                        let dot = Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
                        context.fill(dot, with: .color(palette.text))
                        context.stroke(dot, with: .color(palette.accent), lineWidth: 1.5)
                    }
                }
            }
        }
        .background(palette.well.opacity(0.3), in: RoundedRectangle(cornerRadius: 4))
        .accessibilityLabel("\(style.displayName) frequency spectrum")
        .accessibilityValue(isLive ? "Live Spotify audio" : "Silence")
        .help("Measured Spotify frequency bands. Wave connects spectrum levels; it is not a time-domain waveform.")
    }
}
