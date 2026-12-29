declare global {
	namespace App {
		interface Locals {
			session: import("#lib/session.ts").SessionData | null;
		}
	}
}
export {};
