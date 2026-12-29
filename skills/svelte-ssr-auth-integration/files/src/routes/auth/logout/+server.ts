import { redirect } from "@sveltejs/kit";
import * as oidc from "openid-client";
import { getOidcServer, postLogoutUri, redirectAllowlist } from "#lib/oidc.ts";
import { clearSessionCookie } from "#lib/session.ts";
import type { RequestHandler } from "./$types";

export const GET: RequestHandler = async (event) => {
	const idToken = event.locals.session?.idToken;
	clearSessionCookie(event.cookies);

	if (idToken) {
		const server = await getOidcServer();
		const url = oidc.buildEndSessionUrl(server, {
			id_token_hint: idToken,
			post_logout_redirect_uri: postLogoutUri() // bare origin, no trailing slash
		});
		redirect(302, url.toString(), { external: redirectAllowlist() });
	}
	redirect(302, "/");
};
