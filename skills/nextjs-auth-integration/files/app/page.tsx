import { auth, signIn } from "@/auth";

// The page reads the session per request. With Next 16's cacheComponents
// default, marking the route non-instant makes it a blocking dynamic route —
// a static prerender would run auth() at build time and fail.
export const instant = false;

export default async function Home() {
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
        <a href="/api/auth/federated-logout">Log out</a></p>
      <pre>{JSON.stringify(session.user, null, 2)}</pre>
    </main>
  );
}
