---
name: react-auth-integration
description: Add Drawbridge login (OIDC) to a React single-page app built with Vite. Covers wiring react-oidc-context with a public PKCE client, env configuration, sign-in/sign-out, and verifying the flow end to end. Use when a React app needs to authenticate users against a Drawbridge realm. Requires an issuer URL and client ID from a registered OIDC app.
metadata:
  react: "^19"
  react-oidc-context: "^3"
  oidc-client-ts: "^3"
---

# Drawbridge authentication for a React SPA (Vite)

Wire a React app built with Vite to authenticate users against a Drawbridge realm using OpenID Connect. The app is a **public client**: there is no client secret, PKCE (S256, on by default with the code flow) replaces it — nothing sensitive ships in the bundle.

Tested stack: Vite + React 19 + `react-oidc-context` 3.x + `oidc-client-ts` 3.x. If the project uses Next.js or another SSR framework, stop and tell the user this skill covers SPAs only.

Files under `files/` beside this `SKILL.md` are the code this skill adds to the project. Copy each one to the path given instead of retyping it.

## Before you start

You need three strings from an already-registered Drawbridge OIDC app:

1. **Issuer URL** — looks like `https://sso.drawbridge.xorfox.sh/realms/<realm-name>`
2. **Client ID**
3. **The registered redirect URIs** for that client

Copy the issuer URL verbatim from the realm overview page rather than composing it.

If the Drawbridge MCP server is connected, everything can be done without the dashboard: **`listRealms`** returns each realm's `realmIssuerURL` (that is the issuer URL — copy it verbatim; if more than one realm comes back, ask the user which one this app serves rather than guessing on a write action), and registering with **`registerOidcClient`** (public is the default client type — no `clientType` argument needed) returns `issuerUrl` and `keycloakClientId` directly in the response. Otherwise the user registers an app in the Drawbridge dashboard (realm → Registered apps) and hands you the strings. The redirect URIs are exact-match: `http://localhost:5173` works for local development (loopback http is allowed), everything else must be `https`.

## Collect these inputs

- Issuer URL and client ID (above)
- Dev origin — default `http://localhost:5173` (Vite's default port); adjust if the project runs elsewhere
- Whether a production callback is known yet (can be added later without changing the client ID)

## Step 1 — Install dependencies

```sh
npm install oidc-client-ts react-oidc-context
# or: yarn add oidc-client-ts react-oidc-context
```

## Step 2 — Environment variables

`.env.local` (verify `.gitignore` covers it and create a `.gitignore` with a `.env.local` entry if the project has none):

```
VITE_OIDC_ISSUER=https://sso.drawbridge.xorfox.sh/realms/<realm-name>
VITE_OIDC_CLIENT_ID=app-my-app
```

`src/vite-env.d.ts` (keeps TypeScript happy):
 Copy [files/src/vite-env.d.ts](files/src/vite-env.d.ts) there.

## Step 3 — Create the UserManager

`src/auth.ts`:
 Copy [files/src/auth.ts](files/src/auth.ts) there.

Both URIs are the origin the app is served from, and each must match one of the client's registered redirect URIs **exactly** — scheme, host, port, and path. `http://localhost:5173` is Vite's default dev origin; if the project serves elsewhere (a different port, or the CRA port 3000 case below), register that origin too.

If the app should keep users logged in across refreshes for the token lifetime, add `automaticSilentRenew: true`. Leave it off for a login-only integration: a refresh then means logging in again, with no iframes or refresh tokens to reason about.

## Step 4 — Wrap the app in the AuthProvider

`src/main.tsx` replaces the scaffold's file: copy [files/src/main.tsx](files/src/main.tsx) there, keeping the app's own imports, such as `index.css`.

`react-oidc-context` handles the OIDC callback automatically: when the provider is redirected back with a code, it completes the token exchange before rendering.

## Step 5 — Use the auth state

`src/App.tsx` (minimal pattern — adapt the UI to the app) replaces the scaffold's file: copy [files/src/App.tsx](files/src/App.tsx) there, keeping the app's own imports.

Useful state on `auth.user`: `profile` (ID-token claims — email, name, groups), `access_token` (for calling your backend APIs), `expires_at` (unix seconds).

## Step 6 — Verify

**Verify yourself before reporting done.** These checks need the real strings. If the app is not registered yet, wire everything with placeholder values first and come back here once it is.

1. Run `npm run build` — it type-checks and bundles, which the dev server does not. It must pass.
2. Fetch `<issuer URL>/.well-known/openid-configuration` and confirm it returns JSON — this proves the issuer resolves and is reachable from this machine. A failure here means a wrong or unreachable issuer; fix that before anything else.
3. Start the dev server and confirm it boots with no error overlay. Then confirm the env values are injected: `curl -s http://localhost:5173/src/auth.ts | grep -o 'VITE_OIDC_[A-Z_]*": "[^"]*"'` shows both values. Vite inlines the values rather than the variable names, so there is nothing to grep for in a built bundle. The two most common silent failures are an `.env.local` that isn't loaded and a variable name typo.

**Then hand this checklist to the user** — the login round-trip needs their browser:

1. Open the app and click log in — the browser should land on the realm's Drawbridge login page (with a Register link if the realm owner has enabled self-registration).
2. Sign in (or register + verify email if that flow is on) — the browser returns to the app signed in, with email visible.
3. Log out — the browser returns to the app signed out.

If the user reports a failure at the login redirect, walk the troubleshooting table below before changing any code — the cause is almost always configuration, not the wiring.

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

Add the production callback (e.g. `https://app.example.com`) to the client's redirect URIs — via `updateOidcClient` if you have the Drawbridge MCP server, or the Drawbridge dashboard (realm → Registered apps). The client ID does not change; `auth.ts` sends the origin the app is served from, so one build serves both environments.

## Adapting to another bundler (CRA, webpack, Parcel)

The OIDC code is identical — only environment-variable access and the dev origin change:

- **Env vars:** `import.meta.env.VITE_OIDC_ISSUER` becomes `process.env.REACT_APP_OIDC_ISSUER` (CRA) or whatever your bundler's define mechanism provides (webpack `DefinePlugin`, Parcel `--env` prefixes). Keep the same two variables, prefixed appropriately, and never commit `.env.local`.
- **Typing:** drop `src/vite-env.d.ts`; declare the two `process.env` fields yourself (or via `env.d.ts` with the CRA types).
- **Dev origin:** CRA serves on `http://localhost:3000` by default — register that origin as one of the client's redirect URIs.

React Native is out of scope: it has no browser redirect flow and uses OS-level auth tabs instead.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| Redirected to login, then an "invalid redirect uri" error | `redirect_uri` in `auth.ts` does not exactly match a registered URI. Compare scheme/host/port/path character by character. |
| Loop after login — back at the app still signed out | The callback route isn't the same page that mounted the `AuthProvider` (custom routing setup). Ensure the app renders the provider at the redirect URI. |
| `authority` metadata fetch fails | Issuer URL wrong. It ends with the realm name and has no trailing slash: `https://sso.drawbridge.xorfox.sh/realms/<realm-name>`. Test it: append `/.well-known/openid-configuration` and expect JSON. |
| Claims like groups missing from the profile | Depends on the realm's client configuration/mappers. The `openid profile email` scope always yields sub, email, name basics. |
| Works in one browser, silent-renew fails in another | Third-party cookie blocking — inherent to iframe-based silent renewal; prefer full-page redirect login or refresh tokens if the realm allows them. |

## Out of scope

- Registering the OIDC client itself — use `registerOidcClient` (MCP) or the Drawbridge dashboard.
- Next.js / SSR frameworks, SAML.
- Backend token validation — the access token your app receives is a JWT your API must verify on every request. See the **api-token-validation** skill.
