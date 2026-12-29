import { defineEnvVars } from "@sveltejs/kit/env";

export const variables = defineEnvVars({
	OIDC_ISSUER: { schema: (v) => v, description: "Issuer URL including the realm" },
	OIDC_CLIENT_ID: { schema: (v) => v, description: "Client ID from the Drawbridge registration" },
	OIDC_CLIENT_SECRET: { schema: (v) => v, description: "One-time client secret from registration" },
	SESSION_SECRET: { schema: (v) => v, description: "HMAC key for the signed session cookie" },
	APP_URL: { schema: (v) => v ?? "http://localhost:5173", description: "Where this app is served" },
});
