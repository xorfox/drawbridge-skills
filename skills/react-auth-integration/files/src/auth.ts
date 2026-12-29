import { UserManager } from 'oidc-client-ts';

// The whole Drawbridge integration is three strings from your registration:
// issuer URL, client ID, redirect URI. There is no client secret: the app is
// a public client and PKCE (S256, the library default for the code flow)
// replaces it.
export const userManager = new UserManager({
	authority: import.meta.env.VITE_OIDC_ISSUER,
	client_id: import.meta.env.VITE_OIDC_CLIENT_ID,
	redirect_uri: 'http://localhost:5173',
	post_logout_redirect_uri: 'http://localhost:5173',
	scope: 'openid profile email'
});
