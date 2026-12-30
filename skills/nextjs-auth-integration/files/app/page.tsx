import { auth, signIn } from "@/auth";
import { connection } from "next/server";

// The page reads the session per request. With Next 16's cacheComponents
// default, marking the route non-instant makes it a blocking dynamic route —
// a static prerender would run auth() at build time and fail.
export const instant = false;

export default async function Home() {
  // Wait for a real request before auth(): it mints a CSRF token with
  // crypto.getRandomValues(), which a runtime prerender pass reports as an
  // unstable value even with `instant = false`.
  await connection();
  const session = await auth();

  if (!session?.user) {
    return (
      <main>
        <p>You are logged out.</p>
        <form
          action={async () => {
            "use server";
            await signIn("keycloak");
          }}
        >
          <button type="submit">Log in with Drawbridge</button>
        </form>
      </main>
    );
  }

  return (
    <main>
      <p>Signed in as {session.user.email ?? session.user.name}.{" "}
        {/* eslint-disable-next-line @next/next/no-html-link-for-pages -- a plain link on purpose: prefetching a logout route would run it */}
        <a href="/api/auth/federated-logout">Log out</a></p>
      <pre>{JSON.stringify(session.user, null, 2)}</pre>
    </main>
  );
}
