import AudioToolbox
import CoreAudio
import Foundation
import os

struct AudioTapError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ action: String, status: OSStatus) {
        message = "Could not \(action) (Core Audio error \(status))."
    }

    init(_ message: String) {
        self.message = message
    }
}

/// Lock-protected mono sample history filled from the real-time audio callback and read by the analyzer.
final class AudioSampleRing: @unchecked Sendable {
    private let capacity: Int
    private let storage: UnsafeMutablePointer<Float>
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var writeIndex = 0
    private var totalFrames: UInt64 = 0

    init(capacity: Int) {
        self.capacity = capacity
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        storage.deallocate()
        lock.deallocate()
    }

    var framesWritten: UInt64 {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return totalFrames
    }

    func append(_ list: UnsafePointer<AudioBufferList>, interleaved: Bool) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard buffers.count > 0, let firstData = buffers[0].mData else { return }

        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }

        if interleaved || buffers.count == 1 {
            let channels = max(Int(buffers[0].mNumberChannels), 1)
            let frames = Int(buffers[0].mDataByteSize) / (MemoryLayout<Float>.size * channels)
            let samples = firstData.assumingMemoryBound(to: Float.self)
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels {
                    sum += samples[frame * channels + channel]
                }
                write(sum / Float(channels))
            }
        } else {
            let frames = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
            for frame in 0..<frames {
                var sum: Float = 0
                var count = 0
                for buffer in buffers {
                    guard let data = buffer.mData,
                          Int(buffer.mDataByteSize) / MemoryLayout<Float>.size > frame else { continue }
                    sum += data.assumingMemoryBound(to: Float.self)[frame]
                    count += 1
                }
                write(sum / Float(max(count, 1)))
            }
        }
    }

    /// Copies the most recent `count` samples, oldest first.
    func latest(_ count: Int, into output: inout [Float]) {
        let count = min(count, capacity)
        if output.count != count {
            output = Array(repeating: 0, count: count)
        }
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        var index = (writeIndex - count + capacity) % capacity
        for position in 0..<count {
            output[position] = storage[index]
            index = (index + 1) % capacity
        }
    }

    private func write(_ sample: Float) {
        storage[writeIndex] = sample
        writeIndex = (writeIndex + 1) % capacity
        totalFrames &+= 1
    }
}

enum CoreAudioProcesses {
    /// Core Audio process objects belonging to the Spotify desktop app (main app and helpers).
    static func spotifyProcessObjectIDs() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard let ids: [AudioObjectID] = try? readArray(system, kAudioHardwarePropertyProcessObjectList) else {
            return []
        }
        return ids.filter { id in
            (try? readString(id, kAudioProcessPropertyBundleID))?.hasPrefix("com.spotify.client") == true
        }
        .sorted()
    }

    static func defaultOutputDeviceUID() throws -> String {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var address = propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != kAudioObjectUnknown else {
            throw AudioTapError("find the current audio output device", status: status)
        }
        return try readString(deviceID, kAudioDevicePropertyDeviceUID)
    }

    static func readString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
        var address = propertyAddress(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let string = value?.takeRetainedValue() else {
            throw AudioTapError("read an audio property", status: status)
        }
        return string as String
    }

    static func readArray<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> [T] {
        var address = propertyAddress(selector)
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size)
        guard status == noErr else { throw AudioTapError("read an audio property size", status: status) }
        let count = Int(size) / MemoryLayout<T>.stride
        guard count > 0 else { return [] }
        return try [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!)
            guard status == noErr else { throw AudioTapError("read an audio property", status: status) }
            initialized = Int(size) / MemoryLayout<T>.stride
        }
    }

    static func propertyAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}

/// A started capture whose samples land in `ring`. Tests substitute an in-memory fake.
protocol AudioTapHandle: AnyObject, Sendable {
    var ring: AudioSampleRing { get }
    var sampleRate: Double { get }
    func start() throws
    func stop()
}

/// Discovers Spotify's audio processes and creates taps for them.
protocol AudioCaptureBackend: Sendable {
    var isSupported: Bool { get }
    func spotifyProcessObjectIDs() -> [AudioObjectID]
    func defaultOutputDeviceUID() throws -> String
    func makeTap(processObjectIDs: [AudioObjectID], outputDeviceUID: String) throws -> AudioTapHandle
}

struct CoreAudioCaptureBackend: AudioCaptureBackend {
    var isSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    func spotifyProcessObjectIDs() -> [AudioObjectID] {
        CoreAudioProcesses.spotifyProcessObjectIDs()
    }

    func defaultOutputDeviceUID() throws -> String {
        try CoreAudioProcesses.defaultOutputDeviceUID()
    }

    func makeTap(processObjectIDs: [AudioObjectID], outputDeviceUID: String) throws -> AudioTapHandle {
        guard #available(macOS 14.2, *) else {
            throw AudioTapError("Spotify audio capture requires macOS 14.2 or later.")
        }
        return SpotifyAudioTap(processObjectIDs: processObjectIDs, outputDeviceUID: outputDeviceUID)
    }
}

/// Spotify-only Core Audio process tap. Audio stays in memory for level analysis; nothing is recorded or sent anywhere.
@available(macOS 14.2, *)
final class SpotifyAudioTap: AudioTapHandle, @unchecked Sendable {
    let processObjectIDs: [AudioObjectID]
    let outputDeviceUID: String
    let ring = AudioSampleRing(capacity: 16_384)
    private(set) var sampleRate: Double = 48_000

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "com.retroamp.spotify-audio-tap", qos: .userInteractive)

    init(processObjectIDs: [AudioObjectID], outputDeviceUID: String) {
        self.processObjectIDs = processObjectIDs
        self.outputDeviceUID = outputDeviceUID
    }

    deinit {
        stop()
    }

    func start() throws {
        do {
            try createTapAndDevice()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, ioProcID)
            if let ioProcID {
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func createTapAndDevice() throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        description.name = "Retroamp Spotify Visualizer"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &newTapID)
        guard status == noErr else { throw AudioTapError("create the Spotify audio tap", status: status) }
        tapID = newTapID

        let tapUID = try CoreAudioProcesses.readString(tapID, kAudioTapPropertyUID)

        var format = AudioStreamBasicDescription()
        var address = CoreAudioProcesses.propertyAddress(kAudioTapPropertyFormat)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format)
        guard status == noErr else { throw AudioTapError("read the Spotify audio format", status: status) }
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32 else {
            throw AudioTapError("Spotify's audio tap uses an unsupported sample format.")
        }
        sampleRate = format.mSampleRate
        let interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0

        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Retroamp Spotify Tap",
            kAudioAggregateDeviceUIDKey: "com.retroamp.spotify-tap.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputDeviceUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: tapUID
            ]]
        ]

        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &newAggregateID)
        guard status == noErr else { throw AudioTapError("create the private capture device", status: status) }
        aggregateID = newAggregateID

        let ring = ring
        status = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, queue) { _, inputData, _, _, _ in
            ring.append(inputData, interleaved: interleaved)
        }
        guard status == noErr else { throw AudioTapError("attach to the Spotify audio stream", status: status) }

        status = AudioDeviceStart(aggregateID, ioProcID)
        guard status == noErr else { throw AudioTapError("start Spotify audio capture", status: status) }
    }
}
