import Foundation

struct OAuthCredentials {
    let accessToken:  String
    let refreshToken: String?
    let expiresAt:    Date?

    /// Empty, or past its expiry by the clock: the API would refuse it, so
    /// there's no point sending it.
    func isExpired(at now: Date = Date()) -> Bool {
        guard !accessToken.isEmpty else { return true }
        guard let exp = expiresAt else { return false }
        return exp <= now
    }

    /// Expired or within 5 minutes of it: time to re-read the keychain for a
    /// fresher token. Until it has actually expired it is still sent.
    func needsReread(at now: Date = Date()) -> Bool {
        if isExpired(at: now) { return true }
        guard let exp = expiresAt else { return false }
        return exp.timeIntervalSince(now) <= 300
    }

    var bearerHeader: String {
        "Bearer \(accessToken)"
    }
}

// MARK: - Actual JSON shape stored in Keychain by Claude Code
//
// Claude Code wraps the OAuth token in a "claudeAiOauth" key:
//
//   { "claudeAiOauth": {
//       "accessToken":    "<token>",
//       "refreshToken":   "<token>",
//       "expiresAt":      <unix ms timestamp>,
//       "subscriptionType": "pro"
//   }}

struct ClaudeKeychainWrapper: Codable {
    let claudeAiOauth: ClaudeOAuthPayload
}

struct ClaudeOAuthPayload: Codable {
    let accessToken:      String
    let refreshToken:     String
    let expiresAt:        TimeInterval   // milliseconds since epoch
    let subscriptionType: String?

    func toCredentials() -> OAuthCredentials {
        // expiresAt is in milliseconds — divide by 1000 for Date
        let expiry = Date(timeIntervalSince1970: expiresAt / 1000)
        return OAuthCredentials(
            accessToken:  accessToken,
            refreshToken: refreshToken,
            expiresAt:    expiry
        )
    }
}
