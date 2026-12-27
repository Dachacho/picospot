import AppKit
import CryptoKit
import Foundation
import Network

enum OAuthError: LocalizedError, Equatable {
    case invalidAuthorizationURL
    case listenerFailed(String)
    case authorizationDenied(String)
    case stateMismatch
    case missingCode
    case timeout
    case tokenExchangeFailed(Int, String)
    case notAuthenticated

    var errorDescription: String? {
        switch self {
        case .invalidAuthorizationURL:
            return "Could not build the Spotify authorization URL."
        case .listenerFailed(let detail):
            return "Could not start the local login callback listener (port \(OAuthPKCEClient.callbackPort.rawValue)): \(detail)"
        case .authorizationDenied(let detail):
            return "Spotify login was cancelled or denied: \(detail)"
        case .stateMismatch:
            return "Login response state did not match. Please try again."
        case .missingCode:
            return "Spotify did not return an authorization code."
        case .timeout:
            return "Spotify login timed out. Please try again."
        case .tokenExchangeFailed(let status, let body):
            return "Token exchange failed (HTTP \(status)): \(body)"
        case .notAuthenticated:
            return "Not signed in to Spotify."
        }
    }
}

struct PKCEPair: Sendable, Equatable {
    let verifier: String
    let challenge: String
    let state: String
}

struct OAuthTokenResponse: Codable, Sendable, Equatable {
    let accessToken: String
    let tokenType: String?
    let expiresIn: Int
    let refreshToken: String?
    let scope: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case scope
    }
}

/// OAuth 2.0 Authorization Code Flow with PKCE (S256) and loopback redirect.
struct OAuthPKCEClient: Sendable {
    static let redirectURI = "http://127.0.0.1:8898/login"
    static let callbackPort: NWEndpoint.Port = 8898
    static let authorizeEndpoint = "https://accounts.spotify.com/authorize"
    static let tokenEndpoint = "https://accounts.spotify.com/api/token"

    private let customSession: URLSession?
    private let authenticateOverride: (@Sendable (String, [String]) async throws -> OAuthTokenResponse)?
    private let refreshOverride: (@Sendable (String, String) async throws -> OAuthTokenResponse)?

    init(session: URLSession? = nil,
         authenticateOverride: (@Sendable (String, [String]) async throws -> OAuthTokenResponse)? = nil,
         refreshOverride: (@Sendable (String, String) async throws -> OAuthTokenResponse)? = nil) {
        self.customSession = session
        self.authenticateOverride = authenticateOverride
        self.refreshOverride = refreshOverride
    }

    static let scopes: [String] = [
        "user-read-playback-state",
        "user-modify-playback-state",
        "user-read-currently-playing",
        "user-read-recently-played",
        "user-library-read",
        "user-library-modify",
        "playlist-read-private",
        "playlist-read-collaborative",
    ]

    // MARK: PKCE

    static func generateVerifier(length: Int = 64) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var rng = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet.randomElement(using: &rng)! })
    }

    static func challenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func makePKCE() -> PKCEPair {
        var rng = SystemRandomNumberGenerator()
        let stateAlphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        let state = String((0..<32).map { _ in stateAlphabet.randomElement(using: &rng)! })
        let verifier = generateVerifier()
        return PKCEPair(verifier: verifier, challenge: challenge(for: verifier), state: state)
    }

    static func authorizationURL(clientID: String, pkce: PKCEPair, scopes: [String] = Self.scopes) -> URL? {
        var components = URLComponents(string: authorizeEndpoint)
        components?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
        ]
        return components?.url
    }

    // MARK: Token expiry logic

    static func needsRefresh(expiresAt: Date?, now: Date = Date(), leeway: TimeInterval = 120) -> Bool {
        guard let expiresAt else { return true }
        return expiresAt.timeIntervalSince(now) <= leeway
    }

    // MARK: Flows

    /// Extracts the authorization code from a loopback callback URL, validating
    /// `state` before accepting any `error` parameter.
    static func authorizationCode(from callbackURL: URL, expectedState: String) throws -> String {
        let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)
        let items = components?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }

        // Never accept an error (or anything else) from a callback whose state
        // does not match the state we generated for this login attempt.
        guard value("state") == expectedState else {
            throw OAuthError.stateMismatch
        }
        if let error = value("error") {
            throw OAuthError.authorizationDenied(error)
        }
        guard let code = value("code"), !code.isEmpty else {
            throw OAuthError.missingCode
        }
        return code
    }

    func authenticate(clientID: String, scopes: [String] = Self.scopes) async throws -> OAuthTokenResponse {
        if let authenticateOverride {
            return try await authenticateOverride(clientID, scopes)
        }
        let pkce = Self.makePKCE()
        guard let authURL = Self.authorizationURL(clientID: clientID, pkce: pkce, scopes: scopes) else {
            throw OAuthError.invalidAuthorizationURL
        }

        let loopback = LoopbackCallbackServer(port: Self.callbackPort, expectedState: pkce.state)
        try await loopback.start()
        defer { loopback.cancel() }

        _ = await MainActor.run {
            NSWorkspace.shared.open(authURL)
        }

        let callbackURL = try await withTaskCancellationHandler {
            try await loopback.waitForCallback(timeout: .seconds(300))
        } onCancel: {
            loopback.cancel()
        }
        // Immediately stop listening before doing any network exchange.
        loopback.cancel()

        let code = try Self.authorizationCode(from: callbackURL, expectedState: pkce.state)
        return try await exchangeCode(code: code, verifier: pkce.verifier, clientID: clientID)
    }

    func refresh(clientID: String, refreshToken: String) async throws -> OAuthTokenResponse {
        if let refreshOverride {
            return try await refreshOverride(clientID, refreshToken)
        }
        return try await postTokenForm([
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": clientID,
        ])
    }

    private func exchangeCode(code: String, verifier: String, clientID: String) async throws -> OAuthTokenResponse {
        try await postTokenForm([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": Self.redirectURI,
            "client_id": clientID,
            "code_verifier": verifier,
        ])
    }

    private func postTokenForm(_ fields: [String: String]) async throws -> OAuthTokenResponse {
        guard let url = URL(string: Self.tokenEndpoint) else {
            throw OAuthError.invalidAuthorizationURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncoded(fields).data(using: .utf8)

        let session: URLSession
        let shouldInvalidate: Bool
        if let customSession {
            session = customSession
            shouldInvalidate = false
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            session = URLSession(configuration: configuration)
            shouldInvalidate = true
        }
        defer {
            if shouldInvalidate {
                session.finishTasksAndInvalidate()
            }
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OAuthError.tokenExchangeFailed(-1, "Invalid response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OAuthError.tokenExchangeFailed(http.statusCode, body)
        }
        return try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
    }

    static func formEncoded(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields
            .sorted { $0.key < $1.key }
            .map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return "\(k)=\(v)"
            }
            .joined(separator: "&")
    }
}

/// Ephemeral loopback HTTP listener used only during the OAuth login flow.
final class LoopbackCallbackServer: @unchecked Sendable {
    private static let maxRequestBytes = 16_384

    private let port: NWEndpoint.Port
    private let expectedState: String
    private let queue = DispatchQueue(label: "com.picospot.oauth-loopback")
    private let lock = NSLock()
    private var listener: NWListener?
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var continuation: CheckedContinuation<URL, Error>?
    private var bufferedResult: Result<URL, Error>?
    private var cancelled = false

    init(port: NWEndpoint.Port, expectedState: String) {
        self.port = port
        self.expectedState = expectedState
    }

    func start() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: port)
        parameters.allowLocalEndpointReuse = true

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw OAuthError.listenerFailed(error.localizedDescription)
        }

        setListener(listener)

        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection: connection)
        }

        try await withCheckedThrowingContinuation { (readyContinuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            self.readyContinuation = readyContinuation
            lock.unlock()

            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.finishReady(.success(()))
                case .failed(let error):
                    let err = OAuthError.listenerFailed(error.localizedDescription)
                    self?.finishReady(.failure(err))
                    self?.finish(.failure(err))
                case .cancelled:
                    self?.finishReady(.failure(CancellationError()))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func waitForCallback(timeout: Duration) async throws -> URL {
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            self.finish(.failure(OAuthError.timeout))
        }
        defer { timeoutTask.cancel() }

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            lock.lock()
            if let buffered = bufferedResult {
                lock.unlock()
                switch buffered {
                case .success(let url):
                    continuation.resume(returning: url)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            } else if cancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    private func setListener(_ listener: NWListener?) {
        lock.lock()
        self.listener = listener
        lock.unlock()
    }

    private func finishReady(_ result: Result<Void, Error>) {
        lock.lock()
        let waiting = readyContinuation
        readyContinuation = nil
        lock.unlock()
        guard let waiting else { return }
        switch result {
        case .success:
            waiting.resume()
        case .failure(let error):
            waiting.resume(throwing: error)
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let listener = self.listener
        self.listener = nil
        let waitingReady = readyContinuation
        readyContinuation = nil
        let waiting = continuation
        continuation = nil
        lock.unlock()
        listener?.cancel()
        waitingReady?.resume(throwing: CancellationError())
        waiting?.resume(throwing: CancellationError())
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        let waiting = continuation
        continuation = nil
        if waiting == nil {
            bufferedResult = result
        }
        let listener = self.listener
        if case .success = result {
            self.listener = nil
        }
        lock.unlock()

        if case .success = result {
            listener?.cancel()
        }
        if let waiting {
            switch result {
            case .success(let url):
                waiting.resume(returning: url)
            case .failure(let error):
                waiting.resume(throwing: error)
            }
        }
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxRequestBytes) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error {
                self.finish(.failure(OAuthError.listenerFailed(error.localizedDescription)))
                return
            }

            var buffer = buffer
            if let data {
                buffer.append(data)
            }

            guard buffer.count <= Self.maxRequestBytes else {
                self.sendResponse(on: connection, status: "400 Bad Request", body: "<h1>Bad Request</h1>")
                return
            }

            if let lineEnd = buffer.range(of: Data([0x0D, 0x0A])) {
                let lineData = buffer.subdata(in: buffer.startIndex..<lineEnd.lowerBound)
                guard let firstLine = String(data: lineData, encoding: .utf8) else {
                    self.sendResponse(on: connection, status: "400 Bad Request", body: "<h1>Bad Request</h1>")
                    return
                }
                self.processRequestLine(firstLine, on: connection)
                return
            }

            if isComplete {
                self.sendResponse(on: connection, status: "400 Bad Request", body: "<h1>Bad Request</h1>")
                return
            }

            self.receiveRequest(on: connection, buffer: buffer)
        }
    }

    private func processRequestLine(_ firstLine: String, on connection: NWConnection) {
        let parts = firstLine.split(separator: " ")
        let path = parts.count >= 2 ? String(parts[1]) : "/"

        guard let components = URLComponents(string: "http://127.0.0.1:8898\(path)"),
              components.path == "/login",
              let callbackURL = components.url else {
            sendResponse(on: connection, status: "404 Not Found", body: "<h1>Not Found</h1>")
            return
        }

        let state = components.queryItems?.first(where: { $0.name == "state" })?.value
        guard state == expectedState else {
            // Reject stray/mismatched callbacks without ending the login flow;
            // keep the listener alive for the legitimate callback.
            sendResponse(on: connection, status: "400 Bad Request", body: "<h1>Bad Request</h1>")
            return
        }

        let body = """
        <!doctype html><html><head><meta charset="utf-8"><title>PicoSpot</title></head>\
        <body style="font-family:-apple-system,sans-serif;text-align:center;padding-top:20vh">\
        <h2>Signed in to PicoSpot</h2><p>You can close this tab and return to the app.</p></body></html>
        """
        sendResponse(on: connection, status: "200 OK", body: body)
        finish(.success(callbackURL))
    }

    private func sendResponse(on connection: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(bodyData)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
