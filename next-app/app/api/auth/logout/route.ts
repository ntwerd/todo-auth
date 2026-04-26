import { auth, signOut } from "@/auth";
import { redirect } from "next/navigation";

/**
 * Keycloak RP-initiated logout.
 *
 * 1. Reads the current session to extract the id_token.
 * 2. Clears the local Auth.js session (JWT cookie).
 * 3. Redirects to Keycloak's end_session_endpoint with id_token_hint
 *    so Keycloak also ends the user's SSO session.
 */
export async function GET() {
  const session = await auth();

  const idToken = session?.id_token;
  const issuer = process.env.AUTH_KEYCLOAK_ISSUER;
  const authUrl = process.env.AUTH_URL ?? "http://localhost:3000";

  // Clear the local Auth.js session first.
  // signOut with redirect:false clears the cookie without throwing a redirect.
  try {
    await signOut({ redirect: false });
  } catch {
    // signOut may still throw in some edge cases — proceed with Keycloak logout
  }

  // Build Keycloak logout URL
  if (issuer && idToken) {
    const logoutUrl = new URL(
      `${issuer}/protocol/openid-connect/logout`
    );
    logoutUrl.searchParams.set("id_token_hint", idToken);
    logoutUrl.searchParams.set(
      "post_logout_redirect_uri",
      `${authUrl}/login`
    );
    redirect(logoutUrl.toString());
  }

  // Fallback: no id_token or issuer — just redirect to login page
  redirect("/login");
}
