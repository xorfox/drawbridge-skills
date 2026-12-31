---
name: swift-auth-integration
description: Add Drawbridge login (OIDC) to a native Swift app for iOS or macOS. Covers the public PKCE client's redirect scheme, signing in through the system authentication session, Keychain token storage and refresh, sign-out, optional offline access and passkey enrollment, and verifying the flow on a device. Use when a Swift app (SwiftUI, iOS or macOS) needs to authenticate users against a Drawbridge realm. Requires an issuer URL and client ID from a registered public OIDC app.
---

# Drawbridge authentication for a native Swift app (iOS and macOS)

Wire a Swift app to authenticate users against a Drawbridge realm using OpenID Connect. The app is a **public client**: there is no client secret, and PKCE (S256) replaces it — nothing sensitive ships in the app. The whole flow is built on Apple's frameworks (`AuthenticationServices`, `CryptoKit`, `Security`), with no third-party dependency.

Tested stack: Swift 5 language mode, SwiftUI, iOS 16 and later, macOS 13 and later, including a Mac with App Sandbox on and a real iPhone.

Files under `files/` beside this `SKILL.md` are the code this skill adds to the project. Copy each one instead of retyping it: into `Sources` in a project made from `project.yml`, or added to every target that signs in, in an existing project.

If the project is not Swift (React Native, Flutter) or targets Android, stop and tell the user this skill covers Swift apps on Apple platforms only. The auth class in Step 3 works unchanged in a UIKit or AppKit app; only Step 4's view is SwiftUI.

## Before you start

You need three strings from an already-registered Drawbridge OIDC app:

1. **Issuer URL** — looks like `https://sso.drawbridge.xorfox.sh/realms/<realm-name>`
2. **Client ID** — looks like `app-my-app`
3. **The registered redirect URI** — for a native app this is a reverse-DNS scheme with a path, such as `com.example.myapp:/callback`

Copy the issuer URL verbatim from the realm overview page rather than composing it. It ends with the realm name and has no trailing slash.

A native app's redirect URI is not a web address. Take the app's bundle identifier, write it in lower case (Drawbridge refuses upper-case schemes), and add a path: bundle identifier `com.example.MyApp` gives `com.example.myapp:/callback`. It is exact-match, with no wildcards.

If the Drawbridge MCP server is connected, everything can be done without the dashboard: **`listRealms`** returns each realm's `realmIssuerURL` (that is the issuer URL — copy it verbatim; if more than one realm comes back, ask the user which one this app serves rather than guessing on a write action), and registering with **`registerOidcClient`** (public is the default client type — no `clientType` argument needed) with the scheme URI among its redirect URIs returns `issuerUrl` and the client ID directly in the response. Otherwise the user registers an app in the Drawbridge dashboard (realm → Registered apps) as a public app with that redirect URI, and hands you the strings. A website and its native app can share one registered app: add the site's `https` redirect URIs to the same client.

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

Apple ships no command for creating one, so use XcodeGen: `brew install xcodegen`. Copy [files/project.yml](files/project.yml) into a new project folder, create a `Sources` folder beside it, then run `xcodegen generate` in that folder to produce the Xcode project.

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

`DrawbridgeConfig.swift`, with the three strings from the registration in place of its placeholders: copy [files/DrawbridgeConfig.swift](files/DrawbridgeConfig.swift) into the project.

## Step 3 — The auth manager

`DrawbridgeAuth.swift`: copy [files/DrawbridgeAuth.swift](files/DrawbridgeAuth.swift) into the project rather than retyping it. It is the part of the skill where a transcription error is most likely.

What this gives the app:

- **Sign-in** opens the system sign-in window with a random `state`, `nonce` and PKCE verifier, and refuses any response that does not carry the matching `state` and `nonce`.
- **Tokens** live in the Keychain, so the user stays signed in across launches.
- **Refresh** has one entry point, `validAccessToken()`. Drawbridge ends a sign-in when it sees a refresh token used again after it was replaced, because that is what a stolen token looks like. One accidental repeat is tolerated. `validAccessToken()` keeps the app clear of that: it runs one refresh request at a time, makes concurrent callers wait for the same one, and always stores the new refresh token. Never call the token endpoint from anywhere else.
- **A rejected refresh is not an error to show.** It throws `sessionEnded` with the message "Sign in again", after clearing the tokens. A request that fails for lack of network keeps the tokens, so the next call simply retries.
- **Sign-out** ends the sign-in session, then revokes the refresh token, then clears the Keychain.
- **`email`** comes from the ID token's payload and is for display only. Its signature is not verified on the device; the app received it over a direct connection to Drawbridge, protected by PKCE, `state` and `nonce`. Your API must still verify access tokens (see Out of scope).

## Step 4 — The view

`ContentView.swift`. Adapt the UI to the app; keep the three calls as they are. Copy [files/ContentView.swift](files/ContentView.swift) into the project.

A project created from the `project.yml` above has no entry point yet. Add `MyApp.swift` to `Sources`, once for both targets: copy [files/MyApp.swift](files/MyApp.swift) into it.

`Window` rather than `WindowGroup` is deliberate: it is what keeps an email verification link from opening a second window on macOS.

Replace an existing app's root view with this one, or wire the three calls (`signIn`, `validAccessToken`, `signOut`) into the app's own sign-in screen. `validAccessToken()` returns the token to send to your API as `Authorization: Bearer <accessToken>`; never print it.

## Step 5 — Verify

**Verify yourself before reporting done.** These checks need the real strings. If the app is not registered yet, wire everything with placeholder values first and come back here once it is.

1. Fetch `<issuer URL>/.well-known/openid-configuration` and confirm it returns JSON — this proves the issuer resolves and is reachable. A failure here means a wrong or unreachable issuer; fix that before anything else.
2. Confirm Drawbridge accepts the redirect URI, before anyone opens Xcode. Replace the angle-bracket placeholders, with the redirect URI URL-encoded:

   ```sh
   curl -s -o /dev/null -w '%{http_code}\n' "<issuer URL>/protocol/openid-connect/auth?client_id=<client ID>&redirect_uri=<redirect URI>&response_type=code&scope=openid&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256"
   ```

   `200` means the login page was served and the redirect URI is accepted. `400` means it was refused: it is not registered for this client. Compare the URI character for character, and check its scheme is lower case.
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

The lifetimes below are the realm's defaults.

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

Passkeys are off on every realm until the realm's owner turns them on. The owner does that in Drawbridge, on the realm's page: the **Passkeys** card, switch **Allow passkeys** on. If the Drawbridge MCP server is connected, an agent can do it with **`setRealmPasskeys`** (`realmName`, `enabled: true`). It is a HIGH-risk tool: the call raises a pending action, the change happens only after the owner approves it, and it needs the `sign-in:write` scope. Confirm with **`getRealmPasskeys`** (`realmName`, scope `sign-in:read`) that `passkeysEnabled` is true before you rely on it. The app itself cannot turn passkeys on.

Until the owner does, the login page offers no passkey. `.unavailable` is a different case and a rare one: the realm does not let users create a passkey at all. The iOS simulator holds no passkey, so test on a real device.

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
| Sign-in fails with "The issuer URL did not return an OpenID Connect discovery document" | The issuer URL is wrong or unreachable. It ends with the realm name and has no trailing slash. Fetch `<issuer URL>/.well-known/openid-configuration` and expect JSON. |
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
| Enrollment returns `.unavailable` | The realm does not let users create a passkey. That is on for every realm by default, so the realm's sign-in settings were changed outside Drawbridge and the realm's owner has to turn it back on. |
| No passkey is offered in the iOS simulator | The simulator holds no passkey. It can only offer the QR code flow for a passkey on another device. Test on a real device. |
| Xcode's console shows `RBSServiceErrorDomain … "Client not entitled"` at sign-in | Harmless noise from iOS. It appears when running on a device with a Personal Team, and does not affect sign-in. |

## Out of scope

- Registering the OIDC client itself — use `registerOidcClient` (MCP) or the Drawbridge dashboard.
- Android, React Native, Flutter.
- Sign-in through the user's default browser with a loopback redirect (`http://127.0.0.1`). The system sign-in window covers the same need without a local listener.
- Turning passkeys on for a realm: the realm's owner does that in Drawbridge, or approves an agent's `setRealmPasskeys` call.
- Verifying access tokens — the access token your app receives is a JWT your API must verify on every request. See the **api-token-validation** skill.
