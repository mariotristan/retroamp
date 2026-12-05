import Combine
import CoreAudio
import Foundation
import OSLog

@MainActor
final class AudioVisualizerModel: ObservableObject {
    enum Status: Equatable {
        case unsupportedOS
        case waitingForSpotify
        case starting
        case live
        case silent
        case noAudioWhilePlaying
        case failed(String)
    }

    static let bandCount = 16

    @Published private(set) var status: Status = .starting
    @Published private(set) var bands = [Float](repeating: 0, count: bandCount)
    @Published private(set) var levelDBFS: Float = -.infinity

    private var spotifyIsPlaying = false
    private var spotifyVolume = 0.0
    private var tap: AudioTapHandle?
    private var tapProcessIDs: [AudioObjectID] = []
    private var tapOutputUID: String?
    private var silentSince: Date?
    private var lastFramesWritten: UInt64 = 0
    private var lastFramesChange: Date
    private var lastRetry = Date.distantPast
    private let analyzer = SpectrumAnalyzer()
    private var samples = [Float](repeating: 0, count: SpectrumAnalyzer.fftSize)
    private let logger = Logger(subsystem: "com.retroamp.app", category: "AudioVisualizer")
    private let backend: AudioCaptureBackend
    private let now: () -> Date

    init(backend: AudioCaptureBackend = CoreAudioCaptureBackend(), now: @escaping () -> Date = Date.init) {
        self.backend = backend
        self.now = now
        lastFramesChange = now()
    }

    func updateSpotifyPlayback(isPlaying: Bool, volume: Double) {
        if isPlaying && !spotifyIsPlaying {
            lastFramesChange = now()
        }
        spotifyIsPlaying = isPlaying
        spotifyVolume = volume
    }

    func run() async {
        guard backend.isSupported else {
            status = .unsupportedOS
            return
        }

        var tick = 0
        while !Task.isCancelled {
            await step(tick)
            tick += 1
            try? await Task.sleep(for: .milliseconds(33))
        }
        stopTap()
    }

    /// One ~30 Hz frame: reconnect about every two seconds, analyze every frame.
    func step(_ tick: Int) async {
        if tick % 60 == 0 {
            await reconcileTap()
        }
        analyzeLatestAudio()
    }

    private func reconcileTap() async {
        let processIDs = backend.spotifyProcessObjectIDs()
        guard !processIDs.isEmpty else {
            if tap != nil { stopTap() }
            setStatus(.waitingForSpotify)
            clearLevels()
            return
        }

        let outputUID = try? backend.defaultOutputDeviceUID()
        let needsRebuild = tap == nil || processIDs != tapProcessIDs || outputUID != tapOutputUID
        guard needsRebuild else { return }

        if case .failed = status, now().timeIntervalSince(lastRetry) < 5 { return }
        guard let outputUID else {
            setStatus(.failed("No audio output device is available."))
            return
        }

        stopTap()
        setStatus(.starting)
        lastRetry = now()
        let newTap: AudioTapHandle
        do {
            newTap = try backend.makeTap(processObjectIDs: processIDs, outputDeviceUID: outputUID)
        } catch {
            setStatus(.failed(error.localizedDescription))
            return
        }
        let error: Error? = await Task.detached(priority: .userInitiated) {
            do {
                try newTap.start()
                return nil
            } catch {
                return error
            }
        }.value

        if let error {
            setStatus(.failed(error.localizedDescription))
            return
        }

        tap = newTap
        tapProcessIDs = processIDs
        tapOutputUID = outputUID
        lastFramesWritten = 0
        lastFramesChange = now()
        silentSince = nil
        logger.notice("Spotify-only audio tap started at \(newTap.sampleRate, privacy: .public) Hz.")
    }

    private func analyzeLatestAudio() {
        guard let tap else { return }

        let framesWritten = tap.ring.framesWritten
        let now = now()
        if framesWritten != lastFramesWritten {
            lastFramesWritten = framesWritten
            lastFramesChange = now
        } else if now.timeIntervalSince(lastFramesChange) > 3 {
            // Spotify stops its audio stream while paused; that's silence, not a capture failure.
            guard spotifyIsPlaying else {
                clearLevels()
                setStatus(.silent)
                return
            }
            stopTap()
            clearLevels()
            setStatus(.failed("The audio tap stopped delivering buffers; reconnecting."))
            return
        }

        guard framesWritten >= UInt64(SpectrumAnalyzer.fftSize) else { return }

        tap.ring.latest(SpectrumAnalyzer.fftSize, into: &samples)
        let frame = analyzer.analyze(samples, sampleRate: tap.sampleRate, bandCount: Self.bandCount)

        // Display smoothing only: real values rise immediately and fall gradually.
        bands = zip(bands, frame.bands).map { previous, current in max(current, previous * 0.8) }
        levelDBFS = frame.rmsDBFS

        if frame.peak < 0.00001 {
            if silentSince == nil { silentSince = now }
            if let silentSince, now.timeIntervalSince(silentSince) > 1.5 {
                setStatus(spotifyIsPlaying && spotifyVolume > 0 ? .noAudioWhilePlaying : .silent)
            }
        } else {
            silentSince = nil
            setStatus(.live)
        }
    }

    private func stopTap() {
        tap?.stop()
        tap = nil
        tapProcessIDs = []
        tapOutputUID = nil
    }

    private func clearLevels() {
        bands = [Float](repeating: 0, count: Self.bandCount)
        levelDBFS = -.infinity
    }

    private func setStatus(_ newStatus: Status) {
        guard status != newStatus else { return }
        status = newStatus
        switch newStatus {
        case .failed(let message):
            logger.error("Audio visualizer failed: \(message, privacy: .public)")
        case .noAudioWhilePlaying:
            logger.notice("Spotify reports playback but the tap is delivering digital silence.")
        default:
            logger.notice("Audio visualizer status: \(String(describing: newStatus), privacy: .public)")
        }
    }
}
