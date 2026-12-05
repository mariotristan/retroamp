import Foundation

/// Display text for the SIGNAL panel, derived only from the visualizer's real state.
struct SignalPresentation: Equatable {
    let status: AudioVisualizerModel.Status
    let levelDBFS: Float

    var isLive: Bool { status == .live }

    var showsSpectrum: Bool { status == .live || status == .silent }

    var isProblem: Bool {
        switch status {
        case .failed, .noAudioWhilePlaying, .unsupportedOS: true
        default: false
        }
    }

    var title: String {
        switch status {
        case .live: "LIVE AUDIO"
        case .silent: "SILENCE"
        case .starting: "CONNECTING"
        case .waitingForSpotify: "NO SPOTIFY"
        case .noAudioWhilePlaying: "NO AUDIO"
        case .unsupportedOS: "UNSUPPORTED"
        case .failed: "CAPTURE ERROR"
        }
    }

    var detail: String {
        switch status {
        case .live, .silent: ""
        case .starting: "Starting Spotify-only audio capture…"
        case .waitingForSpotify: "Spotify has no active audio session yet. Open Spotify Desktop and start playback."
        case .noAudioWhilePlaying: "Spotify is playing but no audio reaches Retroamp. Allow it in System Settings → Privacy & Security → Screen & System Audio Recording, then relaunch."
        case .unsupportedOS: "Spotify audio capture requires macOS 14.2 or later."
        case .failed(let message): message
        }
    }

    var levelText: String {
        guard showsSpectrum, levelDBFS.isFinite, levelDBFS > -100 else {
            return "— dBFS"
        }
        return String(format: "%.0f dBFS", levelDBFS)
    }
}

/// Describes where the track list comes from, keeping playlists distinct from other contexts.
struct SourcePresentation: Equatable {
    let status: PlaybackContextModel.Status
    let player: PlayerContextState?
    let playlist: PlaylistSnapshot?
    let playlistNotice: String?
    let localTrackURI: String?

    var isPlaylist: Bool {
        if case .playlist = player?.contextKind { return true }
        return false
    }

    var badge: String {
        switch status {
        case .notConfigured, .notConnected, .authorizing: return "SOURCE UNKNOWN"
        case .loading: return "LOADING"
        case .noActiveDevice: return "NO DEVICE"
        case .failed: return "API ERROR"
        case .ready:
            guard let kind = player?.contextKind else { return "NO CONTEXT" }
            return kind.label
        }
    }

    var isWarning: Bool {
        if case .failed = status { return true }
        if playlistNotice != nil, playlist?.entries == nil { return true }
        return webAPIDisagreesWithLocalPlayer
    }

    var webAPIDisagreesWithLocalPlayer: Bool {
        guard let webURI = player?.itemURI, let localTrackURI else { return false }
        return webURI != localTrackURI
    }

    var description: String {
        switch status {
        case .notConfigured:
            return "Local Spotify can't report which playlist is playing. Connect the Spotify Web API to list it."
        case .notConnected:
            return playlistNotice ?? "Spotify Web API not connected. Choose CONNECT… to authorize in your browser."
        case .authorizing:
            return "Waiting for Spotify authorization in your browser…"
        case .loading:
            return "Reading playback context from the Spotify Web API…"
        case .noActiveDevice:
            return "Spotify Web API reports no active playback device. Start playback in Spotify."
        case .failed(let message):
            return message
        case .ready:
            break
        }

        if webAPIDisagreesWithLocalPlayer {
            let device = player?.deviceName.map { " (\($0))" } ?? ""
            return "Web API reports a different track on its active device\(device); context may not match this Mac. Choose REFRESH."
        }

        switch player?.contextKind {
        case .playlist:
            guard let playlist else {
                return playlistNotice ?? "Loading playlist…"
            }
            var parts = [playlist.name, "by \(playlist.ownerName)"]
            if let total = playlist.total { parts.append("\(total) items") }
            if playlist.isCollaborative { parts.append("collaborative") }
            let summary = parts.joined(separator: " · ")
            return playlistNotice.map { "\(summary) — \($0)" } ?? summary
        case .album:
            return "Playing from an album, not a playlist. Album track listing isn't shown."
        case .artist:
            return "Playing from an artist page, not a playlist."
        case .likedSongs:
            return "Playing from Liked Songs (your library collection), not a playlist."
        case .show:
            return "Playing from a podcast show, not a playlist."
        case .other(let type):
            return "Playing from a \(type) context, not a playlist."
        case nil:
            return "No playback context: the item may come from the queue, search, radio or autoplay. Queue contents aren't shown."
        }
    }
}

extension PlaybackContextModel.PlayRequest {
    var displayText: String {
        switch phase {
        case .starting: "▶ STARTING “\(title)”…"
        case .playing(let message): "▶ \(message)"
        case .failed(let message): "⚠ \(message)"
        }
    }

    var isFailure: Bool {
        if case .failed = phase { return true }
        return false
    }
}

extension PlaybackContextModel.Status {
    /// Status line for the Web API setup sheet.
    var setupDescription: String {
        switch self {
        case .notConfigured: "Not configured"
        case .notConnected: "Client ID saved, not authorized"
        case .authorizing: "Waiting for browser authorization…"
        case .loading: "Connected, loading"
        case .noActiveDevice: "Connected (no active device)"
        case .ready: "Connected"
        case .failed(let message): "Error: \(message)"
        }
    }
}

enum PlaylistRows {
    /// The highlighted row: the clicked occurrence when it's the one playing, otherwise every row with the playing URI.
    static func isCurrent(_ entry: PlaylistEntry, in entries: [PlaylistEntry], playingURI: String?, selectedEntryID: Int?) -> Bool {
        guard let uri = entry.uri, uri == playingURI else { return false }
        if let selected = selectedEntryID, selected < entries.count, entries[selected].uri == uri {
            return selected == entry.id
        }
        return true
    }

    static func scrollTarget(in entries: [PlaylistEntry], playingURI: String?, selectedEntryID: Int?) -> Int? {
        guard let playingURI else { return nil }
        return (entries.first { isCurrent($0, in: entries, playingURI: playingURI, selectedEntryID: selectedEntryID) }
            ?? entries.first { $0.uri == playingURI })?.id
    }

    static func numberText(_ entry: PlaylistEntry, isStarting: Bool) -> String {
        isStarting ? "··" : String(format: "%02d", entry.id + 1)
    }

    static func subtitleText(_ entry: PlaylistEntry) -> String {
        entry.subtitle + (entry.isLocal ? " · LOCAL FILE" : "") + (entry.isEpisode ? " · EPISODE" : "")
    }

    static func helpText(_ entry: PlaylistEntry) -> String {
        if PlaybackContextModel.isPlayable(entry) { return "Play “\(entry.title)” in this playlist" }
        return entry.isLocal ? "Local file: play it in Spotify" : "Unavailable on Spotify"
    }
}

enum PlaybackFormat {
    static func time(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func progress(position: Int, duration: Int) -> Double {
        guard duration > 0 else { return 0 }
        return min(max(Double(position) / Double(duration), 0), 1)
    }
}
