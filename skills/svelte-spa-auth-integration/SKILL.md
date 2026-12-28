---
name: svelte-spa-auth-integration
description: Add Drawbridge login (OIDC) to a Svelte single-page app running in SvelteKit SPA mode. Covers registering the public client, adapter-static SPA configuration, wiring oidc-client-ts with Svelte 5 runes, startup callback handling, sign-in/sign-out, and verifying the flow end to end. Use when a Svelte/SvelteKit client-rendered app needs to authenticate users against a Drawbridge realm. Requires an issuer URL and client ID from a registered public OIDC app.
metadata:
  "@sveltejs/kit": "^3"
  svelte: "^5"
  oidc-client-ts: "^3"
---

# Drawbridge authentication for a Svelte SPA

Wire a client-rendered Svelte app to authenticate users against a Drawbridge realm using OpenID Connect. The app is a **public client**: there is no client secret anywhere in the bundle — PKCE (S256) replaces it. The whole flow runs in the browser.

The app runs in **SvelteKit SPA mode**: `adapter-static` with a fallback page and `ssr = false`, so SvelteKit is used purely as the build tool and router while every page renders client-side. The wiring is identical for a plain Vite + Svelte project — only Step 1's adapter configuration is SvelteKit-specific.

`oidc-client-ts` is the browser library: generic, spec-driven OIDC that works against any compliant IdP, so the app is not coupled to Keycloak because Drawbridge happens to run on it. (If the project has already committed to Keycloak long-term, `keycloak-js` works too — the registration and mental model are identical — but this skill teaches the portable path.)

Tested stack: SvelteKit 3 (`sv create` minimal template, TypeScript, Svelte 5 runes) + `oidc-client-ts` 3.x.

## Before you start

You need two strings from an already-registered Drawbridge OIDC app:

1. **Issuer URL** — looks like `https://sso.drawbridge.xorfox.sh/realms/<realm-name>`
2. **Client ID**

Copy the issuer URL verbatim from the realm overview page rather than composing it.

If the Drawbridge MCP server is connected, everything below can be done without the dashboard: **`listRealms`** returns each realm's `realmIssuerURL` (that is the issuer URL — copy it verbatim), and registering with **`registerOidcClient`** returns `issuerUrl` and `keycloakClientId` directly in the response (public is the default client type — no `clientType` argument needed). Otherwise the user does it themselves in the Drawbridge dashboard (realm → Registered apps) and hands you the two strings.

The redirect URI is exact-match with **one registered URI** for this app: the dev origin root, e.g. `http://localhost:5173` — no trailing slash, no path. Loopback `http` is allowed; any other web address must be `https`. A native app registers a reverse-DNS scheme instead, such as `com.example.app:/callback`. No secret is issued for public clients.

## Collect these inputs

- Issuer URL and client ID (above)
- Dev origin — default `http://localhost:5173` (the SvelteKit dev server's default port); adjust if the project serves elsewhere
- Whether a production origin is known yet (can be added later without changing the client ID)

## Step 1 — Put the app in SPA mode

Install the pieces:

```sh
npm install oidc-client-ts
npm install -D @sveltejs/adapter-static
```

In `vite.config.ts`, swap the scaffold's adapter for the static one with a fallback page. **Read the generated file first**: in the SvelteKit 3 scaffold the adapter is an option *inside* the `sveltekit({ ... })` plugin block — not the SvelteKit 2-style top-level `kit: { adapter }`:

```ts
sveltekit({
	// ...
	adapter: adapter({ fallback: 'index.html' })
})
```

And disable server rendering globally. The minimal scaffold has no `src/routes/+layout.ts` — create it if it is not there, append the export if it is:

```ts
export const ssr = false;
```

The build now emits a static site; every route renders in the browser.

## Step 2 — Environment configuration

Browser-visible values live in `.env`, and it must be ignored — verify `.gitignore` covers it and create a `.gitignore` with a `.env` entry if the project has none. Committing a `.env.example` with empty values is good practice either way. The `VITE_` prefix is Vite's convention for variables exposed to client code — everything else stays server-side and never reaches this app's bundle (this app has no server side):

```
VITE_OIDC_ISSUER=https://sso.drawbridge.xorfox.sh/realms/<realm-name>
VITE_OIDC_CLIENT_ID=app-my-spa
```

## Step 3 — The auth module

`src/lib/auth.svelte.ts` — the whole wiring, in one runes module (the `.svelte.ts` suffix is what lets it hold `$state`):

```ts
import { UserManager, type User } from 'oidc-client-ts';

const manager = new UserManager({
	authority: import.meta.env.VITE_OIDC_ISSUER as string,
	client_id: import.meta.env.VITE_OIDC_CLIENT_ID as string,
	redirect_uri: window.location.origin,
	post_logout_redirect_uri: window.location.origin,
	scope: 'openid profile email',
	response_type: 'code'
	// silent renew is off: this is a login-only integration, a page refresh
	// re-authenticates silently via the realm's SSO session
});

let user = $state<User | null>(null);
let ready = $state(false);

/** Called once on app startup. */
export async function init() {
	try {
		if (location.search.includes('code=') && location.search.includes('state=')) {
			// Returning from the IdP: redeem code+state, then scrub the code
			// from the address bar (it is a one-time credential).
			user = await manager.signinRedirectCallback();
			history.replaceState({}, '', location.pathname);
		} else {
			user = await manager.getUser();
		}
	} catch (err) {
		console.error('OIDC startup failed:', err);
		user = null;
	} finally {
		ready = true;
	}
}

export async function login() {
	await manager.signinRedirect();
}

export async function logout() {
	const idToken = user?.id_token;
	user = null;
	await manager.removeUser();
	// End the realm SSO session too; the post-logout redirect target is the
	// app root, which is the registered redirect URI (exact, no trailing slash).
	if (idToken) {
		await manager.signoutRedirect({ id_token_hint: idToken });
	}
}

export const auth = {
	get user() {
		return user;
	},
	get ready() {
		return ready;
	}
};
```

PKCE (S256) is `oidc-client-ts`'s default for the code flow — nothing to configure, which is exactly what Drawbridge's public clients expect.

## Step 4 — The page

`src/routes/+page.svelte`:

```svelte
<script lang="ts">
	import { onMount } from 'svelte';
	// The explicit .ts suffix keeps both TypeScript and the bundler happy
	// resolving the runes module through the #lib subpath import.
	import { auth, init, login, logout } from '#lib/auth.svelte.ts';

	onMount(init);
</script>

{#if !auth.ready}
	<p>Checking login state…</p>
{:else if auth.user}
	<p>Signed in as {auth.user.profile.email ?? auth.user.profile.sub}.
		<button onclick={logout}>Log out</button></p>
	<pre>{JSON.stringify(auth.user.profile, null, 2)}</pre>
{:else}
	<p>You are logged out.</p>
	<button onclick={login}>Log in with Drawbridge</button>
{/if}
```

Adapt the markup to the app. Login and logout are the two module functions; claims come from `auth.user.profile` (`email`, `sub`, `exp` in unix seconds, and `groups` when the realm's groups scope is attached).

## Step 5 — Verify

**Verify yourself before reporting done:**

1. `npm run check` and `npm run build` both pass. The build writes a static site into `build/`.
2. Fetch `<issuer URL>/.well-known/openid-configuration` and confirm it returns JSON — proves the issuer resolves and is reachable from this machine. A failure means a wrong or unreachable issuer; fix that before anything else.
3. Confirm the dev server is on the port you registered (5173 by default). A silently different port guarantees an "invalid redirect uri" later.

**Then hand this checklist to the user** — the login round-trip needs their browser:

1. Open the app and click log in — the browser should land on the realm's Drawbridge login page (with a Register link if the realm owner has enabled self-registration).
2. Sign in (or register + verify email if that flow is on) — the browser returns to the app signed in, with claims visible, and the `?code=…` is gone from the address bar.
3. Log out — the browser returns to the app signed out (through the IdP's logout screen or directly), and the next login asks for credentials again.
4. Refresh the page — still signed in; a new browser session shows logged-out until "Log in" is clicked, which then completes silently if the realm SSO session is alive.

## Getting users into the realm

By default only the realm admin has an account. Ask the user how other people should get in, then make it so with the Drawbridge MCP server if connected:

- Call **`getRealmEmailConfig`** with the realm name first. For self-registration with email verification or password reset, SMTP must be configured and verified; if not, surface the `setupUrl` it returns **to the user** — the agent cannot set SMTP credentials; this is a deliberate security boundary.
- Call **`setUserRegistration`** with only the toggles being changed. Errors come back as actionable sentences — read them to the user rather than guessing.
- Without MCP, the user sets the same toggles in the Drawbridge dashboard.

## Going to production

Add the production origin (e.g. `https://app.example.com`, exact, no trailing slash) to the client's redirect URIs — via `updateOidcClient` if you have the Drawbridge MCP server, or the Drawbridge dashboard. The client ID does not change; `redirect_uri`/`post_logout_redirect_uri` are already `window.location.origin`, so one build serves both environments — only the two `.env` values differ per environment at build time.

The build output is static files — deploy anywhere they are served. If the app has real routes, configure the host's SPA fallback rewrite (serve `index.html` for unknown paths); some static hosts do this by default and some need it declared.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| IdP login succeeds, then "invalid redirect uri" | `redirect_uri` does not exactly match the registered URI. Compare scheme/host/port character by character; the dev server must be on 5173 (or whatever was registered), and the URI is the bare origin — no path, no trailing slash. |
| Build fails: `` `$lib` has been removed. Use `#lib` instead `` | SvelteKit 3 renamed the alias. Import through `#lib`; `src/lib` is still the directory. |
| `Cannot find module '#lib/auth.svelte'` from TypeScript, the bundler, or both | Runes modules (`auth.svelte.ts`) resolved through the `#lib` subpath import can need the explicit `.ts` suffix in the import path for both resolvers to find the file. Import `#lib/auth.svelte.ts`. |
| Everything works on `/` but deep links 404 in preview/deployment | SPA fallback is host behavior, not build output. `vite preview` and many static hosts won't serve `index.html` for unknown paths unless told — declare the rewrite in the host config. |
| Login completes in another tab than it started, app lands logged out | The OIDC state lives in the originating tab's sessionStorage, which email links (registration verification, password reset) routinely cross. Not a wiring bug: the user lands logged-out and clicking log in signs them in silently via the SSO session. |
| Signed out immediately after login, console shows a state or code-mismatch error | A stale `?code=`/`state=` pair in the URL (e.g. a bookmarked callback URL). `init()` only redeems fresh pairs; navigate to the clean root and log in again. |
| Authority metadata fetch fails | Issuer URL wrong. It ends with the realm name and has no trailing slash: `https://sso.drawbridge.xorfox.sh/realms/<realm-name>`. Test it: append `/.well-known/openid-configuration` and expect JSON. |
| Logout returns to the app but the next login skips the credential prompt | The local session ended but the realm SSO session did not — `removeUser()` was called without `signoutRedirect({ id_token_hint })` (Step 3). |

## Out of scope

- Server-rendered SvelteKit apps (confidential clients) — a different registration and a different shape.
- Registering the OIDC client itself — use `registerOidcClient` (MCP) or the Drawbridge dashboard.
- SAML.
- Backend token validation — the access token your app receives is a JWT your API must verify on every request. See the **api-token-validation** skill.
