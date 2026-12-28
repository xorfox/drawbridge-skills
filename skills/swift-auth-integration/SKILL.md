---
name: swift-auth-integration
description: Add Drawbridge login (OIDC) to a native Swift app for iOS or macOS. Covers the public PKCE client's redirect scheme, signing in through the system authentication session, Keychain token storage and refresh, sign-out, optional offline access and passkey enrollment, and verifying the flow on a device. Use when a Swift app (SwiftUI, iOS or macOS) needs to authenticate users against a Drawbridge realm. Requires an issuer URL and client ID from a registered public OIDC app.
---

# Drawbridge authentication for a native Swift app (iOS and macOS)

Wire a Swift app to authenticate users against a Drawbridge realm using OpenID Connect. The app is a **public client**: there is no client secret, and PKCE (S256) replaces it — nothing sensitive ships in the app. The whole flow is built on Apple's frameworks (`AuthenticationServices`, `CryptoKit`, `Security`), with no third-party dependency.

Tested stack: Swift 5 language mode, SwiftUI, iOS 16 and later, macOS 13 and later, including a Mac with App Sandbox on and a real iPhone.

If the project is not Swift (React Native, Flutter) or targets Android, stop and tell the user this skill covers Swift apps on Apple platforms only. The auth class in Step 3 works unchanged in a UIKit or AppKit app; only Step 4's view is SwiftUI.

## Before you start

You need three strings from an already-registered Drawbridge OIDC app:

1. **Issuer URL** — looks like `https://sso.drawbridge.xorfox.sh/realms/<realm-name>`
2. **Client ID** — looks like `app-my-app`
3. **The registered redirect URI** — for a native app this is a reverse-DNS scheme with a path, such as `com.example.myapp:/callback`

Copy the issuer URL verbatim from the realm overview page rather than composing it. It ends with the realm name and has no trailing slash.

A native app's redirect URI is not a web address. Take the app's bundle identifier, write it in lower case (Drawbridge refuses upper-case schemes), and add a path: bundle identifier `com.example.MyApp` gives `com.example.myapp:/callback`. It is exact-match, with no wildcards.

If the Drawbridge MCP server is connected, everything can be done without the dashboard: **`listRealms`** returns each realm's `realmIssuerURL` (that is the issuer URL — copy it verbatim; if more than one realm comes back, ask the user which one this app serves rather than guessing on a write action), and registering with **`registerOidcClient`** (public is the default client type — no `clientType` argument needed) with the scheme URI among its redirect URIs returns `issuerUrl` and `keycloakClientId` directly in the response. Otherwise the user registers an app in the Drawbridge dashboard (realm → Registered apps) as a public app with that redirect URI, and hands you the strings. A website and its native app can share one registered app: add the site's `https` redirect URIs to the same client.

## Collect these inputs

- Issuer URL, client ID and redirect URI (above)
- The Xcode targets the integration goes into: iOS, macOS, or both
- One decision, made after the basic sign-in passes Step 5: how staying signed in should feel. Ask the user "When someone opens the app after a break, what should happen?" and match the answer:
  - **"They pick up where they left off, for weeks, without ever seeing the sign-in page again."** That is offline access: a token that lasts 30 days and gets 30 more with each use. Apply the Offline access section below, and tell the user what it costs: Drawbridge shows no consent screen, so the app's own switch is the only consent, and the token outlives a sign-out on the website unless the app revokes it.
  - **"Signing in again is fine, but it should be instant, with no password to type."** That is passkeys: one Face ID or Touch ID prompt in place of the password. Apply the Passkeys section below. It only works once passkeys are switched on in the realm, which the realm's owner does in Drawbridge.
  - **"The default is fine."** With the default, a user signs in again after 30 minutes away, or 10 hours after signing in. Nothing to add.
  - The first two answers combine: a passkey makes the first sign-in instant, and offline access removes the ones after it.

The sign-in window shares the user's browser session by default. Change that only if the user says the app's sign-in must stay separate from the browser; the "Shared or private browser session" section below says how.

## No project yet

If the app already has an Xcode project, skip to Step 1.

Apple ships no command for creating one, so use XcodeGen: `brew install xcodegen`. Create a `Sources` folder beside this `project.yml`, then run `xcodegen generate` in that folder to produce the Xcode project:

```yaml
name: MyApp
options:
  deploymentTarget:
    iOS: "16.0"
    macOS: "13.0"
targets:
  MyApp:
    type: application
    platform: iOS
    sources: [Sources]
    info:
      path: iOS/Info.plist
      properties:
        CFBundleDisplayName: MyApp
        UILaunchScreen: {}
        CFBundleURLTypes:
          - CFBundleURLName: com.example.myapp
            CFBundleURLSchemes: [com.example.myapp]
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.example.myapp
        SWIFT_VERSION: "5.0"
  MyAppMac:
    type: application
    platform: macOS
    sources: [Sources]
    info:
      path: macOS/Info.plist
      properties:
        CFBundleDisplayName: MyApp
        CFBundleURLTypes:
          - CFBundleURLName: com.example.myapp
            CFBundleURLSchemes: [com.example.myapp]
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.example.myapp
        SWIFT_VERSION: "5.0"
        ENABLE_APP_SANDBOX: YES
        ENABLE_OUTGOING_NETWORK_CONNECTIONS: YES
```

Replace `MyApp` with the app's name and `com.example.myapp` with the scheme from "Before you start", everywhere it appears. If the app ships on one platform only, delete the other target and its `deploymentTarget` line. The project already declares the URL scheme and, on macOS, the sandbox settings, so Step 1 is done.

## Step 1 — Target settings

Skip this step if you created the project from the `project.yml` above.

**Declare the redirect scheme, on every target.** The scheme is the text before the first colon of the redirect URI. Each target's `Info.plist` needs a URL type for it, where the two `com.example.myapp` strings are that scheme:

```xml
<key>CFBundleURLTypes</key>
<array>
    <dict>
        <key>CFBundleURLName</key>
        <string>com.example.myapp</string>
        <key>CFBundleURLSchemes</key>
        <array>
            <string>com.example.myapp</string>
        </array>
    </dict>
</array>
```

Add it inside the top-level `<dict>`. If the target has no `Info.plist` file of its own (no `INFOPLIST_FILE` build setting, because Xcode generates one), don't hand-write one: give the user the click path and wait for their confirmation. "In Xcode, select the target, open the Info tab, expand URL Types, click +, and set URL Schemes to the scheme."

**On a macOS target, allow outgoing network connections.** The target needs App Sandbox on, with outgoing connections allowed. Where that lives depends on the project's format:

- **Current Xcode projects** keep both as build settings of the macOS target, in `project.pbxproj`: `ENABLE_APP_SANDBOX = YES;` and `ENABLE_OUTGOING_NETWORK_CONNECTIONS = YES;`, in each of the target's build configurations (the `XCBuildConfiguration` blocks whose `SDKROOT` is `macosx`). Add the second line where it is missing.
- **Older projects** keep them in the target's entitlements file, the one named by `CODE_SIGN_ENTITLEMENTS`, as `<key>com.apple.security.app-sandbox</key><true/>` and `<key>com.apple.security.network.client</key><true/>` inside the top-level `<dict>`.

If neither is present, the target has no App Sandbox. Don't create one by editing the project file: hand the click path to the user and wait for their confirmation. "In Xcode, select the macOS target, open Signing & Capabilities, click + Capability, add App Sandbox, and turn on Outgoing Connections (Client)."

An iOS target needs nothing beyond the URL type.

## Step 2 — Configuration

`DrawbridgeConfig.swift`:

```swift
/// The three strings from the app's Drawbridge registration. They are configuration, not secrets.
struct DrawbridgeConfig {
    let issuer: String
    let clientID: String
    let redirectURI: String
    var scope = "openid profile email"

    /// The part of the redirect URI before the first colon.
    var callbackScheme: String {
        guard let scheme = redirectURI.split(separator: ":").first else { return "" }
        return String(scheme)
    }
}

/// Options for one sign-in.
struct SignInOptions {
    /// `true` gives the sign-in window a private cookie store, so it shares nothing with the user's browser.
    var ephemeralBrowserSession = false
    /// `true` asks for an offline token. Set it only when the user asked to stay signed in.
    var offlineAccess = false
    /// `true` has the sign-in page offer passkey setup after the user signs in.
    var enrollPasskey = false
}

enum AppAuth {
    static let drawbridge = DrawbridgeConfig(
        issuer: "https://sso.drawbridge.xorfox.sh/realms/<realm-name>",
        clientID: "app-my-app",
        redirectURI: "com.example.myapp:/callback"
    )
}
```

## Step 3 — The auth manager

`DrawbridgeAuth.swift`. Write the next block to the file exactly as it is. If you can extract it mechanically instead of retyping it, do: it is the part of the skill where a transcription error is most likely.

```swift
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
```

What this gives the app:

- **Sign-in** opens the system sign-in window with a random `state`, `nonce` and PKCE verifier, and refuses any response that does not carry the matching `state` and `nonce`.
- **Tokens** live in the Keychain, so the user stays signed in across launches.
- **Refresh** has one entry point, `validAccessToken()`. Drawbridge ends a sign-in when it sees a refresh token used again after it was replaced, because that is what a stolen token looks like. One accidental repeat is tolerated. `validAccessToken()` keeps the app clear of that: it runs one refresh request at a time, makes concurrent callers wait for the same one, and always stores the new refresh token. Never call the token endpoint from anywhere else.
- **A rejected refresh is not an error to show.** It throws `sessionEnded` with the message "Sign in again", after clearing the tokens. A request that fails for lack of network keeps the tokens, so the next call simply retries.
- **Sign-out** ends the sign-in session, then revokes the refresh token, then clears the Keychain.
- **`email`** comes from the ID token's payload and is for display only. Its signature is not verified on the device; the app received it over a direct connection to Drawbridge, protected by PKCE, `state` and `nonce`. Your API must still verify access tokens (see Out of scope).

## Step 4 — The view

`ContentView.swift`. Adapt the UI to the app; keep the three calls as they are.

```swift
import SwiftUI

struct ContentView: View {
    @StateObject private var auth = DrawbridgeAuth(config: AppAuth.drawbridge)
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if auth.isSigningIn {
                ProgressView("Signing in…")
            } else if auth.isSignedIn {
                signedInView
            } else {
                signedOutView
            }
            if let message {
                Text(message)
            }
        }
        .padding()
    }

    private var signedInView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(auth.email.map { "Signed in as \($0)" } ?? "Signed in")
            Button("Get access token") { Task { await getAccessToken() } }
            Button("Sign out") { Task { await auth.signOut() } }
        }
    }

    private var signedOutView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Not signed in")
            Button("Sign in") { Task { await signIn() } }
        }
    }

    private func signIn() async {
        do {
            _ = try await auth.signIn(options: SignInOptions())
            message = nil
        } catch {
            message = DrawbridgeAuth.isUserCancellation(error) ? nil : error.localizedDescription
        }
    }

    private func getAccessToken() async {
        do {
            // This is the call every authenticated request starts with.
            _ = try await auth.validAccessToken()
            message = "Access token valid until \(Self.timeString(auth.tokens?.expiresAt))"
        } catch {
            message = error.localizedDescription
        }
    }

    private static func timeString(_ date: Date?) -> String {
        guard let date else { return "an unknown time" }
        return DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .medium)
    }
}
```

A project created from the `project.yml` above has no entry point yet. Add `MyApp.swift` to `Sources`, once for both targets:

```swift
import SwiftUI

@main
struct MyApp: App {
    var body: some Scene {
        Window("MyApp", id: "main") {
            ContentView()
        }
    }
}
```

`Window` rather than `WindowGroup` is deliberate: it is what keeps an email verification link from opening a second window on macOS.

Replace an existing app's root view with this one, or wire the three calls (`signIn`, `validAccessToken`, `signOut`) into the app's own sign-in screen. `validAccessToken()` returns the token to send to your API as `Authorization: Bearer <accessToken>`; never print it.

## Step 5 — Verify

**Verify yourself before reporting done:**

1. Fetch `<issuer URL>/.well-known/openid-configuration` and confirm it returns JSON — this proves the issuer resolves and is reachable. A failure here means a wrong or unreachable issuer; fix that before anything else.
2. Confirm Drawbridge accepts the redirect URI, before anyone opens Xcode. Replace the angle-bracket placeholders, with the redirect URI URL-encoded:

   ```sh
   curl -s -o /dev/null -w '%{http_code}\n' "<issuer URL>/protocol/openid-connect/auth?client_id=<client ID>&redirect_uri=<redirect URI>&response_type=code&scope=openid&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256"
   ```

   `200` means the login page was served and the redirect URI is accepted. `400` means it was refused: either it is not registered for this client, or this Drawbridge does not accept native redirect URIs. Compare the URI character for character, and check its scheme is lower case.
3. Compare the three strings in `AppAuth` with the registration.
4. Build each target the integration goes into (in Xcode, or `xcodebuild -scheme <scheme> build`). That needs a Mac with Xcode: if you are not on one, hand the build to the user before going further.

**Then hand this checklist to the user** — the sign-in round-trip needs a device:

1. Run the app and press Sign in. On macOS a system prompt appears first, naming the SSO host ("<App> Wants to Use <sso host> to Sign In"); confirm it. Then the realm's Drawbridge login page appears.
2. Sign in — the window closes and the app shows the signed-in email.
3. Press Get access token — the app shows the time the access token expires.
4. Leave the app for five minutes, then press Get access token again — the expiry time is later than before, and no sign-in window appeared: the token was refreshed.
5. Quit and relaunch the app — still signed in.
6. Press Sign out — a window appears briefly and the app shows Not signed in.
7. Press Sign in — the login page asks for credentials, because signing out ended the browser session too.

If the user reports a failure, walk the troubleshooting table below before changing any code — the cause is almost always configuration, not the wiring.

Once every step passes, ask the user the question from "Collect these inputs" about how staying signed in should feel, and apply the section each answer names.

## Shared or private browser session

`SignInOptions.ephemeralBrowserSession` decides whether the sign-in window shares a session with the user's browser.

- **Shared (`false`, the default).** The window uses the browser's session. Someone already signed in to the realm on the web is signed in with one tap and no login form, and a user who signs out of the website is signed out of the app at their next refresh. Signing out of the app therefore has to end that browser session too, which `signOut()` does. A sign-in the user cancels can leave a browser session without tokens in the app: the app treats that as signed out, and the next sign-in is the one-tap kind.
- **Private (`true`).** The window gets its own cookie store and always shows the login page. Choose it when the app's sign-in must stay separate from the browser, for example when several accounts share a device.

## How long users stay signed in

The lifetimes below are realm defaults. The realm's owner can change them in the Keycloak console.

| What the app asks for | How long the user stays signed in | What ends it |
| --- | --- | --- |
| Nothing extra (the default) | The access token lasts 5 minutes. The refresh token lasts as long as the sign-in session: 30 minutes without a refresh, and 10 hours after sign-in at the latest | Either limit, or signing out. Then the user signs in again |
| `offlineAccess: true` | Up to 30 days without use, and every refresh moves that date 30 days ahead | 30 days without a refresh, sign-out from the app, or the user revoking it in their account |
| `enrollPasskey: true` | Changes no limit. It makes each new sign-in one Touch ID or Face ID prompt | — |

With the default, a user who leaves the app for more than 30 minutes signs in again. For most apps that is the right trade-off, and passkeys are what make it cheap.

## Offline access (opt-in)

Ask for an offline token only when the user asks to stay signed in, through the app's own control. In Step 4's view that is a switch the user turns on before signing in. Never request it on every sign-in.

```swift
@State private var keepMeSignedIn = false

// In signedOutView, above the Sign in button:
Toggle("Keep me signed in", isOn: $keepMeSignedIn)

// signIn passes the switch's value:
_ = try await auth.signIn(options: SignInOptions(offlineAccess: keepMeSignedIn))
```

Before offering it, know what it means:

- **The app's control is the only consent.** Drawbridge shows no consent screen for offline access: the token is granted silently.
- **It outlives the browser session.** Signing out on the website, or ending the sign-in session, does not end an offline token. Only a call to the revocation endpoint does, which `signOut()` makes. An app that skips `signOut()` leaves the token live.
- **It effectively never expires while in use.** Each refresh gives it another 30 days.
- **One refresh at a time matters more.** Replaying an old offline token ends the sign-in, the same as for any other token.

## Passkeys (opt-in)

Passkeys work inside the sign-in window on both platforms, verified on a Mac with Touch ID and on a real iPhone with Face ID.

**Signing in** needs nothing from the app: the realm's login page offers the passkey itself.

**Enrolling** is the app's job. Drawbridge has no screen for it and the login page only offers sign-in, so a user with no passkey never gets one unless the app asks. Pass `enrollPasskey: true` on a sign-in and the page takes the user through passkey setup after they sign in. That setup is compulsory for that sign-in, so ask the user first ("Set up Face ID?") and only then send the option. `signIn` reports the outcome:

| Result | Meaning | What the app does |
| --- | --- | --- |
| `.enrolled` | Passkey created | Remember it and stop offering |
| `.cancelled` | The user backed out of the setup page | Offer again on a later sign-in, never twice in one sign-in |
| `.unavailable` | The realm does not let users create a passkey. The sign-in itself succeeded | Stop offering: this realm cannot do it |

The app's own sign-in screen asks, with a button whose label is the question. Tapping it is the yes, so the option is never sent without the user's choice. On macOS say "Touch ID" instead of "Face ID" in the label.

```swift
@AppStorage("passkeyOffered") private var passkeyOffered = false

// In signedOutView, below the Sign in button. It disappears once the user has answered.
if !passkeyOffered {
    Button("Sign in and set up Face ID") { Task { await signIn(enrollPasskey: true) } }
}

// signIn takes the answer. If the app also offers offline access, set options.offlineAccess here too.
private func signIn(enrollPasskey: Bool = false) async {
    do {
        var options = SignInOptions()
        options.enrollPasskey = enrollPasskey
        let enrollment = try await auth.signIn(options: options)
        if enrollPasskey, enrollment != .cancelled { passkeyOffered = true }
        message = Self.note(for: enrollment)
    } catch {
        message = DrawbridgeAuth.isUserCancellation(error) ? nil : error.localizedDescription
    }
}

private static func note(for enrollment: PasskeyEnrollment) -> String? {
    switch enrollment {
    case .notRequested: return nil
    case .enrolled: return "Passkey added."
    case .cancelled: return "Passkey setup was skipped."
    case .unavailable: return "This realm does not let users create a passkey."
    }
}
```

Passkeys are off on every realm until the realm's owner turns them on. The owner does that in Drawbridge, on the realm's page: the **Passkeys** card, switch **Allow passkeys** on. If the Drawbridge MCP server is connected, an agent can do it with **`setRealmPasskeys`** (`realmName`, `enabled: true`). It is a HIGH-risk tool: the call raises a pending action, the change happens only after the owner approves it, and it needs the `sign-in:write` scope. Confirm with **`getRealmEmailConfig`** that `passkeysEnabled` is true before you rely on it. The app itself cannot turn passkeys on.

Until the owner does, the login page offers no passkey. `.unavailable` is a different case: the realm does not let users create a passkey at all, which is a separate setting in Keycloak that Drawbridge does not manage. The iOS simulator holds no passkey, so test on a real device.

## Email verification and password reset

If the realm requires a verified email and the user registers inside the sign-in window, the page waits on "check your email". The link opens in the user's browser, outside the window. The user then returns to the window and follows the page's own link to continue; if they closed the window, they sign in again. Password reset behaves the same way. No code is involved: put those two sentences in the app's sign-in help.

On macOS the link can open a second copy of the app's window. Use `Window` instead of `WindowGroup` in the app's scene, or handle `onOpenURL` and ignore the callback, so the link does not create a new window.

## Getting users into the realm

By default only the realm admin has an account. Ask the user how other people should get in:

1. **Open self-registration with email verification** (the sensible default — the login page gets a Register link, signups must click a link in their email)
2. **Open self-registration, no verification** (anyone can sign up with any address)
3. **Invite-only** (accounts are created by the realm admin; nothing to configure)

Then make it so, using the Drawbridge MCP server if it is connected:

- Call **`getRealmEmailConfig`** with the realm name first. It returns the registration toggles plus SMTP state.
- For option 1 or password reset, SMTP must be configured and verified. If the response shows SMTP is not configured, surface the `setupUrl` it returns **to the user** — the agent cannot set SMTP credentials; this is a deliberate security boundary. The user configures and tests SMTP in their browser, then call `getRealmEmailConfig` again to confirm `smtpConfigured` is true before going further.
- Call **`setUserRegistration`** with only the toggles being changed: `registrationEnabled` (the Register link), `emailVerificationEnabled` (requires registration **and** verified SMTP), `passwordResetEnabled` (requires verified SMTP). Disabling registration force-disables email verification. Errors come back as actionable sentences — read them to the user rather than guessing.
- If no MCP server is connected, or the tools are unavailable, the user sets the same toggles in the Drawbridge dashboard (realm → email/registration settings).

## Going to production

The redirect URI does not change between environments: it names the app, not a server. The realm does, so keep the issuer URL and client ID per build configuration (an xcconfig file, or an `Info.plist` key read in Step 2) instead of editing the Swift file. Once the app ships, keep its bundle identifier's scheme as registered: a different redirect URI is a different registration.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| Redirected to login, then an "invalid redirect uri" error | The `redirectURI` does not exactly match a registered one. Compare character for character, and check the scheme is lower case. |
| The login page opens, the user signs in, and the app stays signed out | The callback's scheme does not match `callbackScheme`. It is the text before the first colon of the registered redirect URI. |
| Crash at sign-in: "Cannot start ASWebAuthenticationSession without providing presentation context" | `presentationContextProvider` is not set, or the `presentationAnchor` method is missing. It is required on iOS as well as macOS. |
| The app freezes when the sign-in window opens (macOS) | `presentationAnchor` called `DispatchQueue.main.sync`. It already runs on the main thread: keep `MainActor.assumeIsolated`. |
| macOS shows a prompt naming the SSO host on every sign-in and sign-out | Expected. It is Apple's consent prompt for sharing the browser session, and the app cannot suppress it. |
| Tokens are gone after relaunch, or the console shows `errSecMissingEntitlement` (-34018) | On macOS the Keychain store needs the App Sandbox entitlement from Step 1, or the Keychain Sharing capability. Turn one of them on. |
| Refresh fails with "Session not active", "Token is not active" or "Offline user session not found" | The sign-in session ended: 30 minutes without a refresh, 10 hours after sign-in, or a sign-out. The app shows "Sign in again". This is expected. |
| Refresh fails with "Maximum allowed refresh token reuse exceeded" | Something refreshed twice at once, or replayed an old token. Every refresh must go through `validAccessToken()`. The user has to sign in again. |
| The sign-in page sits on "check your email" | Email verification. The link opens in the browser; the user returns to the window and continues from the page. |
| A second app window opens on macOS during email verification | The scene uses `WindowGroup`. Switch to `Window`, or ignore the callback in `onOpenURL`. |
| The user cancelled a sign-in, and the next sign-in skips the login form | The cancelled attempt left a session in the shared browser. It is the one-tap sign-in described under "Shared or private browser session"; use an ephemeral session if the app must always ask. |
| The login page offers no passkey | Passkeys are off for the realm. The owner turns them on in Drawbridge (realm page → Passkeys → Allow passkeys), or an agent calls `setRealmPasskeys` and the owner approves. |
| Enrollment returns `.unavailable` | The realm does not let users create a passkey. The owner re-enables **Webauthn Register Passwordless** under Authentication → Required actions in the Keycloak console. |
| No passkey is offered in the iOS simulator | The simulator holds no passkey. It can only offer the QR code flow for a passkey on another device. Test on a real device. |
| Xcode's console shows `RBSServiceErrorDomain … "Client not entitled"` at sign-in | Harmless noise from iOS. It appears when running on a device with a Personal Team, and does not affect sign-in. |

## Out of scope

- Registering the OIDC client itself — use `registerOidcClient` (MCP) or the Drawbridge dashboard.
- Android, React Native, Flutter.
- Sign-in through the user's default browser with a loopback redirect (`http://127.0.0.1`). The system sign-in window covers the same need without a local listener.
- Turning passkeys on for a realm: the realm's owner does that in Drawbridge, or approves an agent's `setRealmPasskeys` call.
- Verifying access tokens — the access token your app receives is a JWT your API must verify on every request. See the **api-token-validation** skill.
