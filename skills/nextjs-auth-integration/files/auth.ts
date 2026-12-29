import NextAuth from "next-auth";
import Keycloak from "next-auth/providers/keycloak";

export const { handlers, auth, signIn, signOut } = NextAuth({
  providers: [Keycloak],
  // Self-hosted (anything that is not Vercel) must opt in to host detection,
  // or every request fails with UntrustedHost.
  trustHost: true,
  callbacks: {
    // Keep the id_token around: federated logout (Step 5) needs it as the
    // id_token_hint when we end the realm's SSO session ourselves.
    async jwt({ token, account }) {
      if (account) {
        token.idToken = account.id_token;
      }
      return token;
    },
    async session({ session, token }) {
      (session as { idToken?: string }).idToken = token.idToken as string | undefined;
      return session;
    },
  },
});
