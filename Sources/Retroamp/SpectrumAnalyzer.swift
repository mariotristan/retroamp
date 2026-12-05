import Accelerate
import Foundation

struct SpectrumFrame: Equatable {
    var bands: [Float]
    var rmsDBFS: Float
    var peak: Float
}

/// Hann-windowed FFT of real captured samples, reduced to log-spaced frequency bands.
final class SpectrumAnalyzer {
    static let fftSize = 2048
    static let minimumDecibels: Float = -72
    static let maximumDecibels: Float = -6

    private let log2n = vDSP_Length(log2(Double(fftSize)))
    private let setup: FFTSetup
    private let window: [Float]
    private let windowSum: Float
    private var windowed = [Float](repeating: 0, count: fftSize)
    private var real = [Float](repeating: 0, count: fftSize / 2)
    private var imaginary = [Float](repeating: 0, count: fftSize / 2)
    private var magnitudes = [Float](repeating: 0, count: fftSize / 2)

    init() {
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        var window = [Float](repeating: 0, count: Self.fftSize)
        vDSP_hann_window(&window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        self.window = window
        windowSum = vDSP.sum(window)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
    }

    func analyze(_ samples: [Float], sampleRate: Double, bandCount: Int) -> SpectrumFrame {
        precondition(samples.count == Self.fftSize)
        let rms = vDSP.rootMeanSquare(samples)
        let peak = vDSP.maximumMagnitude(samples)

        vDSP.multiply(samples, window, result: &windowed)
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.fftSize / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.fftSize / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                // Bin 0 packs DC and Nyquist; neither belongs in the visible bands.
                split.imagp[0] = 0
                split.realp[0] = 0
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(Self.fftSize / 2))
            }
        }

        let nyquist = sampleRate / 2
        let lowFrequency = 40.0
        let highFrequency = min(16_000.0, nyquist * 0.95)
        let binWidth = sampleRate / Double(Self.fftSize)
        var bands = [Float](repeating: 0, count: bandCount)

        for band in 0..<bandCount {
            let start = lowFrequency * pow(highFrequency / lowFrequency, Double(band) / Double(bandCount))
            let end = lowFrequency * pow(highFrequency / lowFrequency, Double(band + 1) / Double(bandCount))
            let startBin = max(1, Int(start / binWidth))
            let endBin = min(magnitudes.count - 1, max(startBin, Int(end / binWidth)))
            var bandPeak: Float = 0
            for bin in startBin...endBin {
                bandPeak = max(bandPeak, magnitudes[bin])
            }
            // zrip output is doubled; single-sided spectrum doubles again, so |X| / sum(window) is the sine amplitude.
            let amplitude = bandPeak / windowSum
            let decibels = 20 * log10(max(amplitude, 1e-9))
            let normalized = (decibels - Self.minimumDecibels) / (Self.maximumDecibels - Self.minimumDecibels)
            bands[band] = min(max(normalized, 0), 1)
        }

        return SpectrumFrame(
            bands: bands,
            rmsDBFS: 20 * log10(max(rms, 1e-9)),
            peak: peak
        )
    }
}
