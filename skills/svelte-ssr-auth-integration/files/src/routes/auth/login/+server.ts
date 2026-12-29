import { redirect } from "@sveltejs/kit";
import * as oidc from "openid-client";
import { getOidcServer, redirectAllowlist, redirectUri } from "#lib/oidc.ts";
import type { RequestHandler } from "./$types";

// PKCE (S256) is REQUIRED even for confidential clients on Drawbridge —
// defense in depth — so the challenge is sent on every authorize call.
export const GET: RequestHandler = async (event) => {
	const server = await getOidcServer();
	const verifier = oidc.randomPKCECodeVerifier();
	const state = oidc.randomState();

	event.cookies.set("oidc-tx", `${state}|${verifier}`, {
		path: "/", httpOnly: true, sameSite: "lax", maxAge: 600
	});

	const challenge = await oidc.calculatePKCECodeChallenge(verifier); // async in v6
	const url = oidc.buildAuthorizationUrl(server, {
		redirect_uri: redirectUri(),
		scope: "openid profile email",
		state,
		code_challenge: challenge,
		code_challenge_method: "S256"
	});
	// external: allowlist — Kit 3 refuses external redirects otherwise
	redirect(302, url.toString(), { external: redirectAllowlist() });
};
