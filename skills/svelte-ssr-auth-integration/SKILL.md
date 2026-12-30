---
name: svelte-ssr-auth-integration
description: Add Drawbridge login (OIDC) to a server-rendered SvelteKit app using a confidential client and a hand-rolled backend-for-frontend. Covers registering the client with two redirect URIs, the auth endpoints (+server.ts routes), the signed session cookie, environment declaration, and verifying the flow end to end. Use when a server-rendered SvelteKit app needs to authenticate users against a Drawbridge realm. Requires an issuer URL, client ID, and one-time client secret from a registered confidential OIDC app.
metadata:
  "@sveltejs/kit": "^3"
  openid-client: "^6"
---

# Drawbridge authentication for a SvelteKit SSR app

Wire a server-rendered SvelteKit app to authenticate users against a Drawbridge realm using OpenID Connect with a **confidential client**. The wiring is a hand-rolled backend-for-frontend in SvelteKit's own server endpoints: `+server.ts` routes run the authorization-code exchange (code + PKCE S256 verifier + client secret) via `openid-client`, the session is a signed cookie, and the browser never receives the secret.

Why hand-rolled rather than a library: `@auth/sveltekit`, the official Auth.js integration, does not build on SvelteKit 3 (its current release imports `base` from `$app/paths`, which Kit 3 removed). SvelteKit's first-class server endpoints make the hand-rolled version short — three auth routes and a hook.

Tested stack: SvelteKit 3 (`sv create` minimal template, TypeScript, `adapter-node`) + `openid-client` 6.x. If the project is a client-rendered SPA (no server rendering), use the `svelte-spa-auth-integration` skill instead — that is a public client and a different registration.

Files under `files/` beside this `SKILL.md` are the code this skill adds to the project. Copy each one to the path given instead of retyping it.

## Before you start

You need the app's dev origin (default `http://localhost:5173` — the SvelteKit dev server's port) and a registered **confidential** Drawbridge OIDC app. Registration needs **two exact-match redirect URIs**, and each has one job:

1. **`<origin>/auth/callback`** — the login landing: a `+server.ts` route (Step 5), not a page. A dedicated endpoint keeps authorization codes out of page URLs and browser history.
2. **`<origin>`** — the post-logout landing. **No trailing slash, no path.**

If the Drawbridge MCP server is connected, everything can be done without the dashboard: **`listRealms`** returns each realm's `realmIssuerURL` (that is the issuer URL — copy it verbatim; if more than one realm comes back, ask the user which one this app serves rather than guessing on a write action), and registering with **`registerOidcClient`** returns `issuerUrl` and `keycloakClientId` directly in the response. Register with `clientType: "CONFIDENTIAL"` and both URIs. The response carries the **one-time client secret** — never shown again, so capture it now and put it straight into `.env`. If it is lost, rotate it later with `rotateOidcClientSecret` (or the key icon on the app's row). Without MCP, the user registers in the Drawbridge dashboard (realm → Registered apps → Add app → Confidential) and hands you the strings.

Trailing slashes matter everywhere: `http://localhost:5173/` is rejected where `http://localhost:5173` is expected. Register and send exact strings.

## Collect these inputs

- Issuer URL — looks like `https://sso.drawbridge.xorfox.sh/realms/<realm-name>`; copy it verbatim
- Client ID — e.g. `app-my-sveltekit-app`
- Client secret — the one-time value from registration
- Dev origin — default `http://localhost:5173`
- Whether a production origin is known yet (URIs can be added later without changing the client ID)

## Step 1 — Install dependencies and a standalone adapter

```sh
npm install openid-client
npm install -D @types/node @sveltejs/adapter-node
```

In `vite.config.ts`, swap the scaffold's `adapter-auto` for `adapter-node` (read the generated file first — in the SvelteKit 3 scaffold the adapter is an option *inside* the `sveltekit({ ... })` plugin block, not the SvelteKit 2-style top-level `kit: { adapter }`):

```ts
adapter: adapter()
```

## Step 2 — Declare the environment

SvelteKit 3 replaced `$env/dynamic/*` and `$env/static/*` with an explicit model. `src/env.ts` declares what the app reads; values import typed and server-only from `$app/env/private`:
 Copy [files/src/env.ts](files/src/env.ts) to `src/env.ts`.

The `schema` functions matter: without one, **every variable must have a value at build time or `npm run build` fails with `env_invalid`**. `schema: (v) => v` marks a variable optional (build succeeds without credentials; the auth routes throw the actionable missing-config error at runtime), and `schema: (v) => v ?? "<default>"` provides a default.

`.env` holds the actual values (commit a `.env.example` with empty values). It must be ignored — verify `.gitignore` covers it and create a `.gitignore` with a `.env` entry if the project has none, or the client secret sits in an unignored file:

```
OIDC_ISSUER=https://sso.drawbridge.xorfox.sh/realms/<realm-name>
OIDC_CLIENT_ID=app-my-sveltekit-app
OIDC_CLIENT_SECRET=<the one-time secret>
SESSION_SECRET=<openssl rand -base64 32>
APP_URL=http://localhost:5173
```

## Step 3 — The OIDC and session modules

`src/lib/oidc.ts`:
 Copy [files/src/lib/oidc.ts](files/src/lib/oidc.ts) there.

`src/lib/session.ts` — a stateless session: claims + id_token in an HMAC-signed cookie. Swap for a server-side session store when you need central revocation or smaller cookies; a sample app does not.
 Copy [files/src/lib/session.ts](files/src/lib/session.ts) there.

## Step 4 — The hook and locals

`src/app.d.ts`:
 Copy [files/src/app.d.ts](files/src/app.d.ts) there.

`src/hooks.server.ts` — parse the session cookie once per request. Note `Handle` now lives at `@sveltejs/kit/hooks`:
 Copy [files/src/hooks.server.ts](files/src/hooks.server.ts) there.

And expose the claims to every page — `src/routes/+layout.server.ts`:
 Copy [files/src/routes/+layout.server.ts](files/src/routes/+layout.server.ts) there.

## Step 5 — The three auth routes

`src/routes/auth/login/+server.ts`:
 Copy [files/src/routes/auth/login/+server.ts](files/src/routes/auth/login/+server.ts) there.

`src/routes/auth/callback/+server.ts` — the confidential-client moment: this is the only place the secret is presented.
 Copy [files/src/routes/auth/callback/+server.ts](files/src/routes/auth/callback/+server.ts) there.

`src/routes/auth/logout/+server.ts` — end the realm's SSO session, not just the local one:
 Copy [files/src/routes/auth/logout/+server.ts](files/src/routes/auth/logout/+server.ts) there.

## Step 6 — The page

`src/routes/+page.svelte` — the layout data carries the claims, so SSR renders the logged-in state in the first HTML response; login and logout are plain links to the auth routes:
 Copy [files/src/routes/+page.svelte](files/src/routes/+page.svelte) there.

Adapt the markup to the app.

## Step 7 — Verify

**Verify yourself before reporting done.** These checks need the real strings. If the app is not registered yet, wire everything with placeholder values first and come back here once it is.

1. `npm run check` and `npm run build` both pass. A build failure of `env_invalid` means a `defineEnvVars` entry is missing its optional/default `schema` (Step 2).
2. Boot the built server **with** credentials (`PORT=4000 node --env-file=.env build/index.js`) and verify the happy path headlessly: `/` returns 200 logged-out, and `/auth/login` returns a **302 whose `Location` header** points at the issuer and carries the right `client_id`, `redirect_uri` (`.../auth/callback`), and `code_challenge_method=S256`. This catches a typo'd `.env` or a mis-registered client before the user ever opens a browser. (Without credentials, `/auth/login` instead 500s with a generic error page; the actionable missing-config message is in the server's terminal.)
3. Probe the issuer from Node: `node -e "fetch('<issuer URL>/.well-known/openid-configuration').then(r => console.log(r.status))"` and expect 200 — proves the issuer resolves and Node trusts its certificate. Only if it fails with a certificate error (common for local `*.localhost` issuers): export `NODE_EXTRA_CA_CERTS=$(mkcert -CAROOT)/rootCA.pem` before starting the dev server. Browser trust alone is not enough; the token exchange happens in Node.
4. The login round-trip only works when the dev server is actually serving on the port the registered URIs name (5173 by default).

**Then hand this checklist to the user** — the login round-trip needs their browser:

1. Open the app, click log in — land on the realm's Drawbridge login page, authenticate, and return signed in with claims rendered server-side (view-source shows them in the first HTML).
2. Log out — land back signed out, and the next login asks for credentials again (the realm SSO session really ended).
3. Refresh while signed in — the state survives (the session cookie carries it; no re-authentication).

## Getting users into the realm

By default only the realm admin has an account. Ask the user how other people should get in, then make it so with the Drawbridge MCP server if connected:

- Call **`getRealmEmailConfig`** with the realm name first. For self-registration with email verification or password reset, SMTP must be configured and verified; if not, surface the `setupUrl` it returns **to the user** — the agent cannot set SMTP credentials; this is a deliberate security boundary.
- Call **`setUserRegistration`** with only the toggles being changed. Errors come back as actionable sentences — read them to the user rather than guessing.
- Without MCP, the user sets the same toggles in the Drawbridge dashboard.

## Going to production

Add the production URIs to the client — `https://app.example.com/auth/callback` and `https://app.example.com` (both, exact, no trailing slash on the origin) — via `updateOidcClient` (MCP) or the dashboard. The client ID and secret do not change; set the production `APP_URL` in the server environment (`adapter-node` reads the environment at runtime — pass a `.env` file via `node --env-file` or your platform's env mechanism).

If the secret ever needs rotating: `rotateOidcClientSecret` from an interactive MCP session or the key icon in the dashboard returns a new one-time secret — put it in `.env` and restart. Rotation invalidates the old secret immediately, so deploy the new one right away; the realm SSO session survives, users do not re-authenticate.

Set `ORIGIN` to the production origin (`https://app.example.com`) in the server's environment, and `PROTOCOL_HEADER=x-forwarded-proto` behind a proxy. `adapter-node` otherwise treats the app as served over https and marks its cookies `Secure`, which a browser refuses over plain http on any host other than localhost.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| Clicking log in 500s before ever reaching the IdP; dev log shows `redirect_external_not_allowed` | Kit 3 refuses external redirects by default. Pass the third argument to `redirect()` — the allowlist form `{ external: [issuer origin] }` (Step 3/5) is preferred over `{ external: true }` so the open-redirect protection still means something. |
| Build fails with `env_invalid: <VARIABLE> Value is missing` | Every `defineEnvVars` entry needs a value at build time unless its `schema` marks it optional or defaults it (Step 2). |
| `` Cannot find module '$lib/...' `` or `` `$lib` has been removed `` | Kit 3 renamed the alias to `#lib`. |
| `Cannot find module '#lib/<name>'` from TypeScript | Resolving modules through the `#lib` subpath import can need the explicit `.ts` suffix in the import path (`#lib/session.ts`) for TypeScript to find the file, even where the bundler resolves the bare path. |
| `` Module '"@sveltejs/kit"' has no exported member 'Handle' `` | Kit 3 moved `Handle` to `@sveltejs/kit/hooks`. |
| Login reaches the IdP; after authenticating, a 500 on return | The token exchange failed. The dev terminal carries the cause: `unauthorized_client` ("Invalid client or Invalid client credentials") from Keycloak means the secret in `.env` is wrong or was rotated — update and restart. |
| Login works; logout shows "invalid redirect uri" at the realm | `post_logout_redirect_uri` does not exactly match a registered URI: a trailing slash, or the bare origin was never registered (both URIs from "Before you start" must be registered). |
| After logout, the next login signs in without a prompt | The local session ended but the realm SSO session did not — the logout route's end-session redirect is missing or was blocked (see the external-redirect row). |
| Discovery/token fetch fails with a certificate error | The exchange talks to the issuer over TLS from Node, which may not trust the issuer's CA (whether Node consults the system store varies by version and platform). Export `NODE_EXTRA_CA_CERTS` pointing at the CA — the Step 7 probe shows this before a login attempt wastes a round-trip. |
| Signed in, but back to logged-out after a restart | `SESSION_SECRET` changed (or was left to a different value per environment) — the old session cookie no longer verifies. That is expected; a stable `SESSION_SECRET` keeps sessions across restarts. |

## Out of scope

- Client-rendered Svelte/SvelteKit SPAs — use `svelte-spa-auth-integration` (public client, PKCE, no secret).
- Registering the OIDC client itself beyond the two-URI call shown above — `registerOidcClient` (MCP) or the dashboard.
- SAML.
- Backend token validation — the access token the server holds is a JWT your API must verify on every request. See the **api-token-validation** skill.
