---
name: api-token-validation
description: Validate Drawbridge access tokens in a backend API, in any framework. Covers what an access token contains, the five checks every API must make (signature, issuer, expiry, issuing client, token type), what a rejection must look like, and how to verify the API end to end. Use when a backend API receives bearer tokens from an app that signs in to a Drawbridge realm, whatever the framework. Requires an issuer URL and the client ID(s) of the apps the API serves; there is no client registration and no secret.
---

# Validating Drawbridge access tokens in an API

Signing in to Drawbridge answers one question: **is this user who they say they are?** It is answered in the client, which the user controls. An API cannot take the client's word for who is calling, so every request carries its own proof: the **access token** the application received at login. This skill is the API's half of the integration: checking that proof.

The API is a **resource server**. It is not an OIDC client: no registration, no client ID, no secret, no redirect URIs. It needs two strings from an application that is already registered.

## Before you start

You need:

1. **Issuer URL** — e.g. `https://sso.drawbridge.xorfox.sh/realms/<realm-name>`
2. **The client ID(s) of the apps this API serves** — e.g. `app-my-app`

To find them, ask the user, or use the Drawbridge MCP server if it is connected: **listRealms** returns each realm's issuer URL, and **listOidcClients** returns the registered apps' client IDs for a realm. Without the MCP server they are in the Drawbridge dashboard (realm → Registered apps). If the calling application is not registered yet, stop: registering it comes first.

**Check the project needs this.** It does when a client the user controls (a browser app, a mobile app) calls an API. It mostly does not for an app whose own server holds the session and renders behind it: that server already decides who is calling. Those apps need it only for a separate API they call.

## What an access token contains

Verified against a Drawbridge realm:

- A JWT, signed **RS256**. The header carries `alg` and a `kid` naming the realm key that signed it.
- **The `typ` claim in the payload is `Bearer`.** Not the header's `typ`, which is `JWT`. The application also receives an **ID token**, signed with the same key and carrying the same issuer and `azp`; its payload `typ` is `ID` and its header `typ` is the same `JWT`. Only the access token is meant for an API.
- **Short-lived: 5 minutes** on a realm Drawbridge created. The calling application is responsible for getting a fresh one; the API only has to check the one it is handed.
- Standard claims: `iss` (the issuer URL), `sub` (the user's ID), `exp`, `iat`, `jti`, `scope`.
- User claims: `email`, `email_verified`, `name`, `preferred_username`, `given_name`, `family_name`.
- Authorization claims: `realm_access` and `resource_access` (roles).
- **`azp`**: the client ID the token was issued to.
- **`aud`**: `account`. This is Keycloak's default and says nothing about your API.

## The five checks

Every request to a protected route, in this order:

1. **Signature** — verify against the realm's published keys. The issuer's `.well-known/openid-configuration` names the `jwks_uri`; fetch it once and cache it, refetching when a token's `kid` is not in the cache (a realm key rotation).
2. **Issuer** — `iss` equals the configured issuer URL, exactly.
3. **Expiry** — `exp` is in the future and `nbf`, if present, is in the past.
4. **Issuing client** — `azp` is one of the client IDs this API serves.
5. **Token type** — the payload's `typ` claim is `Bearer`.

Check 4 is the one that gets skipped, and checks 1–3 are not enough without it: any app registered in the same realm can obtain a correctly signed token with the right issuer, and it would pass all three. `azp` is what ties the token to an app you chose to serve. Check `azp`, not `aud`.

Check 5 is the one that is easy to get wrong, because the ID token passes checks 1–4: same key, same issuer, same `azp`. Without it the API accepts a token that was issued for the application itself. Read `typ` from the **payload**: the header's `typ` is `JWT` on both kinds of token, so a check against the header rejects every valid token. Most JWT libraries do not look at `typ` at all; check the claim yourself.

## Rules for every implementation

- **Restrict the signing algorithm to RS256, where the signature is verified.** Do not take the algorithm list from the discovery document: it is realm-wide and includes HS256. An unrestricted verifier lets the token's own header choose the algorithm. Check where your library honours the restriction: some ignore it on the key loader, and the restriction then only holds while the published keys happen to declare their own algorithm.
- **Fail at startup if the realm is unreachable, and fetch the keys, not just the discovery document.** Key loading is often lazy, so a reachable discovery document in front of a broken keys endpoint otherwise looks healthy and answers 401 to everyone.
- **Reject with a bare 401, every time.** That includes a missing token and a token from an app the API does not serve. A short error code in the body (e.g. `invalid_token`), `WWW-Authenticate: Bearer` on the response, and the specific reason in the server log only. Never return the verification error's message to the caller.
- **Never log the token** or its claim values.
- **The token travels in the `Authorization` header, never a cookie.** That means no session cookie on the API and no CSRF surface to defend.
- **CORS is not access control.** It is a browser rule about who may read a response; anything that is not a browser ignores it. Configure it so the calling app can reach the API, but the token check is what protects the route.

The calling application sends `Authorization: Bearer <access_token>` on each request. That is all the API depends on.

## Verify

A protected route must refuse everything except a current access token from a served app. Prove the rejections yourself; a valid token needs the user's session:

1. No token on a protected route: `401`, with `WWW-Authenticate: Bearer`.
2. A made-up token (`Authorization: Bearer not.a.jwt`) on a protected route: `401`.
3. A request with no `Authorization` header from a browser preflight: the CORS headers for the allowed origin, and none for another origin.
4. **Hand this to the user:** sign in through the calling application, then have it call the protected route. Expect `200` and the signed-in user's own claims. Then have it send a token that has been altered: expect `401`.

A `200` on any request in steps 1–3 means the route is not protected; fix that before going further. If step 4 is a `401`, the server log names the check that failed: walk the table below before changing code.

**To test the rejections that need a correctly signed token** (another app's `azp`, expired, another algorithm, an ID token), use a stand-in issuer whose signing key you control, and point a test copy of the API at it. Publish its keys **without** an `alg` field, or the algorithm restriction is not what gets tested. Then remove each check in turn and confirm a test fails: a suite that passes with a check deleted proves nothing.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| Every request is 401, and the log says no matching key was found | The API could not fetch the realm's keys. Check the API can reach the issuer, and that a proxy or CA is not blocking it. With cached keys, only tokens with a new `kid` fail, which looks like a bad token but means the fetch failed. |
| A token from an app the API does not serve is accepted | Check 4 is missing. Compare `azp` against the configured client IDs. |
| An ID token is accepted | Check 5 is missing. Require the payload's `typ` claim to be `Bearer`. |
| Every valid token is rejected, and the log names the token type | `typ` is being read from the header, where it is `JWT`. Read the claim from the payload. |
| Valid tokens fail an audience check | `aud` is `account` by default. Check `azp` instead, or have the realm admin add an audience mapper for your API and check that value. |
| A token signed with the realm's key under another algorithm is accepted | The RS256 restriction is not being applied. It is in the wrong place for your library, or the test keys declared their own algorithm and hid it. |
| Requests start failing a few minutes after login, and work after signing in again | The access token expired (5 minutes). The calling application needs to refresh or renew; the API is right to reject. |
| Works from `curl`, fails in a browser with a CORS error | The API is not allowing the app's exact origin, or not allowing the `Authorization` header on preflights. |
| Rejected as not yet valid, or expired immediately | The API host's clock is wrong. Check its time synchronization. |
| The process exits at startup, naming the issuer | Discovery failed: wrong issuer URL (it ends with the realm name, no trailing slash) or the realm is unreachable. Fetch `<issuer URL>/.well-known/openid-configuration` and expect JSON. |
| Starts on your machine, fails elsewhere with "fetch failed" at startup | Certificate trust. The browser trusting the issuer says nothing about the API's runtime. Node, for one, ignores the system certificate store unless started with `--use-system-ca` (Node 22.15 or later) or given `NODE_EXTRA_CA_CERTS`. Test in a clean shell: one that already exports the variable hides the problem. |

## Out of scope

- The code for a particular framework. No framework skill exists for this yet: apply the checks and rules above with that framework's JWT library.
- Issuing tokens, sign-in and refresh: the calling application's job.
- Machine-to-machine tokens. Drawbridge's app registration does not enable client credentials.
