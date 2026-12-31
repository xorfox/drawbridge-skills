import AuthenticationServices
import Combine
import CryptoKit
import Foundation
import Security

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// What a sign-in that asked for passkey enrollment achieved.
enum PasskeyEnrollment {
    case notRequested
    case enrolled      // the user created a passkey
    case cancelled     // the user backed out of the setup page
    case unavailable   // the realm does not let users create a passkey
}

enum DrawbridgeAuthError: Error, LocalizedError {
    case badIssuer
    case webSessionUnavailable
    case rejected(String)
    case invalidCallback
    case requestFailed(Int)
    case sessionEnded

    var errorDescription: String? {
        switch self {
        case .badIssuer:
            return "The issuer URL did not return an OpenID Connect discovery document."
        case .webSessionUnavailable:
            return "The system could not open the sign-in window."
        case .rejected(let error):
            return "Sign-in was refused (\(error))."
        case .invalidCallback:
            return "The sign-in response was missing, malformed, or does not belong to this sign-in."
        case .requestFailed(let status):
            return "A request to the identity provider failed (HTTP \(status))."
        case .sessionEnded:
            return "The session has ended. Sign in again."
        }
    }
}

/// The signed-in user's tokens.
struct Tokens: Codable {
    var accessToken: String
    var refreshToken: String?
    var idToken: String?
    var expiresAt: Date   // when the access token stops being valid
    var offline: Bool     // the sign-in asked for `offlineAccess`
}

/// Keeps the tokens in the Keychain, under a service name that includes the client ID,
/// so two clients (a dev realm and a prod realm, for example) never share a session.
enum KeychainStore {
    private static func baseQuery(clientID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "\(Bundle.main.bundleIdentifier ?? "app").drawbridge.\(clientID)",
            kSecAttrAccount as String: "tokens",
            kSecUseDataProtectionKeychain as String: true
        ]
    }

    static func load(clientID: String) -> Tokens? {
        var query = baseQuery(clientID: clientID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Tokens.self, from: data)
    }

    static func save(_ tokens: Tokens, clientID: String) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let query = baseQuery(clientID: clientID)
        let attributes = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            _ = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
    }

    static func clear(clientID: String) {
        _ = SecItemDelete(baseQuery(clientID: clientID) as CFDictionary)
    }
}

@MainActor
final class DrawbridgeAuth: NSObject, ObservableObject {
    @Published private(set) var tokens: Tokens?
    @Published private(set) var isSigningIn = false

    let config: DrawbridgeConfig

    private var endpoints: Endpoints?
    private var webSession: ASWebAuthenticationSession?
    /// The refresh request in flight, if any. Every caller waits for the same one.
    private var refreshTask: Task<Tokens, Error>?

    init(config: DrawbridgeConfig) {
        self.config = config
        tokens = KeychainStore.load(clientID: config.clientID)
    }

    var isSignedIn: Bool { tokens != nil }

    /// The email in the ID token, for display only. Its signature is not verified on the device.
    var email: String? {
        guard let idToken = tokens?.idToken else { return nil }
        return Self.claims(of: idToken)?["email"] as? String
    }

    // MARK: - Sign in

    @discardableResult
    func signIn(options: SignInOptions = SignInOptions()) async throws -> PasskeyEnrollment {
        isSigningIn = true
        defer { isSigningIn = false }

        let endpoints = try await loadEndpoints()
        let verifier = Self.randomToken(byteCount: 32)
        let state = Self.randomToken(byteCount: 16)
        let nonce = Self.randomToken(byteCount: 16)

        var scope = config.scope
        if options.offlineAccess { scope += " offline_access" }

        var items = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "code_challenge", value: Self.codeChallenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        if options.enrollPasskey {
            items.append(URLQueryItem(name: "kc_action", value: "webauthn-register-passwordless"))
        }
        guard let requestURL = Self.addingQueryItems(items, to: endpoints.authorization) else {
            throw DrawbridgeAuthError.badIssuer
        }

        let callbackURL = try await openWebSession(to: requestURL, ephemeral: options.ephemeralBrowserSession)
        let callback = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func query(_ name: String) -> String? {
            callback.first { $0.name == name }?.value
        }

        if let error = query("error") {
            throw DrawbridgeAuthError.rejected(error)
        }
        guard let code = query("code"), query("state") == state else {
            throw DrawbridgeAuthError.invalidCallback
        }
        if let issuer = query("iss"), issuer != config.issuer {
            throw DrawbridgeAuthError.invalidCallback
        }

        let (status, data) = try await postForm([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": config.redirectURI,
            "client_id": config.clientID,
            "code_verifier": verifier
        ], to: endpoints.token)

        guard status == 200,
              let response = try? Self.decoder().decode(TokenResponse.self, from: data) else {
            throw DrawbridgeAuthError.requestFailed(status)
        }
        if let idToken = response.idToken, Self.claims(of: idToken)?["nonce"] as? String != nonce {
            throw DrawbridgeAuthError.invalidCallback
        }

        store(Tokens(
            accessToken: response.accessToken,
            refreshToken: response.refreshToken,
            idToken: response.idToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(response.expiresIn)),
            offline: options.offlineAccess
        ))

        guard options.enrollPasskey else { return .notRequested }
        switch query("kc_action_status") {
        case "success": return .enrolled
        case "cancelled": return .cancelled
        default: return .unavailable
        }
    }

    // MARK: - Access token and refresh

    /// Returns an access token with at least a minute of life left, refreshing it first if needed.
    /// Callers that arrive while a refresh is running wait for that same refresh.
    func validAccessToken() async throws -> String {
        if let tokens, tokens.expiresAt.timeIntervalSinceNow > 60 {
            return tokens.accessToken
        }
        if let refreshTask {
            return try await refreshTask.value.accessToken
        }
        let task = Task { try await self.refreshTokens() }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value.accessToken
    }

    private func refreshTokens() async throws -> Tokens {
        guard let current = tokens, let refreshToken = current.refreshToken else {
            throw DrawbridgeAuthError.sessionEnded
        }
        let endpoints = try await loadEndpoints()
        let (status, data) = try await postForm([
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": config.clientID
        ], to: endpoints.token)

        guard status == 200,
              let response = try? Self.decoder().decode(TokenResponse.self, from: data) else {
            // A rejected refresh means the sign-in is over. A request that failed for lack of network never gets here.
            clearTokens()
            throw DrawbridgeAuthError.sessionEnded
        }
        let updated = Tokens(
            accessToken: response.accessToken,
            refreshToken: response.refreshToken ?? current.refreshToken,
            idToken: response.idToken ?? current.idToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(response.expiresIn)),
            offline: current.offline
        )
        store(updated)
        return updated
    }

    // MARK: - Sign out

    func signOut() async {
        guard let tokens else { return }
        let endpoints = try? await loadEndpoints()

        // 1. End the sign-in session itself, so the next sign-in asks for credentials again.
        if let endSession = endpoints?.endSession {
            var items = [
                URLQueryItem(name: "client_id", value: config.clientID),
                URLQueryItem(name: "post_logout_redirect_uri", value: config.redirectURI)
            ]
            if let idToken = tokens.idToken {
                items.append(URLQueryItem(name: "id_token_hint", value: idToken))
            }
            if let url = Self.addingQueryItems(items, to: endSession) {
                _ = try? await openWebSession(to: url, ephemeral: false)
            }
        }

        // 2. Revoke the refresh token. This is the only step that ends an offline token.
        if let refreshToken = tokens.refreshToken, let revoke = endpoints?.revocation {
            _ = try? await postForm([
                "token": refreshToken,
                "token_type_hint": "refresh_token",
                "client_id": config.clientID
            ], to: revoke)
        }

        clearTokens()
    }

    // MARK: - Private

    private func store(_ tokens: Tokens) {
        self.tokens = tokens
        KeychainStore.save(tokens, clientID: config.clientID)
    }

    private func clearTokens() {
        tokens = nil
        KeychainStore.clear(clientID: config.clientID)
    }

    private struct Endpoints {
        let authorization: URL
        let token: URL
        let endSession: URL?
        let revocation: URL?
    }

    /// Reads the realm's discovery document once and keeps the endpoints.
    private func loadEndpoints() async throws -> Endpoints {
        if let endpoints { return endpoints }
        guard let url = URL(string: "\(config.issuer)/.well-known/openid-configuration") else {
            throw DrawbridgeAuthError.badIssuer
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let document = try? Self.decoder().decode(DiscoveryDocument.self, from: data),
              let authorization = URL(string: document.authorizationEndpoint),
              let token = URL(string: document.tokenEndpoint) else {
            throw DrawbridgeAuthError.badIssuer
        }
        let endpoints = Endpoints(
            authorization: authorization,
            token: token,
            endSession: document.endSessionEndpoint.flatMap { URL(string: $0) },
            revocation: document.revocationEndpoint.flatMap { URL(string: $0) }
        )
        self.endpoints = endpoints
        return endpoints
    }

    private func openWebSession(to url: URL, ephemeral: Bool) async throws -> URL {
        let scheme = config.callbackScheme
        defer { webSession = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callbackURL, error in
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(throwing: DrawbridgeAuthError.invalidCallback)
                }
            }
            session.prefersEphemeralWebBrowserSession = ephemeral
            session.presentationContextProvider = self
            webSession = session

            if !session.start() {
                webSession = nil
                continuation.resume(throwing: DrawbridgeAuthError.webSessionUnavailable)
            }
        }
    }

    private func postForm(_ parameters: [String: String], to url: URL) async throws -> (status: Int, data: Data) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(parameters
            .map { "\($0.key)=\(Self.formEncode($0.value))" }
            .joined(separator: "&")
            .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    private static func randomToken(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return Data(bytes).base64URLEncoded()
    }

    private static func codeChallenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded()
    }

    private static func addingQueryItems(_ items: [URLQueryItem], to url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = items
        return components.url
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func isUserCancellation(_ error: Error) -> Bool {
        (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
    }

    /// The payload of a JWT. The signature is not checked: use this for display only.
    private static func claims(of jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var base64 = parts[1]
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

extension DrawbridgeAuth: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // The session calls this on the main thread, but the method must be nonisolated to satisfy the protocol.
        MainActor.assumeIsolated {
            #if os(macOS)
            NSApp.windows.first { $0.isKeyWindow } ?? NSApp.windows.first!
            #else
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }?
                .windows.first { $0.isKeyWindow }
            ?? UIWindow()
            #endif
        }
    }
}

private struct DiscoveryDocument: Decodable {
    let authorizationEndpoint: String
    let tokenEndpoint: String
    let endSessionEndpoint: String?
    let revocationEndpoint: String?
}

private struct TokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String?
    let idToken: String?
    let expiresIn: Int
}

extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
