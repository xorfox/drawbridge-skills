import type { LayoutServerLoad } from "./$types";

export const load: LayoutServerLoad = async (event) => {
	return { claims: event.locals.session?.claims ?? null };
};
