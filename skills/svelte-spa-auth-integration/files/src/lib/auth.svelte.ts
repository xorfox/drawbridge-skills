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
