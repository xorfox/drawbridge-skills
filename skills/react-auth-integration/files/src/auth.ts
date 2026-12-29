import { UserManager } from 'oidc-client-ts';

// The whole Drawbridge integration is two strings from your registration:
// issuer URL and client ID. There is no client secret: the app is a public
// client and PKCE (S256, the library default for the code flow) replaces it.
export const userManager = new UserManager({
	authority: import.meta.env.VITE_OIDC_ISSUER,
	client_id: import.meta.env.VITE_OIDC_CLIENT_ID,
	// The origin serving the app: http://localhost:5173 in dev, the https domain
	// in production. Each must match a registered redirect URI exactly.
	redirect_uri: window.location.origin,
	post_logout_redirect_uri: window.location.origin,
	scope: 'openid profile email'
});
