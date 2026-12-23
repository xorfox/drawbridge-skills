import Foundation
import AuthenticationServices
import CryptoKit

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

@MainActor
final class AuthManager: NSObject, ObservableObject {

    // MARK: - Constants
    static let issuer        = "https://sso.drawbridge.xorfox.sh/realms/test-xorfox-com-5"
    static let clientID      = "app-swift-spike"
    static let redirectURI   = "sh.xorfox.drawbridge.spike:/callback"
    static let callbackScheme = "sh.xorfox.drawbridge.spike"
    static let scope         = "openid profile email"

    // MARK: - Published
    @Published var isSignedIn = false
    @Published var userEmail: String?
    @Published var logLines: [String] = []
    @Published var tamperNextExchange = false

    // Previous RT (auto-saved on every refresh, for replay tests)
    private var savedOldRefreshToken: String?

    // Session A tokens (for cross-session scope test)
    private var sessionARefreshToken: String?

    // MARK: - Token storage (memory only – never written to disk or logged)
    private var accessToken: String?
    private var refreshToken: String?
    private var idToken: String?

    // MARK: - Discovered endpoints
    private var authorizationEndpoint: URL?
    private var tokenEndpoint: URL?
    private var endSessionEndpoint: URL?
    private var revocationEndpoint: URL?

    // MARK: - In-flight PKCE state
    private var pendingState: String?

    // MARK: - Logging (claims and status codes only, no tokens)
    func log(_ message: String) {
        let ts = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let line = "[\(ts)] \(message)"
        logLines.append(line)
        print(line)
    }

    // MARK: - Discovery
    func fetchDiscovery() async throws {
        let url = URL(string: "\(AuthManager.issuer)/.well-known/openid-configuration")!
        log("Fetching discovery: \(url)")
        let (data, response) = try await URLSession.shared.data(from: url)
        let http = response as! HTTPURLResponse
        log("Discovery HTTP \(http.statusCode)")
        guard http.statusCode == 200 else { throw AuthError.httpError(http.statusCode) }
        let doc = try JSONDecoder().decode(OIDCDiscovery.self, from: data)
        authorizationEndpoint = URL(string: doc.authorizationEndpoint)
        tokenEndpoint         = URL(string: doc.tokenEndpoint)
        endSessionEndpoint    = doc.endSessionEndpoint.flatMap { URL(string: $0) }
        revocationEndpoint    = doc.revocationEndpoint.flatMap { URL(string: $0) }
            ?? URL(string: "\(AuthManager.issuer)/protocol/openid-connect/revoke")
        log("auth=\(doc.authorizationEndpoint)")
        log("token=\(doc.tokenEndpoint)")
        log("end_session=\(doc.endSessionEndpoint ?? "none")")
        log("revocation=\(revocationEndpoint?.absoluteString ?? "none")")
    }

    // MARK: - Sign In
    func signIn(ephemeral: Bool = false) async {
        log("--- Sign In (ephemeral=\(ephemeral)) ---")
        do {
            if authorizationEndpoint == nil { try await fetchDiscovery() }
            guard let authURL = authorizationEndpoint, let tokenURL = tokenEndpoint else {
                log("ERROR: endpoints unavailable"); return
            }

            let verifier  = generateCodeVerifier()
            let challenge = codeChallenge(for: verifier)
            let state     = generateState()
            pendingState  = state

            var comps = URLComponents(url: authURL, resolvingAgainstBaseURL: false)!
            comps.queryItems = [
                URLQueryItem(name: "response_type",          value: "code"),
                URLQueryItem(name: "client_id",              value: AuthManager.clientID),
                URLQueryItem(name: "redirect_uri",           value: AuthManager.redirectURI),
                URLQueryItem(name: "scope",                  value: AuthManager.scope),
                URLQueryItem(name: "state",                  value: state),
                URLQueryItem(name: "code_challenge",         value: challenge),
                URLQueryItem(name: "code_challenge_method",  value: "S256"),
            ]
            guard let requestURL = comps.url else { log("ERROR: bad auth URL"); return }
            log("Opening ASWebAuthenticationSession (ephemeral=\(ephemeral))")

            let callbackURL = try await openSession(url: requestURL, ephemeral: ephemeral)
            log("Callback: \(callbackURL.absoluteString)")

            let cbComps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)!
            if let error = cbComps.queryItems?.first(where: { $0.name == "error" })?.value {
                let desc = cbComps.queryItems?.first(where: { $0.name == "error_description" })?.value ?? ""
                log("ERROR from server: \(error) – \(desc)")
                return
            }
            guard
                let code          = cbComps.queryItems?.first(where: { $0.name == "code" })?.value,
                let returnedState = cbComps.queryItems?.first(where: { $0.name == "state" })?.value
            else { log("ERROR: no code in callback"); return }

            guard returnedState == pendingState else { log("ERROR: state mismatch"); return }
            log("Code received ✓, state OK ✓")

            try await exchangeCode(code: code, verifier: verifier, tokenURL: tokenURL)

        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            log("User cancelled sign-in")
        } catch {
            log("Sign-in error: \(error)")
        }
    }

    func signInPasskey() async {
        log("--- Sign In with passkey registration (kc_action=webauthn-register-passwordless) ---")
        do {
            if authorizationEndpoint == nil { try await fetchDiscovery() }
            guard let authURL = authorizationEndpoint, let tokenURL = tokenEndpoint else {
                log("ERROR: endpoints unavailable"); return
            }

            let verifier  = generateCodeVerifier()
            let challenge = codeChallenge(for: verifier)
            let state     = generateState()
            pendingState  = state

            var comps = URLComponents(url: authURL, resolvingAgainstBaseURL: false)!
            comps.queryItems = [
                URLQueryItem(name: "response_type",          value: "code"),
                URLQueryItem(name: "client_id",              value: AuthManager.clientID),
                URLQueryItem(name: "redirect_uri",           value: AuthManager.redirectURI),
                URLQueryItem(name: "scope",                  value: AuthManager.scope),
                URLQueryItem(name: "state",                  value: state),
                URLQueryItem(name: "code_challenge",         value: challenge),
                URLQueryItem(name: "code_challenge_method",  value: "S256"),
                URLQueryItem(name: "kc_action",              value: "webauthn-register-passwordless"),
            ]
            guard let requestURL = comps.url else { log("ERROR: bad auth URL"); return }
            log("Opening ASWebAuthenticationSession")

            let callbackURL = try await openSession(url: requestURL, ephemeral: false)
            log("Callback: \(callbackURL.absoluteString)")

            let cbComps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)!
            if let error = cbComps.queryItems?.first(where: { $0.name == "error" })?.value {
                let desc = cbComps.queryItems?.first(where: { $0.name == "error_description" })?.value ?? ""
                log("ERROR from server: \(error) – \(desc)"); return
            }
            guard
                let code          = cbComps.queryItems?.first(where: { $0.name == "code" })?.value,
                let returnedState = cbComps.queryItems?.first(where: { $0.name == "state" })?.value
            else { log("ERROR: no code in callback"); return }

            guard returnedState == pendingState else { log("ERROR: state mismatch"); return }
            log("Code received ✓, state OK ✓")
            try await exchangeCode(code: code, verifier: verifier, tokenURL: tokenURL)

        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            log("User cancelled")
        } catch { log("Passkey sign-in error: \(error)") }
    }

    // MARK: - Token exchange
    private func exchangeCode(code: String, verifier: String, tokenURL: URL) async throws {
        let actualVerifier: String
        if tamperNextExchange {
            tamperNextExchange = false
            actualVerifier = generateCodeVerifier() // random wrong verifier
            log("⚠️ TAMPERED: substituting wrong code_verifier")
        } else {
            actualVerifier = verifier
        }
        log("Exchanging code…")
        let verifier = actualVerifier
        let body: [String: String] = [
            "grant_type":    "authorization_code",
            "code":          code,
            "redirect_uri":  AuthManager.redirectURI,
            "client_id":     AuthManager.clientID,
            "code_verifier": verifier,
        ]
        let (data, http) = try await postForm(to: tokenURL, params: body)
        log("Token exchange HTTP \(http.statusCode)")
        guard http.statusCode == 200 else {
            log("Token error body: \(String(data: data, encoding: .utf8) ?? "")")
            throw AuthError.httpError(http.statusCode)
        }
        try applyTokenResponse(data: data)
    }

    // MARK: - Refresh
    func refresh() async {
        log("--- Refresh ---")
        guard let rt = refreshToken, let tokenURL = tokenEndpoint else {
            log("ERROR: no refresh token or endpoint"); return
        }
        do {
            let body: [String: String] = [
                "grant_type":    "refresh_token",
                "refresh_token": rt,
                "client_id":     AuthManager.clientID,
            ]
            let (data, http) = try await postForm(to: tokenURL, params: body)
            log("Refresh HTTP \(http.statusCode)")
            guard http.statusCode == 200 else {
                log("Refresh error: \(String(data: data, encoding: .utf8) ?? "")")
                return
            }
            let oldRT = refreshToken
            try applyTokenResponse(data: data)
            log("Refresh token changed: \(oldRT != refreshToken)")
        } catch { log("Refresh error: \(error)") }
    }

    // MARK: - Logout
    func logout() async {
        log("--- Logout ---")
        guard let endURL = endSessionEndpoint else {
            log("No end_session_endpoint; clearing tokens locally")
            clearTokens(); return
        }
        var comps = URLComponents(url: endURL, resolvingAgainstBaseURL: false)!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "client_id",               value: AuthManager.clientID),
            URLQueryItem(name: "post_logout_redirect_uri", value: AuthManager.redirectURI),
        ]
        if let idt = idToken {
            items.append(URLQueryItem(name: "id_token_hint", value: idt))
        }
        comps.queryItems = items
        guard let logoutURL = comps.url else { log("ERROR: bad logout URL"); return }
        log("Opening logout session")
        do {
            let cb = try await openSession(url: logoutURL, ephemeral: false)
            log("Logout redirect received: \(cb)")
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            log("Logout session dismissed (expected if Keycloak redirects without embedded browser)")
        } catch { log("Logout error: \(error)") }
        clearTokens()
        log("Tokens cleared")
    }

    // MARK: - Step 8: loopback redirect (macOS only)
#if os(macOS)
    static let loopbackRedirectURI = "http://127.0.0.1:8765/callback"

    func signInLoopback() async {
        log("--- Sign In (loopback redirect, macOS) ---")
        do {
            if authorizationEndpoint == nil { try await fetchDiscovery() }
            guard let authURL = authorizationEndpoint, let tokenURL = tokenEndpoint else {
                log("ERROR: endpoints unavailable"); return
            }

            let verifier  = generateCodeVerifier()
            let challenge = codeChallenge(for: verifier)
            let state     = generateState()
            pendingState  = state

            var comps = URLComponents(url: authURL, resolvingAgainstBaseURL: false)!
            comps.queryItems = [
                URLQueryItem(name: "response_type",         value: "code"),
                URLQueryItem(name: "client_id",             value: AuthManager.clientID),
                URLQueryItem(name: "redirect_uri",          value: AuthManager.loopbackRedirectURI),
                URLQueryItem(name: "scope",                 value: AuthManager.scope),
                URLQueryItem(name: "state",                 value: state),
                URLQueryItem(name: "code_challenge",        value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
            ]
            guard let requestURL = comps.url else { log("ERROR: bad auth URL"); return }

            log("Starting loopback listener on port 8765")
            let callbackURL = try await runLoopbackServer(port: 8765) {
                self.log("Opening system browser")
                NSWorkspace.shared.open(requestURL)
            }
            log("Callback: \(callbackURL)")

            let cbComps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)!
            if let error = cbComps.queryItems?.first(where: { $0.name == "error" })?.value {
                log("ERROR from server: \(error)"); return
            }
            guard
                let code          = cbComps.queryItems?.first(where: { $0.name == "code" })?.value,
                let returnedState = cbComps.queryItems?.first(where: { $0.name == "state" })?.value
            else { log("ERROR: no code in callback"); return }
            guard returnedState == pendingState else { log("ERROR: state mismatch"); return }
            log("Code received ✓, state OK ✓")

            // Exchange using loopback redirect_uri
            log("Exchanging code…")
            let body: [String: String] = [
                "grant_type":    "authorization_code",
                "code":          code,
                "redirect_uri":  AuthManager.loopbackRedirectURI,
                "client_id":     AuthManager.clientID,
                "code_verifier": verifier,
            ]
            let (data, http) = try await postForm(to: tokenURL, params: body)
            log("Token exchange HTTP \(http.statusCode)")
            guard http.statusCode == 200 else {
                log("Token error: \(String(data: data, encoding: .utf8) ?? "")"); return
            }
            try applyTokenResponse(data: data)
        } catch {
            log("Loopback sign-in error: \(error)")
        }
    }

    // Simple single-connection HTTP listener using POSIX sockets.
    // onListening is called once the socket is bound and ready, before accept blocks.
    private func runLoopbackServer(port: UInt16, onListening: @escaping () -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let serverFd = socket(AF_INET, SOCK_STREAM, 0)
                guard serverFd >= 0 else { cont.resume(throwing: AuthError.unexpectedResponse); return }

                var opt: Int32 = 1
                setsockopt(serverFd, SOL_SOCKET, SO_REUSEADDR, &opt, socklen_t(MemoryLayout<Int32>.size))

                var addr = sockaddr_in()
                addr.sin_family   = sa_family_t(AF_INET)
                addr.sin_port     = port.bigEndian
                addr.sin_addr     = in_addr(s_addr: inet_addr("127.0.0.1"))
                addr.sin_len      = UInt8(MemoryLayout<sockaddr_in>.size)

                let bindOK = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.bind(serverFd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                } == 0
                guard bindOK else { close(serverFd); cont.resume(throwing: AuthError.unexpectedResponse); return }

                Darwin.listen(serverFd, 1)
                onListening() // socket is ready — open the browser now

                var clientAddr = sockaddr_in()
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let clientFd = withUnsafeMutablePointer(to: &clientAddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(serverFd, $0, &len)
                    }
                }
                close(serverFd)
                guard clientFd >= 0 else { cont.resume(throwing: AuthError.unexpectedResponse); return }

                var buf = [UInt8](repeating: 0, count: 8192)
                let n = Darwin.read(clientFd, &buf, buf.count - 1)
                let request = String(bytes: buf.prefix(max(0, n)), encoding: .utf8) ?? ""
                let firstLine = request.components(separatedBy: "\r\n").first ?? ""
                let path = firstLine.components(separatedBy: " ").dropFirst().first ?? "/"

                let body = "<html><body><p>Sign-in complete. You can close this tab and return to the app.</p></body></html>"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                _ = response.withCString { Darwin.write(clientFd, $0, strlen($0)) }
                close(clientFd)

                if let url = URL(string: "http://127.0.0.1:\(port)\(path)") {
                    cont.resume(returning: url)
                } else {
                    cont.resume(throwing: AuthError.unexpectedResponse)
                }
            }
        }
    }
#endif

    // MARK: - Token revocation (round 2)
    func revokeToken() async {
        log("--- Revoking current refresh token ---")
        guard let rt = refreshToken, let url = revocationEndpoint else {
            log("ERROR: not signed in or no revocation endpoint"); return
        }
        let body: [String: String] = [
            "token":            rt,
            "token_type_hint":  "refresh_token",
            "client_id":        AuthManager.clientID,
        ]
        do {
            let (data, http) = try await postForm(to: url, params: body)
            log("Revoke HTTP \(http.statusCode)")
            let text = String(data: data, encoding: .utf8) ?? ""
            log(text.isEmpty ? "Revoke response: (empty — success per RFC 7009)" : "Revoke response: \(text)")
        } catch { log("Revoke error: \(error)") }
    }

    // MARK: - Session A/B management (round 2 step 4)
    func saveCurrentAsSessionA() {
        guard let rt = refreshToken else { log("ERROR: not signed in"); return }
        sessionARefreshToken = rt
        log("Session A RT saved ✓")
    }

    func replaySessionAToken() async {
        log("--- Replaying Session A's refresh token ---")
        guard let aRT = sessionARefreshToken, let tokenURL = tokenEndpoint else {
            log("ERROR: no session A RT — press Save Session A first"); return
        }
        let body: [String: String] = [
            "grant_type":    "refresh_token",
            "refresh_token": aRT,
            "client_id":     AuthManager.clientID,
        ]
        do {
            let (data, http) = try await postForm(to: tokenURL, params: body)
            log("Session A replay HTTP \(http.statusCode)")
            if let text = String(data: data, encoding: .utf8) { log("Response: \(text)") }
        } catch { log("Session A replay error: \(error)") }
    }

    // MARK: - Rotation replay test
    func saveOldTokenAndRefresh() async {
        guard refreshToken != nil else { log("ERROR: not signed in"); return }
        log("--- Rotation replay: saving current RT then refreshing ---")
        savedOldRefreshToken = refreshToken
        log("Old RT saved ✓")
        await refresh()
        log("New RT is now active. Call replayOldToken() to test the old one.")
    }

    func replayOldToken() async {
        log("--- Replaying old (pre-rotation) refresh token ---")
        guard let oldRT = savedOldRefreshToken, let tokenURL = tokenEndpoint else {
            log("ERROR: no saved RT or endpoint — call Save+Refresh first"); return
        }
        let body: [String: String] = [
            "grant_type":    "refresh_token",
            "refresh_token": oldRT,
            "client_id":     AuthManager.clientID,
        ]
        do {
            let (data, http) = try await postForm(to: tokenURL, params: body)
            log("Old-RT replay HTTP \(http.statusCode)")
            if let text = String(data: data, encoding: .utf8) { log("Response: \(text)") }
        } catch { log("Replay error: \(error)") }
    }

    // MARK: - offline_access test
    func signInOffline() async {
        log("--- Sign In with offline_access scope ---")
        do {
            if authorizationEndpoint == nil { try await fetchDiscovery() }
            guard let authURL = authorizationEndpoint, let tokenURL = tokenEndpoint else {
                log("ERROR: endpoints unavailable"); return
            }
            let verifier  = generateCodeVerifier()
            let challenge = codeChallenge(for: verifier)
            let state     = generateState()
            pendingState  = state

            var comps = URLComponents(url: authURL, resolvingAgainstBaseURL: false)!
            comps.queryItems = [
                URLQueryItem(name: "response_type",         value: "code"),
                URLQueryItem(name: "client_id",             value: AuthManager.clientID),
                URLQueryItem(name: "redirect_uri",          value: AuthManager.redirectURI),
                URLQueryItem(name: "scope",                 value: "openid profile email offline_access"),
                URLQueryItem(name: "state",                 value: state),
                URLQueryItem(name: "code_challenge",        value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
            ]
            guard let requestURL = comps.url else { log("ERROR: bad auth URL"); return }
            log("Opening ASWebAuthenticationSession (offline_access scope)")

            let callbackURL = try await openSession(url: requestURL, ephemeral: false)
            let cbComps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)!
            guard
                let code          = cbComps.queryItems?.first(where: { $0.name == "code" })?.value,
                let returnedState = cbComps.queryItems?.first(where: { $0.name == "state" })?.value,
                returnedState == pendingState
            else { log("ERROR: bad callback"); return }

            log("Code received ✓")
            let exchangeBody: [String: String] = [
                "grant_type":    "authorization_code",
                "code":          code,
                "redirect_uri":  AuthManager.redirectURI,
                "client_id":     AuthManager.clientID,
                "code_verifier": verifier,
            ]
            let (data, http) = try await postForm(to: tokenURL, params: exchangeBody)
            log("Token exchange HTTP \(http.statusCode)")
            guard http.statusCode == 200 else {
                log("Error: \(String(data: data, encoding: .utf8) ?? "")"); return
            }
            try applyTokenResponse(data: data)
            if let re = (try? JSONDecoder().decode(TokenResponse.self, from: data))?.refreshExpiresIn {
                if re == 0 {
                    log("offline_access: refresh token does not expire (offline token)")
                } else {
                    log("offline_access: refresh token expires in \(re) s (\(re / 3600) h)")
                }
            }
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            log("Cancelled")
        } catch { log("offline_access sign-in error: \(error)") }
    }

    // MARK: - Step 4: post-logout token rejection test
    func logoutAndTestSavedToken() async {
        guard let savedRT = refreshToken, let tokenURL = tokenEndpoint else {
            log("ERROR: not signed in — sign in first"); return
        }
        log("--- Step 4: saving refresh token then logging out ---")
        await logout()
        log("Replaying saved refresh token against Keycloak…")
        let body: [String: String] = [
            "grant_type":    "refresh_token",
            "refresh_token": savedRT,
            "client_id":     AuthManager.clientID,
        ]
        do {
            let (data, http) = try await postForm(to: tokenURL, params: body)
            log("Post-logout refresh HTTP \(http.statusCode)")
            if let text = String(data: data, encoding: .utf8) { log("Response: \(text)") }
        } catch { log("Post-logout refresh error: \(error)") }
    }

    // MARK: - Tampered PKCE sanity check
    func testTamperedPKCE() async {
        log("--- Tampered PKCE test ---")
        log("Sign in normally, then this method exchanges the code with a wrong verifier.")
        log("Run signIn() first; then call this immediately from Xcode debugger with a captured code if needed.")
        log("For the spike, perform a fresh sign-in and pass a wrong verifier manually:")
        guard let tokenURL = tokenEndpoint else { log("No token endpoint yet; run Sign In first"); return }
        // Can't get a fresh code without going through the browser. Demonstrate with an obviously invalid code.
        let body: [String: String] = [
            "grant_type":    "authorization_code",
            "code":          "tampered_code_xxxxxxxxxxx",
            "redirect_uri":  AuthManager.redirectURI,
            "client_id":     AuthManager.clientID,
            "code_verifier": "tampered_verifier_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
        ]
        do {
            let (data, http) = try await postForm(to: tokenURL, params: body)
            log("Tampered exchange HTTP \(http.statusCode)")
            if let body = String(data: data, encoding: .utf8) { log("Response: \(body)") }
        } catch { log("Error: \(error)") }
    }

    // MARK: - Local sign-out (preserves SSO session)
    func clearTokensLocally() {
        log("Clearing tokens locally (SSO session preserved)")
        clearTokens()
    }

    private func clearTokens() {
        accessToken  = nil
        refreshToken = nil
        idToken      = nil
        isSignedIn   = false
        userEmail    = nil
    }

    // MARK: - Private helpers

    private func openSession(url: URL, ephemeral: Bool) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: AuthManager.callbackScheme
            ) { callbackURL, error in
                if let error  { cont.resume(throwing: error); return }
                if let callbackURL { cont.resume(returning: callbackURL); return }
                cont.resume(throwing: AuthError.unexpectedResponse)
            }
            session.prefersEphemeralWebBrowserSession = ephemeral
            session.presentationContextProvider = self
            session.start()
        }
    }

    private func postForm(to url: URL, params: [String: String]) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = params
            .map { k, v in "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? v)" }
            .joined(separator: "&")
            .data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        return (data, response as! HTTPURLResponse)
    }

    private func applyTokenResponse(data: Data) throws {
        let tr = try JSONDecoder().decode(TokenResponse.self, from: data)
        savedOldRefreshToken = refreshToken  // auto-save previous RT before rotating
        accessToken  = tr.accessToken
        refreshToken = tr.refreshToken
        idToken      = tr.idToken
        log("expires_in=\(tr.expiresIn) refresh_expires_in=\(tr.refreshExpiresIn ?? -1)")
        if let rt = tr.refreshToken, let claims = decodeJWTPayload(rt),
           let exp = claims["exp"] as? Int {
            log("RT exp=\(exp) (\(Date(timeIntervalSince1970: TimeInterval(exp))))")
        }
        if let idt = tr.idToken, let claims = decodeJWTPayload(idt) {
            let email = claims["email"] as? String ?? "?"
            let iss   = claims["iss"]   as? String ?? "?"
            let azp   = claims["azp"]   as? String ?? "?"
            log("ID token: email=\(email) iss=\(iss) azp=\(azp)")
            userEmail = email
        }
        isSignedIn = true
    }

    private func generateCodeVerifier() -> String {
        var buf = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, buf.count, &buf)
        return Data(buf).base64URLEncoded()
    }

    private func codeChallenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded()
    }

    private func generateState() -> String {
        var buf = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, buf.count, &buf)
        return Data(buf).base64URLEncoded()
    }

    // JWT payload decode — no signature verification (spike only)
    private func decodeJWTPayload(_ token: String) -> [String: Any]? {
        let parts = token.components(separatedBy: ".")
        guard parts.count == 3 else { return nil }
        var b64 = parts[1]
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

// MARK: - Presentation context (macOS + iOS)
extension AuthManager: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // ASWebAuthenticationSession guarantees this is called on the main thread.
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

// MARK: - Models

struct OIDCDiscovery: Decodable {
    let authorizationEndpoint: String
    let tokenEndpoint: String
    let endSessionEndpoint: String?
    let userinfoEndpoint: String?
    let revocationEndpoint: String?
    enum CodingKeys: String, CodingKey {
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint         = "token_endpoint"
        case endSessionEndpoint    = "end_session_endpoint"
        case userinfoEndpoint      = "userinfo_endpoint"
        case revocationEndpoint    = "revocation_endpoint"
    }
}

struct TokenResponse: Decodable {
    let accessToken:      String
    let refreshToken:     String?
    let idToken:          String?
    let expiresIn:        Int
    let refreshExpiresIn: Int?
    enum CodingKeys: String, CodingKey {
        case accessToken      = "access_token"
        case refreshToken     = "refresh_token"
        case idToken          = "id_token"
        case expiresIn        = "expires_in"
        case refreshExpiresIn = "refresh_expires_in"
    }
}

enum AuthError: Error {
    case unexpectedResponse
    case httpError(Int)
}

// MARK: - Data+base64url

extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
