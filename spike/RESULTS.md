# Drawbridge Swift spike — results

## Environment

- macOS: 26.5.1 (Build 25F80)
- Xcode: 26.6 (Build 17F113)
- iOS simulator runtime: iOS 26.5 (23F77)
- Keycloak version: not recorded (check admin console footer)
- Realm issuer: `https://sso.drawbridge.xorfox.sh/realms/test-xorfox-com-5`
- Client ID: `app-swift-spike` (public client, PKCE S256, redirect URI `sh.xorfox.drawbridge.spike:/callback`)

---

## Step 1 — Password sign-in (macOS)

**Status: PASS**

macOS presented a system consent sheet before opening the browser session:

> "DrawbridgeMac" Wants to Use "sso.drawbridge.xorfox.sh" to Sign In
> This allows the app and website to share information about you.

The login page appearance (whether the realm theme was applied) was not recorded.

After sign-in the callback was delivered to the app:

```
Discovery HTTP 200
Opening ASWebAuthenticationSession (ephemeral=false)
Callback: sh.xorfox.drawbridge.spike:///callback
Code received ✓, state OK ✓
Token exchange HTTP 200
expires_in=300 refresh_expires_in=1800
ID token: email=sbtestswift@localhost iss=https://sso.drawbridge.xorfox.sh/realms/test-xorfox-com-5 azp=app-swift-spike
```

The callback URL logged as `sh.xorfox.drawbridge.spike:///callback` (triple slash). This is an artefact of the log formatter (`scheme://host/path` with an empty host component); the actual URL returned by Keycloak matched the registered redirect URI and was parsed correctly by URLComponents.

`expires_in=300` (5 min access token), `refresh_expires_in=1800` (30 min refresh token).

---

## Step 2 — Refresh (macOS)

**Status: PASS**

```
Refresh HTTP 200
expires_in=300 refresh_expires_in=1800
Refresh token changed: true
```

A new access token was issued with a fresh 300-second lifetime. The refresh token itself changed on every call — Keycloak's default refresh token rotation is active. The skill must always replace the stored refresh token with the value from each refresh response.

---

## Step 3 — SSO reuse (macOS)

**Status: PASS**

A sign-in attempt was started, left open long enough for the user to authenticate (42 s elapsed), then cancelled via the macOS Cancel button. Even though the app never received the callback, the Keycloak SSO session cookie was written to the system browser's shared store.

After pressing Clear Locally (tokens cleared, SSO session preserved), a second non-ephemeral Sign In was started. The callback was received in approximately 4 seconds — consistent with the consent sheet appearing and the user confirming, with no login form shown. Full credential entry in earlier runs took 6–7 s.

```
Clearing tokens locally (SSO session preserved)
--- Sign In (ephemeral=false) ---
Opening ASWebAuthenticationSession (ephemeral=false)
[~4 s elapsed]
Callback: sh.xorfox.drawbridge.spike:///callback
Token exchange HTTP 200
```

The ephemeral case was also tested under identical conditions (SSO session active, tokens cleared locally): `prefersEphemeralWebBrowserSession = true` showed the login form and required credentials. The non-ephemeral session skipped the form; the ephemeral session did not.

---

## Step 4 — Logout redirect (macOS)

**Status: PASS**

```
--- Step 4: saving refresh token then logging out ---
--- Logout ---
Opening logout session
Logout redirect received: sh.xorfox.drawbridge.spike:/callback
Tokens cleared
Replaying saved refresh token against Keycloak…
Post-logout refresh HTTP 400
Response: {"error":"invalid_grant","error_description":"Session not active"}
```

The end_session endpoint redirected back to the custom scheme. Replaying the saved refresh token immediately after logout returned `400 invalid_grant / Session not active` — Keycloak invalidated the session server-side. Logout is complete in both directions.

---

## Step 5 — Email verification during sign-up (iOS simulator, fresh account)

**Status: PASS — issue #55287 not reproduced**

SMTP configured via Gmail app password. User registration and email verification enabled on the realm.

Flow observed:

1. Pressed Sign In → chose Register → submitted new account form with a fresh email address
2. In-app browser session showed a "check your email" page and stayed there
3. Opened Safari on the simulator, signed into Gmail, clicked the verification link — verification completed in a Safari tab outside the ASWebAuthenticationSession
4. Returned to the DrawbridgeSpike app and refreshed the in-app browser tab (the "check your email" page made refreshing feel like the natural next step)
5. The page updated to a login form; entered credentials and signed in successfully
6. App received the callback and completed the token exchange

The same flow worked for password reset: clicked "Forgot password" in the in-app browser, received the reset link in Gmail, completed reset in Safari, returned to the app, refreshed the in-app browser, and signed in normally.

**Issue #55287 (error page after out-of-session verification) was not reproduced on this Keycloak version.** The session showed no error — it stayed on "check your email" and proceeded normally after a refresh.

**UX note:** the refresh was intuitive because the page showed a "check your email" state — a technically literate user will know to refresh. It is not clear whether the page contains explicit "refresh to continue" instructions or whether less technical users would know to do so. The skill should document this expected flow, and customer teams building the app UI should consider whether to add a native "I've verified my email" prompt that re-presents the session rather than relying on the user to refresh the in-app browser.

---

## Step 5b — Email verification during sign-up (macOS)

**Status: PASS with one macOS-specific issue**

Overall flow succeeded (same as iOS simulator). One difference from iOS: after clicking the verification link in Safari, Keycloak redirects to the custom scheme (`sh.xorfox.drawbridge.spike:/callback`). On macOS, Safari hands this URL to the system URL handler, which launches a second app window via `WindowGroup`. The original window (with the active `ASWebAuthenticationSession`) still works — refreshing it proceeds to the login form and completes sign-in — but a fresh empty window also appears.

This does not happen on iOS because the in-app browser sheet is scoped to the app and cannot trigger the system URL handler.

**Root cause:** `WindowGroup` supports multiple windows on macOS by default. When macOS receives a custom-scheme URL for a running app, it opens a new window rather than routing it to the existing window. Fixed in this spike by switching to `Window` (single-window scene) for macOS.

**Additional macOS observation:** when Safari hands the custom-scheme URL back to the app, macOS shows a brief system confirmation dialog ("Allow 'DrawbridgeMac' to open a link?" or similar) before switching focus. This is a macOS platform security feature and cannot be suppressed. It only appears during email verification and password reset — normal sign-in does not show it because `ASWebAuthenticationSession` intercepts the callback internally without involving Safari.

## Step 6 — iOS simulator

**Status: PASS (Steps 1, 3 and 5)**

**Step 1:** Sign-in worked. Discovery, callback, and token exchange all succeeded identically to macOS.

One notable difference from macOS: `ASWebAuthenticationSession` on iOS presents an in-app browser sheet (SFSafariViewController-style) rather than handing off to the system browser. The sheet is visible briefly before Keycloak's SSO redirect closes it.

One code difference from macOS: `presentationContextProvider` must be set on iOS as well as macOS — the original macOS-only guard caused a crash (`Cannot start ASWebAuthenticationSession without providing presentation context`). The fix uses `UIApplication.shared.connectedScenes` to find the active window, wrapped in `MainActor.assumeIsolated` for the same reason as macOS.

**Step 3:** SSO reuse works on iOS. After Clear Locally, a non-ephemeral sign-in briefly opened the in-app sheet then closed immediately as Keycloak redirected — no login form shown. After Clear Locally, an ephemeral sign-in showed the login form and required credentials. Behaviour is identical to macOS.

---

## Step 7 — App Sandbox (macOS)

**Status: PASS**

App Sandbox enabled via Xcode Signing & Capabilities with only **Outgoing Connections (Client)** (`com.apple.security.network.client`) checked. Sign-in completed normally — `ASWebAuthenticationSession` works inside the sandbox with no additional entitlements. An App Store build needs nothing beyond the standard network client entitlement.

---

## Step 8 — Loopback redirect (macOS)

**Status: PASS**

A second redirect URI `http://127.0.0.1:8765/callback` was registered on the client. The app bound a POSIX TCP socket on port 8765, then opened the authorization URL in Safari via `NSWorkspace.shared.open()`. After the user signed in, Safari redirected to the loopback URI, the app's listener received the HTTP GET, returned a "Sign-in complete" page, and exchanged the code successfully:

```
Callback: http://127.0.0.1:8765/callback?state=...&code=...
Code received ✓, state OK ✓
Token exchange HTTP 200
expires_in=300 refresh_expires_in=1800
ID token: email=... iss=https://sso.drawbridge.xorfox.sh/realms/test-xorfox-com-5 azp=app-swift-spike
```

The sandbox required both `com.apple.security.network.client` (outgoing) and `com.apple.security.network.server` (listening) entitlements. Without the server entitlement, `bind()` fails immediately.

This path works today without any Drawbridge change, since the validator already accepts `http://127.0.0.1` redirect URIs. It is a viable interim option for macOS apps while the custom-scheme validator fix is pending.

---

## Step 9 — Social sign-in

**Status: NOT RUN** (optional; no IdP configured on this realm)

---

## Step 10 — Tampered PKCE

**Status: PASS**

A real authorization code was exchanged with a randomly generated wrong `code_verifier` (substituted in place of the correct one after the callback was received). Keycloak evaluated the verifier against the stored challenge and returned:

```
Token exchange HTTP 400
{"error":"invalid_grant","error_description":"PKCE verification failed: Code mismatch"}
```

`Code mismatch` confirms the PKCE check ran and failed on the verifier, as distinct from `Code not valid` (code doesn't exist). PKCE S256 enforcement is confirmed.

---

## Supplemental: refresh token rotation — revocation not enforced

**Finding: the old refresh token remains valid after rotation.**

After a successful refresh (which issued RT2 and invalidated RT1 in the app), replaying RT1 against the token endpoint returned HTTP 200 with a fresh access token and a new refresh token. Keycloak's "Revoke Refresh Token" setting is off by default — rotation records that a new token was issued but does not invalidate the previous one. The old token stays valid until its natural expiry (30 min from issuance on this realm).

```
Old-RT replay HTTP 200
Response: {"access_token":…,"expires_in":300,"refresh_expires_in":1800,…}
```

This is a security posture decision for Drawbridge tenant realms. With revocation off, a stolen refresh token remains exploitable for up to 30 minutes even after the legitimate client has rotated past it. Enabling "Revoke Refresh Token" in the Keycloak realm settings changes this: a replayed old token would return `400 invalid_grant / Token reuse detected` and also terminate the entire session (Keycloak detects the replay as a potential theft). Drawbridge should decide the default and document it clearly.

## Supplemental: offline_access scope and logout behaviour

**Finding: `offline_access` issues a 30-day refresh token that survives logout.**

```
expires_in=300 refresh_expires_in=2592000
offline_access: refresh token expires in 2592000 s (720 h)
```

`offline_access` extends the refresh token lifetime from 30 minutes (idle) to 30 days (absolute). The 30-day limit is Keycloak's default `offlineSessionMaxLifespan`, configurable per realm. The access token lifetime (300 s) is unchanged. No Keycloak consent screen appeared — the scope was granted silently because the client has "Consent Required" disabled (Keycloak default).

**Critical: offline tokens are not revoked by `end_session_endpoint` logout.**

After signing in with `offline_access` and pressing Logout, replaying the saved offline refresh token returned HTTP 200 with a fresh access token and `refresh_expires_in=2592000`. The token type in the JWT payload is `"typ":"Offline"`, confirming it is an offline token. `end_session` only terminates the SSO session; it does not touch offline tokens.

```
Post-logout refresh HTTP 200
Response: {…"refresh_expires_in":2592000,…"scope":"openid offline_access profile email groups"}
```

An app using `offline_access` must explicitly call the token revocation endpoint (`/protocol/openid-connect/revoke`) with the offline refresh token to fully sign the user out. Calling only `end_session_endpoint` leaves the offline token live for the remainder of its 30-day window. This is a material difference from standard (non-offline) tokens, where logout via `end_session` invalidates the refresh token immediately (confirmed in Step 4).

## Supplemental: session expiry

**Finding: expired SSO session kills the refresh token immediately.**

SSO Session Idle set to 3 minutes and SSO Session Max to 4 minutes on the throwaway realm. After waiting for the session to expire, a Refresh call returned:

```
Refresh HTTP 400
{"error":"invalid_grant","error_description":"Token is not active"}
```

The refresh token is not an independent timer — it is tied to the SSO session. When the SSO session expires (whether through idle timeout, max lifetime, or explicit logout), the refresh token becomes invalid regardless of its own `refresh_expires_in` value. A returning user after session expiry must re-authenticate fully.

The default realm configuration (30-minute idle, 10-hour max) means a user who backgrounds the app for more than 30 minutes will need to sign in again. `offline_access` sidesteps this by using an offline session (separate from the SSO session) with a 30-day absolute lifetime.

## Supplemental: refresh-token revocation (round 2)

All tests in this section used realm `test-xorfox-com-5` with SSO Session Idle 1800 s and SSO Session Max 36000 s restored to defaults.

**Baseline.** With "Revoke Refresh Token" off (Keycloak default), replaying a pre-rotation refresh token returned HTTP 200 — confirmed again at the start of this round.

**Step 1 — revocation endpoint (default settings, no realm change).**

Signing in with `offline_access`, pressing Revoke Token, then Refresh returned:

```
Revoke HTTP 200
Revoke response: (empty — success per RFC 7009)
Refresh HTTP 400
{"error":"invalid_grant","error_description":"Offline user session not found"}
```

Repeating with an online (non-offline) sign-in:

```
Revoke HTTP 200
Refresh HTTP 400
{"error":"invalid_grant","error_description":"Session not active"}
```

The revocation endpoint works for both token types. Two-step logout (call `end_session_endpoint` then POST to `/protocol/openid-connect/revoke`) fully invalidates both online and offline tokens. The different error messages (`Offline user session not found` vs `Session not active`) are cosmetic — both mean the token is dead.

**Step 2 — sliding vs fixed offline token lifetime (default settings).**

Two consecutive refresh calls on an offline token:

```
Refresh HTTP 200  — RT exp=1800470602 (2027-01-20 18:43:22 +0000)
[80 seconds pass]
Refresh HTTP 200  — RT exp=1800470682 (2027-01-20 18:44:42 +0000)
```

The `exp` advanced by exactly 80 seconds — the elapsed time between refreshes. The 30-day lifetime is **sliding**: each refresh recalculates expiry as `now + 30 days`. An offline token used at least once every 30 days effectively never expires. Only explicit revocation or 30 consecutive days of inactivity will invalidate it.

**Step 3 — "Revoke Refresh Token" on, max reuse 0.**

Sam enabled "Revoke Refresh Token" in Realm Settings → Tokens and set Refresh Token Max Reuse to 0.

Online (non-ephemeral sign-in):

```
Replay Prev RT → HTTP 400 {"error":"invalid_grant","error_description":"Maximum allowed refresh token reuse exceeded"}
Refresh (current token) → HTTP 400 {"error":"invalid_grant","error_description":"Session doesn't have required client"}
```

Offline sign-in (same sequence):

```
Replay Prev RT → HTTP 400 {"error":"invalid_grant","error_description":"Maximum allowed refresh token reuse exceeded"}
Refresh (current token) → HTTP 400 {"error":"invalid_grant","error_description":"Session doesn't have required client"}
```

Identical behaviour for both token types. A replay detection with max reuse 0 **terminates the entire client session** — not just the replayed token. The legitimate app instance holding the current (non-replayed) token is also logged out. A network error that causes the app to retry a refresh with the same token would trigger this, locking the user out permanently until they re-authenticate.

**Step 4 — cross-session scope of detection (max reuse 0).**

Session A: non-ephemeral sign-in, RT saved, RT rotated via Refresh. Session B: ephemeral sign-in (separate SSO session). Replay triggered on session A's pre-rotation token while session B was active:

```
Session A replay → HTTP 400 "Maximum allowed refresh token reuse exceeded"
Session B Refresh → HTTP 200 (new access token and RT issued)
```

**Detection is scoped to the individual client session, not the user account.** Detecting a replay on session A did not affect session B. A user signed in on two devices simultaneously would only lose the device where the replay was detected.

**Step 5 — max reuse 1.**

Sam changed Refresh Token Max Reuse to 1.

```
First replay  → HTTP 200  (accepted — one retry allowed)
Second replay → HTTP 400 "Maximum allowed refresh token reuse exceeded"
Refresh (current token after second replay) → HTTP 400 "Session doesn't have required client"
```

The first replay was accepted (covering a lost network response). The second triggered detection and again killed the entire session, including the token returned by the first (allowed) replay. Max reuse 1 buys one retry — no more.

**Step 6 — concurrent refresh race condition.** Not run (optional step).

**Recommendation (observation only, not a Drawbridge decision).**

Enabling "Revoke Refresh Token" with max reuse 0 gives the strongest security guarantee but has a material reliability cost: any duplicate refresh request (network retry, background/foreground race) permanently locks the user out. Max reuse 1 mitigates this for single retries but still kills the session on a second duplicate. For native apps with unreliable mobile networks, the safest default is to leave revocation off and rely on short refresh-token lifetimes (30 min idle) for online sessions, with explicit revocation at logout for offline tokens. If revocation is enabled, the skill must implement strict serialisation of refresh calls and must not retry on `invalid_grant`.

---

## Notes and surprises

- The macOS consent sheet wording ("This allows the app and website to share information about you") implies a cross-site data-sharing relationship between the native app and the SSO host. This is standard macOS copy but may feel unexpected to users who think of native sign-in as separate from web browsing.
- Refresh token rotation is on by default. Any implementation that discards the new refresh token from a refresh response will silently break on the second refresh.
- `expires_in=300` is short. A production integration needs either proactive refresh (e.g. refresh 60 s before expiry) or transparent retry on 401.
- A cancelled `ASWebAuthenticationSession` can leave an active SSO session in the system browser's cookie store. The skill should handle the "app has no tokens, but SSO session exists" state gracefully — a silent re-sign-in is possible without prompting credentials again.
- The `presentationAnchor` callback on macOS is called on the main thread by `ASWebAuthenticationSession`, but the method must be declared `nonisolated` to satisfy the protocol. Using `DispatchQueue.main.sync` from that call site causes a deadlock. The fix is `MainActor.assumeIsolated {}`.
- Callback URL: Keycloak returns `sh.xorfox.drawbridge.spike:/callback?code=...` and macOS URL parsing produces an empty-string host, causing `scheme://host/path` log formatting to show three slashes. Harmless.

---

## Open items before this spike is complete

- [ ] Record Keycloak version from admin console footer

---

## Design implications for a `swift-auth-integration` skill

These are conclusions drawn from observed behaviour, not speculation.

1. **Drawbridge validator must accept custom-scheme redirect URIs.** The only blocker to self-service registration is the validator rejecting non-https redirect URIs. The fix is small and already understood.

2. **The skill should own the full PKCE flow.** `ASWebAuthenticationSession` + `URLSession` + CryptoKit cover everything needed with no third-party dependency. No OAuth library is required.

3. **Refresh token rotation issues a new token but does not revoke the old one by default.** The old token remains valid until its natural expiry (30 min). The skill must always use the new token from each refresh response, but Drawbridge should decide whether to enable "Revoke Refresh Token" on tenant realms. With revocation on, a replayed old token terminates the entire session — stronger security, but risky if the app ever sends two overlapping refresh requests.

4. **Short-lived access tokens require a refresh strategy.** Default `expires_in=300`. The skill should expose a `validToken()` async method that proactively refreshes when less than N seconds remain, so callers never need to handle expiry themselves.

5. **Both macOS and iOS require `presentationContextProvider` to be set.** On iOS, omitting it causes an immediate crash ("Cannot start ASWebAuthenticationSession without providing presentation context"). The `presentationAnchor` method must be `nonisolated` to satisfy the protocol, but `NSApp`/`UIApplication` are `@MainActor` — use `MainActor.assumeIsolated {}` to bridge the gap. On macOS, using `DispatchQueue.main.sync` there instead caused a deadlock.

6. **Logout redirect to the custom scheme works.** `end_session_endpoint` with `post_logout_redirect_uri` and `id_token_hint` returns the callback correctly. The skill should always pass `id_token_hint` to ensure the redirect fires even if Keycloak's config changes.

7. **Tokens should be stored in the Keychain, not in memory.** Out of scope for this spike but required before shipping. The skill should use a dedicated Keychain service name per client ID.

8. **The SSO-session-without-tokens state needs a defined policy.** A cancelled sign-in can leave an active SSO session. The skill should document whether to treat this as "signed out" (default) or offer a `silentSignIn()` path that reuses the session without a credential prompt.

8b. **`offline_access` requires a two-step logout.** The skill must call both `end_session_endpoint` (SSO logout) and the token revocation endpoint (`/protocol/openid-connect/revoke`) when the user has an offline token. Calling only `end_session` leaves the offline token live for up to 30 days. No Keycloak consent screen appears by default, so users are unaware they granted long-lived access — the skill's documentation should make this explicit. Expose `offline_access` as an opt-in parameter, not the default.

9. **Email verification works but needs explicit UX guidance.** Issue #55287 (error page) was not reproduced — the in-app session simply stays on "check your email" after out-of-session verification. The user must return to the app and refresh. A production implementation needs a "I've verified my email" button that re-presents the `ASWebAuthenticationSession`, or clear instructional text. The same applies to password reset.

10. **App Sandbox entitlements by path:** custom-scheme sign-in needs only `com.apple.security.network.client`. Loopback sign-in additionally needs `com.apple.security.network.server` (for the local listener). An app shipping both paths needs both entitlements.

11. **macOS apps must use `Window` (not `WindowGroup`) or implement `onOpenURL`.** When a custom-scheme redirect arrives in Safari during the email verification or password reset flow, macOS opens a second app window. The fix is `Window` for single-window apps, or `onOpenURL` on the scene to route the callback to the existing `AuthManager`. This is a macOS-only issue.
