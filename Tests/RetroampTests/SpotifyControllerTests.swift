import Foundation
import Testing
@testable import Retroamp

@Suite struct SnapshotParsingTests {
    @Test func parsesFullSnapshot() throws {
        let output = "Song\nArtist\nAlbum\nplaying\n215500\n61.9\n55\nspotify:track:abc"
        let snapshot = try #require(SpotifyPlaybackSnapshot.parse(output))
        #expect(snapshot.track == SpotifyTrack(title: "Song", artist: "Artist", album: "Album", playerState: "playing", duration: 215, position: 61, uri: "spotify:track:abc"))
        #expect(snapshot.volume == 55)
        #expect(snapshot.hasTrack)
    }

    @Test func emptyTrackFallsBackToPlaceholders() throws {
        let snapshot = try #require(SpotifyPlaybackSnapshot.parse("\n\n\nstopped\n0\n0\n0\n"))
        #expect(snapshot.track.title == "Nothing playing")
        #expect(snapshot.track.artist == "Choose a track in Spotify")
        #expect(snapshot.track.uri == nil)
        #expect(!snapshot.hasTrack)
    }

    @Test func ignoresNonSpotifyURIAndMissingURIField() throws {
        #expect(try #require(SpotifyPlaybackSnapshot.parse("a\nb\nc\nplaying\n1000\n1\n1\nfile:x")).track.uri == nil)
        #expect(try #require(SpotifyPlaybackSnapshot.parse("a\nb\nc\nplaying\n1000\n1\n1")).track.uri == nil)
    }

    @Test(arguments: [
        "a\nb\nc\nplaying\n1000\n1",
        "a\nb\nc\nplaying\nx\n1\n1",
        "a\nb\nc\nplaying\n1000\nx\n1",
        "a\nb\nc\nplaying\n1000\n1\nx",
        "a\nb\nc\nplaying\n1000\n1\n101",
        "a\nb\nc\nplaying\ninf\n1\n1",
        "a\nb\nc\nplaying\n1000\nnan\n1",
        "a\nb\nc\nplaying\n-1000\n1\n1",
        "a\nb\nc\nplaying\n1e300\n1\n1",
    ])
    func rejectsMalformedOutput(_ output: String) {
        #expect(SpotifyPlaybackSnapshot.parse(output) == nil)
    }
}

@Suite struct SpotifyScriptsTests {
    @Test func playTrackBuildsContextClause() {
        #expect(SpotifyScripts.playTrack(uri: "spotify:track:1", inContext: "spotify:playlist:2")
            == #"tell application "Spotify" to play track "spotify:track:1" in context "spotify:playlist:2""#)
        #expect(SpotifyScripts.playTrack(uri: "spotify:track:1", inContext: nil)
            == #"tell application "Spotify" to play track "spotify:track:1""#)
    }

    @Test(arguments: [
        ("spotify:track:1\" & do shell script \"x", nil as String?),
        ("spotify:track:1", "spotify:playlist:\"bad"),
        ("https://open.spotify.com/track/1", nil),
        ("spotify:track:é", nil),
    ])
    func playTrackRejectsUnsafeURIs(uri: String, context: String?) {
        #expect(SpotifyScripts.playTrack(uri: uri, inContext: context) == nil)
    }

    @Test func setVolumeEmbedsValue() {
        #expect(SpotifyScripts.setVolume(37).contains("set sound volume to 37"))
    }
}

@Suite(.serialized) struct AppleScriptRunnerTests {
    @Test func returnsScriptValue() {
        #expect(AppleScriptRunner().run(#"return "hi""#) == .success("hi"))
    }

    @Test func emptyResultBecomesEmptyString() {
        #expect(AppleScriptRunner().run("set x to 1") == .success("1"))
        #expect(AppleScriptRunner().run("return {}") == .success(""))
    }

    @Test func reportsErrorNumber() {
        #expect(AppleScriptRunner().run(#"error "Not authorized" number -1743"#) == .failure("Not authorized (AppleScript error -1743)"))
    }

    @Test func reportsCompileErrors() {
        guard case .failure(let message) = AppleScriptRunner().run("this is not ( applescript") else {
            Issue.record("expected failure")
            return
        }
        #expect(!message.isEmpty)
    }
}

@MainActor
@Suite struct SpotifyControllerTests {
    @Test func refreshPublishesTrackAndVerifiesVolumeOnce() async {
        let spotify = SimulatedSpotify()
        let controller = SpotifyController(scripting: spotify.fake)
        await controller.refresh()
        #expect(controller.track.title == "Song")
        #expect(controller.track.position == 12)
        #expect(controller.volume == 40)
        #expect(controller.hasConnection)
        #expect(controller.errorMessage == nil)
        await controller.refresh()
        #expect(spotify.fake.sources.current.filter { $0 == SpotifyScripts.verifyVolumeControl }.count == 1)
    }

    @Test func unexpectedFormatIsReported() async {
        let fake = FakeScripting { _ in .success("garbage") }
        let controller = SpotifyController(scripting: fake)
        await controller.refresh()
        #expect(controller.errorMessage == "Spotify returned track information in an unexpected format.")
        #expect(!controller.hasConnection)
        #expect(!controller.needsAutomationPermission)
    }

    @Test func automationDenialSetsPermissionFlag() async {
        let fake = FakeScripting { _ in .failure("Not authorized to send Apple events to Spotify. (AppleScript error -1743)") }
        let controller = SpotifyController(scripting: fake)
        await controller.refresh()
        #expect(controller.needsAutomationPermission)
        #expect(!controller.hasConnection)
        // Repeating the same failure keeps the same state.
        await controller.refresh()
        #expect(controller.needsAutomationPermission)
    }

    @Test func volumeVerificationFailures() async {
        let spotify = SimulatedSpotify()
        spotify.fake.setHandler { source in
            source == SpotifyScripts.verifyVolumeControl ? .success("loud") : .success("a\nb\nc\nplaying\n1000\n1\n50\nspotify:track:x")
        }
        let controller = SpotifyController(scripting: spotify.fake)
        await controller.refresh()
        #expect(controller.errorMessage == "Spotify responded to track reads but did not confirm the volume control check.")

        spotify.fake.setHandler { source in
            source == SpotifyScripts.verifyVolumeControl ? .failure("volume denied") : .success("a\nb\nc\nplaying\n1000\n1\n50\nspotify:track:x")
        }
        await controller.refresh()
        #expect(controller.errorMessage == "volume denied")
        #expect(!controller.hasConnection)
    }

    @Test func transportCommandsSendScriptsAndRefresh() async {
        let spotify = SimulatedSpotify()
        let controller = SpotifyController(scripting: spotify.fake)
        await controller.playPause()
        #expect(controller.track.playerState == "paused")
        await controller.nextTrack()
        await controller.previousTrack()
        #expect(spotify.fake.commands == [SpotifyScripts.playPause, SpotifyScripts.nextTrack, SpotifyScripts.previousTrack])
        #expect(controller.hasConnection)
    }

    @Test func transportFailureIsRecorded() async {
        let fake = FakeScripting { _ in .failure("Spotify got an error") }
        let controller = SpotifyController(scripting: fake)
        await controller.nextTrack()
        #expect(controller.errorMessage == "Spotify got an error")
        #expect(fake.sources.current == [SpotifyScripts.nextTrack])
    }

    @Test func setVolumeClampsAndRecords() async {
        let spotify = SimulatedSpotify()
        let controller = SpotifyController(scripting: spotify.fake)
        await controller.setVolume(140.4)
        #expect(controller.volume == 100)
        #expect(spotify.state.current.volume == 100)
        await controller.setVolume(-3)
        #expect(controller.volume == 0)

        spotify.fake.setHandler { _ in .failure("nope") }
        await controller.setVolume(50)
        #expect(controller.volume == 0)
        #expect(controller.errorMessage == "nope")
    }

    @Test func playTrackOutcomes() async {
        let spotify = SimulatedSpotify()
        let controller = SpotifyController(scripting: spotify.fake)
        #expect(await controller.playTrack(uri: "spotify:track:zzz", inContext: "spotify:playlist:p") == nil)
        #expect(spotify.state.current.uri == "spotify:track:zzz")
        #expect(await controller.playTrack(uri: "bad uri", inContext: nil) == "This item has no playable Spotify URI.")

        spotify.fake.setHandler { _ in .failure("Track unavailable") }
        #expect(await controller.playTrack(uri: "spotify:track:zzz", inContext: nil) == "Track unavailable")
        #expect(controller.errorMessage == "Track unavailable")
    }

    @Test func concurrentRefreshIsSkippedWhileOneIsRunning() async {
        let gate = Locked(0)
        let fake = FakeScripting { _ in
            gate.withValue { $0 += 1 }
            Thread.sleep(forTimeInterval: 0.1)
            return .success("a\nb\nc\nplaying\n1000\n1\n50")
        }
        let controller = SpotifyController(scripting: fake)
        async let first: Void = controller.refresh()
        async let second: Void = controller.refresh()
        _ = await (first, second)
        #expect(fake.sources.current.filter { $0 == SpotifyScripts.snapshot }.count == 1)
    }

    @Test func pollingRefreshesUntilCancelled() async throws {
        let spotify = SimulatedSpotify()
        let controller = SpotifyController(scripting: spotify.fake, pollInterval: .milliseconds(10))
        let task = Task { await controller.startPolling() }
        defer { task.cancel() }
        for _ in 0..<100 {
            if spotify.fake.sources.current.filter({ $0 == SpotifyScripts.snapshot }).count >= 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        task.cancel()
        await task.value
        #expect(spotify.fake.sources.current.filter { $0 == SpotifyScripts.snapshot }.count >= 2)
    }
}
