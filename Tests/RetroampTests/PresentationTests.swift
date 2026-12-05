import Foundation
import Testing
@testable import Retroamp

@Suite struct SignalPresentationTests {
    @Test(arguments: [
        (AudioVisualizerModel.Status.live, "LIVE AUDIO", false, true),
        (.silent, "SILENCE", false, true),
        (.starting, "CONNECTING", false, false),
        (.waitingForSpotify, "NO SPOTIFY", false, false),
        (.noAudioWhilePlaying, "NO AUDIO", true, false),
        (.unsupportedOS, "UNSUPPORTED", true, false),
        (.failed("boom"), "CAPTURE ERROR", true, false),
    ])
    func statusText(status: AudioVisualizerModel.Status, title: String, isProblem: Bool, showsSpectrum: Bool) {
        let p = SignalPresentation(status: status, levelDBFS: -12.4)
        #expect(p.title == title)
        #expect(p.isProblem == isProblem)
        #expect(p.showsSpectrum == showsSpectrum)
        #expect(p.isLive == (status == .live))
        #expect(p.detail.isEmpty == showsSpectrum)
        #expect(p.levelText == (showsSpectrum ? "-12 dBFS" : "— dBFS"))
    }

    @Test func failureDetailIsTheRealMessage() {
        #expect(SignalPresentation(status: .failed("boom"), levelDBFS: 0).detail == "boom")
        #expect(SignalPresentation(status: .live, levelDBFS: -.infinity).levelText == "— dBFS")
        #expect(SignalPresentation(status: .live, levelDBFS: -120).levelText == "— dBFS")
    }
}

@Suite struct SourcePresentationTests {
    let player = PlayerContextState(deviceID: "d", deviceName: "Mac", isPlaying: true, itemURI: "spotify:track:a", contextKind: .playlist(id: "p"), contextURI: "spotify:playlist:p")
    let playlist = PlaylistSnapshot(id: "p", name: "Mix", ownerName: "Owner", isCollaborative: true, snapshotID: nil, entries: [], total: 3, isTruncated: false)

    func source(_ status: PlaybackContextModel.Status, player: PlayerContextState? = nil, playlist: PlaylistSnapshot? = nil, notice: String? = nil, local: String? = "spotify:track:a") -> SourcePresentation {
        SourcePresentation(status: status, player: player, playlist: playlist, playlistNotice: notice, localTrackURI: local)
    }

    @Test func badgesForStatuses() {
        #expect(source(.notConfigured).badge == "SOURCE UNKNOWN")
        #expect(source(.notConnected).badge == "SOURCE UNKNOWN")
        #expect(source(.authorizing).badge == "SOURCE UNKNOWN")
        #expect(source(.loading).badge == "LOADING")
        #expect(source(.noActiveDevice).badge == "NO DEVICE")
        #expect(source(.failed("x")).badge == "API ERROR")
        #expect(source(.ready).badge == "NO CONTEXT")
        #expect(source(.ready, player: player).badge == "PLAYLIST")
        #expect(source(.ready, player: player).isPlaylist)
        #expect(!source(.ready).isPlaylist)
    }

    @Test func descriptionsForStatuses() {
        #expect(source(.notConfigured).description.hasPrefix("Local Spotify can't report"))
        #expect(source(.notConnected).description.hasPrefix("Spotify Web API not connected"))
        #expect(source(.notConnected, notice: "revoked").description == "revoked")
        #expect(source(.authorizing).description.hasPrefix("Waiting for Spotify authorization"))
        #expect(source(.loading).description.hasPrefix("Reading playback context"))
        #expect(source(.noActiveDevice).description.hasPrefix("Spotify Web API reports no active"))
        #expect(source(.failed("bad")).description == "bad")
        #expect(source(.failed("bad")).isWarning)
    }

    @Test func playlistDescriptions() {
        #expect(source(.ready, player: player, playlist: playlist).description == "Mix · by Owner · 3 items · collaborative")
        #expect(source(.ready, player: player, playlist: playlist, notice: "Showing the first 1000").description == "Mix · by Owner · 3 items · collaborative — Showing the first 1000")
        var plain = playlist
        plain = PlaylistSnapshot(id: "p", name: "Solo", ownerName: "Me", isCollaborative: false, snapshotID: nil, entries: nil, total: nil, isTruncated: false)
        #expect(source(.ready, player: player, playlist: plain).description == "Solo · by Me")
        #expect(source(.ready, player: player, playlist: plain, notice: "metadata only").isWarning)
        #expect(source(.ready, player: player).description == "Loading playlist…")
        #expect(source(.ready, player: player, notice: "Not exposed").description == "Not exposed")
        #expect(!source(.ready, player: player, playlist: playlist).isWarning)
    }

    @Test(arguments: [
        (PlaybackContextKind.album, "album"),
        (.artist, "artist page"),
        (.likedSongs, "Liked Songs"),
        (.show, "podcast show"),
        (.other("audiobook"), "audiobook context"),
    ])
    func nonPlaylistContexts(kind: PlaybackContextKind, phrase: String) {
        var state = player
        state.contextKind = kind
        let text = source(.ready, player: state).description
        #expect(text.contains(phrase))
        #expect(text.contains("not a playlist"))
    }

    @Test func missingContextAndDeviceMismatch() {
        var state = player
        state.contextKind = nil
        #expect(source(.ready, player: state).description.hasPrefix("No playback context"))
        let mismatch = source(.ready, player: player, playlist: playlist, local: "spotify:track:other")
        #expect(mismatch.webAPIDisagreesWithLocalPlayer)
        #expect(mismatch.isWarning)
        #expect(mismatch.description.contains("(Mac)"))
        state = player
        state.deviceName = nil
        #expect(source(.ready, player: state, local: "spotify:track:z").description.hasPrefix("Web API reports a different track on its active device;"))
        #expect(!source(.ready, player: player, local: nil).webAPIDisagreesWithLocalPlayer)
    }

    @Test func setupDescriptions() {
        #expect(PlaybackContextModel.Status.notConfigured.setupDescription == "Not configured")
        #expect(PlaybackContextModel.Status.notConnected.setupDescription == "Client ID saved, not authorized")
        #expect(PlaybackContextModel.Status.authorizing.setupDescription == "Waiting for browser authorization…")
        #expect(PlaybackContextModel.Status.loading.setupDescription == "Connected, loading")
        #expect(PlaybackContextModel.Status.noActiveDevice.setupDescription == "Connected (no active device)")
        #expect(PlaybackContextModel.Status.ready.setupDescription == "Connected")
        #expect(PlaybackContextModel.Status.failed("x").setupDescription == "Error: x")
    }

    @Test func playRequestStartingText() {
        let request = PlaybackContextModel.PlayRequest(entryID: 0, title: "Song", phase: .starting)
        #expect(request.displayText == "▶ STARTING “Song”…")
        #expect(!request.isFailure)
    }
}

@Suite struct PlaylistRowTests {
    func entry(_ id: Int, _ uri: String?, local: Bool = false, episode: Bool = false) -> PlaylistEntry {
        PlaylistEntry(id: id, uri: uri, title: "T\(id)", subtitle: "Artist", durationMs: nil, isLocal: local, isEpisode: episode)
    }

    @Test func highlightsSelectedDuplicateOrAllMatches() {
        let entries = [entry(0, "spotify:track:a"), entry(1, "spotify:track:b"), entry(2, "spotify:track:a")]
        #expect(entries.map { PlaylistRows.isCurrent($0, in: entries, playingURI: "spotify:track:a", selectedEntryID: 2) } == [false, false, true])
        #expect(entries.map { PlaylistRows.isCurrent($0, in: entries, playingURI: "spotify:track:a", selectedEntryID: nil) } == [true, false, true])
        // A stale selection pointing at another song is ignored.
        #expect(entries.map { PlaylistRows.isCurrent($0, in: entries, playingURI: "spotify:track:a", selectedEntryID: 1) } == [true, false, true])
        #expect(entries.map { PlaylistRows.isCurrent($0, in: entries, playingURI: "spotify:track:a", selectedEntryID: 9) } == [true, false, true])
        #expect(!PlaylistRows.isCurrent(entry(3, nil), in: entries, playingURI: nil, selectedEntryID: nil))

        #expect(PlaylistRows.scrollTarget(in: entries, playingURI: "spotify:track:a", selectedEntryID: 2) == 2)
        #expect(PlaylistRows.scrollTarget(in: entries, playingURI: "spotify:track:a", selectedEntryID: nil) == 0)
        #expect(PlaylistRows.scrollTarget(in: entries, playingURI: "spotify:track:z", selectedEntryID: nil) == nil)
        #expect(PlaylistRows.scrollTarget(in: entries, playingURI: nil, selectedEntryID: nil) == nil)
    }

    @Test func rowText() {
        #expect(PlaylistRows.numberText(entry(8, "x"), isStarting: false) == "09")
        #expect(PlaylistRows.numberText(entry(8, "x"), isStarting: true) == "··")
        #expect(PlaylistRows.subtitleText(entry(0, nil, local: true)) == "Artist · LOCAL FILE")
        #expect(PlaylistRows.subtitleText(entry(0, "x", episode: true)) == "Artist · EPISODE")
        #expect(PlaylistRows.helpText(entry(0, "spotify:track:a")) == "Play “T0” in this playlist")
        #expect(PlaylistRows.helpText(entry(0, "spotify:local:a", local: true)) == "Local file: play it in Spotify")
        #expect(PlaylistRows.helpText(entry(0, nil)) == "Unavailable on Spotify")
    }

    @Test func formatting() {
        #expect(PlaybackFormat.time(0) == "0:00")
        #expect(PlaybackFormat.time(605) == "10:05")
        #expect(PlaybackFormat.progress(position: 30, duration: 120) == 0.25)
        #expect(PlaybackFormat.progress(position: 200, duration: 120) == 1)
        #expect(PlaybackFormat.progress(position: -1, duration: 120) == 0)
        #expect(PlaybackFormat.progress(position: 5, duration: 0) == 0)
    }
}
