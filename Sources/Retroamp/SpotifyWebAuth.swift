import AppKit
import CryptoKit
import Foundation
import Network
import Security

struct SpotifyWebError: LocalizedError, Equatable {
    enum Kind: Equatable {
        case notConfigured
        case notAuthorized
        case authorizationFailed
        case forbidden
        case notFound
        case rateLimited(retryAfter: Int)
        case server
        case network
        case invalidResponse
    }

    let kind: Kind
    let message: String

    var errorDescription: String? { message }
}

/// OAuth tokens returned by Spotify. Persisted only in the user's login Keychain.
struct SpotifyTokens: Codable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var scope: String

    var isExpiringSoon: Bool { expiresAt.timeIntervalSinceNow < 60 }
}

/// Sends HTTP requests. Tests substitute a scripted fake; the app uses URLSession.
protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

struct URLSessionTransport: HTTPTransport {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await URLSession.shared.data(for: request)
    }
}

enum SpotifyWebConfiguration {
    static let callbackPort: UInt16 = 43821
    static let redirectURI = redirectURI(port: callbackPort)
    static let dashboardURL = URL(string: "https://developer.spotify.com/dashboard")!
    static let scopes = [
        "user-read-playback-state",
        "user-modify-playback-state",
        "playlist-read-private",
        "playlist-read-collaborative"
    ]

    static let clientIDKey = "SpotifyWebClientID"

    static func redirectURI(port: UInt16) -> String {
        "http://127.0.0.1:\(port)/callback"
    }

    /// The Client ID is a public identifier for PKCE apps; it is not a secret.
    static func storedClientID(in defaults: UserDefaults) -> String? {
        defaults.string(forKey: clientIDKey)
    }

    static func storeClientID(_ clientID: String?, in defaults: UserDefaults) {
        if let clientID { defaults.set(clientID, forKey: clientIDKey) }
        else { defaults.removeObject(forKey: clientIDKey) }
    }

    static func isValidClientID(_ value: String) -> Bool {
        value.count == 32 && value.allSatisfy { $0.isHexDigit }
    }
}

/// Persists OAuth tokens per Client ID.
protocol SpotifyTokenStoring: Sendable {
    func load(clientID: String) -> SpotifyTokens?
    func save(_ tokens: SpotifyTokens, clientID: String) throws
    func delete(clientID: String)
}

struct KeychainTokenStore: SpotifyTokenStoring {
    var service = "com.retroamp.app.spotify-web-api"

    func load(clientID: String) -> SpotifyTokens? {
        var query = baseQuery(clientID: clientID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SpotifyTokens.self, from: data)
    }

    func save(_ tokens: SpotifyTokens, clientID: String) throws {
        let data = try JSONEncoder().encode(tokens)
        let query = baseQuery(clientID: clientID)
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw SpotifyWebError(kind: .authorizationFailed, message: "Could not save Spotify authorization to the Keychain (OSStatus \(status)).")
        }
    }

    func delete(clientID: String) {
        SecItemDelete(baseQuery(clientID: clientID) as CFDictionary)
    }

    private func baseQuery(clientID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: clientID
        ]
    }
}

/// Authorization Code with PKCE: no client secret is used or stored.
struct SpotifyAuthorizer: Sendable {
    var transport: HTTPTransport = URLSessionTransport()
    var port: UInt16 = SpotifyWebConfiguration.callbackPort
    var callbackTimeout: TimeInterval = 300
    var openURL: @Sendable (URL) async -> Void = { url in
        await MainActor.run { _ = NSWorkspace.shared.open(url) }
    }

    private var redirectURI: String { SpotifyWebConfiguration.redirectURI(port: port) }

    func authorize(clientID: String) async throws -> SpotifyTokens {
        let verifier = Self.randomURLSafeString(byteCount: 64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded
        let state = Self.randomURLSafeString(byteCount: 24)

        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: SpotifyWebConfiguration.scopes.joined(separator: " "))
        ]

        let server = LoopbackCallbackServer(port: port)
        try await server.start()
        await openURL(components.url!)
        let callback = try await server.waitForCallback(timeout: callbackTimeout)

        guard callback["state"] == state else {
            throw SpotifyWebError(kind: .authorizationFailed, message: "Spotify authorization was rejected: the response did not match this request.")
        }
        if let error = callback["error"] {
            let reason = error == "access_denied" ? "you declined access" : error
            throw SpotifyWebError(kind: .authorizationFailed, message: "Spotify authorization failed: \(reason).")
        }
        guard let code = callback["code"] else {
            throw SpotifyWebError(kind: .authorizationFailed, message: "Spotify authorization did not return a code.")
        }

        return try await requestTokens(clientID: clientID, form: [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "client_id": clientID,
            "code_verifier": verifier
        ], previousRefreshToken: nil)
    }

    func refresh(_ tokens: SpotifyTokens, clientID: String) async throws -> SpotifyTokens {
        try await requestTokens(clientID: clientID, form: [
            "grant_type": "refresh_token",
            "refresh_token": tokens.refreshToken,
            "client_id": clientID
        ], previousRefreshToken: tokens.refreshToken)
    }

    private func requestTokens(
        clientID: String,
        form: [String: String],
        previousRefreshToken: String?
    ) async throws -> SpotifyTokens {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = body.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
            .data(using: .utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch {
            throw SpotifyWebError(kind: .network, message: "Could not reach Spotify accounts: \(error.localizedDescription)")
        }

        struct TokenResponse: Decodable {
            let access_token: String
            let refresh_token: String?
            let expires_in: Int
            let scope: String?
        }
        struct ErrorResponse: Decodable {
            let error: String
            let error_description: String?
        }

        guard let http = response as? HTTPURLResponse else {
            throw SpotifyWebError(kind: .invalidResponse, message: "Spotify accounts returned an invalid response.")
        }
        guard http.statusCode == 200 else {
            let detail = (try? JSONDecoder().decode(ErrorResponse.self, from: data))
                .map { $0.error_description ?? $0.error } ?? "HTTP \(http.statusCode)"
            throw SpotifyWebError(kind: .notAuthorized, message: "Spotify rejected the authorization: \(detail).")
        }
        guard let token = try? JSONDecoder().decode(TokenResponse.self, from: data),
              let refreshToken = token.refresh_token ?? previousRefreshToken else {
            throw SpotifyWebError(kind: .invalidResponse, message: "Spotify returned an unexpected token response.")
        }
        return SpotifyTokens(
            accessToken: token.access_token,
            refreshToken: refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(token.expires_in)),
            scope: token.scope ?? ""
        )
    }

    static func randomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        precondition(status == errSecSuccess, "Secure random generation failed")
        return Data(bytes).base64URLEncoded
    }
}

/// One-shot HTTP listener bound to 127.0.0.1 that receives the OAuth redirect.
final class LoopbackCallbackServer: @unchecked Sendable {
    private let port: UInt16
    private let queue = DispatchQueue(label: "com.retroamp.app.oauth-callback")
    private var listener: NWListener?
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var finished = false
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var pendingResult: Result<[String: String], Error>?

    init(port: UInt16) {
        self.port = port
    }

    func start() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw SpotifyWebError(kind: .authorizationFailed, message: "Could not listen on 127.0.0.1:\(port) for the Spotify callback: \(error.localizedDescription)")
        }
        self.listener = listener

        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            queue.async {
                self.readyContinuation = ready
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self, let ready = self.readyContinuation else { return }
                    switch state {
                    case .ready:
                        self.readyContinuation = nil
                        ready.resume()
                    case .failed(let error):
                        self.readyContinuation = nil
                        ready.resume(throwing: SpotifyWebError(kind: .authorizationFailed, message: "Port \(self.port) is unavailable for the Spotify callback: \(error.localizedDescription)"))
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    self?.handle(connection)
                }
                listener.start(queue: self.queue)
            }
        }
    }

    func waitForCallback(timeout: TimeInterval) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if let pendingResult = self.pendingResult {
                    self.pendingResult = nil
                    continuation.resume(with: pendingResult)
                    return
                }
                self.continuation = continuation
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    self.finish(.failure(SpotifyWebError(kind: .authorizationFailed, message: "Timed out waiting for Spotify authorization in the browser.")))
                }
            }
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let requestLine = data.flatMap { String(data: $0, encoding: .utf8) }?
                .components(separatedBy: "\r\n").first ?? ""
            let parts = requestLine.split(separator: " ")
            guard parts.count >= 2,
                  parts[0] == "GET",
                  let components = URLComponents(string: String(parts[1])),
                  components.path == "/callback" else {
                self.respond(connection, status: "404 Not Found", body: "Not found.")
                return
            }
            var values: [String: String] = [:]
            for item in components.queryItems ?? [] {
                values[item.name] = item.value ?? ""
            }
            let succeeded = values["code"] != nil
            self.respond(
                connection,
                status: "200 OK",
                body: succeeded
                    ? "Retroamp received Spotify authorization. You can close this tab."
                    : "Spotify authorization did not complete. You can close this tab and try again in Retroamp."
            )
            self.finish(.success(values))
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: String) {
        let html = "<!doctype html><meta charset=utf-8><title>Retroamp</title><body style=\"font-family:-apple-system;background:#0b0d0e;color:#b3f53d;padding:40px\"><p>\(body)</p>"
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func finish(_ result: Result<[String: String], Error>) {
        guard !finished else { return }
        finished = true
        listener?.cancel()
        listener = nil
        if let continuation {
            self.continuation = nil
            continuation.resume(with: result)
        } else {
            pendingResult = result
        }
    }
}

extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
