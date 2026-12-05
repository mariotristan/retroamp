import CoreAudio
import Foundation
@testable import Retroamp

/// Minimal thread-safe box for state shared with fakes called off the main actor.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withValue<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }

    var current: Value { withValue { $0 } }
}

/// Scripted stand-in for AppleScript: answers by matching the script source.
final class FakeScripting: SpotifyScripting, @unchecked Sendable {
    let sources = Locked<[String]>([])
    let handler: Locked<@Sendable (String) -> ScriptResult>

    init(_ handler: @escaping @Sendable (String) -> ScriptResult) {
        self.handler = Locked(handler)
    }

    func run(_ source: String) -> ScriptResult {
        sources.withValue { $0.append(source) }
        return handler.current(source)
    }

    func setHandler(_ handler: @escaping @Sendable (String) -> ScriptResult) {
        self.handler.withValue { $0 = handler }
    }

    var commands: [String] { sources.current.filter { $0 != SpotifyScripts.snapshot } }
}

/// A Spotify player simulated in memory and driven through the same AppleScript sources the app sends.
final class SimulatedSpotify: @unchecked Sendable {
    struct State {
        var title = "Song"
        var artist = "Artist"
        var album = "Album"
        var playerState = "playing"
        var durationMs = 200_000
        var position = 12.5
        var volume = 40
        var uri = "spotify:track:aaa"
        /// URI that actually starts when a track is requested; nil means the requested one.
        var substitute: String?
    }

    let state = Locked(State())
    let fake: FakeScripting

    init() {
        let state = state
        fake = FakeScripting { source in
            state.withValue { s in
                switch source {
                case SpotifyScripts.snapshot:
                    return .success([s.title, s.artist, s.album, s.playerState, String(s.durationMs), String(s.position), String(s.volume), s.uri].joined(separator: "\n"))
                case SpotifyScripts.verifyVolumeControl:
                    return .success(String(s.volume))
                case SpotifyScripts.playPause:
                    s.playerState = s.playerState == "playing" ? "paused" : "playing"
                    return .success("")
                case SpotifyScripts.nextTrack, SpotifyScripts.previousTrack:
                    return .success("")
                default:
                    if source.contains("play track \"") {
                        let requested = source.components(separatedBy: "\"")[3]
                        s.uri = s.substitute ?? requested
                        s.playerState = "playing"
                        return .success("")
                    }
                    if let line = source.components(separatedBy: "\n").first(where: { $0.contains("set sound volume to") }),
                       let value = Int(line.components(separatedBy: " ").last ?? "") {
                        s.volume = value
                        return .success("")
                    }
                    return .failure("unexpected script")
                }
            }
        }
    }
}

struct HTTPCall: Sendable {
    let method: String
    let url: URL
    let headers: [String: String]
    let body: Data?
}

struct StubResponse: Sendable {
    var status: Int
    var body: Data
    var headers: [String: String] = [:]

    static func json(_ object: Any, status: Int = 200) -> StubResponse {
        StubResponse(status: status, body: try! JSONSerialization.data(withJSONObject: object))
    }

    static func empty(_ status: Int) -> StubResponse { StubResponse(status: status, body: Data()) }
}

/// Routes requests to a handler and records them; `.failure` simulates a network error.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    let calls = Locked<[HTTPCall]>([])
    private let handler: @Sendable (HTTPCall) throws -> StubResponse

    init(_ handler: @escaping @Sendable (HTTPCall) throws -> StubResponse) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let call = HTTPCall(
            method: request.httpMethod ?? "GET",
            url: request.url!,
            headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody
        )
        calls.withValue { $0.append(call) }
        let stub = try handler(call)
        let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)!
        return (stub.body, response)
    }

    func calls(to path: String) -> [HTTPCall] {
        calls.current.filter { $0.url.path == path }
    }
}

/// Returns a non-HTTP response, which real servers never do but the client must reject.
struct NonHTTPTransport: HTTPTransport {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        (Data(), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
    }
}

final class InMemoryTokenStore: SpotifyTokenStoring, @unchecked Sendable {
    let tokens = Locked<[String: SpotifyTokens]>([:])
    let failSaves = Locked(false)

    func load(clientID: String) -> SpotifyTokens? { tokens.current[clientID] }

    func save(_ tokens: SpotifyTokens, clientID: String) throws {
        if failSaves.current {
            throw SpotifyWebError(kind: .authorizationFailed, message: "save failed")
        }
        self.tokens.withValue { $0[clientID] = tokens }
    }

    func delete(clientID: String) { tokens.withValue { $0[clientID] = nil } }
}

extension SpotifyTokens {
    static func valid(scope: String = "user-read-playback-state user-modify-playback-state", access: String = "access-1") -> SpotifyTokens {
        SpotifyTokens(accessToken: access, refreshToken: "refresh-1", expiresAt: Date().addingTimeInterval(3600), scope: scope)
    }

    static var expired: SpotifyTokens {
        SpotifyTokens(accessToken: "old", refreshToken: "refresh-1", expiresAt: Date().addingTimeInterval(-10), scope: "user-read-playback-state")
    }
}

enum TestIDs {
    static let clientID = "0123456789abcdef0123456789abcdef"
}

func isolatedDefaults() -> UserDefaults {
    let name = "RetroampTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

final class FakeTap: AudioTapHandle, @unchecked Sendable {
    let ring = AudioSampleRing(capacity: 16_384)
    let sampleRate: Double
    let startError: Error?
    let stopCount = Locked(0)

    init(sampleRate: Double = 48_000, startError: Error? = nil) {
        self.sampleRate = sampleRate
        self.startError = startError
    }

    func start() throws {
        if let startError { throw startError }
    }

    func stop() { stopCount.withValue { $0 += 1 } }

    /// Writes mono samples through the same AudioBufferList path Core Audio uses.
    func feed(_ samples: [Float]) {
        var copy = samples
        copy.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            )
            ring.append(&list, interleaved: true)
        }
    }
}

final class FakeBackend: AudioCaptureBackend, @unchecked Sendable {
    let isSupported: Bool
    let processIDs = Locked<[AudioObjectID]>([42])
    let outputUID = Locked<String?>("speakers")
    let makeError = Locked<Error?>(nil)
    let nextTap = Locked<FakeTap?>(nil)
    let taps = Locked<[FakeTap]>([])

    init(isSupported: Bool = true) {
        self.isSupported = isSupported
    }

    func spotifyProcessObjectIDs() -> [AudioObjectID] { processIDs.current }

    func defaultOutputDeviceUID() throws -> String {
        guard let uid = outputUID.current else { throw AudioTapError("no output") }
        return uid
    }

    func makeTap(processObjectIDs: [AudioObjectID], outputDeviceUID: String) throws -> AudioTapHandle {
        if let error = makeError.current { throw error }
        let tap = nextTap.withValue { next in
            defer { next = nil }
            return next ?? FakeTap()
        }
        taps.withValue { $0.append(tap) }
        return tap
    }

    var lastTap: FakeTap? { taps.current.last }
}

/// Mutable clock for timeouts measured in seconds.
@MainActor
final class TestClock {
    var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    func advance(_ seconds: TimeInterval) { now.addTimeInterval(seconds) }
}

func sine(frequency: Double, amplitude: Float, sampleRate: Double = 48_000, count: Int = SpectrumAnalyzer.fftSize) -> [Float] {
    (0..<count).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / sampleRate)) }
}
