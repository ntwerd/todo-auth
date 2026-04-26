import NextAuth from "next-auth";
import Keycloak from "next-auth/providers/keycloak";
import type { JWT } from "next-auth/jwt";
import type { Account, Session } from "next-auth";

/**
 * Refresh an expired access token using the Keycloak refresh token.
 * Returns the updated JWT on success, or the original JWT with an error flag on failure.
 */
async function refreshAccessToken(token: JWT): Promise<JWT> {
  try {
    const issuer = process.env.AUTH_KEYCLOAK_ISSUER;
    if (!issuer || !token.refresh_token) {
      console.error("[auth] Missing issuer or refresh_token — cannot refresh");
      return { ...token, error: "RefreshTokenError" };
    }

    const response = await fetch(
      `${issuer}/protocol/openid-connect/token`,
      {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({
          grant_type: "refresh_token",
          client_id: process.env.AUTH_KEYCLOAK_ID ?? "",
          client_secret: process.env.AUTH_KEYCLOAK_SECRET ?? "",
          refresh_token: token.refresh_token,
        }),
      }
    );

    if (!response.ok) {
      console.error(
        `[auth] Failed to refresh access token: ${response.status} ${response.statusText}`
      );
      return { ...token, error: "RefreshTokenError" };
    }

    const refreshedTokens = await response.json();

    return {
      ...token,
      access_token: refreshedTokens.access_token,
      expires_at: Math.floor(Date.now() / 1000) + (refreshedTokens.expires_in ?? 300),
      refresh_token: refreshedTokens.refresh_token ?? token.refresh_token,
      id_token: refreshedTokens.id_token ?? token.id_token,
      error: undefined,
    };
  } catch (error) {
    console.error("[auth] Exception during token refresh:", error);
    return { ...token, error: "RefreshTokenError" };
  }
}

export const { handlers, auth, signIn, signOut } = NextAuth({
  providers: [Keycloak],
  session: {
    strategy: "jwt",
  },
  callbacks: {
    async jwt({
      token,
      account,
    }: {
      token: JWT;
      account?: Account | null;
    }): Promise<JWT> {
      // First login: persist the OIDC tokens from Keycloak
      if (account) {
        return {
          ...token,
          access_token: account.access_token!,
          expires_at: account.expires_at!,
          refresh_token: account.refresh_token,
          id_token: account.id_token,
        };
      }

      // Subsequent calls: check if the access token is still valid
      if (Date.now() < token.expires_at * 1000) {
        return token;
      }

      // Token expired — attempt refresh
      return refreshAccessToken(token);
    },

    async session({
      session,
      token,
    }: {
      session: Session;
      token: JWT;
    }): Promise<Session> {
      if (token.error) {
        session.error = token.error;
      }
      if (token.access_token) {
        session.access_token = token.access_token;
      }
      if (token.id_token) {
        session.id_token = token.id_token;
      }
      return session;
    },
  },
  pages: {
    signIn: "/login",
  },
});
