# Authentication Flow

This document describes the complete authentication lifecycle for the todo-auth project — from OIDC login through Keycloak, to session management via Auth.js v5 JWT strategy, token refresh, and RP-initiated logout.

For the system-level service topology and startup order, see [architecture.md](./architecture.md). For how Kong validates JWTs after auth, see [kong-routing.md](./kong-routing.md).

---

## Overview

The todo-auth app uses **Auth.js v5** (formerly NextAuth.js) with a **Keycloak** OIDC provider. Sessions use the **JWT strategy** — encrypted HTTP-only cookies hold OIDC tokens, with no database sessions.

Key files:

| File | Role |
|---|---|
| `next-app/auth.ts` | Auth.js v5 config — Keycloak provider, JWT/session callbacks, `refreshAccessToken()` |
| `next-app/middleware.ts` | Route protection — runs `auth()` on every matched route |
| `next-app/app/api/auth/[...nextauth]/route.ts` | Auth.js route handler (GET + POST) |
| `next-app/app/api/auth/logout/route.ts` | Custom logout — RP-initiated logout via Keycloak |
| `next-app/app/login/page.tsx` | Client component — sign-in button calling `signIn("keycloak")` |

Session strategy details:

- **No database** — the JWT strategy stores OIDC tokens in an encrypted session cookie.
- **JWT callback** (`auth.ts`): on first login, persists `access_token`, `expires_at`, `refresh_token`, and `id_token` from the OIDC account. On subsequent calls, checks token expiry and calls `refreshAccessToken()` when needed.
- **Session callback** (`auth.ts`): injects `access_token` and `id_token` into the session object; surfaces `error` (e.g., `"RefreshTokenError"`) when token refresh fails.
- **Login page** (`app/login/page.tsx`): a client component that calls `signIn("keycloak", { callbackUrl: "/todos" })` from `next-auth/react`.

---

## OIDC Login Sequence

This diagram shows the full multi-party login dance from the browser's initial request to the final redirect to `/todos`.

```mermaid
sequenceDiagram
    participant B as Browser
    participant N as Next.js BFF<br/>(:3000)
    participant AJ as Auth.js<br/>/api/auth/*
    participant KC as Keycloak<br/>(:8080)

    B->>N: GET /todos (unauthenticated)
    N->>AJ: middleware → auth() → no session
    AJ-->>N: redirect to /login (pages.signIn)

    Note over B,N: Login page renders
    B->>N: GET /login
    N-->>B: Login page with "Sign in with Keycloak" button
    B->>AJ: click → signIn("keycloak", {callbackUrl: "/todos"})

    Note over AJ,KC: OIDC Authorization Code flow begins
    AJ->>KC: GET /realms/todo-app/protocol/openid-connect/auth<br/>?response_type=code&client_id=...&redirect_uri=...
    KC-->>B: 302 → Keycloak login form

    B->>KC: User submits credentials
    KC-->>B: 302 → /api/auth/callback/keycloak?code=<authz_code>

    B->>AJ: GET /api/auth/callback/keycloak?code=<authz_code>
    AJ->>KC: POST /realms/todo-app/protocol/openid-connect/token<br/>grant_type=authorization_code&code=<code>&redirect_uri=...
    KC-->>AJ: 200 OK — {access_token, id_token, refresh_token, expires_in}

    Note over AJ: JWT callback fires<br/>Persists: access_token, expires_at,<br/>refresh_token, id_token
    AJ-->>B: Set-Cookie: session token (encrypted, HTTP-only)<br/>302 → /todos (callbackUrl)

    B->>N: GET /todos (with session cookie)
    N->>AJ: middleware → auth() → session valid
    AJ-->>N: session with access_token
    N-->>B: 200 OK — Todos page
```

### Login Sequence Notes

1. **Middleware intercepts** every matched route (see [Middleware Protection](#middleware-protection)). Unauthenticated requests are redirected to `/login`.
2. **`signIn("keycloak")`** is called from the client component using `next-auth/react` (not the server-side import from `@/auth` — see the import convention below).
3. **Authorization Code flow**: Auth.js exchanges the authorization code for tokens at Keycloak's token endpoint. The client ID and secret come from `AUTH_KEYCLOAK_ID` and `AUTH_KEYCLOAK_SECRET` environment variables.
4. **JWT callback** fires with the `account` parameter populated on first login, which triggers the token persistence block.
5. **Session cookie**: Auth.js encrypts the JWT (containing OIDC tokens) and sets it as an HTTP-only cookie. The cookie is never sent to Kong — the BFF extracts the `access_token` server-side.

> **Import convention:** Client components import `signIn` from `next-auth/react`. Server components and server actions import `signIn` from `@/auth`. Using the wrong import causes runtime errors.

---

## Session Management

Auth.js v5 with the JWT strategy stores the entire session in an encrypted cookie. The `jwt` and `session` callbacks in `next-app/auth.ts` control what gets stored and what gets exposed.

### JWT Callback

The `jwt` callback runs every time a session is checked (e.g., `auth()`, `useSession()`). It has two code paths:

```mermaid
flowchart TD
    A["jwt() callback invoked"] --> B{"account parameter<br/>present?"}
    B -- Yes<br/>"first login" --> C["Persist OIDC tokens to JWT:<br/>access_token, expires_at,<br/>refresh_token, id_token"]
    C --> D["Return enriched JWT"]
    B -- No<br/>"subsequent call" --> E{"Date.now() < token.expires_at × 1000?"}
    E -- "Token still valid" --> F["Return token unchanged"]
    E -- "Token expired" --> G["refreshAccessToken(token)"]
    G --> H{"Refresh succeeded?"}
    H -- Yes --> I["Return JWT with new tokens:<br/>access_token, expires_at<br/>(refresh_token if rotated)"]
    H -- No --> J["Return JWT with<br/>error = RefreshTokenError"]

    style C fill:#C8E6C9,stroke:#2E7D32
    style I fill:#C8E6C9,stroke:#2E7D32
    style J fill:#FFCDD2,stroke:#C62828
```

### Session Callback

The `session` callback runs after the `jwt` callback and shapes what the application sees when calling `auth()` or `useSession()`:

| JWT token field | Session field | Purpose |
|---|---|---|
| `access_token` | `session.access_token` | Used by server actions to call Kong (see [kong-routing.md](./kong-routing.md)) |
| `id_token` | `session.id_token` | Used by the logout route for RP-initiated logout |
| `error` | `session.error` | Surfaces `"RefreshTokenError"` to the UI for graceful handling |

> **Security:** The session cookie is encrypted. The raw OIDC tokens are only available server-side through the `jwt` and `session` callbacks. Client-side `useSession()` sees whatever the `session` callback returns.

---

## Token Refresh

When the access token expires (checked via `Date.now() < token.expires_at * 1000`), the `jwt` callback triggers `refreshAccessToken()` to obtain new tokens from Keycloak without user interaction.

```mermaid
sequenceDiagram
    participant B as Browser
    participant N as Next.js BFF
    participant AJ as Auth.js<br/>jwt callback
    participant KC as Keycloak<br/>(:8080)

    B->>N: Request (e.g., GET /todos)
    N->>AJ: auth() → jwt() callback

    Note over AJ: Date.now() >= token.expires_at × 1000<br/>Token is expired

    AJ->>AJ: refreshAccessToken(token)

    alt issuer or refresh_token missing
        AJ-->>AJ: Return {error: "RefreshTokenError"}
    else tokens available
        AJ->>KC: POST /realms/todo-app/protocol/openid-connect/token<br/>grant_type=refresh_token<br/>&client_id=...&client_secret=...<br/>&refresh_token=<token>
        alt refresh successful (200 OK)
            KC-->>AJ: {access_token, expires_in, refresh_token?, id_token?}
            Note over AJ: Update JWT:<br/>access_token, expires_at = now + expires_in<br/>refresh_token (if rotated), id_token (if returned)<br/>Clear error
        else refresh failed (4xx/5xx)
            KC-->>AJ: Error response
            Note over AJ: Return {error: "RefreshTokenError"}
        end
    end

    AJ-->>N: Session (with new tokens or error)
    N-->>B: Response
```

### Refresh Behavior Details

| Aspect | Behavior |
|---|---|
| **Trigger** | `jwt` callback detects `Date.now() >= token.expires_at * 1000` |
| **Endpoint** | `${AUTH_KEYCLOAK_ISSUER}/protocol/openid-connect/token` |
| **Grant type** | `refresh_token` |
| **Auth** | `client_id` + `client_secret` in the POST body |
| **Token rotation** | Keycloak may return a new `refresh_token` (rotation). The code falls back to the old one: `refreshedTokens.refresh_token ?? token.refresh_token` |
| **Error handling** | On any failure (network error, non-2xx response, missing issuer), sets `error: "RefreshTokenError"` and returns the original JWT. The session callback surfaces this error to the application. |
| **Logging** | Errors are logged with `[auth]` prefix for grep-ability |
| **Graceful degradation** | The JWT still contains the old (expired) `access_token`. Server actions can detect `RefreshTokenError` and prompt re-authentication. |

### Error Propagation

When `refreshAccessToken()` fails:

1. The JWT gets `error: "RefreshTokenError"` (the old tokens are preserved).
2. The `session` callback copies this into `session.error`.
3. Server actions check for this error via `getAccessToken()` and return a structured error to the client.
4. The UI can redirect to `/login` for re-authentication.

> **Environment variable note:** `AUTH_KEYCLOAK_ISSUER` must use the Docker internal hostname (`http://keycloak:8080/realms/todo-app`) when running in Docker Compose, but `localhost:8080` when running Next.js on the host. This is because the refresh call is made server-side from the Next.js container.

---

## Logout Flow

The application implements **RP-initiated logout** — both the local Auth.js session and the Keycloak SSO session are terminated. This ensures the user is fully logged out from Keycloak, not just from the Next.js cookie.

```mermaid
sequenceDiagram
    participant B as Browser
    participant N as Next.js BFF<br/>/api/auth/logout
    participant AJ as Auth.js
    participant KC as Keycloak<br/>(:8080)

    B->>N: GET /api/auth/logout
    N->>AJ: auth() → read session
    AJ-->>N: session with id_token

    Note over N: Extract id_token from session
    N->>AJ: signOut({redirect: false})
    Note over AJ: Clear encrypted session cookie
    AJ-->>N: Cookie cleared

    alt id_token and issuer available
        N->>N: Build Keycloak logout URL:<br/>${issuer}/protocol/openid-connect/logout<br/>?id_token_hint=${id_token}<br/>&post_logout_redirect_uri=${AUTH_URL}/login
        N-->>B: 302 → Keycloak logout URL
        B->>KC: GET /protocol/openid-connect/logout?id_token_hint=...
        KC->>KC: Terminate SSO session
        KC-->>B: 302 → ${AUTH_URL}/login (post_logout_redirect_uri)
        B->>N: GET /login
        N-->>B: Login page
    else no id_token or issuer
        N-->>B: 302 → /login (fallback)
        Note over B,N: Local session cleared,<br/>but Keycloak SSO may persist
    end
```

### Logout Route Implementation

The custom logout route (`next-app/app/api/auth/logout/route.ts`) handles the full flow:

1. **Read session** — calls `auth()` to get the current session and extract `id_token`.
2. **Clear local session** — calls `signOut({ redirect: false })` to delete the encrypted JWT cookie. The `redirect: false` option prevents Auth.js from throwing a NEXT_REDIRECT error.
3. **Build Keycloak logout URL** — constructs the end-session endpoint with:
   - `id_token_hint` — tells Keycloak which session to terminate.
   - `post_logout_redirect_uri` — where Keycloak sends the browser after logout (`${AUTH_URL}/login`).
4. **Redirect** — uses Next.js `redirect()` to send the browser to Keycloak's logout endpoint.
5. **Fallback** — if `id_token` or `issuer` is unavailable, redirects directly to `/login` (local session is still cleared, but Keycloak SSO may persist).

> **Why custom logout?** Auth.js's built-in `signOut()` only clears the local session cookie. Without the Keycloak logout redirect, the user's SSO session at Keycloak remains active — visiting a protected route would auto-login without credentials.

---

## Middleware Protection

The Next.js middleware (`next-app/middleware.ts`) enforces authentication on every route that matches its pattern. Unauthenticated requests are redirected to `/login`.

```mermaid
flowchart TD
    A["Incoming request"] --> B{"Route matches<br/>middleware pattern?"}
    B -- No --> C["Pass through<br/>(no auth check)"]
    B -- Yes --> D["Run auth()"]
    D --> E{"Session exists?"}
    E -- Yes --> F["Continue to route handler<br/>(authenticated)"]
    E -- No --> G["Redirect to /login<br/>(pages.signIn)"]

    style C fill:#E3F2FD,stroke:#1565C0
    style F fill:#C8E6C9,stroke:#2E7D32
    style G fill:#FFCDD2,stroke:#C62828
```

### Matcher Pattern

```typescript
// next-app/middleware.ts
export const config = {
  matcher: [
    "/((?!api/auth|login|_next/static|_next/image|favicon.ico).*)",
  ],
};
```

This regex-based matcher excludes the following paths from authentication:

| Excluded path | Why |
|---|---|
| `/api/auth/*` | Auth.js callback and sign-in endpoints must work without a session |
| `/login` | The login page itself must render for unauthenticated users |
| `/_next/static/*` | Static assets (JS, CSS) must load on the login page |
| `/_next/image` | Next.js image optimization endpoint |
| `/favicon.ico` | Browser favicon request |

All other routes — including `/todos`, `/api/auth/logout`, and any future pages — go through the `auth()` check.

### Middleware Behavior

- **Auth check**: The middleware re-exports `auth` from `@/auth` as its default export. This means every matching request runs the full Auth.js session validation, including the `jwt` callback (which may trigger token refresh).
- **Redirect**: When no session exists, Auth.js redirects to `/login` (configured via `pages.signIn` in `auth.ts`).
- **No custom logic**: The middleware has no additional code beyond `export { auth as default }`. All auth behavior comes from the Auth.js configuration.

---

## Cross-Reference

| Topic | Document |
|---|---|
| Kong JWT validation and request pipeline | [kong-routing.md](./kong-routing.md) |
| System architecture and Docker topology | [architecture.md](./architecture.md) |
| Server action BFF pattern (token usage) | [kong-routing.md](./kong-routing.md) — Request Pipeline section |
