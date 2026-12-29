interface SampleSession {
  state?: string;
  verifier?: string;
  claims?: Record<string, unknown>;
  idToken?: string;
}

app.use(
  cookieSession({
    name: 'my-app-session',
    secret: SESSION_SECRET,
    sameSite: 'lax',
    path: '/',
  }),
);

// Login: mint PKCE + state into the session cookie, redirect to the realm.
// PKCE (S256) is REQUIRED even for confidential clients on Drawbridge —
// defense in depth — so the challenge is sent on every authorize.
app.get('/api/auth/login', async (req, res, next) => {
  try {
    const oidcServer = await getOidcServer();
    const session = req.session as SampleSession;
    const verifier = oidc.randomPKCECodeVerifier();
    session.verifier = verifier;
    session.state = oidc.randomState();
    const challenge = await oidc.calculatePKCECodeChallenge(verifier); // async in v6
    const url = oidc.buildAuthorizationUrl(oidcServer, {
      redirect_uri: redirectUri,
      scope: 'openid profile email',
      state: session.state,
      code_challenge: challenge,
      code_challenge_method: 'S256',
    });
    res.redirect(url.href);
  } catch (err) {
    next(err);
  }
});

// Callback: the server redeems code + verifier + CLIENT SECRET. This is the
// only place the secret is presented. The browser never sees it.
app.get('/api/auth/callback', async (req, res, next) => {
  try {
    const oidcServer = await getOidcServer();
    const session = req.session as SampleSession;
    if (!session.state || !session.verifier) {
      res.redirect('/');
      return;
    }
    const tokens = await oidc.authorizationCodeGrant(
      oidcServer,
      new URL(req.originalUrl, APP_URL),
      { expectedState: session.state, pkceCodeVerifier: session.verifier },
    );
    session.claims = tokens.claims() as Record<string, unknown>; // verified against the issuer's JWKS
    session.idToken = tokens.id_token;
    session.state = undefined;
    session.verifier = undefined;
    res.redirect('/');
  } catch (err) {
    next(err);
  }
});

// Who am I: what the Angular component calls after hydration.
app.get('/api/me', (req, res) => {
  const session = req.session as SampleSession | undefined;
  if (!session?.claims) {
    res.status(401).json({ authenticated: false });
    return;
  }
  res.json({ authenticated: true, claims: session.claims });
});

// Logout: clear the local session, then end the realm SSO session.
app.get('/api/auth/logout', async (req, res, next) => {
  try {
    const session = req.session as SampleSession;
    const idToken = session?.idToken;
    session.claims = undefined;
    session.idToken = undefined;
    session.state = undefined;
    session.verifier = undefined;
    if (idToken) {
      const oidcServer = await getOidcServer();
      const url = oidc.buildEndSessionUrl(oidcServer, {
        id_token_hint: idToken,
        // Bare origin, NO trailing slash — must match a registered URI
        // exactly or Keycloak rejects it as an invalid redirect uri.
        post_logout_redirect_uri: APP_URL,
      });
      res.redirect(url.href);
      return;
    }
    res.redirect('/');
  } catch (err) {
    next(err);
  }
});
