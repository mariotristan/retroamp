import Combine
import Foundation
import OSLog

struct SpotifyTrack: Equatable, Sendable {
    var title = "Nothing playing"
    var artist = "Choose a track in Spotify"
    var album = ""
    var playerState = "stopped"
    var duration = 0
    var position = 0
    var uri: String?
}

struct SpotifyPlaybackSnapshot: Equatable, Sendable {
    let track: SpotifyTrack
    let volume: Double
    let hasTrack: Bool

    static func parse(_ output: String) -> SpotifyPlaybackSnapshot? {
        let fields = output.components(separatedBy: .newlines)
        guard fields.count >= 7,
              let durationMilliseconds = Double(fields[4]),
              let positionSeconds = Double(fields[5]),
              let volume = Double(fields[6]),
              durationMilliseconds.isFinite,
              positionSeconds.isFinite,
              (0...100).contains(volume),
              let duration = wholeSeconds(durationMilliseconds / 1000),
              let position = wholeSeconds(positionSeconds) else {
            return nil
        }

        return SpotifyPlaybackSnapshot(
            track: SpotifyTrack(
                title: fields[0].isEmpty ? "Nothing playing" : fields[0],
                artist: fields[1].isEmpty ? "Choose a track in Spotify" : fields[1],
                album: fields[2],
                playerState: fields[3],
                duration: duration,
                position: position,
                uri: fields.count > 7 && fields[7].hasPrefix("spotify:") ? fields[7] : nil
            ),
            volume: volume,
            hasTrack: !fields[0].isEmpty
        )
    }

    private static func wholeSeconds(_ value: Double) -> Int? {
        guard value.isFinite, value >= 0, value < Double(Int.max) else { return nil }
        return Int(value.rounded(.down))
    }
}

enum ScriptResult: Equatable, Sendable {
    case success(String)
    case failure(String)
}

/// Runs AppleScript source against Spotify. Tests substitute a scripted fake.
protocol SpotifyScripting: Sendable {
    func run(_ source: String) -> ScriptResult
}

struct AppleScriptRunner: SpotifyScripting {
    func run(_ source: String) -> ScriptResult {
        guard let script = NSAppleScript(source: source) else {
            return .failure("Could not prepare the Spotify control script.")
        }

        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = errorInfo["NSAppleScriptErrorMessage"] as? String
                ?? "Spotify did not respond to the control request."
            let number = errorInfo["NSAppleScriptErrorNumber"] as? Int
            return .failure(number.map { "\(message) (AppleScript error \($0))" } ?? message)
        }

        return .success(result.stringValue ?? "")
    }
}

enum SpotifyScripts {
    static let snapshot = """
    tell application "Spotify"
        set trackName to name of current track
        set trackArtist to artist of current track
        set trackAlbum to album of current track
        set trackState to player state as text
        set trackDuration to duration of current track
        set trackPosition to player position
        set currentVolume to sound volume
        set trackURI to id of current track
        return trackName & linefeed & trackArtist & linefeed & trackAlbum & linefeed & trackState & linefeed & trackDuration & linefeed & trackPosition & linefeed & currentVolume & linefeed & trackURI
    end tell
    """

    static let verifyVolumeControl = """
    tell application "Spotify"
        set currentVolume to sound volume
        set sound volume to currentVolume
        return sound volume
    end tell
    """

    static let playPause = #"tell application "Spotify" to playpause"#
    static let previousTrack = #"tell application "Spotify" to previous track"#
    static let nextTrack = #"tell application "Spotify" to next track"#

    static func setVolume(_ volume: Int) -> String {
        """
        tell application "Spotify"
            set sound volume to \(volume)
        end tell
        """
    }

    /// Returns nil unless both URIs are plain `spotify:` identifiers, so nothing else can reach the script.
    static func playTrack(uri: String, inContext contextURI: String?) -> String? {
        guard isSafeURI(uri), contextURI.map(isSafeURI) ?? true else { return nil }
        let contextClause = contextURI.map { #" in context ""# + $0 + #"""# } ?? ""
        return #"tell application "Spotify" to play track ""# + uri + #"""# + contextClause
    }

    static func isSafeURI(_ value: String) -> Bool {
        value.hasPrefix("spotify:") && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == ":") }
    }
}

@MainActor
final class SpotifyController: ObservableObject {
    @Published private(set) var track = SpotifyTrack()
    @Published private(set) var volume = 60.0
    @Published private(set) var errorMessage: String?
    @Published private(set) var needsAutomationPermission = false
    @Published private(set) var hasConnection = false
    @Published private(set) var isRefreshing = false

    private let logger = Logger(subsystem: "com.retroamp.app", category: "Spotify")
    private let scripting: SpotifyScripting
    private let pollInterval: Duration
    private var hasVerifiedVolumeControl = false
    private var hasReadMetadata = false
    private var lastLoggedError: String?

    init(scripting: SpotifyScripting = AppleScriptRunner(), pollInterval: Duration = .seconds(2)) {
        self.scripting = scripting
        self.pollInterval = pollInterval
    }

    func startPolling() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: pollInterval)
        }
    }

    private func run(_ source: String, priority: TaskPriority) async -> ScriptResult {
        let scripting = scripting
        return await Task.detached(priority: priority) { scripting.run(source) }.value
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        let result = await run(SpotifyScripts.snapshot, priority: .utility)
        isRefreshing = false

        switch result {
        case .success(let output):
            guard let snapshot = SpotifyPlaybackSnapshot.parse(output) else {
                hasReadMetadata = false
                recordFailure("Spotify returned track information in an unexpected format.")
                return
            }
            track = snapshot.track
            volume = snapshot.volume
            hasReadMetadata = true
            errorMessage = nil
            needsAutomationPermission = false
            if !hasVerifiedVolumeControl {
                hasVerifiedVolumeControl = true
                let result = await run(SpotifyScripts.verifyVolumeControl, priority: .utility)
                switch result {
                case .success(let output):
                    guard let confirmedVolume = Int(output), (0...100).contains(confirmedVolume) else {
                        recordFailure("Spotify responded to track reads but did not confirm the volume control check.")
                        return
                    }
                    hasConnection = true
                    lastLoggedError = nil
                    logger.notice("Spotify metadata parsed (hasTrack: \(snapshot.hasTrack), state: \(snapshot.track.playerState)); no-change volume control verified at volume \(confirmedVolume).")
                case .failure(let message):
                    recordFailure(message)
                }
            }
        case .failure(let message):
            hasReadMetadata = false
            hasConnection = false
            recordFailure(message)
        }
    }

    func playPause() async {
        await send(SpotifyScripts.playPause)
    }

    func previousTrack() async {
        await send(SpotifyScripts.previousTrack)
    }

    func nextTrack() async {
        await send(SpotifyScripts.nextTrack)
    }

    /// Starts `uri` inside `contextURI` in the local Spotify app. Returns an error message on failure.
    func playTrack(uri: String, inContext contextURI: String?) async -> String? {
        guard let source = SpotifyScripts.playTrack(uri: uri, inContext: contextURI) else {
            return "This item has no playable Spotify URI."
        }
        let result = await run(source, priority: .userInitiated)
        if case .failure(let message) = result {
            recordFailure(message)
            return message
        }
        errorMessage = nil
        needsAutomationPermission = false
        return nil
    }

    func setVolume(_ value: Double) async {
        let newVolume = Int(value.rounded()).clamped(to: 0...100)
        let result = await run(SpotifyScripts.setVolume(newVolume), priority: .utility)

        if case .failure(let message) = result {
            recordFailure(message)
        } else {
            volume = Double(newVolume)
            errorMessage = nil
            needsAutomationPermission = false
            hasConnection = hasReadMetadata
            hasVerifiedVolumeControl = true
        }
    }

    private func send(_ source: String) async {
        let result = await run(source, priority: .userInitiated)
        if case .failure(let message) = result {
            recordFailure(message)
        } else {
            errorMessage = nil
            needsAutomationPermission = false
            hasConnection = hasReadMetadata
            hasVerifiedVolumeControl = true
            await refresh()
        }
    }

    private func recordFailure(_ message: String) {
        errorMessage = message
        needsAutomationPermission = message.contains("AppleScript error -1743")
        hasConnection = false
        hasVerifiedVolumeControl = false
        if lastLoggedError != message {
            logger.error("Spotify request failed: \(message, privacy: .public)")
            lastLoggedError = message
        }
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
