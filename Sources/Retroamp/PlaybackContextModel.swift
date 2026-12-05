import Combine
import Foundation
import OSLog

@MainActor
final class PlaybackContextModel: ObservableObject {
    enum Status: Equatable {
        case notConfigured
        case notConnected
        case authorizing
        case loading
        case noActiveDevice
        case ready
        case failed(String)
    }

    @Published private(set) var status: Status = .notConfigured
    @Published private(set) var player: PlayerContextState?
    @Published private(set) var playlist: PlaylistSnapshot?
    /// Explains why playlist rows are unavailable even though the context is a playlist.
    @Published private(set) var playlistNotice: String?
    @Published private(set) var clientID: String?
    @Published private(set) var playRequest: PlayRequest?
    /// The clicked row, kept so duplicate songs highlight the occurrence that was started.
    @Published private(set) var selectedEntryID: Int?

    struct PlayRequest: Equatable {
        enum Phase: Equatable {
            case starting
            case playing(String)
            case failed(String)
        }

        let entryID: Int
        let title: String
        var phase: Phase
    }

    private var premiumPlaybackUnavailable = false
    private let defaults: UserDefaults
    private let tokenStore: SpotifyTokenStoring
    private let makeClient: (String) -> SpotifyWebClient
    private let pollInterval: Duration
    private let confirmationInterval: Duration

    private var client: SpotifyWebClient?
    private var lastRefresh = Date.distantPast
    private var retryNotBefore = Date.distantPast
    private var lastLocalTrackURI: String?
    private var isRefreshing = false
    private let logger = Logger(subsystem: "com.retroamp.app", category: "PlaylistContext")

    init(
        defaults: UserDefaults = .standard,
        tokenStore: SpotifyTokenStoring = KeychainTokenStore(),
        makeClient: ((String) -> SpotifyWebClient)? = nil,
        pollInterval: Duration = .seconds(1),
        confirmationInterval: Duration = .milliseconds(400)
    ) {
        self.defaults = defaults
        self.tokenStore = tokenStore
        self.makeClient = makeClient ?? { SpotifyWebClient(clientID: $0, tokenStore: tokenStore) }
        self.pollInterval = pollInterval
        self.confirmationInterval = confirmationInterval
        configure(clientID: SpotifyWebConfiguration.storedClientID(in: defaults))
    }

    var isConnected: Bool {
        switch status {
        case .notConfigured, .notConnected, .authorizing: false
        default: true
        }
    }

    func configure(clientID: String?) {
        let trimmed = clientID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let current = self.clientID, current != trimmed {
            tokenStore.delete(clientID: current)
        }
        SpotifyWebConfiguration.storeClientID(trimmed, in: defaults)
        self.clientID = trimmed
        player = nil
        playlist = nil
        playlistNotice = nil
        guard let trimmed, SpotifyWebConfiguration.isValidClientID(trimmed) else {
            client = nil
            status = .notConfigured
            return
        }
        client = makeClient(trimmed)
        status = tokenStore.load(clientID: trimmed) == nil ? .notConnected : .loading
    }

    func connect() async {
        guard let client else { return }
        status = .authorizing
        do {
            try await client.authorize()
            logger.notice("Spotify Web API authorized with scopes for playback state and playlists.")
            status = .loading
            await refresh(force: true)
        } catch {
            status = .failed(error.localizedDescription)
            logger.error("Spotify authorization failed: \(error.localizedDescription, privacy: .public)")
            if await !client.isAuthorized { status = .notConnected; playlistNotice = error.localizedDescription }
        }
    }

    func disconnect() async {
        await client?.signOut()
        player = nil
        playlist = nil
        playlistNotice = nil
        status = client == nil ? .notConfigured : .notConnected
    }

    func run(localTrackURI: @escaping @MainActor () -> String?) async {
        while !Task.isCancelled {
            let localURI = localTrackURI()
            let trackChanged = localURI != lastLocalTrackURI
            lastLocalTrackURI = localURI
            if isConnected, trackChanged || Date().timeIntervalSince(lastRefresh) > 20 {
                await refresh(force: false)
            }
            try? await Task.sleep(for: pollInterval)
        }
    }

    nonisolated static func isPlayable(_ entry: PlaylistEntry) -> Bool {
        entry.uri != nil && !entry.isLocal
    }

    func play(_ entry: PlaylistEntry, using spotify: SpotifyController) async {
        if case .starting = playRequest?.phase { return }
        guard let playlist, let entries = playlist.entries, entries.contains(entry) else { return }
        guard Self.isPlayable(entry), let uri = entry.uri else {
            playRequest = PlayRequest(
                entryID: entry.id,
                title: entry.title,
                phase: .failed(entry.isLocal
                    ? "Local files can't be started from Retroamp. Play them in Spotify."
                    : "This item is unavailable on Spotify and can't be played.")
            )
            return
        }

        let contextURI = "spotify:playlist:\(playlist.id)"
        let duplicateCount = entries.filter { $0.uri == uri }.count
        playRequest = PlayRequest(entryID: entry.id, title: entry.title, phase: .starting)

        var usedExactPosition = false
        var fallbackReason: String?
        let webDeviceIsThisMac = player?.itemURI != nil && player?.itemURI == spotify.track.uri
        if let client, await client.canControlPlayback, !premiumPlaybackUnavailable, webDeviceIsThisMac {
            do {
                try await client.startPlayback(contextURI: contextURI, position: entry.id, deviceID: player?.deviceID)
                usedExactPosition = true
            } catch let error as SpotifyWebError {
                if error.kind == .forbidden { premiumPlaybackUnavailable = true }
                fallbackReason = error.message
                logger.error("Web API playback failed; falling back to local Spotify: \(error.message, privacy: .public)")
            } catch {
                fallbackReason = error.localizedDescription
            }
        } else if let client, await client.isAuthorized, await !client.canControlPlayback {
            fallbackReason = "Reconnect the Web API to allow exact-position playback."
        } else if premiumPlaybackUnavailable {
            fallbackReason = "Exact-position playback requires Spotify Premium."
        } else if player != nil, !webDeviceIsThisMac {
            fallbackReason = "The Web API's active device isn't this Mac."
        }

        if !usedExactPosition {
            if let error = await spotify.playTrack(uri: uri, inContext: contextURI) {
                playRequest?.phase = .failed("Spotify couldn't start “\(entry.title)”: \(error)")
                return
            }
        }
        selectedEntryID = usedExactPosition || duplicateCount == 1 ? entry.id : nil

        // Spotify accepts unavailable items without an error and plays something else instead, so confirm the result.
        for _ in 0..<10 {
            try? await Task.sleep(for: confirmationInterval)
            await spotify.refresh()
            if spotify.track.uri == uri { break }
        }

        guard spotify.track.uri == uri else {
            selectedEntryID = nil
            let hint = usedExactPosition
                ? "The playlist may have changed since it loaded; choose REFRESH."
                : "The song may be unavailable for your account or region."
            playRequest?.phase = .failed("Spotify didn't start “\(entry.title)” and is playing a different item. \(hint)")
            logger.error("Requested playlist item did not start (method: \(usedExactPosition ? "web-api" : "applescript", privacy: .public)).")
            return
        }

        var message = usedExactPosition
            ? "Playing item \(entry.id + 1) in this playlist."
            : "Playing in this playlist via local Spotify."
        if !usedExactPosition, duplicateCount > 1 {
            message += " This song appears \(duplicateCount) times; Spotify may have chosen another occurrence."
        }
        if let fallbackReason, !usedExactPosition, duplicateCount > 1 {
            message += " \(fallbackReason)"
        }
        playRequest?.phase = .playing(message)
        logger.notice("Started playlist item via \(usedExactPosition ? "web-api exact position" : "applescript in-context", privacy: .public).")
        await refresh(force: false)
    }

    func refresh(force: Bool) async {
        guard let client, !isRefreshing, status != .authorizing else { return }
        guard force || Date() >= retryNotBefore else { return }
        isRefreshing = true
        defer {
            isRefreshing = false
            lastRefresh = Date()
        }

        do {
            guard let state = try await client.playerState() else {
                player = nil
                playlist = nil
                playlistNotice = nil
                status = .noActiveDevice
                return
            }
            player = state

            guard case .playlist(let id) = state.contextKind else {
                playlist = nil
                playlistNotice = nil
                status = .ready
                return
            }

            if force || playlist?.id != id {
                try await loadPlaylist(id: id, client: client)
            }
            status = .ready
        } catch let error as SpotifyWebError {
            handle(error)
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func loadPlaylist(id: String, client: SpotifyWebClient) async throws {
        do {
            let snapshot = try await client.playlist(id: id)
            if playlist?.id != snapshot.id || playlist?.snapshotID != snapshot.snapshotID {
                selectedEntryID = nil
                playRequest = nil
            }
            playlist = snapshot
            if snapshot.entries == nil {
                playlistNotice = "Spotify returns only metadata for playlists you neither own nor collaborate on, so tracks can't be listed."
            } else if snapshot.isTruncated {
                playlistNotice = "Showing the first \(SpotifyWebClient.maximumEntries) of \(snapshot.total ?? 0) items."
            } else {
                playlistNotice = nil
            }
            logger.notice("Loaded playlist context (items listed: \(snapshot.entries?.count ?? -1), total: \(snapshot.total ?? -1)).")
        } catch let error as SpotifyWebError {
            playlist = nil
            switch error.kind {
            case .notFound:
                playlistNotice = "Spotify doesn't expose this playlist to third-party apps (often Spotify-generated or editorial playlists)."
            case .forbidden:
                playlistNotice = "Spotify denied access to this playlist's items. \(error.message)"
            case .rateLimited, .notAuthorized:
                throw error
            default:
                playlistNotice = error.message
            }
            logger.error("Playlist load failed: \(error.message, privacy: .public)")
        } catch {
            playlist = nil
            playlistNotice = error.localizedDescription
        }
    }

    private func handle(_ error: SpotifyWebError) {
        logger.error("Spotify Web API request failed: \(error.message, privacy: .public)")
        switch error.kind {
        case .rateLimited(let retryAfter):
            retryNotBefore = Date().addingTimeInterval(TimeInterval(retryAfter))
            status = .failed(error.message)
        case .notAuthorized:
            player = nil
            playlist = nil
            playlistNotice = error.message
            status = .notConnected
        case .forbidden:
            status = .failed("\(error.message) In development mode, your Spotify account must be added under User Management, and the app owner needs Premium.")
        default:
            status = .failed(error.message)
        }
    }
}
