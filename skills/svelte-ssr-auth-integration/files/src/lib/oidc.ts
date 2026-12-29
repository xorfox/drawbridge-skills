import * as oidc from "openid-client";
import { APP_URL, OIDC_CLIENT_ID, OIDC_CLIENT_SECRET, OIDC_ISSUER } from "$app/env/private";

let server: oidc.Configuration | null = null;

// Lazy discovery: a missing environment produces an actionable error on the
// auth routes, not a boot-time crash.
export async function getOidcServer(): Promise<oidc.Configuration> {
	if (server) return server;
	if (!OIDC_ISSUER || !OIDC_CLIENT_ID || !OIDC_CLIENT_SECRET) {
		throw new Error("Missing OIDC_ISSUER, OIDC_CLIENT_ID, or OIDC_CLIENT_SECRET — see .env.example");
	}
	server = await oidc.discovery(new URL(OIDC_ISSUER), OIDC_CLIENT_ID, OIDC_CLIENT_SECRET);
	return server;
}

/** Login landing: the registered redirect URI, exact. */
export function redirectUri(): string {
	return `${APP_URL.replace(/\/+$/, "")}/auth/callback`;
}

/** Post-logout landing: the bare registered origin, no trailing slash. */
export function postLogoutUri(): string {
	return APP_URL.replace(/\/+$/, "");
}

/**
 * Kit 3 blocks external redirects by default (open-redirect protection);
 * the auth routes redirect to the issuer, so this allowlist scopes the
 * permission to exactly the issuer's origin.
 */
export function redirectAllowlist(): string[] {
	if (!OIDC_ISSUER) throw new Error("Missing OIDC_ISSUER — see .env.example");
	return [new URL(OIDC_ISSUER).origin];
}
