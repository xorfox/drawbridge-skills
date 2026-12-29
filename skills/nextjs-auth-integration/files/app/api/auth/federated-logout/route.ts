import { auth, signOut } from "@/auth";
import { NextResponse } from "next/server";

export async function GET(request: Request) {
  const session = (await auth()) as { idToken?: string } | null;
  const idToken = session?.idToken;
  const issuer = process.env.AUTH_KEYCLOAK_ISSUER;
  // Bare origin, NO trailing slash — must match a registered URI exactly
  // or Keycloak rejects it as an invalid redirect uri.
  const origin = (process.env.APP_URL ?? new URL(request.url).origin).replace(/\/+$/, "");

  await signOut({ redirect: false });

  if (idToken && issuer) {
    const url = new URL(`${issuer}/protocol/openid-connect/logout`);
    url.searchParams.set("id_token_hint", idToken);
    url.searchParams.set("post_logout_redirect_uri", origin);
    return NextResponse.redirect(url);
  }
  return NextResponse.redirect(origin);
}
