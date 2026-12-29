import { createHmac, timingSafeEqual } from "node:crypto";
import type { Cookies } from "@sveltejs/kit";
import { SESSION_SECRET } from "$app/env/private";

export interface SessionData {
	claims: Record<string, unknown>;
	idToken: string;
	exp: number; // unix seconds
}

const COOKIE_NAME = "sveltekit-ssr-session";
const MAX_AGE_SECONDS = 8 * 60 * 60;

function sign(payload: string): string {
	if (!SESSION_SECRET) throw new Error("Missing SESSION_SECRET — see .env.example");
	return createHmac("sha256", SESSION_SECRET).update(payload).digest("base64url");
}

function encode(data: SessionData): string {
	const payload = Buffer.from(JSON.stringify(data)).toString("base64url");
	return `${payload}.${sign(payload)}`;
}

function decode(raw: string | undefined): SessionData | null {
	if (!raw) return null;
	const [payload, mac] = raw.split(".");
	if (!payload || !mac) return null;
	const expected = Buffer.from(sign(payload));
	const given = Buffer.from(mac);
	if (expected.length !== given.length || !timingSafeEqual(expected, given)) return null;
	try {
		const data = JSON.parse(Buffer.from(payload, "base64url").toString()) as SessionData;
		if (typeof data.exp !== "number" || data.exp * 1000 < Date.now()) return null;
		return data;
	} catch {
		return null;
	}
}

export function setSessionCookie(cookies: Cookies, claims: Record<string, unknown>, idToken: string) {
	cookies.set(
		COOKIE_NAME,
		encode({ claims, idToken, exp: Math.floor(Date.now() / 1000) + MAX_AGE_SECONDS }),
		{ path: "/", httpOnly: true, sameSite: "lax", maxAge: MAX_AGE_SECONDS }
	);
}

export function readSessionCookie(cookies: Cookies): SessionData | null {
	return decode(cookies.get(COOKIE_NAME));
}

export function clearSessionCookie(cookies: Cookies) {
	cookies.delete(COOKIE_NAME, { path: "/" });
}
