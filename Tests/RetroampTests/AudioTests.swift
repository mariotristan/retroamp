import CoreAudio
import Foundation
import Testing
@testable import Retroamp

@Suite struct AudioSampleRingTests {
    @Test func interleavedStereoIsMixedToMono() {
        let ring = AudioSampleRing(capacity: 8)
        var samples: [Float] = [1, 0, 0.5, 0.5, -1, 1]
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            ring.append(&list, interleaved: true)
        }
        var out: [Float] = []
        ring.latest(3, into: &out)
        #expect(out == [0.5, 0.5, 0])
        #expect(ring.framesWritten == 3)
    }

    @Test func nonInterleavedBuffersAreAveraged() {
        let ring = AudioSampleRing(capacity: 8)
        var left: [Float] = [1, 1]
        var right: [Float] = [0, 0.5, 9]
        let list = AudioBufferList.allocate(maximumBuffers: 3)
        defer { free(list.unsafeMutablePointer) }
        left.withUnsafeMutableBytes { l in
            right.withUnsafeMutableBytes { r in
                list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(l.count), mData: l.baseAddress)
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(r.count), mData: r.baseAddress)
                list[2] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: nil)
                ring.append(list.unsafePointer, interleaved: false)
            }
        }
        var out: [Float] = []
        ring.latest(2, into: &out)
        #expect(out == [0.5, 0.75])
    }

    @Test func emptyListIsIgnoredAndRingWraps() {
        let ring = AudioSampleRing(capacity: 4)
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: nil))
        ring.append(&list, interleaved: true)
        #expect(ring.framesWritten == 0)

        let tap = FakeTap()
        tap.feed([1, 2, 3, 4, 5, 6])
        var out: [Float] = []
        tap.ring.latest(3, into: &out)
        #expect(out == [4, 5, 6])

        let small = AudioSampleRing(capacity: 4)
        var values: [Float] = [1, 2, 3, 4, 5, 6]
        values.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 0, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            small.append(&list, interleaved: true)
        }
        var all: [Float] = [0]
        small.latest(10, into: &all)
        #expect(all == [3, 4, 5, 6])
        #expect(small.framesWritten == 6)
    }
}

@Suite struct CoreAudioTests {
    @Test func systemQueriesSucceedWithoutCapturePermission() throws {
        let backend = CoreAudioCaptureBackend()
        #expect(backend.isSupported)
        // Values depend on the machine; these reads must not throw or crash.
        _ = backend.spotifyProcessObjectIDs()
        if let uid = try? backend.defaultOutputDeviceUID() {
            #expect(!uid.isEmpty)
        }
        let tap = try backend.makeTap(processObjectIDs: [], outputDeviceUID: "none")
        #expect(tap.sampleRate == 48_000)
        tap.stop()
    }

    @Test func unknownObjectReadsThrow() {
        #expect(throws: AudioTapError.self) {
            try CoreAudioProcesses.readString(AudioObjectID(kAudioObjectUnknown), kAudioDevicePropertyDeviceUID)
        }
        #expect(throws: AudioTapError.self) {
            let _: [AudioObjectID] = try CoreAudioProcesses.readArray(AudioObjectID(kAudioObjectUnknown), kAudioHardwarePropertyProcessObjectList)
        }
    }

    @Test func errorMessages() {
        #expect(AudioTapError("start capture", status: -50).errorDescription == "Could not start capture (Core Audio error -50).")
        #expect(AudioTapError("plain").localizedDescription == "plain")
    }
}

@MainActor
@Suite struct AudioVisualizerModelTests {
    let clock = TestClock()

    func model(_ backend: FakeBackend) -> AudioVisualizerModel {
        let clock = clock
        return AudioVisualizerModel(backend: backend, now: { clock.now })
    }

    @Test func unsupportedOSStopsImmediately() async {
        let visualizer = model(FakeBackend(isSupported: false))
        await visualizer.run()
        #expect(visualizer.status == .unsupportedOS)
    }

    @Test func waitsForSpotifyWhenNoProcesses() async {
        let backend = FakeBackend()
        backend.processIDs.withValue { $0 = [] }
        let visualizer = model(backend)
        await visualizer.step(0)
        #expect(visualizer.status == .waitingForSpotify)
        #expect(visualizer.levelDBFS == -.infinity)
    }

    @Test func liveAudioProducesBands() async throws {
        let backend = FakeBackend()
        let visualizer = model(backend)
        visualizer.updateSpotifyPlayback(isPlaying: true, volume: 50)
        await visualizer.step(0)
        #expect(visualizer.status == .starting)
        let tap = try #require(backend.lastTap)
        tap.feed(sine(frequency: 1_000, amplitude: 0.5))
        await visualizer.step(1)
        #expect(visualizer.status == .live)
        #expect(visualizer.bands.contains { $0 > 0.5 })
        #expect(visualizer.levelDBFS > -10)
        // Unchanged process and device: no rebuild.
        await visualizer.step(60)
        #expect(backend.taps.current.count == 1)
    }

    @Test func digitalSilenceWhilePlayingIsAProblem() async throws {
        let backend = FakeBackend()
        let visualizer = model(backend)
        visualizer.updateSpotifyPlayback(isPlaying: true, volume: 50)
        await visualizer.step(0)
        let tap = try #require(backend.lastTap)
        tap.feed([Float](repeating: 0, count: SpectrumAnalyzer.fftSize))
        await visualizer.step(1)
        #expect(visualizer.status == .starting)
        clock.advance(2)
        tap.feed([0])
        await visualizer.step(2)
        #expect(visualizer.status == .noAudioWhilePlaying)

        visualizer.updateSpotifyPlayback(isPlaying: true, volume: 0)
        tap.feed([0])
        await visualizer.step(3)
        #expect(visualizer.status == .silent)

        tap.feed(sine(frequency: 440, amplitude: 0.2))
        await visualizer.step(4)
        #expect(visualizer.status == .live)
    }

    @Test func stalledBuffersWhilePausedAreSilence() async throws {
        let backend = FakeBackend()
        let visualizer = model(backend)
        await visualizer.step(0)
        let tap = try #require(backend.lastTap)
        tap.feed(sine(frequency: 440, amplitude: 0.2))
        await visualizer.step(1)
        clock.advance(4)
        await visualizer.step(2)
        #expect(visualizer.status == .silent)
        #expect(tap.stopCount.current == 0)
    }

    @Test func stalledBuffersWhilePlayingReconnect() async throws {
        let backend = FakeBackend()
        let visualizer = model(backend)
        visualizer.updateSpotifyPlayback(isPlaying: true, volume: 50)
        await visualizer.step(0)
        let tap = try #require(backend.lastTap)
        clock.advance(4)
        await visualizer.step(1)
        #expect(visualizer.status == .failed("The audio tap stopped delivering buffers; reconnecting."))
        #expect(tap.stopCount.current == 1)
        // Retries are throttled for five seconds after a failure.
        await visualizer.step(60)
        #expect(backend.taps.current.count == 1)
        clock.advance(6)
        await visualizer.step(120)
        #expect(backend.taps.current.count == 2)
        #expect(visualizer.status == .starting)
    }

    @Test func tapCreationAndStartFailuresAreReported() async {
        let backend = FakeBackend()
        backend.makeError.withValue { $0 = AudioTapError("create a tap", status: 1) }
        let visualizer = model(backend)
        await visualizer.step(0)
        #expect(visualizer.status == .failed("Could not create a tap (Core Audio error 1)."))

        backend.makeError.withValue { $0 = nil }
        backend.nextTap.withValue { $0 = FakeTap(startError: AudioTapError("permission denied")) }
        clock.advance(6)
        await visualizer.step(60)
        #expect(visualizer.status == .failed("permission denied"))
    }

    @Test func missingOutputDeviceFails() async {
        let backend = FakeBackend()
        backend.outputUID.withValue { $0 = nil }
        let visualizer = model(backend)
        await visualizer.step(0)
        #expect(visualizer.status == .failed("No audio output device is available."))
    }

    @Test func processChangesRebuildAndQuittingStopsTap() async throws {
        let backend = FakeBackend()
        let visualizer = model(backend)
        await visualizer.step(0)
        let first = try #require(backend.lastTap)
        backend.processIDs.withValue { $0 = [42, 43] }
        await visualizer.step(60)
        #expect(first.stopCount.current == 1)
        #expect(backend.taps.current.count == 2)
        backend.processIDs.withValue { $0 = [] }
        await visualizer.step(120)
        #expect(backend.lastTap?.stopCount.current == 1)
        #expect(visualizer.status == .waitingForSpotify)
    }

    @Test func runLoopStopsTapOnCancel() async throws {
        let backend = FakeBackend()
        let visualizer = model(backend)
        let task = Task { await visualizer.run() }
        try await Task.sleep(for: .milliseconds(120))
        task.cancel()
        await task.value
        #expect(backend.lastTap?.stopCount.current == 1)
    }
}
