import CryptoKit
import Foundation
import Network

/// Google OAuth for a "Desktop app" client: PKCE (S256) with a loopback redirect on 127.0.0.1.
public enum GmailOAuth {
    public static let authorizeURL = "https://accounts.google.com/o/oauth2/v2/auth"
    public static let tokenURL = "https://oauth2.googleapis.com/token"
    public static let userInfoURL = "https://www.googleapis.com/oauth2/v2/userinfo"
    public static let emailScope = "https://www.googleapis.com/auth/userinfo.email"
    public static let scopes = ["https://www.googleapis.com/auth/gmail.readonly",
                                "https://www.googleapis.com/auth/gmail.compose",
                                "https://www.googleapis.com/auth/userinfo.email"]

    public struct PKCE: Sendable, Hashable {
        public var verifier: String
        public var challenge: String

        /// A 64-character verifier from the unreserved alphabet (RFC 7636 allows 43–128).
        public static func make() -> PKCE {
            var bytes = [UInt8](repeating: 0, count: 48)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            return PKCE(verifier: base64URL(Data(bytes)))
        }

        public init(verifier: String) {
            self.verifier = verifier
            challenge = GmailOAuth.challenge(for: verifier)
        }
    }

    /// `BASE64URL(SHA256(verifier))`, no padding.
    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func randomState() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    public static func authorizationURL(clientId: String, redirectURI: String, state: String, pkce: PKCE,
                                        scopes: [String] = GmailOAuth.scopes) -> URL? {
        var components = URLComponents(string: authorizeURL)
        components?.percentEncodedQueryItems = [
            ("client_id", clientId), ("redirect_uri", redirectURI), ("response_type", "code"),
            ("scope", scopes.joined(separator: " ")), ("access_type", "offline"),
            // The account chooser every time, so a second mailbox can be added while signed in to the first.
            ("prompt", "select_account consent"),
            ("include_granted_scopes", "true"), ("state", state),
            ("code_challenge", pkce.challenge), ("code_challenge_method", "S256"),
        ].map { URLQueryItem(name: $0.0, value: FormEncoding.escape($0.1)) }
        return components?.url
    }

    public static func tokenRequest(code: String, verifier: String, clientId: String, clientSecret: String,
                                    redirectURI: String, tokenURL: String = GmailOAuth.tokenURL) -> URLRequest {
        formRequest(tokenURL, [("code", code), ("client_id", clientId), ("client_secret", clientSecret),
                               ("redirect_uri", redirectURI), ("grant_type", "authorization_code"),
                               ("code_verifier", verifier)])
    }

    public static func refreshRequest(refreshToken: String, clientId: String, clientSecret: String,
                                      tokenURL: String = GmailOAuth.tokenURL) -> URLRequest {
        formRequest(tokenURL, [("client_id", clientId), ("client_secret", clientSecret),
                               ("refresh_token", refreshToken), ("grant_type", "refresh_token")])
    }

    private static func formRequest(_ url: String, _ pairs: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: URL(string: url) ?? URL(fileURLWithPath: "/"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(FormEncoding.encode(pairs).utf8)
        return request
    }

    public struct Token: Sendable, Hashable {
        public var accessToken: String
        public var refreshToken: String?
        public var expiresIn: Int
    }

    public static func parseToken(_ data: Data, status: Int) throws -> Token {
        guard (200..<300).contains(status) else {
            throw AppError.http(app: "Google", status: status, message: JSON.errorMessage(data))
        }
        let object = try JSON.object(data)
        guard let access = object.str("access_token") else { throw AppError.message("Google didn't return an access token.") }
        return Token(accessToken: access, refreshToken: object.str("refresh_token"),
                     expiresIn: Int(object.str("expires_in") ?? "") ?? 3600)
    }

    /// Runs the whole sign-in: listens on 127.0.0.1, opens the consent page with `open`, waits for the
    /// redirect, exchanges the code and reads the account email. Returns the credentials to store.
    /// Google Chat passes its own `scopes` and `appName`; the email scope is always added.
    public static func signIn(clientId: String, clientSecret: String, scopes: [String] = GmailOAuth.scopes,
                              appName: String = "Gmail", transport: any HTTPTransport = URLSessionTransport(),
                              timeout: Duration = .seconds(300), tokenURL: String = GmailOAuth.tokenURL,
                              userInfoURL: String = GmailOAuth.userInfoURL,
                              open: @escaping @Sendable (URL) async -> Void) async throws -> AppCredentials {
        let clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty, !clientSecret.isEmpty else { throw AppError.message("Paste the client ID and secret first.") }
        let pkce = PKCE.make()
        let state = randomState()
        let receiver = LoopbackReceiver(appName: appName)
        let port = try await receiver.start()
        defer { receiver.stop() }
        let redirect = "http://127.0.0.1:\(port)"
        let allScopes = scopes.contains(emailScope) ? scopes : scopes + [emailScope]
        guard let url = authorizationURL(clientId: clientId, redirectURI: redirect, state: state, pkce: pkce, scopes: allScopes) else {
            throw AppError.message("Couldn't build the Google sign-in link.")
        }
        await open(url)
        let callback = try await receiver.waitForCallback(timeout: timeout)
        if let error = callback.error {
            throw AppError.message(error == "access_denied" ? "Google sign-in was cancelled." : "Google said \(error).")
        }
        guard callback.state == state else { throw AppError.message("The sign-in reply didn't match this request. Try again.") }
        guard let code = callback.code else { throw AppError.message("Google didn't send an authorization code.") }
        let (data, response) = try await transport.send(tokenRequest(code: code, verifier: pkce.verifier, clientId: clientId,
                                                                     clientSecret: clientSecret, redirectURI: redirect,
                                                                     tokenURL: tokenURL))
        let token = try parseToken(data, status: response.statusCode)
        guard let refresh = token.refreshToken else {
            throw AppError.message("Google didn't return a refresh token. Remove Crewbase's access in your Google account and sign in again.")
        }
        var info = URLRequest(url: URL(string: userInfoURL) ?? URL(fileURLWithPath: "/"))
        info.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        let (infoData, infoResponse) = try await transport.send(info)
        guard (200..<300).contains(infoResponse.statusCode) else {
            throw AppError.http(app: "Google", status: infoResponse.statusCode, message: JSON.errorMessage(infoData))
        }
        let email = try JSON.object(infoData).str("email") ?? ""
        return AppCredentials(["clientId": clientId, "clientSecret": clientSecret, "refreshToken": refresh,
                               "accessToken": token.accessToken,
                               "expiresAt": String(nowMillis() + Int64(token.expiresIn) * 1000), "email": email])
    }
}

// MARK: - Loopback receiver

/// The `code`, `state` or `error` from the OAuth redirect.
public struct OAuthCallback: Sendable, Hashable {
    public var code: String?
    public var state: String?
    public var error: String?

    /// Parses the request line of `GET /?code=…&state=… HTTP/1.1`; nil for other paths (favicon).
    public static func parse(requestHead: String) -> OAuthCallback? {
        guard let line = requestHead.components(separatedBy: "\r\n").first ?? requestHead.components(separatedBy: "\n").first
        else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
              let components = URLComponents(string: "http://127.0.0.1" + parts[1]) else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("code") != nil || value("error") != nil else { return nil }
        return OAuthCallback(code: value("code"), state: value("state"), error: value("error"))
    }
}

/// A one-shot HTTP listener on 127.0.0.1 with a random port, for the OAuth redirect.
public final class LoopbackReceiver: @unchecked Sendable {
    private let lock = NSLock()
    private var listener: NWListener?
    private var result: Result<OAuthCallback, Error>?
    private var waiter: CheckedContinuation<OAuthCallback, Error>?
    private let queue = DispatchQueue(label: "crewbase.oauth.loopback")
    private let appName: String

    public init(appName: String = "Gmail") {
        self.appName = appName
    }

    /// Starts listening and returns the port.
    public func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        lock.withLock { self.listener = listener }
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let once = OnceFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.set(), let port = listener.port?.rawValue { continuation.resume(returning: port) }
                case .failed(let error):
                    if once.set() { continuation.resume(throwing: error) }
                    self.finish(.failure(error))
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func waitForCallback(timeout: Duration) async throws -> OAuthCallback {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.finish(.failure(AppError.message("Timed out waiting for Google. Try again.")))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let result {
                    lock.unlock()
                    continuation.resume(with: result)
                } else {
                    waiter = continuation
                    lock.unlock()
                }
            }
        } onCancel: { [weak self] in
            self?.finish(.failure(CancellationError()))
        }
    }

    public func stop() {
        lock.withLock { listener }?.cancel()
    }

    private func finish(_ value: Result<OAuthCallback, Error>) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = value
        let waiter = self.waiter
        self.waiter = nil
        lock.unlock()
        waiter?.resume(with: value)
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            let head = String(decoding: buffer, as: UTF8.self)
            if head.contains("\r\n\r\n") || head.contains("\n\n") || complete || error != nil || buffer.count > 16_384 {
                if let callback = OAuthCallback.parse(requestHead: head) {
                    let ok = callback.error == nil
                    self.respond(connection, status: "200 OK", body: Self.page(ok ? "You're signed in" : "Sign-in didn't finish",
                                                                         ok ? "\(self.appName) is connected to Crewbase. You can close this tab."
                                                                            : "Return to Crewbase to try again."))
                    self.finish(.success(callback))
                } else {
                    self.respond(connection, status: "404 Not Found", body: "")
                }
            } else {
                self.receive(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: String) {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
    }

    static func page(_ title: String, _ message: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>Crewbase</title>
        <style>body{font:15px -apple-system,system-ui,sans-serif;background:#0E1012;color:#E8EAED;display:grid;place-items:center;height:100vh;margin:0}
        main{text-align:center}h1{font-size:20px;margin:0 0 8px}p{color:#9AA3AD;margin:0}</style></head>
        <body><main><h1>\(title)</h1><p>\(message)</p></main></body></html>
        """
    }
}

/// True the first time `set()` is called.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func set() -> Bool {
        lock.withLock {
            if done { return false }
            done = true
            return true
        }
    }
}
