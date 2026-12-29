import type { Handle } from "@sveltejs/kit/hooks";
import { readSessionCookie } from "#lib/session.ts";

export const handle: Handle = async ({ event, resolve }) => {
	event.locals.session = readSessionCookie(event.cookies);
	return resolve(event);
};
