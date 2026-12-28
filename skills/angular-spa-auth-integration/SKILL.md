---
name: angular-spa-auth-integration
description: Add Drawbridge login (OIDC) to an Angular single-page app. Covers wiring angular-auth-oidc-client with a public PKCE client, environment configuration, safe startup callback handling, sign-in/sign-out, and verifying the flow end to end. Use when an Angular app needs to authenticate users against a Drawbridge realm. Requires an issuer URL and client ID from a registered OIDC app.
metadata:
  "@angular/core": "^22"
  angular-auth-oidc-client: "^22"
---

# Drawbridge authentication for an Angular SPA

Wire an Angular app to authenticate users against a Drawbridge realm using OpenID Connect. The app is a **public client**: there is no client secret, PKCE (S256, the library default for the code flow) replaces it — nothing sensitive ships in the bundle.

Tested stack: Angular 22 (standalone components, signals) + `angular-auth-oidc-client` 22.x. The wiring is the same for recent Angular versions that support `provideAuth`. If the project uses NgModules or AngularJS hybrid mode, stop and tell the user this skill covers standalone-API Angular only.

## Before you start

You need three strings from an already-registered Drawbridge OIDC app:

1. **Issuer URL** — looks like `https://sso.drawbridge.xorfox.sh/realms/<realm-name>`
2. **Client ID**
3. **The registered redirect URIs** for that client

Copy the issuer URL verbatim from the realm overview page rather than composing it.

If the Drawbridge MCP server is connected, registration and discovery can be done without the dashboard: **`listRealms`** returns each realm's `realmIssuerURL` (that is the issuer URL — copy it verbatim; if more than one realm comes back, ask the user which one this app serves rather than guessing on a write action), and registering with **`registerOidcClient`** (public is the default client type — no `clientType` argument needed) returns `issuerUrl` and `keycloakClientId` directly in the response. Otherwise the user can register an app themselves in the Drawbridge dashboard (realm → Registered apps). The redirect URIs are exact-match: `http://localhost:4200` works for local development (loopback http is allowed), and any other web address must be `https`. A native app registers a reverse-DNS scheme instead, such as `com.example.app:/callback`.

## Collect these inputs

- Issuer URL and client ID (above)
- Dev origin — default `http://localhost:4200` (the Angular dev server's default port); adjust if the project serves elsewhere
- Whether a production callback is known yet (can be added later without changing the client ID)

## Step 1 — Install dependencies

```sh
npm install angular-auth-oidc-client
```

## Step 2 — Environment configuration

The issuer and client ID live in `src/environments/` files, swapped by build-time file replacement. If the project has no environments directory, generate it (`ng generate environments` creates the files and wires `fileReplacements` into `angular.json`).

`src/environments/environment.ts` (production placeholder):

```ts
export const environment = {
  oidcIssuer: 'https://sso.drawbridge.xorfox.sh/realms/<realm-name>',
  oidcClientId: 'app-my-app',
};
```

`src/environments/environment.development.ts` (used by `ng serve`):

```ts
export const environment = {
  oidcIssuer: 'https://sso.drawbridge.xorfox.sh/realms/<realm-name>',
  oidcClientId: 'app-my-app',
};
```

The redirect URIs are derived from `window.location.origin` (Step 3), so the environment files carry only these two strings.

## Step 3 — Provide the auth config

`src/app/app.config.ts`:

```ts
import { ApplicationConfig, provideBrowserGlobalErrorListeners } from '@angular/core';
import { provideRouter } from '@angular/router';
import { provideAuth } from 'angular-auth-oidc-client';
import { environment } from '../environments/environment';
import { routes } from './app.routes';

export const appConfig: ApplicationConfig = {
  providers: [
    provideBrowserGlobalErrorListeners(),
    provideRouter(routes),
    provideAuth({
      config: {
        configId: 'drawbridge',
        authority: environment.oidcIssuer,
        clientId: environment.oidcClientId,
        redirectUrl: window.location.origin,
        postLogoutRedirectUri: window.location.origin,
        scope: 'openid profile email',
        responseType: 'code',
      },
    }),
    // See Step 4 — the startup check goes here, NOT inside provideAuth.
  ],
};
```

Three details that matter:

- **Set `configId` explicitly.** Without it the library auto-assigns `` `${index}-${clientId}` `` (e.g. `0-app-my-app`), which lands in storage keys and every log line and surprises anyone debugging later.
- **`redirectUrl: window.location.origin`** makes one build serve every environment; the origin must be one of the client's registered redirect URIs, exactly — scheme, host, port, and path.
- Leave silent renew off for a login-only integration: a page refresh then means logging in again, with no iframes or refresh tokens to reason about.

## Step 4 — Run the startup check safely (do not use withAppInitializerAuthCheck)

The sign-in callback (code + state in the URL) must be exchanged before the first component renders. The library advertises `withAppInitializerAuthCheck()` for this — **do not use it**. It wires `checkAuthMultiple()` straight into Angular's `APP_INITIALIZER`; when the callback fails to validate (see the troubleshooting table — a login completed in another tab is enough), the initializer rejects and **Angular aborts bootstrap: a permanently blank page**. The failure path is unreachable, so no route or error UI you build ever runs.

Instead, run the same check in an initializer that swallows the failure so the app boots signed-out. The complete `src/app/app.config.ts` (this replaces the Step 3 version — the initializer is a sibling of `provideAuth`, not nested in it):

```ts
import { ApplicationConfig, inject, provideAppInitializer, provideBrowserGlobalErrorListeners } from '@angular/core';
import { provideRouter } from '@angular/router';
import { firstValueFrom } from 'rxjs';
import { provideAuth, OidcSecurityService } from 'angular-auth-oidc-client';
import { environment } from '../environments/environment';
import { routes } from './app.routes';

export const appConfig: ApplicationConfig = {
  providers: [
    provideBrowserGlobalErrorListeners(),
    provideRouter(routes),
    provideAuth({
      config: {
        configId: 'drawbridge',
        authority: environment.oidcIssuer,
        clientId: environment.oidcClientId,
        redirectUrl: window.location.origin,
        postLogoutRedirectUri: window.location.origin,
        scope: 'openid profile email',
        responseType: 'code',
      },
    }),
    provideAppInitializer(() => {
      const oidc = inject(OidcSecurityService);
      return firstValueFrom(oidc.checkAuthMultiple()).catch((err) =>
        console.error('OIDC callback check failed:', err)
      );
    }),
  ],
};
```

## Step 5 — Use the auth state

Minimal component pattern (adapt the UI to the app):

```ts
import { Component, computed, inject } from '@angular/core';
import { OidcSecurityService } from 'angular-auth-oidc-client';

@Component({ /* selector, template, ... */ })
export class App {
  private readonly oidc = inject(OidcSecurityService);

  protected readonly authenticated = this.oidc.authenticated; // Signal<AuthenticatedResult>
  protected readonly profile = computed(() => {
    const result = this.oidc.userData(); // Signal<UserDataResult>
    return (result?.userData ?? null) as Record<string, unknown> | null;
  });

  login(): void {
    this.oidc.authorize(); // void — fire and forget, redirects the page
  }

  logout(): void {
    this.oidc.logoff().subscribe(); // Observable — unsubscribed, nothing happens
  }
}
```

In a template: `@if (authenticated().isAuthenticated) { ... }`, then read claims from `profile()` (`profile()?.['email']`, `profile()?.['groups']`, `profile()?.['exp']` for token expiry in unix seconds).

Watch the API surface — it is mixed, and this is where silent bugs come from:

- `authorize()` is `void`; `logoff()` returns an **Observable** and does nothing unless subscribed — an unsubscribed `logoff()` is a dead logout button with no error.
- `authenticated` and `userData` are **signals**; `isAuthenticated()` and `getAccessToken()` are **methods returning Observables**. Prefer the signals.

## Step 6 — Add a wildcard route

When a callback fails to validate, the library navigates to `/unauthorized` (its default `unauthorizedRoute`). An Angular app with only specific routes throws `NG04002` on that navigation. Add to `app.routes.ts`:

```ts
export const routes: Routes = [
  { path: '**', redirectTo: '' },
];
```

(Combined with Step 4 this means a failed callback lands on the signed-out home page instead of a blank screen.)

## Step 7 — Verify

**Verify yourself before reporting done:**

1. Run `ng build` — it must pass with no compile or template type errors.
2. Start `ng serve` and confirm it boots serving on the expected port.
3. Fetch `<issuer URL>/.well-known/openid-configuration` and confirm it returns JSON — this proves the issuer resolves and is reachable from this machine. A failure here means a wrong or unreachable issuer; fix that before anything else.
4. Confirm the dev server is on the port you registered as a redirect URI (4200 by default). A silently different port guarantees an "invalid redirect uri" later.

**Then hand this checklist to the user** — the login round-trip needs their browser:

1. Open the app and click log in — the browser should land on the realm's Drawbridge login page (with a Register link if the realm owner has enabled self-registration).
2. Sign in (or register + verify email if that flow is on) — the browser returns to the app signed in, with email visible.
3. Log out — the browser returns to the app signed out, and the next login asks for credentials again.

If the user reports a failure, walk the troubleshooting table below before changing any code — the cause is almost always configuration, not the wiring.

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

Add the production callback (e.g. `https://app.example.com`) to the client's redirect URIs — via `updateOidcClient` if you have the Drawbridge MCP server, or the Drawbridge dashboard (realm → Registered apps). The client ID does not change; `redirectUrl`/`postLogoutRedirectUri` are already `window.location.origin`, so one build serves both environments — only the two environment-file strings differ.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| Permanently blank page after login | The callback failed and bootstrap aborted. Almost always `withAppInitializerAuthCheck()` — replace with the catching initializer from Step 4. Confirm in the console: `could not find matching config for state …` followed by no render at all. |
| `could not find matching config for state …` | The login completed in a different tab/browser session than the one that started it — the OIDC state lives in the originating tab's sessionStorage, which email links (registration verification, password reset) routinely cross. Not a wiring bug: the user lands signed-out and clicking log in signs them in silently via the SSO session. With Step 4's initializer this degrades to the signed-out page; with anything that lets the error propagate it is a blank page. |
| Logout button does nothing, no error | `logoff()` returns an Observable — unsubscribed, nothing happens. Subscribe to it (Step 5). |
| Redirected to login, then an "invalid redirect uri" error | `redirectUrl` does not exactly match a registered URI. Compare scheme/host/port/path character by character; remember the dev server must be on 4200 (or whatever was registered). |
| `NG04002: Cannot match any routes. URL Segment: 'unauthorized'` | The library navigated to `/unauthorized` after a failed callback and the router has no such route. Add the wildcard route (Step 6). |
| Authority metadata fetch fails | Issuer URL wrong. It ends with the realm name and has no trailing slash: `https://sso.drawbridge.xorfox.sh/realms/<realm-name>`. Test it: append `/.well-known/openid-configuration` and expect JSON. |
| Login page appears, but submitting credentials returns to the app still signed out | Same state-mismatch row above — check which tab started the login. Also confirm the registered redirect URI matches the port the dev server actually serves on. |
| After a password reset (or email verification), the user lands on the login page instead of signed in | Expected Keycloak behavior when the reset completes outside the original login session: the email link cannot resume the SPA's login. The next login is silent (SSO cookie). Not a wiring bug; nothing to fix in the app. |
| Claims like groups missing from the profile | Depends on the realm's client configuration/mappers. The `openid profile email` scope always yields sub, email, name basics. |

## Out of scope

- Registering the OIDC client itself — use `registerOidcClient` (MCP) or the Drawbridge dashboard.
- Angular SSR / `@angular/ssr` — this skill covers client-rendered SPAs only; server-side rendering changes where the OIDC session and checkAuth run.
- SAML.
- Backend token validation — the access token your app receives is a JWT your API must verify on every request. See the **api-token-validation** skill.
