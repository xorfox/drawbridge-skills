---
name: angular-ssr-auth-integration
description: Add Drawbridge login (OIDC) to an Angular server-side rendered app using a confidential client and a backend-for-frontend exchange. Covers registering the client with two redirect URIs, server-side code+PKCE+secret exchange in the Express server, session cookies, environment handling, and verifying the flow end to end. Use when an Angular SSR (@angular/ssr) app needs to authenticate users against a Drawbridge realm. Requires an issuer URL, client ID, and one-time client secret from a registered confidential OIDC app.
metadata:
  "@angular/core": "^22"
  openid-client: "^6"
---

# Drawbridge authentication for an Angular SSR app

Wire a server-rendered Angular app to authenticate users against a Drawbridge realm using OpenID Connect with a **confidential client**. The client secret stays in the app's server process: the authorization-code exchange (code + PKCE verifier + secret) happens in the Express server that `@angular/ssr` provides, and the browser only ever holds a session cookie. This is the backend-for-frontend (BFF) shape — it is what the confidential client type is for, and it is the only correct way to use one from a web app.

Tested stack: Angular 22 (`@angular/ssr` with the Express server in `src/server.ts`) + `openid-client` 6.x + `cookie-session`. The wiring is the same for recent Angular versions whose dev server runs `src/server.ts` in `ng serve`. If the project has no SSR (no `src/server.ts`), it is a SPA — use `angular-spa-auth-integration` skill instead.

## Before you start

You need the app's dev origin (default `http://localhost:4200` — the Angular dev server's port) and a registered **confidential** Drawbridge OIDC app. Registration needs **two exact-match redirect URIs**, and each has one job:

1. **`<origin>/api/auth/callback`** — the login landing: the server consumes `?code&state` here. A dedicated path keeps authorization codes out of page URLs, browser history, and client-side routing.
2. **`<origin>`** — the post-logout landing: where the browser returns after the realm's SSO session ends. **No trailing slash, no path.**

Register via the **`registerOidcClient`** Drawbridge MCP tool with `clientType: "CONFIDENTIAL"` and both URIs, or the user does it in the Drawbridge dashboard (realm → Registered apps → Add app → Confidential). With the MCP server connected, **`listRealms`** returns each realm's `realmIssuerURL` — that is the issuer URL, and the `registerOidcClient` response also carries `issuerUrl` and `keycloakClientId` directly. (If `listRealms` returns more than one realm, ask the user which one this app serves rather than guessing on a write action.) The response carries the **one-time client secret** — it is never shown again, so capture it now and put it straight into the server's environment (Step 2). If it is lost, rotate it later with `rotateOidcClientSecret` (or the key icon on the app's row).

Trailing slashes matter everywhere: `http://localhost:4200/` is rejected where `http://localhost:4200` is expected. Register and send exact strings.

If the Drawbridge MCP server is not connected, consider having the user connect it — registration and later changes (adding a production URI, rotating the secret) can then be done for the user instead of by hand.

## Collect these inputs

- Issuer URL — looks like `https://sso.drawbridge.xorfox.sh/realms/<realm-name>`; copy it verbatim from the registration response or realm overview rather than composing it
- Client ID — e.g. `app-my-ssr-app`
- Client secret — the one-time value from registration
- Dev origin — default `http://localhost:4200`
- Whether a production origin is known yet (URIs can be added later without changing the client ID)

## Step 1 — Install dependencies

```sh
npm install openid-client cookie-session dotenv
npm install -D @types/cookie-session
```

## Step 2 — Environment configuration (server-side only)

The secret lives in `.env`, read by `src/server.ts` at boot. It never appears in `src/environments/`, `angular.json`, or anything the build ships to the browser.

`.env` (verify `.gitignore` covers it and create one with a `.env` entry if the project has none; commit a `.env.example` with empty values):

```
OIDC_ISSUER=https://sso.drawbridge.xorfox.sh/realms/<realm-name>
OIDC_CLIENT_ID=app-my-ssr-app
OIDC_CLIENT_SECRET=<the one-time secret>
APP_URL=http://localhost:4200
SESSION_SECRET=<any long random string>
```

`APP_URL` is where the app is served; the login redirect URI is derived as `APP_URL + /api/auth/callback`, so it must match what was registered.

## Step 3 — The auth routes in the Express server

In `src/server.ts`, above the static-file and Angular middleware, add `import 'dotenv/config'` and four routes. The shape below is the verified wiring; adapt names to taste.

**Discovery must be lazy.** `ng build` imports `src/server.ts` for route extraction, so no top-level `await oidc.discovery(...)`, no top-level `process.exit` on missing config — the issuer metadata is fetched on the first auth request:

```ts
import 'dotenv/config';
import { randomBytes } from 'node:crypto';
import cookieSession from 'cookie-session';
import express from 'express';
import * as oidc from 'openid-client';

const ISSUER = process.env['OIDC_ISSUER'] ?? '';
const CLIENT_ID = process.env['OIDC_CLIENT_ID'] ?? '';
const CLIENT_SECRET = process.env['OIDC_CLIENT_SECRET'] ?? '';
const APP_URL = (process.env['APP_URL'] ?? 'http://localhost:4200').replace(/\/+$/, '');
const SESSION_SECRET = process.env['SESSION_SECRET'] ?? randomBytes(32).toString('hex');
const redirectUri = `${APP_URL}/api/auth/callback`;

let oidcServer: oidc.Configuration | null = null;
async function getOidcServer(): Promise<oidc.Configuration> {
  if (oidcServer) return oidcServer;
  if (!ISSUER || !CLIENT_ID || !CLIENT_SECRET) {
    throw new Error('Missing OIDC_ISSUER, OIDC_CLIENT_ID, or OIDC_CLIENT_SECRET — see .env.example');
  }
  oidcServer = await oidc.discovery(new URL(ISSUER), CLIENT_ID, CLIENT_SECRET);
  return oidcServer;
}
```

Session and routes:

```ts
interface SampleSession {
  state?: string;
  verifier?: string;
  claims?: Record<string, unknown>;
  idToken?: string;
}

app.use(
  cookieSession({
    name: 'my-app-session',
    secret: SESSION_SECRET,
    sameSite: 'lax',
    path: '/',
  }),
);

// Login: mint PKCE + state into the session cookie, redirect to the realm.
// PKCE (S256) is REQUIRED even for confidential clients on Drawbridge —
// defense in depth — so the challenge is sent on every authorize.
app.get('/api/auth/login', async (req, res, next) => {
  try {
    const oidcServer = await getOidcServer();
    const session = req.session as SampleSession;
    const verifier = oidc.randomPKCECodeVerifier();
    session.verifier = verifier;
    session.state = oidc.randomState();
    const challenge = await oidc.calculatePKCECodeChallenge(verifier); // async in v6
    const url = oidc.buildAuthorizationUrl(oidcServer, {
      redirect_uri: redirectUri,
      scope: 'openid profile email',
      state: session.state,
      code_challenge: challenge,
      code_challenge_method: 'S256',
    });
    res.redirect(url.href);
  } catch (err) {
    next(err);
  }
});

// Callback: the server redeems code + verifier + CLIENT SECRET. This is the
// only place the secret is presented. The browser never sees it.
app.get('/api/auth/callback', async (req, res, next) => {
  try {
    const oidcServer = await getOidcServer();
    const session = req.session as SampleSession;
    if (!session.state || !session.verifier) {
      res.redirect('/');
      return;
    }
    const tokens = await oidc.authorizationCodeGrant(
      oidcServer,
      new URL(req.originalUrl, APP_URL),
      { expectedState: session.state, pkceCodeVerifier: session.verifier },
    );
    session.claims = tokens.claims() as Record<string, unknown>; // verified against the issuer's JWKS
    session.idToken = tokens.id_token;
    session.state = undefined;
    session.verifier = undefined;
    res.redirect('/');
  } catch (err) {
    next(err);
  }
});

// Who am I: what the Angular component calls after hydration.
app.get('/api/me', (req, res) => {
  const session = req.session as SampleSession | undefined;
  if (!session?.claims) {
    res.status(401).json({ authenticated: false });
    return;
  }
  res.json({ authenticated: true, claims: session.claims });
});

// Logout: clear the local session, then end the realm SSO session.
app.get('/api/auth/logout', async (req, res, next) => {
  try {
    const session = req.session as SampleSession;
    const idToken = session?.idToken;
    session.claims = undefined;
    session.idToken = undefined;
    session.state = undefined;
    session.verifier = undefined;
    if (idToken) {
      const oidcServer = await getOidcServer();
      const url = oidc.buildEndSessionUrl(oidcServer, {
        id_token_hint: idToken,
        // Bare origin, NO trailing slash — must match a registered URI
        // exactly or Keycloak rejects it as an invalid redirect uri.
        post_logout_redirect_uri: APP_URL,
      });
      res.redirect(url.href);
      return;
    }
    res.redirect('/');
  } catch (err) {
    next(err);
  }
});
```

## Step 4 — Allow the app's hosts in the SSR engine

`@angular/ssr` validates the request's `Host` header against an allowlist that is empty by default in standalone builds — without this every page render returns 400:

```ts
const angularApp = new AngularNodeAppEngine({
  allowedHosts: ['localhost', '127.0.0.1'],
});
```

For production, put the public hostname there (or terminate Host validation at a trusted proxy layer and document that).

## Step 5 — Use the auth state in the component

The component reads `/api/me` **in the browser only** — the server-rendered pass shows a checking state, hydration fills in the real one:

```ts
import { Component, PLATFORM_ID, inject, signal } from '@angular/core';
import { isPlatformBrowser, JsonPipe } from '@angular/common';

interface Me {
  authenticated: boolean;
  claims?: Record<string, unknown>;
}

@Component({
  selector: 'app-root',
  imports: [JsonPipe],
  templateUrl: './app.html',
})
export class App {
  private readonly platformId = inject(PLATFORM_ID);
  protected readonly me = signal<Me | null>(null);

  constructor() {
    if (isPlatformBrowser(this.platformId)) {
      fetch('/api/me')
        .then((r) => (r.ok ? r.json() : { authenticated: false }))
        .then((m) => this.me.set(m))
        .catch(() => this.me.set({ authenticated: false }));
    }
  }
}
```

`src/app/app.html` (minimal — adapt the UI to the app):

```html
<main>
  <h1>My app</h1>
  @if (me() === null) {
    <p>Checking login state…</p>
  } @else if (!me()!.authenticated) {
    <p>You are logged out.</p>
    <a href="/api/auth/login">Log in with Drawbridge</a>
  } @else {
    <p>Logged in. <a href="/api/auth/logout">Log out</a></p>
    <h2>ID-token claims</h2>
    <pre>{{ me()!.claims | json }}</pre>
  }
</main>
```

Login and logout are plain links to the server routes — no client-side OIDC state to manage.

## Step 6 — Verify

**Verify yourself before reporting done:**

1. `ng build` passes. If it fails inside "extracting routes", something in `src/server.ts` runs at import time (top-level discovery, `process.exit`) — make it lazy (Step 3).
2. The built server boots and `/` returns 200; `/api/me` returns 401. Any free port works for this smoke test (`PORT=4100 node dist/<app>/server/server.mjs`) — the port only matters for login (item 4).
3. Boot **with** credentials in `.env` and verify the happy path headlessly: `/api/auth/login` returns a **302 whose `Location` header** points at the issuer and carries the right `client_id`, `redirect_uri`, and `code_challenge_method=S256`. This catches a typo'd `.env` or a mis-registered client before the user ever opens a browser. (Without credentials, the same route 500s with the actionable missing-config message.)
4. Probe the issuer from Node: `node -e "fetch('<issuer URL>/.well-known/openid-configuration').then(r => console.log(r.status))"` and expect 200 — this proves both that the issuer resolves and that Node trusts its certificate. Only if it fails with a certificate error (common for local `*.localhost` issuers whose CA lives in a browser or system store Node does not consult — whether it does depends on Node version and platform): export `NODE_EXTRA_CA_CERTS=$(mkcert -CAROOT)/rootCA.pem` before starting the server. Browser trust alone is not enough; the token exchange happens in Node.
5. The login round-trip only works when the server is actually serving on the port `APP_URL` names, and that origin is registered. `ng serve` on 4200 with `APP_URL=http://localhost:4200` is the aligned default; a server on any other port redirects the browser to the `APP_URL` origin mid-login, which fails confusingly.

**Then hand this checklist to the user** — the login round-trip needs their browser:

1. Open the app, click log in, authenticate at the realm (or register + verify email if the realm has self-registration on) — land back signed in with claims visible.
2. Log out — land back signed out, and the next login asks for credentials again (the realm SSO session really ended).
3. Log in again — if it signs in without a prompt, the previous logout never completed; walk the troubleshooting table.

## Getting users into the realm

By default only the realm admin has an account. Ask the user how other people should get in, then make it so with the Drawbridge MCP server if connected:

- Call **`getRealmEmailConfig`** with the realm name first. For self-registration with email verification or password reset, SMTP must be configured and verified; if not, surface the `setupUrl` it returns **to the user** — the agent cannot set SMTP credentials; this is a deliberate security boundary.
- Call **`setUserRegistration`** with only the toggles being changed. Errors come back as actionable sentences — read them to the user rather than guessing.
- Without MCP, the user sets the same toggles in the Drawbridge dashboard.

## Going to production

Add the production URIs to the client — `https://app.example.com/api/auth/callback` and `https://app.example.com` (both, exact, no trailing slash on the origin) — via `updateOidcClient` (MCP) or the dashboard. The client ID and secret do not change; set the production `APP_URL` (and the hostname in `allowedHosts`) in the server environment.

If the secret ever needs rotating: `rotateOidcClientSecret` from an interactive MCP session or the key icon in the dashboard returns a new one-time secret — put it in `.env` and restart. Rotation invalidates the old secret immediately, so deploy the new one right away; the realm SSO session survives, users do not re-authenticate.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| Login works; logout shows "invalid redirect uri" | `post_logout_redirect_uri` does not exactly match a registered URI. Two usual causes: a trailing slash (`http://localhost:4200/` — send the bare origin), or the bare origin was never registered (Keycloak's `post.logout.redirect.uris` matching does not derive it from a callback path — both URIs from "Before you start" must be registered). |
| IdP login succeeds, then an error page / 500 on return | The token exchange failed. `invalid_client` in the response body means the secret in `.env` is wrong — that is the secret being enforced, not a wiring bug. Fix `.env`, restart. |
| Every page returns 400 with a "host … not allowed" error | The SSR engine's Host allowlist is empty. Set `allowedHosts` (Step 4). |
| `ng build` fails during route extraction ("worker exited") | Something in `src/server.ts` executes at import time — top-level `await oidc.discovery(...)` or `process.exit(1)` on missing env. Make discovery lazy and throw from the request handlers instead (Step 3). |
| Discovery/token fetch fails with a certificate error | The server-side exchange talks to the issuer over TLS from Node, which may not trust the issuer's CA (whether Node consults the system store varies by version and platform). Export `NODE_EXTRA_CA_CERTS` pointing at the CA (mkcert's root for local `*.localhost` issuers) — the Step 6 probe shows this before a login attempt wastes a round-trip. |
| `error: invalid_request` / PKCE-required from the authorization endpoint | The authorize request is missing the code challenge — Drawbridge enforces PKCE S256 on confidential clients too. Build it as in Step 3 (and remember `calculatePKCECodeChallenge` is async in openid-client v6). |
| Signed in, but `/api/me` says 401 after a restart | The session cookie was signed with a boot-time random `SESSION_SECRET`. Set a stable `SESSION_SECRET` in `.env`. |
| Login signs in without prompting after logout | The realm SSO session outlived the app logout — the end-session call failed (see the invalid-redirect-uri row). The next logout that succeeds clears it. |

## Out of scope

- Client-rendered SPAs — use `angular-spa-auth-integration` (public client, PKCE, no secret).
- Registering the OIDC client itself beyond the two-URI call shown above — `registerOidcClient` (MCP) or the dashboard.
- SAML.
- Backend token validation — the access token the server holds is a JWT your API must verify on every request. See the **api-token-validation** skill.
