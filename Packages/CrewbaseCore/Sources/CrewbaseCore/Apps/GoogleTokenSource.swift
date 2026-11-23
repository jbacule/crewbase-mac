import Foundation

/// A Google access token from a stored refresh token, shared by Gmail and Google Chat. A refreshed
/// token goes to the narrow `GmailTokenCache` (when given), so the next run reuses it until it expires.
actor GoogleTokenSource {
    private var credentials: AppCredentials
    private let transport: any HTTPTransport
    private let tokenURL: String
    private let tokenCache: (any GmailTokenCache)?
    private let cacheScope: String
    private let appName: String
    private let now: @Sendable () -> Int64

    init(credentials: AppCredentials, transport: any HTTPTransport, tokenCache: (any GmailTokenCache)?,
         cacheScope: String, appName: String, now: @escaping @Sendable () -> Int64) {
        self.credentials = credentials
        self.transport = transport
        tokenURL = credentials["tokenURL"].flatMap { URL(string: $0) }.map { BaseURL.isLoopback($0) ? $0.absoluteString : GmailOAuth.tokenURL }
            ?? GmailOAuth.tokenURL
        self.tokenCache = tokenCache
        self.cacheScope = cacheScope
        self.appName = appName
        self.now = now
    }

    /// The current access token, refreshed when it expires within a minute.
    func accessToken() async throws -> String {
        if let token = credentials["accessToken"], let expires = Int64(credentials["expiresAt"] ?? ""), expires > now() + 60_000 {
            return token
        }
        if let cached = tokenCache?.token(for: cacheScope), cached.expiresAt > now() + 60_000 {
            credentials["accessToken"] = cached.accessToken
            credentials["expiresAt"] = String(cached.expiresAt)
            return cached.accessToken
        }
        guard let refresh = credentials["refreshToken"], let id = credentials["clientId"], let secret = credentials["clientSecret"] else {
            throw AppError.message("\(appName) is not connected. Connect it in Marketplace › Apps.")
        }
        let (data, response) = try await transport.send(GmailOAuth.refreshRequest(refreshToken: refresh, clientId: id,
                                                                                  clientSecret: secret, tokenURL: tokenURL))
        let token = try GmailOAuth.parseToken(data, status: response.statusCode)
        let expiresAt = now() + Int64(token.expiresIn) * 1000
        credentials["accessToken"] = token.accessToken
        credentials["expiresAt"] = String(expiresAt)
        tokenCache?.save(GmailCachedToken(accessToken: token.accessToken, expiresAt: expiresAt), for: cacheScope)
        return token.accessToken
    }
}
