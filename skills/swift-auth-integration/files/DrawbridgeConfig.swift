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
