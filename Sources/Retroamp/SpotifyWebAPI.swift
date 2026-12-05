import Foundation

enum PlaybackContextKind: Equatable, Sendable {
    case playlist(id: String)
    case album
    case artist
    case likedSongs
    case show
    case other(String)

    init(type: String, uri: String) {
        let parts = uri.split(separator: ":").map(String.init)
        switch type {
        case "playlist" where parts.count >= 3 && parts[1] == "playlist":
            self = .playlist(id: parts[2])
        case "album": self = .album
        case "artist": self = .artist
        case "collection": self = .likedSongs
        case "show": self = .show
        default:
            self = uri.hasSuffix(":collection") ? .likedSongs : .other(type)
        }
    }

    var label: String {
        switch self {
        case .playlist: "PLAYLIST"
        case .album: "ALBUM"
        case .artist: "ARTIST"
        case .likedSongs: "LIKED SONGS"
        case .show: "PODCAST SHOW"
        case .other(let type): type.uppercased()
        }
    }
}

struct PlayerContextState: Equatable, Sendable {
    var deviceID: String?
    var deviceName: String?
    var isPlaying: Bool
    var itemURI: String?
    var contextKind: PlaybackContextKind?
    var contextURI: String?
}

struct PlaylistEntry: Identifiable, Equatable, Sendable {
    let id: Int
    let uri: String?
    let title: String
    let subtitle: String
    let durationMs: Int?
    let isLocal: Bool
    let isEpisode: Bool
}

struct PlaylistSnapshot: Equatable, Sendable {
    let id: String
    let name: String
    let ownerName: String
    let isCollaborative: Bool
    let snapshotID: String?
    /// nil when Spotify returned metadata only (playlist not owned by or shared with the user).
    var entries: [PlaylistEntry]?
    var total: Int?
    var isTruncated: Bool
}

actor SpotifyWebClient {
    static let maximumEntries = 1000

    let clientID: String
    private var tokens: SpotifyTokens?
    private let transport: HTTPTransport
    private let tokenStore: SpotifyTokenStoring
    private let authorizer: SpotifyAuthorizer

    init(
        clientID: String,
        transport: HTTPTransport = URLSessionTransport(),
        tokenStore: SpotifyTokenStoring = KeychainTokenStore(),
        authorizer: SpotifyAuthorizer? = nil
    ) {
        self.clientID = clientID
        self.transport = transport
        self.tokenStore = tokenStore
        self.authorizer = authorizer ?? SpotifyAuthorizer(transport: transport)
        tokens = tokenStore.load(clientID: clientID)
    }

    var isAuthorized: Bool { tokens != nil }

    func authorize() async throws {
        let newTokens = try await authorizer.authorize(clientID: clientID)
        try tokenStore.save(newTokens, clientID: clientID)
        tokens = newTokens
    }

    func signOut() {
        tokenStore.delete(clientID: clientID)
        tokens = nil
    }

    /// Returns nil when Spotify reports no active playback device (HTTP 204).
    func playerState() async throws -> PlayerContextState? {
        let (status, data) = try await get(URL(string: "https://api.spotify.com/v1/me/player?additional_types=episode")!)
        if status == 204 || data.isEmpty { return nil }

        struct Response: Decodable {
            struct Device: Decodable { let id: String?; let name: String? }
            struct Context: Decodable { let type: String?; let uri: String? }
            struct Item: Decodable { let uri: String? }
            let device: Device?
            let is_playing: Bool?
            let context: Context?
            let item: Item?
        }
        let response = try decode(Response.self, from: data)
        let kind = response.context.flatMap { context in
            context.uri.map { PlaybackContextKind(type: context.type ?? "", uri: $0) }
        }
        return PlayerContextState(
            deviceID: response.device?.id,
            deviceName: response.device?.name,
            isPlaying: response.is_playing ?? false,
            itemURI: response.item?.uri,
            contextKind: kind,
            contextURI: response.context?.uri
        )
    }

    var canControlPlayback: Bool {
        tokens?.scope.split(separator: " ").contains("user-modify-playback-state") ?? false
    }

    /// Starts the playlist at a zero-based position so duplicate songs resolve to the clicked occurrence.
    /// Spotify requires Premium for this endpoint.
    func startPlayback(contextURI: String, position: Int, deviceID: String?) async throws {
        var components = URLComponents(string: "https://api.spotify.com/v1/me/player/play")!
        if let deviceID {
            components.queryItems = [URLQueryItem(name: "device_id", value: deviceID)]
        }
        let body: [String: Any] = ["context_uri": contextURI, "offset": ["position": position]]
        _ = try await send(components.url!, method: "PUT", body: try JSONSerialization.data(withJSONObject: body))
    }

    func playlist(id: String) async throws -> PlaylistSnapshot {
        guard id.allSatisfy({ $0.isLetter || $0.isNumber }),
              let url = URL(string: "https://api.spotify.com/v1/playlists/\(id)?additional_types=track,episode") else {
            throw SpotifyWebError(kind: .invalidResponse, message: "Spotify reported an invalid playlist ID.")
        }
        let (_, data) = try await get(url)
        let response = try decode(PlaylistResponse.self, from: data)

        var snapshot = PlaylistSnapshot(
            id: id,
            name: response.name ?? "Untitled playlist",
            ownerName: response.owner?.display_name ?? response.owner?.id ?? "unknown owner",
            isCollaborative: response.collaborative ?? false,
            snapshotID: response.snapshot_id,
            entries: nil,
            total: nil,
            isTruncated: false
        )

        guard var page = response.items ?? response.tracks else {
            return snapshot
        }
        var entries: [PlaylistEntry] = []
        snapshot.total = page.total
        while true {
            for row in page.items ?? [] {
                guard entries.count < Self.maximumEntries else { break }
                entries.append(row.entry(index: entries.count))
            }
            guard entries.count < Self.maximumEntries,
                  let next = page.next,
                  let nextURL = URL(string: next),
                  nextURL.host == "api.spotify.com" else { break }
            let (_, pageData) = try await get(nextURL)
            page = try decode(PlaylistPage.self, from: pageData)
        }
        snapshot.entries = entries
        snapshot.isTruncated = (snapshot.total ?? entries.count) > entries.count
        return snapshot
    }

    private func get(_ url: URL) async throws -> (Int, Data) {
        try await send(url, method: "GET", body: nil)
    }

    private func send(_ url: URL, method: String, body: Data?, isRetry: Bool = false) async throws -> (Int, Data) {
        guard var current = tokens else {
            throw SpotifyWebError(kind: .notAuthorized, message: "Spotify Web API is not authorized.")
        }
        if current.isExpiringSoon {
            current = try await refresh(current)
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue("Bearer \(current.accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch {
            throw SpotifyWebError(kind: .network, message: "Could not reach the Spotify Web API: \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw SpotifyWebError(kind: .invalidResponse, message: "Spotify Web API returned an invalid response.")
        }

        switch http.statusCode {
        case 200, 202, 204:
            return (http.statusCode, data)
        case 401 where !isRetry:
            _ = try await refresh(current)
            return try await send(url, method: method, body: body, isRetry: true)
        case 401:
            throw SpotifyWebError(kind: .notAuthorized, message: "Spotify authorization expired. Connect again.")
        case 403:
            throw SpotifyWebError(kind: .forbidden, message: Self.apiMessage(data) ?? "Spotify denied access (HTTP 403).")
        case 404:
            throw SpotifyWebError(kind: .notFound, message: Self.apiMessage(data) ?? "Spotify could not find this resource (HTTP 404).")
        case 429:
            let retryAfter = Int(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 30
            throw SpotifyWebError(kind: .rateLimited(retryAfter: retryAfter), message: "Spotify rate limit reached; retrying in \(retryAfter)s.")
        case 500...599:
            throw SpotifyWebError(kind: .server, message: "Spotify Web API is unavailable (HTTP \(http.statusCode)).")
        default:
            throw SpotifyWebError(kind: .invalidResponse, message: Self.apiMessage(data) ?? "Spotify Web API returned HTTP \(http.statusCode).")
        }
    }

    private func refresh(_ current: SpotifyTokens) async throws -> SpotifyTokens {
        do {
            let refreshed = try await authorizer.refresh(current, clientID: clientID)
            try tokenStore.save(refreshed, clientID: clientID)
            tokens = refreshed
            return refreshed
        } catch let error as SpotifyWebError where error.kind == .notAuthorized {
            signOut()
            throw SpotifyWebError(kind: .notAuthorized, message: "Spotify authorization was revoked or expired. Connect again.")
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw SpotifyWebError(kind: .invalidResponse, message: "Spotify Web API returned data in an unexpected format.")
        }
    }

    private static func apiMessage(_ data: Data) -> String? {
        struct Envelope: Decodable {
            struct Body: Decodable { let message: String?; let reason: String? }
            let error: Body?
        }
        guard let body = (try? JSONDecoder().decode(Envelope.self, from: data))?.error,
              let message = body.message, !message.isEmpty else { return nil }
        if body.reason == "PREMIUM_REQUIRED" {
            return "Spotify: \(message) (Premium required)"
        }
        return "Spotify: \(message)"
    }
}

private struct PlaylistResponse: Decodable {
    struct Owner: Decodable { let id: String?; let display_name: String? }
    let name: String?
    let owner: Owner?
    let collaborative: Bool?
    let snapshot_id: String?
    /// Development-mode field name since February 2026.
    let items: PlaylistPage?
    /// Legacy field name still used by extended-quota apps.
    let tracks: PlaylistPage?
}

private struct PlaylistPage: Decodable {
    let items: [PlaylistRow]?
    let next: String?
    let total: Int?
}

private struct PlaylistRow: Decodable {
    struct Named: Decodable { let name: String? }
    struct Content: Decodable {
        let type: String?
        let uri: String?
        let name: String?
        let duration_ms: Int?
        let artists: [Named]?
        let album: Named?
        let show: Named?
    }

    let is_local: Bool?
    let item: Content?
    let track: Content?

    func entry(index: Int) -> PlaylistEntry {
        let content = item ?? track
        let isEpisode = content?.type == "episode"
        let subtitle: String
        if isEpisode {
            subtitle = content?.show?.name ?? "Podcast episode"
        } else {
            subtitle = (content?.artists ?? []).compactMap(\.name).joined(separator: ", ")
        }
        return PlaylistEntry(
            id: index,
            uri: content?.uri,
            title: content?.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Unavailable item",
            subtitle: subtitle,
            durationMs: content?.duration_ms,
            isLocal: is_local ?? false,
            isEpisode: isEpisode
        )
    }
}
