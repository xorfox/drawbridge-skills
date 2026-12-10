---
name: nextjs-auth-integration
description: Add Drawbridge login (OIDC) to a Next.js App Router app using a confidential client with Auth.js. Covers registering the client with two redirect URIs, the Keycloak provider configuration, environment variables, the federated logout route, and verifying the flow end to end. Use when a Next.js app needs to authenticate users against a Drawbridge realm. Requires an issuer URL, client ID, and one-time client secret from a registered confidential OIDC app.
metadata:
  next: "^16"
  next-auth: "^5.0.0-beta.32"
---

# Drawbridge authentication for a Next.js app

Wire a Next.js (App Router) app to authenticate users against a Drawbridge realm using OpenID Connect with a **confidential client**. Auth.js (`next-auth` v5) plays the backend-for-frontend role out of the box: the authorization-code exchange (code + PKCE S256 + client secret) happens in Next's server, the secret lives only in server environment variables, and the browser holds nothing but the signed session cookie.

PKCE is a non-issue here: S256 is Auth.js's default check for every provider (confirmed in `@auth/core`'s source), and Drawbridge enforces S256 on confidential clients — no provider overrides are needed. The one piece Auth.js does not do for you is ending the realm's SSO session at logout; that is a small hand-rolled route (Step 5).

Tested stack: Next.js 16 (App Router, with the `cacheComponents` default) + `next-auth` 5.0.0-beta.32 (`Keycloak` provider). If the project is a client-rendered React SPA with no Next.js server, stop and use the `react-auth-integration` skill instead — that is a public client and a different registration.

If the project has an `AGENTS.md` pointing at the docs bundled with the installed package (`node_modules/next/dist/docs/`), read the relevant pages and prefer them on any conflict — those docs match the project's exact Next version, while this skill was verified against Next.js 16.

## Before you start

You need the app's dev origin (default `http://localhost:3000` — the Next dev server's port) and a registered **confidential** Drawbridge OIDC app. Registration needs **two exact-match redirect URIs**, and each has one job:

1. **`<origin>/api/auth/callback/keycloak`** — Auth.js's login callback. The `keycloak` suffix is the provider id from Step 3; it is part of the URI, exact.
2. **`<origin>`** — the post-logout landing (Step 5 sends `post_logout_redirect_uri` here). **No trailing slash, no path.**

Register via the **`registerOidcClient`** Drawbridge MCP tool with `clientType: "CONFIDENTIAL"` and both URIs, or the user does it in the Drawbridge dashboard (realm → Registered apps → Add app → Confidential). With the MCP server connected, **`listRealms`** returns each realm's `realmIssuerURL` — that is the issuer URL, and the `registerOidcClient` response also carries `issuerUrl` and `keycloakClientId` directly. (If `listRealms` returns more than one realm, ask the user which one this app serves rather than guessing on a write action.) The response carries the **one-time client secret** — never shown again, so capture it now and put it straight into `.env.local`. If it is lost, rotate it later with `rotateOidcClientSecret` (or the key icon on the app's row).

Trailing slashes matter everywhere: `http://localhost:3000/` is rejected where `http://localhost:3000` is expected. Register and send exact strings.

If the Drawbridge MCP server is not connected, consider having the user connect it — registration and later changes (adding a production URI, rotating the secret) can then be done for the user instead of by hand.

## Collect these inputs

- Issuer URL — looks like `https://sso.drawbridge.xorfox.sh/realms/<realm-name>`; copy it verbatim from the registration response or realm overview rather than composing it
- Client ID — e.g. `app-my-next-app`
- Client secret — the one-time value from registration
- Dev origin — default `http://localhost:3000`
- Whether a production origin is known yet (URIs can be added later without changing the client ID)

## Step 1 — Install dependencies

```sh
npm install next-auth@beta
```

(v5 is the current line; it installs as `5.0.0-beta.x`.)

## Step 2 — Environment configuration (server-side only)

Next.js loads `.env.local` automatically. Verify `.gitignore` covers it (scaffolded projects include it; create a `.gitignore` with a `.env.local` entry if the project has none). Commit a `.env.example` with empty values instead:

```
AUTH_KEYCLOAK_ISSUER=https://sso.drawbridge.xorfox.sh/realms/<realm-name>
AUTH_KEYCLOAK_ID=app-my-next-app
AUTH_KEYCLOAK_SECRET=<the one-time secret>
AUTH_SECRET=<openssl rand -base64 32>
APP_URL=http://localhost:3000
```

The three `AUTH_KEYCLOAK_*` names are Auth.js conventions — with them set, the provider needs no explicit arguments. `AUTH_SECRET` signs the session cookie (any long random string, stable across restarts). `APP_URL` is only used by the logout route (Step 5).

## Step 3 — The auth config and route handler

`auth.ts` in the project root:

```ts
import NextAuth from "next-auth";
import Keycloak from "next-auth/providers/keycloak";

export const { handlers, auth, signIn, signOut } = NextAuth({
  providers: [Keycloak],
  // Self-hosted (anything that is not Vercel) must opt in to host detection,
  // or every request fails with UntrustedHost.
  trustHost: true,
  callbacks: {
    // Keep the id_token around: federated logout (Step 5) needs it as the
    // id_token_hint when we end the realm's SSO session ourselves.
    async jwt({ token, account }) {
      if (account) {
        token.idToken = account.id_token;
      }
      return token;
    },
    async session({ session, token }) {
      (session as { idToken?: string }).idToken = token.idToken as string | undefined;
      return session;
    },
  },
});
```

`app/api/auth/[...nextauth]/route.ts` — the handler mount; this path is the registered callback URI:

```ts
import { handlers } from "@/auth";

export const { GET, POST } = handlers;
```

## Step 4 — The page

A server component reading `auth()`; login is a server action calling `signIn`. `app/page.tsx`:

```tsx
import { auth, signIn } from "@/auth";

// The page reads the session per request. With Next 16's cacheComponents
// default, marking the route non-instant makes it a blocking dynamic route —
// a static prerender would run auth() at build time and fail.
export const instant = false;

export default async function Home() {
  const session = await auth();

  if (!session?.user) {
    return (
      <main>
        <p>You are logged out.</p>
        <form
          action={async () => {
            "use server";
            await signIn("keycloak");
          }}
        >
          <button type="submit">Log in with Drawbridge</button>
        </form>
      </main>
    );
  }

  return (
    <main>
      <p>Signed in as {session.user.email ?? session.user.name}.{" "}
        <a href="/api/auth/federated-logout">Log out</a></p>
      <pre>{JSON.stringify(session.user, null, 2)}</pre>
    </main>
  );
}
```

Adapt the markup to the app. The important parts: `export const instant = false` (see the troubleshooting table for what happens with the older `export const dynamic`), and `signIn("keycloak")` inside a server action — no client-side OIDC state to manage.

## Step 5 — Federated logout

`signOut()` only destroys the local Auth.js session — a well-known Keycloak gap: the realm's SSO session survives, and the next login is silently signed in. End it properly with a small route. `app/api/auth/federated-logout/route.ts`:

```ts
import { auth, signOut } from "@/auth";
import { NextResponse } from "next/server";

export async function GET(request: Request) {
  const session = (await auth()) as { idToken?: string } | null;
  const idToken = session?.idToken;
  const issuer = process.env.AUTH_KEYCLOAK_ISSUER;
  // Bare origin, NO trailing slash — must match a registered URI exactly
  // or Keycloak rejects it as an invalid redirect uri.
  const origin = (process.env.APP_URL ?? new URL(request.url).origin).replace(/\/+$/, "");

  await signOut({ redirect: false });

  if (idToken && issuer) {
    const url = new URL(`${issuer}/protocol/openid-connect/logout`);
    url.searchParams.set("id_token_hint", idToken);
    url.searchParams.set("post_logout_redirect_uri", origin);
    return NextResponse.redirect(url);
  }
  return NextResponse.redirect(origin);
}
```

Point the app's Log out link at `/api/auth/federated-logout` (a plain link — it redirects the page).

## Step 6 — Verify

**Verify yourself before reporting done:**

1. `npm run build` passes. A prerender failure on the session page means the `export const instant = false` line is missing (Step 4).
2. The built server boots and `/` returns 200; `/api/auth/providers` returns the keycloak provider JSON once `.env.local` is filled. Without env it 500s with `InvalidEndpoints: missing both issuer and authorization` — that is the actionable missing-config signal, not a wiring bug.
3. Probe the issuer from Node: `node -e "fetch('<issuer URL>/.well-known/openid-configuration').then(r => console.log(r.status))"` and expect 200 — this proves both that the issuer resolves and that Node trusts its certificate. Only if it fails with a certificate error (common for local `*.localhost` issuers whose CA lives in a browser or system store Node does not consult — whether it does depends on Node version and platform): export `NODE_EXTRA_CA_CERTS=$(mkcert -CAROOT)/rootCA.pem` before starting the dev server. Browser trust alone is not enough; the token exchange happens in Node.
4. The login round-trip only works when the dev server is actually serving on the port the registered URIs name (3000 by default).

**Then hand this checklist to the user** — the login round-trip needs their browser:

1. Open the app, click log in, authenticate at the realm (or register + verify email if the realm has self-registration on) — land back signed in.
2. Log out — land back signed out, and the next login asks for credentials again (the realm SSO session really ended; if it signs in without a prompt, the federated-logout route never ran — check Step 5).

## Getting users into the realm

By default only the realm admin has an account. Ask the user how other people should get in, then make it so with the Drawbridge MCP server if connected:

- Call **`getRealmEmailConfig`** with the realm name first. For self-registration with email verification or password reset, SMTP must be configured and verified; if not, surface the `setupUrl` it returns **to the user** — the agent cannot set SMTP credentials; this is a deliberate security boundary.
- Call **`setUserRegistration`** with only the toggles being changed. Errors come back as actionable sentences — read them to the user rather than guessing.
- Without MCP, the user sets the same toggles in the Drawbridge dashboard.

## Going to production

Add the production URIs to the client — `https://app.example.com/api/auth/callback/keycloak` and `https://app.example.com` (both, exact, no trailing slash on the origin) — via `updateOidcClient` (MCP) or the dashboard. The client ID and secret do not change; set the production `APP_URL` in the server environment.

If the secret ever needs rotating: `rotateOidcClientSecret` from an interactive MCP session or the key icon in the dashboard returns a new one-time secret — put it in `.env.local` and restart. Rotation invalidates the old secret immediately, so deploy the new one right away; the realm SSO session survives, users do not re-authenticate.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| After entering credentials at the IdP: "Server error — There is a problem with the server configuration", and the terminal shows `[auth][error] CallbackRouteError` | The token exchange was rejected. Look at the `[auth][details]` block right below it in the terminal: `"error": "unauthorized_client", "error_description": "Invalid client or Invalid client credentials"` means the secret in `.env.local` is wrong or was rotated. The error page itself never says this — the details block is the only actionable signal. |
| `InvalidEndpoints: Provider "keycloak" is missing both issuer and authorization endpoint config` | `AUTH_KEYCLOAK_ISSUER` is not set (or `.env.local` was created after the server started — restart). The issuer must include the realm and no trailing slash. |
| Every request fails with `UntrustedHost` | Missing `trustHost: true` in the config (Step 3) — required for anything self-hosted. |
| Build fails: prerender error on the session page | The page renders `auth()` during a static prerender. Add `export const instant = false` (Step 4). |
| Build fails: `Route segment config "dynamic" is not compatible with nextConfig.cacheComponents` | The project uses the older `export const dynamic = "force-dynamic"`. On Next 16 with cacheComponents, replace it with `export const instant = false`. |
| Login works; logout shows "invalid redirect uri" at the realm | `post_logout_redirect_uri` does not exactly match a registered URI: a trailing slash (`http://localhost:3000/` — send the bare origin), or the bare origin was never registered (Keycloak does not derive it from the callback path — both URIs from "Before you start" must be registered). |
| After logout, the next login signs in without a prompt | The local session ended but the realm SSO session did not — a plain `signOut()` was called instead of the federated-logout route (Step 5). |
| Discovery/token fetch fails with a certificate error | The exchange talks to the issuer over TLS from Node, which may not trust the issuer's CA (whether Node consults the system store varies by version and platform). Export `NODE_EXTRA_CA_CERTS` pointing at the CA (mkcert's root for local `*.localhost` issuers) — the Step 6 probe shows this before a login attempt wastes a round-trip. |
| Provider error page on login with a redirect-uri complaint before credentials are even entered | The registered callback URI does not match what Auth.js sends — it must be `<origin>/api/auth/callback/keycloak` exactly, including the `keycloak` suffix. |

## Out of scope

- Client-rendered React SPAs — use `react-auth-integration` (public client, PKCE, no secret).
- Registering the OIDC client itself beyond the two-URI call shown above — `registerOidcClient` (MCP) or the dashboard.
- SAML.
- Backend token validation — the access token the server holds is a JWT your API must verify on every request. See the **api-token-validation** skill.
