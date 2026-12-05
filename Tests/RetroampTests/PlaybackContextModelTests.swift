import Foundation
import Testing
@testable import Retroamp

/// In-memory Spotify Web API whose responses tests change between steps.
final class FakeSpotifyWeb: @unchecked Sendable {
    struct State {
        var player: StubResponse = .json(playerJSON())
        var playlist: StubResponse = .json(playlistJSON(rows: [trackRow("spotify:track:aaa", name: "First"), trackRow("spotify:track:bbb", name: "Second"), trackRow("spotify:track:aaa", name: "First again"), trackRow(nil, name: "Gone"), trackRow("spotify:local:l", name: "Local", local: true)]))
        var play: StubResponse = .empty(204)
        var token: StubResponse = .json(tokenJSON())
        /// Applied to the simulated local player when the Web API starts playback.
        var onPlay: (@Sendable (Int) -> Void)?
    }

    let state = Locked(State())
    let store = InMemoryTokenStore()
    lazy var transport = FakeTransport { [state] call in
        let s = state.current
        switch call.url.path {
        case "/api/token": return s.token
        case "/v1/me/player": return s.player
        case "/v1/me/player/play":
            if s.play.status == 204, let body = call.body,
               let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let position = (json["offset"] as? [String: Int])?["position"] {
                s.onPlay?(position)
            }
            return s.play
        default: return s.playlist
        }
    }

    init(tokens: SpotifyTokens? = .valid()) {
        if let tokens { try! store.save(tokens, clientID: TestIDs.clientID) }
    }

    @MainActor
    func model(defaults: UserDefaults = isolatedDefaults(), clientID: String? = TestIDs.clientID, authorizer: SpotifyAuthorizer? = nil) -> PlaybackContextModel {
        SpotifyWebConfiguration.storeClientID(clientID, in: defaults)
        let transport = transport
        let store = store
        return PlaybackContextModel(
            defaults: defaults,
            tokenStore: store,
            makeClient: { SpotifyWebClient(clientID: $0, transport: transport, tokenStore: store, authorizer: authorizer) },
            pollInterval: .milliseconds(10),
            confirmationInterval: .milliseconds(1)
        )
    }
}

@MainActor
@Suite struct PlaybackContextModelTests {
    @Test func configurationStates() {
        let web = FakeSpotifyWeb(tokens: nil)
        let defaults = isolatedDefaults()
        let model = web.model(defaults: defaults, clientID: nil)
        #expect(model.status == .notConfigured)
        #expect(!model.isConnected)
        model.configure(clientID: "  not-valid ")
        #expect(model.status == .notConfigured)
        #expect(model.clientID == "not-valid")
        model.configure(clientID: " \(TestIDs.clientID)\n")
        #expect(model.status == .notConnected)
        #expect(SpotifyWebConfiguration.storedClientID(in: defaults) == TestIDs.clientID)
        try? web.store.save(.valid(), clientID: TestIDs.clientID)
        model.configure(clientID: TestIDs.clientID)
        #expect(model.status == .loading)
        #expect(model.isConnected)
        // Switching Client IDs forgets the previous app's tokens.
        model.configure(clientID: nil)
        #expect(web.store.load(clientID: TestIDs.clientID) == nil)
        #expect(model.status == .notConfigured)
    }

    @Test func refreshLoadsPlaylistContext() async throws {
        let web = FakeSpotifyWeb()
        let model = web.model()
        await model.refresh(force: false)
        #expect(model.status == .ready)
        #expect(model.player?.contextKind == .playlist(id: "pl1"))
        #expect(model.playlist?.entries?.count == 5)
        #expect(model.playlistNotice == nil)
        // Same playlist: not reloaded unless forced.
        await model.refresh(force: false)
        #expect(web.transport.calls(to: "/v1/playlists/pl1").count == 1)
        await model.refresh(force: true)
        #expect(web.transport.calls(to: "/v1/playlists/pl1").count == 2)
    }

    @Test func nonPlaylistContextsAndNoDevice() async {
        let web = FakeSpotifyWeb()
        let model = web.model()
        web.state.withValue { $0.player = .json(playerJSON(contextType: "album", contextURI: "spotify:album:1")) }
        await model.refresh(force: false)
        #expect(model.status == .ready)
        #expect(model.player?.contextKind == .album)
        #expect(model.playlist == nil)
        web.state.withValue { $0.player = .empty(204) }
        await model.refresh(force: false)
        #expect(model.status == .noActiveDevice)
        #expect(model.player == nil)
    }

    @Test func playlistNotices() async {
        let web = FakeSpotifyWeb()
        let model = web.model()
        web.state.withValue { $0.playlist = .json(["name": "Theirs", "owner": ["id": "x"]]) }
        await model.refresh(force: true)
        #expect(model.playlist?.entries == nil)
        #expect(model.playlistNotice?.contains("only metadata") == true)

        web.state.withValue { $0.playlist = .json(playlistJSON(rows: [trackRow("spotify:track:1")], total: 1500)) }
        await model.refresh(force: true)
        #expect(model.playlistNotice == "Showing the first 1000 of 1500 items.")

        web.state.withValue { $0.playlist = .empty(404) }
        await model.refresh(force: true)
        #expect(model.playlist == nil)
        #expect(model.playlistNotice?.contains("doesn't expose this playlist") == true)
        #expect(model.status == .ready)

        web.state.withValue { $0.playlist = .empty(403) }
        await model.refresh(force: true)
        #expect(model.playlistNotice == "Spotify denied access to this playlist's items. Spotify denied access (HTTP 403).")

        web.state.withValue { $0.playlist = .empty(500) }
        await model.refresh(force: true)
        #expect(model.playlistNotice == "Spotify Web API is unavailable (HTTP 500).")

        web.state.withValue { $0.playlist = StubResponse(status: 429, body: Data(), headers: ["Retry-After": "60"]) }
        await model.refresh(force: true)
        #expect(model.status == .failed("Spotify rate limit reached; retrying in 60s."))
        // Rate limiting suppresses unforced refreshes.
        let before = web.transport.calls.current.count
        await model.refresh(force: false)
        #expect(web.transport.calls.current.count == before)
    }

    @Test func playerErrorsMapToStatus() async {
        let web = FakeSpotifyWeb()
        let model = web.model()
        web.state.withValue { $0.player = .empty(403) }
        await model.refresh(force: true)
        #expect(model.status == .failed("Spotify denied access (HTTP 403). In development mode, your Spotify account must be added under User Management, and the app owner needs Premium."))
        web.state.withValue { $0.player = .empty(502) }
        await model.refresh(force: true)
        #expect(model.status == .failed("Spotify Web API is unavailable (HTTP 502)."))
        web.state.withValue {
            $0.player = .empty(401)
            $0.token = .json(["error": "invalid_grant"], status: 400)
        }
        await model.refresh(force: true)
        #expect(model.status == .notConnected)
        #expect(model.playlistNotice == "Spotify authorization was revoked or expired. Connect again.")
    }

    @Test func connectAndDisconnect() async {
        let web = FakeSpotifyWeb(tokens: nil)
        let failing = SpotifyAuthorizer(transport: web.transport, port: 1, callbackTimeout: 1) { _ in }
        let model = web.model(authorizer: failing)
        #expect(model.status == .notConnected)
        await model.connect()
        #expect(model.status == .notConnected)
        #expect(model.playlistNotice?.isEmpty == false)

        web.state.withValue { $0.token = .json(tokenJSON()) }
        let port = SpotifyAuthorizerLoopbackTests.nextPort.withValue { p -> UInt16 in p += 1; return p }
        let working = SpotifyAuthorizer(transport: web.transport, port: port, callbackTimeout: 10) { url in
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
            Task.detached { _ = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/callback?code=c&state=\(state)")!) }
        }
        let connected = web.model(authorizer: working)
        await connected.connect()
        #expect(connected.status == .ready)
        #expect(connected.playlist != nil)
        await connected.disconnect()
        #expect(connected.status == .notConnected)
        #expect(connected.player == nil)

        let unconfigured = web.model(clientID: nil)
        await unconfigured.connect()
        await unconfigured.disconnect()
        #expect(unconfigured.status == .notConfigured)
    }

    @Test func connectFailureWhileStillAuthorizedShowsError() async {
        let web = FakeSpotifyWeb()
        let failing = SpotifyAuthorizer(transport: web.transport, port: 1, callbackTimeout: 1) { _ in }
        let model = web.model(authorizer: failing)
        await model.connect()
        guard case .failed = model.status else {
            Issue.record("expected failure, got \(model.status)")
            return
        }
    }

    @Test func runRefreshesWhenLocalTrackChanges() async throws {
        let web = FakeSpotifyWeb()
        let model = web.model()
        var uri = "spotify:track:aaa"
        let task = Task { await model.run { uri } }
        try await Task.sleep(for: .milliseconds(60))
        uri = "spotify:track:bbb"
        try await Task.sleep(for: .milliseconds(60))
        task.cancel()
        await task.value
        #expect(web.transport.calls(to: "/v1/me/player").count == 2)
    }
}

@MainActor
@Suite struct PlaylistPlaybackTests {
    func setUp(scope: String = "user-read-playback-state user-modify-playback-state") async -> (FakeSpotifyWeb, PlaybackContextModel, SimulatedSpotify, SpotifyController) {
        let web = FakeSpotifyWeb(tokens: .valid(scope: scope))
        let local = SimulatedSpotify()
        web.state.withValue { state in
            state.onPlay = { position in
                let uris = ["spotify:track:aaa", "spotify:track:bbb", "spotify:track:aaa"]
                local.state.withValue { $0.uri = uris[position] }
            }
        }
        let model = web.model()
        await model.refresh(force: true)
        let controller = SpotifyController(scripting: local.fake)
        await controller.refresh()
        return (web, model, local, controller)
    }

    func entry(_ model: PlaybackContextModel, _ index: Int) -> PlaylistEntry { model.playlist!.entries![index] }

    @Test func exactPositionViaWebAPI() async {
        let (web, model, local, controller) = await setUp()
        await model.play(entry(model, 2), using: controller)
        #expect(model.playRequest?.phase == .playing("Playing item 3 in this playlist."))
        #expect(model.selectedEntryID == 2)
        #expect(web.transport.calls(to: "/v1/me/player/play").first?.url.query == "device_id=dev1")
        #expect(!local.fake.commands.contains { $0.contains("play track") })
        #expect(model.playRequest?.displayText == "▶ Playing item 3 in this playlist.")
        #expect(model.playRequest?.isFailure == false)
    }

    @Test func premiumRequiredFallsBackToLocalAndRemembers() async {
        let (web, model, local, controller) = await setUp()
        web.state.withValue { $0.play = .json(["error": ["message": "Player command failed", "reason": "PREMIUM_REQUIRED"]], status: 403) }
        await model.play(entry(model, 0), using: controller)
        guard case .playing(let message) = model.playRequest?.phase else {
            Issue.record("expected playing")
            return
        }
        #expect(message.contains("appears 2 times"))
        #expect(message.contains("Premium required"))
        #expect(model.selectedEntryID == nil)
        #expect(local.fake.commands.last == SpotifyScripts.playTrack(uri: "spotify:track:aaa", inContext: "spotify:playlist:pl1"))

        await model.play(entry(model, 2), using: controller)
        #expect(web.transport.calls(to: "/v1/me/player/play").count == 1)
        guard case .playing(let second) = model.playRequest?.phase else { return }
        #expect(second.hasSuffix("Exact-position playback requires Spotify Premium."))
    }

    @Test func otherWebFailuresFallBack() async {
        let (web, model, _, controller) = await setUp()
        web.state.withValue { $0.play = .empty(500) }
        await model.play(entry(model, 1), using: controller)
        #expect(model.playRequest?.phase == .playing("Playing in this playlist via local Spotify."))
        #expect(model.selectedEntryID == 1)
    }

    @Test func missingScopeExplainsReconnect() async {
        let (_, model, _, controller) = await setUp(scope: "user-read-playback-state")
        await model.play(entry(model, 0), using: controller)
        guard case .playing(let message) = model.playRequest?.phase else { return }
        #expect(message.hasSuffix("Reconnect the Web API to allow exact-position playback."))
    }

    @Test func otherDeviceUsesLocalSpotify() async {
        let (web, model, local, controller) = await setUp()
        local.state.withValue { $0.uri = "spotify:track:zzz" }
        await controller.refresh()
        await model.play(entry(model, 0), using: controller)
        #expect(web.transport.calls(to: "/v1/me/player/play").isEmpty)
        guard case .playing(let message) = model.playRequest?.phase else { return }
        #expect(message.hasSuffix("The Web API's active device isn't this Mac."))
    }

    @Test func unplayableEntries() async {
        let (_, model, _, controller) = await setUp()
        await model.play(entry(model, 3), using: controller)
        #expect(model.playRequest?.phase == .failed("This item is unavailable on Spotify and can't be played."))
        await model.play(entry(model, 4), using: controller)
        #expect(model.playRequest?.phase == .failed("Local files can't be started from Retroamp. Play them in Spotify."))
        #expect(model.playRequest?.isFailure == true)
        #expect(model.playRequest?.displayText.hasPrefix("⚠ ") == true)
        // Entries that aren't in the loaded playlist are ignored.
        let stranger = PlaylistEntry(id: 99, uri: "spotify:track:q", title: "Q", subtitle: "", durationMs: nil, isLocal: false, isEpisode: false)
        await model.play(stranger, using: controller)
        #expect(model.playRequest?.entryID == 4)
    }

    @Test func localFailureAndSubstitutedTrack() async {
        let (web, model, local, controller) = await setUp(scope: "user-read-playback-state")
        local.fake.setHandler { $0.contains("play track") ? .failure("Spotify is not running") : .success("") }
        await model.play(entry(model, 1), using: controller)
        #expect(model.playRequest?.phase == .failed("Spotify couldn't start “Second”: Spotify is not running"))

        let (_, model2, local2, controller2) = await setUp(scope: "user-read-playback-state")
        local2.state.withValue { $0.substitute = "spotify:track:other" }
        await model2.play(entry(model2, 1), using: controller2)
        guard case .failed(let message) = model2.playRequest?.phase else {
            Issue.record("expected failure")
            return
        }
        #expect(message.hasSuffix("The song may be unavailable for your account or region."))
        #expect(model2.selectedEntryID == nil)

        let (web3, model3, _, controller3) = await setUp()
        web3.state.withValue { $0.onPlay = nil }
        await model3.play(entry(model3, 1), using: controller3)
        guard case .failed(let stale) = model3.playRequest?.phase else { return }
        #expect(stale.hasSuffix("choose REFRESH."))
        _ = web
    }

    @Test func playlistChangeClearsSelection() async {
        let (web, model, _, controller) = await setUp()
        await model.play(entry(model, 1), using: controller)
        #expect(model.selectedEntryID == 1)
        web.state.withValue { $0.playlist = .json(playlistJSON(rows: [trackRow("spotify:track:bbb")], snapshot: "s2")) }
        await model.refresh(force: true)
        #expect(model.selectedEntryID == nil)
        #expect(model.playRequest == nil)
    }
}
