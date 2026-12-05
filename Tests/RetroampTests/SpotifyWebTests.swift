import Foundation
import Testing
@testable import Retroamp

func playerJSON(contextType: String? = "playlist", contextURI: String? = "spotify:playlist:pl1", itemURI: String = "spotify:track:aaa", deviceID: String = "dev1") -> [String: Any] {
    var json: [String: Any] = ["device": ["id": deviceID, "name": "Mac"], "is_playing": true, "item": ["uri": itemURI]]
    if let contextURI { json["context"] = ["type": contextType as Any, "uri": contextURI] }
    return json
}

func trackRow(_ uri: String?, name: String? = "Song", local: Bool = false) -> [String: Any] {
    var item: [String: Any] = ["type": "track", "name": name ?? NSNull(), "duration_ms": 1000, "artists": [["name": "A"], ["name": "B"]]]
    if let uri { item["uri"] = uri }
    return ["is_local": local, "item": item]
}

func playlistJSON(rows: [[String: Any]], total: Int? = nil, next: String? = nil, legacy: Bool = false, snapshot: String = "s1") -> [String: Any] {
    var page: [String: Any] = ["items": rows, "total": total ?? rows.count]
    if let next { page["next"] = next }
    return ["name": "Mix", "owner": ["id": "owner1", "display_name": "Owner"], "collaborative": true, "snapshot_id": snapshot, legacy ? "tracks" : "items": page]
}

func tokenJSON(access: String = "access-2", refresh: String? = "refresh-2") -> [String: Any] {
    var json: [String: Any] = ["access_token": access, "expires_in": 3600, "scope": "user-read-playback-state user-modify-playback-state"]
    if let refresh { json["refresh_token"] = refresh }
    return json
}

@Suite struct PlaybackContextKindTests {
    @Test(arguments: [
        ("playlist", "spotify:playlist:abc", PlaybackContextKind.playlist(id: "abc"), "PLAYLIST"),
        ("playlist", "spotify:user:x", .other("playlist"), "PLAYLIST"),
        ("album", "spotify:album:1", .album, "ALBUM"),
        ("artist", "spotify:artist:1", .artist, "ARTIST"),
        ("collection", "spotify:user:u:collection", .likedSongs, "LIKED SONGS"),
        ("", "spotify:user:u:collection", .likedSongs, "LIKED SONGS"),
        ("show", "spotify:show:1", .show, "PODCAST SHOW"),
        ("audiobook", "spotify:audiobook:1", .other("audiobook"), "AUDIOBOOK"),
    ])
    func classifies(type: String, uri: String, kind: PlaybackContextKind, label: String) {
        let parsed = PlaybackContextKind(type: type, uri: uri)
        #expect(parsed == kind)
        #expect(parsed.label == label)
    }
}

@Suite struct SpotifyConfigurationTests {
    @Test func clientIDValidationAndStorage() {
        #expect(SpotifyWebConfiguration.isValidClientID(TestIDs.clientID))
        #expect(!SpotifyWebConfiguration.isValidClientID("short"))
        #expect(!SpotifyWebConfiguration.isValidClientID(String(repeating: "g", count: 32)))
        let defaults = isolatedDefaults()
        SpotifyWebConfiguration.storeClientID("abc", in: defaults)
        #expect(SpotifyWebConfiguration.storedClientID(in: defaults) == "abc")
        SpotifyWebConfiguration.storeClientID(nil, in: defaults)
        #expect(SpotifyWebConfiguration.storedClientID(in: defaults) == nil)
        #expect(SpotifyWebConfiguration.redirectURI == "http://127.0.0.1:43821/callback")
        #expect(SpotifyWebConfiguration.scopes.contains("playlist-read-private"))
        #expect(SpotifyWebConfiguration.dashboardURL.host == "developer.spotify.com")
    }

    @Test func base64URLAndRandomStrings() {
        #expect(Data([0xfb, 0xff, 0xfe]).base64URLEncoded == "-__-")
        let random = SpotifyAuthorizer.randomURLSafeString(byteCount: 32)
        #expect(random.count == 43)
        #expect(random != SpotifyAuthorizer.randomURLSafeString(byteCount: 32))
        #expect(!random.contains { "+/=".contains($0) })
    }

    @Test func tokenExpiry() {
        #expect(SpotifyTokens.expired.isExpiringSoon)
        #expect(!SpotifyTokens.valid().isExpiringSoon)
    }
}

@Suite(.serialized) struct KeychainTokenStoreTests {
    @Test func savesUpdatesLoadsAndDeletes() throws {
        let store = KeychainTokenStore(service: "com.retroamp.tests.\(UUID().uuidString)")
        defer { store.delete(clientID: TestIDs.clientID) }
        #expect(store.load(clientID: TestIDs.clientID) == nil)
        try store.save(.valid(access: "first"), clientID: TestIDs.clientID)
        #expect(store.load(clientID: TestIDs.clientID)?.accessToken == "first")
        try store.save(.valid(access: "second"), clientID: TestIDs.clientID)
        #expect(store.load(clientID: TestIDs.clientID)?.accessToken == "second")
        store.delete(clientID: TestIDs.clientID)
        #expect(store.load(clientID: TestIDs.clientID) == nil)
    }
}

@Suite struct SpotifyAuthorizerRefreshTests {
    @Test func refreshKeepsPreviousRefreshTokenWhenOmitted() async throws {
        let transport = FakeTransport { _ in .json(tokenJSON(refresh: nil)) }
        let authorizer = SpotifyAuthorizer(transport: transport)
        let tokens = try await authorizer.refresh(.expired, clientID: TestIDs.clientID)
        #expect(tokens.accessToken == "access-2")
        #expect(tokens.refreshToken == "refresh-1")
        let call = try #require(transport.calls.current.first)
        #expect(call.url.absoluteString == "https://accounts.spotify.com/api/token")
        #expect(call.headers["Content-Type"] == "application/x-www-form-urlencoded")
        let body = String(decoding: call.body ?? Data(), as: UTF8.self)
        #expect(body.contains("grant_type=refresh_token"))
        #expect(body.contains("client_id=\(TestIDs.clientID)"))
    }

    @Test func refreshErrors() async {
        await #expect(throws: SpotifyWebError(kind: .notAuthorized, message: "Spotify rejected the authorization: Refresh token revoked.")) {
            try await SpotifyAuthorizer(transport: FakeTransport { _ in .json(["error": "invalid_grant", "error_description": "Refresh token revoked"], status: 400) })
                .refresh(.expired, clientID: TestIDs.clientID)
        }
        await #expect(throws: SpotifyWebError(kind: .notAuthorized, message: "Spotify rejected the authorization: HTTP 500.")) {
            try await SpotifyAuthorizer(transport: FakeTransport { _ in .empty(500) }).refresh(.expired, clientID: TestIDs.clientID)
        }
        await #expect(throws: SpotifyWebError(kind: .invalidResponse, message: "Spotify returned an unexpected token response.")) {
            try await SpotifyAuthorizer(transport: FakeTransport { _ in .json(["nope": 1]) }).refresh(.expired, clientID: TestIDs.clientID)
        }
        await #expect(throws: SpotifyWebError(kind: .invalidResponse, message: "Spotify accounts returned an invalid response.")) {
            try await SpotifyAuthorizer(transport: NonHTTPTransport()).refresh(.expired, clientID: TestIDs.clientID)
        }
        do {
            _ = try await SpotifyAuthorizer(transport: FakeTransport { _ in throw URLError(.notConnectedToInternet) }).refresh(.expired, clientID: TestIDs.clientID)
            Issue.record("expected failure")
        } catch let error as SpotifyWebError {
            #expect(error.kind == .network)
            #expect(error.message.hasPrefix("Could not reach Spotify accounts"))
        } catch {
            Issue.record("unexpected \(error)")
        }
    }
}

/// Drives the real loopback server: the "browser" follows Spotify's redirect with the given query.
@Suite(.serialized) struct SpotifyAuthorizerLoopbackTests {
    static let nextPort = Locked<UInt16>(43_950)

    func authorizer(transport: HTTPTransport, timeout: TimeInterval = 10, redirect: @escaping @Sendable (_ state: String) -> String?) -> SpotifyAuthorizer {
        let port = Self.nextPort.withValue { p -> UInt16 in p += 1; return p }
        return SpotifyAuthorizer(transport: transport, port: port, callbackTimeout: timeout) { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let state = items.first { $0.name == "state" }?.value ?? ""
            let redirectURI = items.first { $0.name == "redirect_uri" }?.value ?? ""
            guard let query = redirect(state) else { return }
            Task.detached {
                _ = try? await URLSession.shared.data(from: URL(string: "\(redirectURI)?\(query)")!)
            }
        }
    }

    @Test func fullPKCEFlowExchangesCode() async throws {
        let transport = FakeTransport { _ in .json(tokenJSON()) }
        let requestedURL = Locked<URL?>(nil)
        var auth = authorizer(transport: transport) { "code=the-code&state=\($0)" }
        let open = auth.openURL
        auth.openURL = { url in requestedURL.withValue { $0 = url }; await open(url) }
        let tokens = try await auth.authorize(clientID: TestIDs.clientID)
        #expect(tokens.accessToken == "access-2")
        let query = try #require(requestedURL.current.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems })
        #expect(query.first { $0.name == "code_challenge_method" }?.value == "S256")
        #expect(query.first { $0.name == "scope" }?.value == SpotifyWebConfiguration.scopes.joined(separator: " "))
        let body = String(decoding: transport.calls.current.first?.body ?? Data(), as: UTF8.self)
        #expect(body.contains("code=the-code"))
        #expect(body.contains("code_verifier="))
    }

    @Test func rejectsMismatchedState() async {
        await #expect(throws: SpotifyWebError(kind: .authorizationFailed, message: "Spotify authorization was rejected: the response did not match this request.")) {
            try await authorizer(transport: FakeTransport { _ in .json(tokenJSON()) }) { _ in "code=x&state=forged" }.authorize(clientID: TestIDs.clientID)
        }
    }

    @Test func reportsDeclinedAccessAndOtherErrors() async {
        await #expect(throws: SpotifyWebError(kind: .authorizationFailed, message: "Spotify authorization failed: you declined access.")) {
            try await authorizer(transport: FakeTransport { _ in .empty(500) }) { "error=access_denied&state=\($0)" }.authorize(clientID: TestIDs.clientID)
        }
        await #expect(throws: SpotifyWebError(kind: .authorizationFailed, message: "Spotify authorization failed: server_error.")) {
            try await authorizer(transport: FakeTransport { _ in .empty(500) }) { "error=server_error&state=\($0)" }.authorize(clientID: TestIDs.clientID)
        }
        await #expect(throws: SpotifyWebError(kind: .authorizationFailed, message: "Spotify authorization did not return a code.")) {
            try await authorizer(transport: FakeTransport { _ in .empty(500) }) { "state=\($0)" }.authorize(clientID: TestIDs.clientID)
        }
    }

    @Test func timesOutWithoutCallback() async {
        await #expect(throws: SpotifyWebError(kind: .authorizationFailed, message: "Timed out waiting for Spotify authorization in the browser.")) {
            try await authorizer(transport: FakeTransport { _ in .empty(500) }, timeout: 0.2) { _ in nil }.authorize(clientID: TestIDs.clientID)
        }
    }

    @Test func serverAnswers404ForOtherPathsAndFailsOnBusyPort() async throws {
        let port = Self.nextPort.withValue { p -> UInt16 in p += 1; return p }
        let server = LoopbackCallbackServer(port: port)
        try await server.start()
        let (_, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/favicon.ico")!)
        #expect((response as? HTTPURLResponse)?.statusCode == 404)

        let clash = LoopbackCallbackServer(port: port)
        await #expect(throws: SpotifyWebError.self) { try await clash.start() }

        // A callback that arrives before anyone waits is delivered later.
        let (body, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/callback?code=c&state=s")!)
        #expect(String(decoding: body, as: UTF8.self).contains("You can close this tab"))
        let values = try await server.waitForCallback(timeout: 5)
        #expect(values == ["code": "c", "state": "s"])
    }
}

@Suite struct SpotifyWebClientTests {
    func client(tokens: SpotifyTokens? = .valid(), _ handler: @escaping @Sendable (HTTPCall) throws -> StubResponse) -> (SpotifyWebClient, FakeTransport, InMemoryTokenStore) {
        let transport = FakeTransport(handler)
        let store = InMemoryTokenStore()
        if let tokens { try! store.save(tokens, clientID: TestIDs.clientID) }
        return (SpotifyWebClient(clientID: TestIDs.clientID, transport: transport, tokenStore: store), transport, store)
    }

    @Test func readsPlayerState() async throws {
        let (client, transport, _) = client { _ in .json(playerJSON()) }
        let state = try #require(try await client.playerState())
        #expect(state == PlayerContextState(deviceID: "dev1", deviceName: "Mac", isPlaying: true, itemURI: "spotify:track:aaa", contextKind: .playlist(id: "pl1"), contextURI: "spotify:playlist:pl1"))
        #expect(transport.calls.current.first?.headers["Authorization"] == "Bearer access-1")
        #expect(await client.isAuthorized)
        #expect(await client.canControlPlayback)
    }

    @Test func noActiveDeviceAndNoContext() async throws {
        #expect(try await client { _ in .empty(204) }.0.playerState() == nil)
        let state = try await client { _ in .json(playerJSON(contextURI: nil)) }.0.playerState()
        #expect(state?.contextKind == nil)
    }

    @Test func unauthorizedClientThrows() async {
        let (client, _, _) = client(tokens: nil) { _ in .empty(200) }
        #expect(await !client.isAuthorized)
        #expect(await !client.canControlPlayback)
        await #expect(throws: SpotifyWebError(kind: .notAuthorized, message: "Spotify Web API is not authorized.")) {
            try await client.playerState()
        }
    }

    @Test func refreshesExpiredTokensBeforeRequest() async throws {
        let (client, transport, store) = client(tokens: .expired) { call in
            call.url.host == "accounts.spotify.com" ? .json(tokenJSON()) : .json(playerJSON())
        }
        _ = try await client.playerState()
        #expect(transport.calls.current.last?.headers["Authorization"] == "Bearer access-2")
        #expect(store.load(clientID: TestIDs.clientID)?.accessToken == "access-2")
    }

    @Test func retriesOnceAfter401() async throws {
        let count = Locked(0)
        let (client, transport, _) = client { call in
            if call.url.host == "accounts.spotify.com" { return .json(tokenJSON()) }
            return count.withValue { $0 += 1; return $0 } == 1 ? .empty(401) : .json(playerJSON())
        }
        _ = try await client.playerState()
        #expect(transport.calls.current.map(\.url.host) == ["api.spotify.com", "accounts.spotify.com", "api.spotify.com"])

        let (always401, _, _) = self.client { call in call.url.host == "accounts.spotify.com" ? .json(tokenJSON()) : .empty(401) }
        await #expect(throws: SpotifyWebError(kind: .notAuthorized, message: "Spotify authorization expired. Connect again.")) {
            try await always401.playerState()
        }
    }

    @Test func revokedRefreshSignsOut() async {
        let (client, _, store) = client(tokens: .expired) { _ in .json(["error": "invalid_grant"], status: 400) }
        await #expect(throws: SpotifyWebError(kind: .notAuthorized, message: "Spotify authorization was revoked or expired. Connect again.")) {
            try await client.playerState()
        }
        #expect(await !client.isAuthorized)
        #expect(store.load(clientID: TestIDs.clientID) == nil)
    }

    @Test func refreshNetworkErrorKeepsTokens() async {
        let (client, _, _) = client(tokens: .expired) { _ in throw URLError(.timedOut) }
        await #expect(throws: SpotifyWebError.self) { try await client.playerState() }
        #expect(await client.isAuthorized)
    }

    @Test(arguments: [
        (StubResponse.json(["error": ["status": 403, "message": "Player command failed", "reason": "PREMIUM_REQUIRED"]], status: 403), SpotifyWebError(kind: .forbidden, message: "Spotify: Player command failed (Premium required)")),
        (.empty(403), SpotifyWebError(kind: .forbidden, message: "Spotify denied access (HTTP 403).")),
        (.json(["error": ["status": 404, "message": "Not found"]], status: 404), SpotifyWebError(kind: .notFound, message: "Spotify: Not found")),
        (.empty(404), SpotifyWebError(kind: .notFound, message: "Spotify could not find this resource (HTTP 404).")),
        (StubResponse(status: 429, body: Data(), headers: ["Retry-After": "7"]), SpotifyWebError(kind: .rateLimited(retryAfter: 7), message: "Spotify rate limit reached; retrying in 7s.")),
        (.empty(429), SpotifyWebError(kind: .rateLimited(retryAfter: 30), message: "Spotify rate limit reached; retrying in 30s.")),
        (.empty(503), SpotifyWebError(kind: .server, message: "Spotify Web API is unavailable (HTTP 503).")),
        (.json(["error": ["message": ""]], status: 418), SpotifyWebError(kind: .invalidResponse, message: "Spotify Web API returned HTTP 418.")),
        (.json(["error": ["message": "Bad request"]], status: 400), SpotifyWebError(kind: .invalidResponse, message: "Spotify: Bad request")),
        (StubResponse(status: 200, body: Data("not json".utf8)), SpotifyWebError(kind: .invalidResponse, message: "Spotify Web API returned data in an unexpected format.")),
    ])
    func mapsHTTPErrors(response: StubResponse, expected: SpotifyWebError) async {
        let (client, _, _) = client { _ in response }
        await #expect(throws: expected) { try await client.playerState() }
    }

    @Test func transportFailures() async {
        do {
            _ = try await client { _ in throw URLError(.notConnectedToInternet) }.0.playerState()
            Issue.record("expected failure")
        } catch let error as SpotifyWebError {
            #expect(error.kind == .network)
        } catch {
            Issue.record("unexpected \(error)")
        }
        let store = InMemoryTokenStore()
        try? store.save(.valid(), clientID: TestIDs.clientID)
        let client = SpotifyWebClient(clientID: TestIDs.clientID, transport: NonHTTPTransport(), tokenStore: store)
        await #expect(throws: SpotifyWebError(kind: .invalidResponse, message: "Spotify Web API returned an invalid response.")) {
            try await client.playerState()
        }
    }

    @Test func startPlaybackSendsContextAndPosition() async throws {
        let (client, transport, _) = client { _ in .empty(204) }
        try await client.startPlayback(contextURI: "spotify:playlist:pl1", position: 4, deviceID: "dev1")
        try await client.startPlayback(contextURI: "spotify:playlist:pl1", position: 0, deviceID: nil)
        let calls = transport.calls.current
        #expect(calls[0].method == "PUT")
        #expect(calls[0].url.query == "device_id=dev1")
        #expect(calls[1].url.query == nil)
        #expect(calls[0].headers["Content-Type"] == "application/json")
        let body = try JSONSerialization.jsonObject(with: calls[0].body!) as! [String: Any]
        #expect(body["context_uri"] as? String == "spotify:playlist:pl1")
        #expect((body["offset"] as? [String: Int])?["position"] == 4)
    }

    @Test func loadsPlaylistAcrossPagesAndKinds() async throws {
        let (client, transport, _) = client { call in
            if call.url.path == "/v1/playlists/pl1" {
                return .json(playlistJSON(rows: [trackRow("spotify:track:1"), trackRow(nil, name: ""), trackRow("spotify:local:x", local: true)], total: 4, next: "https://api.spotify.com/v1/playlists/pl1/items?offset=3"))
            }
            return .json(["items": [["item": ["type": "episode", "uri": "spotify:episode:e", "name": "Ep", "show": ["name": "Pod"]]]], "total": 4])
        }
        let playlist = try await client.playlist(id: "pl1")
        #expect(playlist.name == "Mix")
        #expect(playlist.ownerName == "Owner")
        #expect(playlist.isCollaborative)
        #expect(playlist.snapshotID == "s1")
        #expect(playlist.total == 4)
        #expect(!playlist.isTruncated)
        let entries = try #require(playlist.entries)
        #expect(entries.map(\.id) == [0, 1, 2, 3])
        #expect(entries[0].subtitle == "A, B")
        #expect(entries[1].title == "Unavailable item")
        #expect(entries[1].uri == nil)
        #expect(entries[2].isLocal)
        #expect(entries[3].isEpisode)
        #expect(entries[3].subtitle == "Pod")
        #expect(transport.calls.current.count == 2)
    }

    @Test func playlistLegacyFieldMetadataOnlyAndFallbacks() async throws {
        let legacy = try await client { _ in .json(playlistJSON(rows: [["track": ["uri": "spotify:track:1", "name": "Old", "type": "episode"]]], legacy: true)) }.0.playlist(id: "pl1")
        #expect(legacy.entries?.first?.title == "Old")
        #expect(legacy.entries?.first?.subtitle == "Podcast episode")

        let metadataOnly = try await client { _ in .json(["name": NSNull(), "owner": ["id": "o"]]) }.0.playlist(id: "pl1")
        #expect(metadataOnly.entries == nil)
        #expect(metadataOnly.name == "Untitled playlist")
        #expect(metadataOnly.ownerName == "o")

        let noOwner = try await client { _ in .json([:]) }.0.playlist(id: "pl1")
        #expect(noOwner.ownerName == "unknown owner")
    }

    @Test func stopsAtEntryCapAndForeignHosts() async throws {
        let body = StubResponse.json(playlistJSON(rows: (0..<SpotifyWebClient.maximumEntries + 5).map { trackRow("spotify:track:\($0)") }, total: 2000, next: "https://api.spotify.com/next"))
        let capped = try await client { _ in body }.0.playlist(id: "pl1")
        #expect(capped.entries?.count == SpotifyWebClient.maximumEntries)
        #expect(capped.isTruncated)

        let (client, transport, _) = client { _ in .json(playlistJSON(rows: [trackRow("spotify:track:1")], total: 3, next: "https://evil.example/steal")) }
        let foreign = try await client.playlist(id: "pl1")
        #expect(transport.calls.current.count == 1)
        #expect(foreign.isTruncated)
    }

    @Test func rejectsInvalidPlaylistID() async {
        await #expect(throws: SpotifyWebError(kind: .invalidResponse, message: "Spotify reported an invalid playlist ID.")) {
            try await client { _ in .empty(200) }.0.playlist(id: "../me")
        }
    }

    @Test func authorizeStoresTokensAndSignOutDeletes() async throws {
        let store = InMemoryTokenStore()
        let transport = FakeTransport { _ in .json(tokenJSON()) }
        let port = SpotifyAuthorizerLoopbackTests.nextPort.withValue { p -> UInt16 in p += 1; return p }
        let authorizer = SpotifyAuthorizer(transport: transport, port: port, callbackTimeout: 10) { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let state = items.first { $0.name == "state" }?.value ?? ""
            Task.detached { _ = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/callback?code=c&state=\(state)")!) }
        }
        let client = SpotifyWebClient(clientID: TestIDs.clientID, transport: transport, tokenStore: store, authorizer: authorizer)
        try await client.authorize()
        #expect(store.load(clientID: TestIDs.clientID)?.accessToken == "access-2")
        await client.signOut()
        #expect(store.load(clientID: TestIDs.clientID) == nil)
        #expect(await !client.isAuthorized)
    }
}
