import AppKit
import CryptoKit
import Observation

/// The Google OAuth client, written to Resources/GoogleClient.plist at build
/// time from client_secret_*.json by the "Embed Google client" build phase.
nonisolated struct GoogleClient: Sendable {
    let id: String
    let secret: String

    static let current: GoogleClient? = {
        guard let url = Bundle.main.url(forResource: "GoogleClient", withExtension: "plist"),
              let info = NSDictionary(contentsOf: url) as? [String: Any],
              let id = info["GoogleClientID"] as? String, !id.isEmpty,
              let secret = info["GoogleClientSecret"] as? String, !secret.isEmpty else { return nil }
        return GoogleClient(id: id, secret: secret)
    }()
}

nonisolated enum GoogleAuthError: LocalizedError {
    case noClient
    case notSignedIn
    /// Google no longer accepts the refresh token (revoked, or expired because
    /// the Cloud project's consent screen is in "Testing").
    case signInExpired
    case denied(String)
    case timedOut
    case cancelled
    case network(String)
    case google(String)

    var errorDescription: String? {
        switch self {
        case .noClient: "This copy of Brookcam was built without a Google client, so it can't sign in."
        case .notSignedIn: "Brookcam isn't signed in to YouTube."
        case .signInExpired: "YouTube sign-in stopped working. Sign in again in Settings › YouTube."
        case .denied(let why): "Google didn't allow the sign-in (\(why))."
        case .timedOut: "Sign-in wasn't finished in the browser within 5 minutes."
        case .cancelled: "Sign-in was cancelled."
        case .network(let why): "Couldn't reach Google: \(why)"
        case .google(let why): "Google said: \(why)"
        }
    }
}

/// YouTube sign-in: a browser sign-in that sends Google's reply to a loopback
/// listener on this Mac, with PKCE, then a refresh token kept in the Keychain.
@Observable
final class GoogleAuth {
    enum State: Equatable {
        case signedOut
        case signingIn
        case signedIn(channel: String)
        /// The Keychain has a token Google no longer accepts.
        case expired
    }

    private(set) var state: State

    private static let channelKey = "youtubeChannelTitle"
    private static let scope = "https://www.googleapis.com/auth/youtube"
    private nonisolated static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!

    private var accessToken: String?
    private var accessTokenExpiry = Date.distantPast
    private var refreshing: Task<String, Error>?
    private var loopback: LoopbackServer?

    init() {
        state = Keychain.read(.youtubeRefreshToken).isEmpty
            ? .signedOut
            : .signedIn(channel: UserDefaults.standard.string(forKey: Self.channelKey) ?? "YouTube")
    }

    var isSignedIn: Bool {
        if case .signedIn = state { true } else { false }
    }

    /// Opens Google's sign-in page in the browser and waits for the redirect.
    /// Returns the YouTube channel's name.
    @discardableResult
    func signIn() async throws -> String {
        guard let client = GoogleClient.current else { throw GoogleAuthError.noClient }
        let before = state
        state = .signingIn
        do {
            let channel = try await runSignIn(client)
            state = .signedIn(channel: channel)
            return channel
        } catch {
            state = before == .signingIn ? .signedOut : before
            throw error
        }
    }

    func cancelSignIn() {
        loopback?.stop()
    }

    /// Forgets the token on this Mac only. It is deliberately not revoked with
    /// Google: revoking cancels the whole grant for this OAuth client, which
    /// would also sign out the scripts (or another Mac) using the same client.
    func signOut() {
        Keychain.write("", for: .youtubeRefreshToken)
        UserDefaults.standard.removeObject(forKey: Self.channelKey)
        accessToken = nil
        accessTokenExpiry = .distantPast
        state = .signedOut
    }

    /// A current access token, refreshed when it's about to run out.
    func token() async throws -> String {
        if let accessToken, accessTokenExpiry.timeIntervalSinceNow > 60 { return accessToken }
        if let refreshing { return try await refreshing.value }
        let task = Task { try await refresh() }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    // MARK: -

    private func runSignIn(_ client: GoogleClient) async throws -> String {
        let verifier = Self.randomURLSafe(bytes: 32)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let expectedState = Self.randomURLSafe(bytes: 16)

        let server: LoopbackServer
        do { server = try await LoopbackServer.start() } catch {
            throw GoogleAuthError.network("couldn't open a local port for the sign-in reply")
        }
        loopback = server
        defer { loopback = nil; server.stop() }
        let redirect = "http://127.0.0.1:\(server.port)"

        var auth = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        auth.queryItems = [
            .init(name: "client_id", value: client.id),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: Self.scope),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: expectedState),
        ]
        NSWorkspace.shared.open(auth.url!)

        let reply: [String: String]
        do {
            reply = try await server.waitForRedirect(timeout: .seconds(5 * 60))
        } catch LoopbackServer.Failure.timedOut {
            throw GoogleAuthError.timedOut
        } catch {
            throw GoogleAuthError.cancelled
        }
        NSApp.activate()
        if let error = reply["error"] { throw GoogleAuthError.denied(error) }
        guard reply["state"] == expectedState, let code = reply["code"] else {
            throw GoogleAuthError.google("the sign-in reply didn't match this request")
        }

        let tokens = try await Self.postToken([
            "client_id": client.id,
            "client_secret": client.secret,
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": redirect,
            "grant_type": "authorization_code",
        ])
        guard let refreshToken = tokens.refresh_token else {
            throw GoogleAuthError.google("no refresh token was returned")
        }
        guard Keychain.write(refreshToken, for: .youtubeRefreshToken) else {
            throw GoogleAuthError.google("couldn't save the sign-in in the Keychain")
        }
        accessToken = tokens.access_token
        accessTokenExpiry = Date(timeIntervalSinceNow: TimeInterval(tokens.expires_in ?? 3600))

        let channel = (try? await YouTubeAPI(auth: self).myChannelTitle()) ?? "YouTube"
        UserDefaults.standard.set(channel, forKey: Self.channelKey)
        return channel
    }

    private func refresh() async throws -> String {
        guard let client = GoogleClient.current else { throw GoogleAuthError.noClient }
        let refreshToken = Keychain.read(.youtubeRefreshToken)
        guard !refreshToken.isEmpty else { throw GoogleAuthError.notSignedIn }
        do {
            let tokens = try await Self.postToken([
                "client_id": client.id,
                "client_secret": client.secret,
                "refresh_token": refreshToken,
                "grant_type": "refresh_token",
            ])
            guard let token = tokens.access_token else { throw GoogleAuthError.google("no access token") }
            accessToken = token
            accessTokenExpiry = Date(timeIntervalSinceNow: TimeInterval(tokens.expires_in ?? 3600))
            if state == .expired {
                state = .signedIn(channel: UserDefaults.standard.string(forKey: Self.channelKey) ?? "YouTube")
            }
            return token
        } catch GoogleAuthError.signInExpired {
            state = .expired
            throw GoogleAuthError.signInExpired
        }
    }

    private struct TokenResponse: Decodable {
        var access_token: String?
        var refresh_token: String?
        var expires_in: Int?
        var error: String?
        var error_description: String?
    }

    private nonisolated static func postToken(_ form: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: tokenURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        request.httpBody = Data(form.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&").utf8)

        let data: Data
        do { (data, _) = try await URLSession.shared.data(for: request) } catch {
            throw GoogleAuthError.network(error.localizedDescription)
        }
        guard let reply = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
            throw GoogleAuthError.google("an unreadable reply from oauth2.googleapis.com")
        }
        if let error = reply.error {
            if error == "invalid_grant" { throw GoogleAuthError.signInExpired }
            throw GoogleAuthError.google(reply.error_description ?? error)
        }
        return reply
    }

    private nonisolated static func randomURLSafe(bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return base64URL(data)
    }

    private nonisolated static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
