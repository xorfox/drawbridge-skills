import { redirect } from "@sveltejs/kit";
import * as oidc from "openid-client";
import { getOidcServer } from "#lib/oidc.ts";
import { setSessionCookie } from "#lib/session.ts";
import type { RequestHandler } from "./$types";

export const GET: RequestHandler = async (event) => {
	const tx = event.cookies.get("oidc-tx");
	const [state, verifier] = tx?.split("|") ?? [];
	if (!state || !verifier) redirect(302, "/");

	const server = await getOidcServer();
	const tokens = await oidc.authorizationCodeGrant(server, event.url, {
		expectedState: state,
		pkceCodeVerifier: verifier
	});

	event.cookies.delete("oidc-tx", { path: "/" });
	setSessionCookie(event.cookies, tokens.claims() as Record<string, unknown>, tokens.id_token!);
	redirect(302, "/");
};
