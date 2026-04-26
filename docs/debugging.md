# Debugging Guide

This guide helps you diagnose and fix common issues with the Todo Auth stack. Start with the Quick Health Check to identify which layer is failing, then jump to the relevant section.

For initial setup instructions, see [getting-started.md](getting-started.md). For background on how services connect, see [architecture.md](architecture.md).

---

## Quick Health Check

Run through each endpoint to identify which layer is failing:

```bash
# 1. Keycloak — OIDC discovery
curl -sf http://localhost:8080/realms/todo-app/.well-known/openid-configuration > /dev/null && echo "OK" || echo "FAIL"

# 2. Kong Admin API
curl -sf http://localhost:8001/status > /dev/null && echo "OK" || echo "FAIL"

# 3. Kong Proxy (unauthenticated — should return 401)
curl -sf -o /dev/null -w "%{http_code}" http://localhost:8000/todos

# 4. NestJS API (direct, bypasses Kong)
curl -sf http://localhost:3001/todos > /dev/null && echo "OK" || echo "FAIL"

# 5. Next.js auth endpoint
curl -sf http://localhost:3000/api/auth/csrf > /dev/null && echo "OK" || echo "FAIL"
```

```mermaid
flowchart TD
    START([Run health checks above]) --> KC{Keycloak :8080<br/>responding?}
    KC -- No --> KC_SEC[Go to:<br/>Keycloak Won't Start]
    KC -- Yes --> KADMIN{Kong Admin :8001<br/>responding?}
    KADMIN -- No --> KONG_SEC[Go to:<br/>Container Issues]
    KADMIN -- Yes --> KPROXY{Kong Proxy :8000<br/>returns 401?}
    KPROXY -- No --> KPROXY_SEC[Go to:<br/>Kong JWT Init Failures]
    KPROXY -- Yes --> NEST{NestJS :3001<br/>responding?}
    NEST -- No --> DB_SEC[Go to:<br/>Database Issues]
    NEST -- Yes --> NEXT{Next.js :3000<br/>responding?}
    NEXT -- No --> ENV_SEC[Go to:<br/>Environment Variable Problems]
    NEXT -- Yes --> LOGIN{Can you<br/>log in?}
    LOGIN -- No --> AUTH_SEC[Go to:<br/>Authentication Issues]
    LOGIN -- Yes --> API{API requests<br/>work?}
    API -- No --> API_SEC[Go to:<br/>API Request Failures]
    API -- Yes --> ALL_OK([All healthy!])

    style ALL_OK fill:#4CAF50,color:#fff
    style KC_SEC fill:#FF9800,color:#fff
    style KONG_SEC fill:#FF9800,color:#fff
    style KPROXY_SEC fill:#FF9800,color:#fff
    style DB_SEC fill:#FF9800,color:#fff
    style ENV_SEC fill:#FF9800,color:#fff
    style AUTH_SEC fill:#FF9800,color:#fff
    style API_SEC fill:#FF9800,color:#fff
```

---

## Container Issues

### Check Container Status

```bash
docker compose ps -a
```

Every container should be either **healthy** (running services) or **exited (0)** (init containers):

| Container | Expected State | What to check if unhealthy |
|-----------|---------------|---------------------------|
| `app-db` | healthy | Database connectivity |
| `keycloak-db` | healthy | Database connectivity |
| `kong-db` | healthy | Database connectivity |
| `keycloak` | healthy | Keycloak startup (60s `start_period`) |
| `kong` | healthy | Kong migration must succeed first |
| `nest-api` | healthy | `app-db` must be healthy, Prisma migrations |
| `next-app` | healthy | `AUTH_KEYCLOAK_SECRET` and `AUTH_SECRET` must be set |
| `kong-migration` | exited (0) | Check `kong-db` is healthy |
| `deck-init` | exited (0) | Check `kong` is healthy |
| `kong-jwt-init` | exited (0) | Check both `keycloak` and `kong` are healthy |

### Common Container States

| State | Meaning | Action |
|-------|---------|--------|
| `restarting` | Container crashes on startup, Docker restarts it | `docker compose logs <service> --tail 50` |
| `unhealthy` | Health check failing after `start_period` | Check the specific health check command in `docker-compose.yml` |
| `exited (1)` | Container exited with an error | `docker compose logs <service> --tail 100` |
| `exited (0)` for init containers | Normal — init containers run once and exit | No action needed |
| `waiting` | Dependencies not met yet | Wait, or check if dependency services are healthy |

### View Logs

```bash
# All services
docker compose logs --tail 50

# Specific service
docker compose logs keycloak --tail 100
docker compose logs kong-jwt-init --tail 50

# Follow logs in real-time
docker compose logs next-app --follow
```

### What Each Service Should Log

| Service | Normal log output |
|---------|-------------------|
| `keycloak` | `Keycloak ... started in X seconds` — the startup banner appears after the 60s initialization |
| `kong` | `kong health` succeeds; access logs appear on requests |
| `nest-api` | `Nest application successfully started` followed by `Listening on http://[::]:3000` |
| `next-app` | `Ready in X seconds` or `✓ Ready on http://localhost:3000` |
| `kong-jwt-init` | `✅ JWT validation setup complete` — all 7 steps completed |
| `kong-migration` | `Database is up-to-date` or migration application messages |
| `deck-init` | `Summary: Created X, Updated X, Deleted X` |

---

## Environment Variable Problems

The stack requires two environment variables with **no defaults**. If either is missing, services will fail.

### Required Variables

| Variable | Used By | Failure Mode |
|----------|---------|-------------|
| `AUTH_KEYCLOAK_SECRET` | `next-app` | Next.js won't start — Auth.js cannot initialize the Keycloak provider without the client secret |
| `AUTH_SECRET` | `next-app` | Sessions fail — Auth.js cannot encrypt/decrypt the session cookie, causing login to fail silently |

### Verify Variables Are Set

```bash
# Check if .env file exists and has both required variables
grep -E '^AUTH_KEYCLOAK_SECRET=' .env
grep -E '^AUTH_SECRET=' .env
```

### Common AUTH_KEYCLOAK_ISSUER Confusion

`AUTH_KEYCLOAK_ISSUER` has different values depending on context:

| Context | Value | Why |
|---------|-------|-----|
| `next-app` container (default) | `http://keycloak:8080/realms/todo-app` | Docker internal DNS — container-to-container communication |
| `next-app` running on host | `http://localhost:8080/realms/todo-app` | Host-to-Docker port mapping |
| JWT `iss` claim (always) | `http://localhost:8080/realms/todo-app` | Keycloak sets this based on its hostname config |

The default in `docker-compose.yml` (`http://keycloak:8080/realms/todo-app`) is correct for Docker Compose. The `kong-jwt-setup.sh` script uses `http://localhost:8080/realms/todo-app` for the JWT credential key because that matches the `iss` claim in tokens that Keycloak issues.

### Common AUTH_URL Confusion

| Context | Value | Why |
|---------|-------|-----|
| Docker Compose (default) | `http://localhost:3000` | Browser redirects go to the host-mapped port |
| Behind a reverse proxy | Your public URL (e.g., `https://todo.example.com`) | Auth.js needs the externally-visible URL for callback generation |

A wrong `AUTH_URL` causes login redirect loops — after authentication, Keycloak redirects back to the wrong URL and the session cookie is never set.

### Missing .env File

If you see `next-app` restarting with Auth.js errors:

```bash
# Create the .env file
cp .env.example .env 2>/dev/null || cat > .env << 'EOF'
AUTH_KEYCLOAK_SECRET=todo-app-client-secret-2026
AUTH_SECRET=$(openssl rand -base64 32)
EOF

# Restart next-app
docker compose up -d next-app
```

---

## Keycloak Won't Start

Keycloak 26 has specific startup behavior that differs from typical Docker services.

### 60-Second start_period

The Keycloak health check in `docker-compose.yml` uses a **60-second `start_period`** with a TCP check:

```yaml
healthcheck:
  test: ["CMD-SHELL", "echo > /dev/tcp/localhost/8080"]
  interval: 10s
  timeout: 5s
  retries: 15
  start_period: 60s
```

- **During the first 60 seconds**, health check failures are ignored — Keycloak is still initializing.
- **After 60 seconds**, 15 consecutive failures (at 10s intervals = 150s) will mark the container unhealthy.
- The TCP check (`echo > /dev/tcp/localhost/8080`) is used because **Keycloak 26 does not include `curl` or `wget`**.

If Keycloak shows `starting` after 3+ minutes:

```bash
# Check Keycloak logs for errors
docker compose logs keycloak --tail 100

# Common issues:
# - "Connection refused" → keycloak-db not ready
# - "Realm import failed" → check realm-export.json mounts correctly
# - Out of memory → increase Docker memory to 4 GB+
```

### Realm Import Behavior

Keycloak imports the realm from `keycloak/realm-export.json` on **first start only**. If the database volume (`keycloak-db-data`) already exists from a previous run, the import is **skipped**. This means:

- **Realm changes** in `realm-export.json` won't apply until you run `docker compose down -v` (removes volumes) and restart.
- If you modified the realm file but changes aren't reflected, reset the Keycloak database:

```bash
docker compose down -v keycloak-db-data
docker compose up -d keycloak
```

### sslRequired=none

The realm is configured with `sslRequired=none` for local development. If you see SSL-related errors, verify the realm import was applied correctly by checking the Keycloak Admin Console at `http://localhost:8080` (login: `admin` / `admin`):

1. Go to **Realm Settings** → **Security Defenses** (or **Keys** in older versions).
2. Confirm **Require SSL** is set to **none**.

---

## Kong JWT Init Failures

The `kong-jwt-init` init container runs `scripts/kong-jwt-setup.sh` which configures JWT validation. If it exits with a non-zero code, the Kong JWT plugin won't be configured and all authenticated API requests will fail.

```mermaid
flowchart TD
    START([kong-jwt-init exited with error]) --> LOGS[Check logs:<br/>docker compose logs kong-jwt-init]
    LOGS --> ERR1{"Error says<br/>'OIDC discovery<br/>not ready'?"}
    ERR1 -- Yes --> FIX1[Keycloak not healthy yet.<br/>Verify Keycloak:<br/>curl -sf http://localhost:8080/realms/todo-app/.well-known/openid-configuration<br/>Then re-run init:<br/>docker compose up kong-jwt-init --force-recreate]
    ERR1 -- No --> ERR2{"Error says<br/>'Could not extract<br/>public_key'?'}
    ERR2 -- Yes --> FIX2[Keycloak realm not configured.<br/>Check realm-export.json mount:<br/>docker compose exec keycloak ls /opt/keycloak/data/import/<br/>Then restart Keycloak]
    ERR2 -- No --> ERR3{"Error says<br/>'Kong Admin API<br/>not ready'?}
    ERR3 -- Yes --> FIX3[Kong not healthy.<br/>Verify Kong Admin:<br/>curl -sf http://localhost:8001/status<br/>Check Kong logs:<br/>docker compose logs kong]
    ERR3 -- No --> ERR4{"Error says<br/>'Failed to create<br/>Kong consumer/plugin'?}
    ERR4 -- Yes --> FIX4[Kong DB issue.<br/>Reset Kong database:<br/>docker compose down -v kong-db-data<br/>docker compose up -d]
    ERR4 -- No --> UNKNOWN[Check full logs for details:<br/>docker compose logs kong-jwt-init<br/>Re-run init:<br/>docker compose up kong-jwt-init --force-recreate]

    style FIX1 fill:#C8E6C9,stroke:#2E7D32
    style FIX2 fill:#C8E6C9,stroke:#2E7D32
    style FIX3 fill:#C8E6C9,stroke:#2E7D32
    style FIX4 fill:#C8E6C9,stroke:#2E7D32
    style UNKNOWN fill:#FFF9C4,stroke:#F57F17
```

### Re-run JWT Init Manually

The init script is idempotent — it deletes existing configuration before creating new entries. You can safely re-run it:

```bash
docker compose up kong-jwt-init --force-recreate
```

Expected output should end with:
```
kong-jwt-init  | [kong-jwt-init] ✅ JWT validation setup complete.
kong-jwt-init  | [kong-jwt-init] Consumer: keycloak-issuer
kong-jwt-init  | [kong-jwt-init] JWT issuer key: http://localhost:8080/realms/todo-app
kong-jwt-init  | [kong-jwt-init] Plugins: jwt (verify exp + iss), post-function (inject X-Authenticated-User)
```

### Init Script Retry Behavior

The `kong-jwt-setup.sh` script has built-in retry loops:

| Step | What | Max Retries | Interval | Total Wait |
|------|------|-------------|----------|------------|
| Step 1 | Keycloak OIDC discovery | 60 | 2s | 120s |
| Step 2 | Fetch realm public key | — | — | Immediate |
| Step 3 | Kong Admin API | 30 | 2s | 60s |
| Steps 4–7 | Kong configuration | — | — | Immediate |

If both Keycloak and Kong are healthy but the init still fails, the issue is likely in the Kong Admin API configuration (e.g., `todo-api` service not found — check that `deck-init` ran successfully).

### Keycloak Realm Key Rotation

The JWT plugin stores Keycloak's RSA public key at init time. If the Keycloak realm signing key is rotated (rare in dev), the stored key becomes stale and all authenticated requests get `401 Unauthorized`. Fix by re-running the init:

```bash
docker compose up kong-jwt-init --force-recreate
```

---

## Authentication Issues

### Login Redirect Loops

If clicking "Sign in with Keycloak" redirects back to the login page endlessly:

1. **Check `AUTH_URL`** — must be `http://localhost:3000` (default). If it points to a wrong URL, the OIDC callback fails and the session cookie is never set.

2. **Check `AUTH_KEYCLOAK_SECRET`** — must match the client secret in the Keycloak realm (`todo-app-client-secret-2026` by default). A mismatch causes the token exchange to fail silently.

3. **Check `AUTH_SECRET`** — if this is missing or changed after login, existing sessions can't be decrypted. Generate a new one and clear cookies.

4. **Check cookies** — open browser DevTools → Application → Cookies. Look for the `session-token` (or `__Secure-next-auth.session-token`) cookie on `localhost:3000`.

### Token Refresh Failures

When the access token expires, Auth.js attempts to refresh it via Keycloak. If refresh fails, you'll see `RefreshTokenError` in the session.

**Symptoms:**

- Users are unexpectedly logged out after the access token expires (default 5 minutes in Keycloak).
- Server actions return authentication errors.
- Browser console shows `SessionExpired` or similar.

**Causes and fixes:**

| Cause | Fix |
|-------|-----|
| `AUTH_KEYCLOAK_ISSUER` wrong | Must be `http://keycloak:8080/realms/todo-app` inside Docker (default). The refresh call is made server-side from the `next-app` container. |
| Keycloak not reachable | `next-app` depends on `keycloak` being healthy, but network issues can occur. Check: `docker compose exec next-app wget -qO- http://keycloak:8080/realms/todo-app` |
| Refresh token expired in Keycloak | Keycloak has SSO session max and idle timeouts. If the user is inactive too long, the refresh token expires and re-login is required. This is expected behavior. |

### Session Cookie Problems

Auth.js v5 uses the **JWT strategy** with encrypted HTTP-only cookies. Issues:

| Symptom | Cause | Fix |
|---------|-------|-----|
| Cookie not set after login | `AUTH_SECRET` missing or wrong | Set `AUTH_SECRET` in `.env` and restart `next-app` |
| Cookie too large (4KB limit) | Session contains too much data | Check JWT callback — only `access_token`, `expires_at`, `refresh_token`, and `id_token` should be stored |
| Cookie set but session is null | `AUTH_SECRET` changed after cookie was created | Clear browser cookies and re-login |

For the full authentication flow details, see [auth-flow.md](auth-flow.md).

---

## API Request Failures

When API requests to `/todos` fail, the issue can be at any layer: Kong (JWT validation), NestJS (application logic), or CORS.

```mermaid
flowchart TD
    START([API request to<br/>/todos fails]) --> CODE{What HTTP<br/>status code?}
    CODE -- "401 from Kong" --> AUTH401[Missing or invalid JWT]
    AUTH401 --> MISSING{Authorization<br/>header present?}
    MISSING -- No --> FIX_MISSING[Client must send:<br/>Authorization: Bearer &lt;JWT&gt;<br/>Check next-app server actions]
    MISSING -- Yes --> ISSUER{JWT iss claim matches<br/>http://localhost:8080/realms/todo-app?}
    ISSUER -- No --> FIX_ISSUER[Token from wrong issuer.<br/>Check AUTH_KEYCLOAK_ISSUER]
    ISSUER -- Yes --> SIG{Token expired?}
    SIG -- Yes --> FIX_EXPIRED[Token expired — check:<br/>1. kong-jwt-init ran successfully<br/>2. Token is not older than Keycloak SSO timeout]
    SIG -- No --> FIX_SIG[Signature invalid —<br/>realm key may have rotated.<br/>Re-run: docker compose up kong-jwt-init --force-recreate]

    CODE -- "401 from NestJS" --> NEST401[NestJS returns 401]
    NEST401 --> FIX_NEST[NestJS does not enforce auth itself.<br/>If Kong is bypassed, requests reach NestJS without auth.<br/>Always route through Kong :8000, not NestJS :3001 directly]

    CODE -- "CORS error" --> CORS[CORS headers missing or wrong]
    CORS --> FIX_CORS[Kong handles CORS.<br/>If calling from a browser, use Kong proxy :8000.<br/>Check kong/kong.yaml route configuration]

    CODE -- "Network timeout" --> TIMEOUT[Connection refused or timeout]
    TIMEOUT --> SVC_DOWN{Is the target<br/>container running?}
    SVC_DOWN -- No --> FIX_DOWN[Start the service:<br/>docker compose up -d &lt;service&gt;]
    SVC_DOWN -- Yes --> FIX_NETWORK[Check Docker network:<br/>docker network ls<br/>docker compose ps — all on app-network?]

    CODE -- "Other" --> UNKNOWN[Check logs:<br/>docker compose logs kong --tail 50<br/>docker compose logs nest-api --tail 50]

    style FIX_MISSING fill:#C8E6C9,stroke:#2E7D32
    style FIX_ISSUER fill:#C8E6C9,stroke:#2E7D32
    style FIX_EXPIRED fill:#C8E6C9,stroke:#2E7D32
    style FIX_SIG fill:#C8E6C9,stroke:#2E7D32
    style FIX_NEST fill:#C8E6C9,stroke:#2E7D32
    style FIX_CORS fill:#C8E6C9,stroke:#2E7D32
    style FIX_DOWN fill:#C8E6C9,stroke:#2E7D32
    style FIX_NETWORK fill:#C8E6C9,stroke:#2E7D32
    style UNKNOWN fill:#FFF9C4,stroke:#F57F17
```

### Kong 401 Error Messages

Kong's `jwt` plugin returns specific error messages for different failure modes. See the error responses table in [kong-routing.md](kong-routing.md) for details:

| Error Message | Cause |
|--------------|-------|
| `No Authorization header found` | Request missing `Authorization: Bearer <token>` header |
| `No matching key found for issuer` | JWT `iss` claim doesn't match any consumer credential key |
| `Signature verification failed` | Token signed with a different key than the one stored in Kong |
| `Token is expired` | JWT `exp` claim is in the past — token needs refresh |

### Verify Kong JWT Configuration

```bash
# Check if JWT plugin exists on the todo-api service
curl -sf http://localhost:8001/services/todo-api/plugins | python3 -m json.tool

# Check if consumer exists
curl -sf http://localhost:8001/consumers/keycloak-issuer | python3 -m json.tool

# Check JWT credential
curl -sf http://localhost:8001/consumers/keycloak-issuer/jwt | python3 -m json.tool
```

If any of these return `404` or an empty `data` array, re-run the init: `docker compose up kong-jwt-init --force-recreate`.

---

## Database Issues

### Prisma Migration Failures

The NestJS API runs Prisma migrations automatically on startup. If migrations fail:

```bash
# Check NestJS logs for migration errors
docker compose logs nest-api --tail 100

# Common errors:
# - "P1001: Can't reach database server" → app-db not ready
# - "P3005: Database schema is not empty" → stale migration state in volume
```

### Connection Refused

If `nest-api` logs show database connection errors:

```bash
# 1. Is app-db running and healthy?
docker compose ps app-db

# 2. Can nest-api reach app-db? (internal Docker network)
docker compose exec nest-api wget -qO- http://app-db:5432 2>&1 || echo "Cannot reach app-db"

# 3. Check the DATABASE_URL matches docker-compose.yml
# Expected: postgresql://app_user:app_password@app-db:5432/todo_app
```

The `DATABASE_URL` in `docker-compose.yml` is hardcoded (not from env vars):

```
postgresql://app_user:app_password@app-db:5432/todo_app
```

### Stale Data in Volumes

If data seems corrupted or migrations are stuck:

```bash
# Remove only the app-db data volume
docker compose down
docker volume rm todo-auth_app-db-data 2>/dev/null || true
docker compose up -d

# Or reset ALL volumes (nuclear — see Nuclear Option below)
docker compose down -v
```

---

## Rebuild Required

Docker containers don't automatically pick up code changes. You must rebuild the image after modifying source code.

### NestJS (nest-api)

```bash
# After DTO changes, controller updates, or any nest-api source code changes
docker compose up -d --build nest-api
```

The `nest-api` Dockerfile compiles TypeScript at build time. Changes to `nest-api/src/` files require a rebuild.

### Next.js (next-app)

```bash
# After page components, auth config, or any next-app source code changes
docker compose up -d --build next-app
```

The `next-app` Dockerfile runs `next build` at build time. Changes to `next-app/` files require a rebuild.

### Keycloak Realm

```bash
# After modifying keycloak/realm-export.json
docker compose down -v keycloak-db-data
docker compose up -d
```

Keycloak only imports the realm on **first start** (when the database volume is empty). Changing `realm-export.json` requires removing the `keycloak-db-data` volume and recreating the Keycloak database.

### Kong Configuration

```bash
# After modifying kong/kong.yaml
docker compose up deck-init --force-recreate

# If JWT config also needs updating
docker compose up kong-jwt-init --force-recreate
```

### Full Rebuild

```bash
docker compose up -d --build
```

This rebuilds all custom images (`nest-api`, `next-app`) and restarts all services. Init containers (`kong-migration`, `deck-init`, `kong-jwt-init`) re-run automatically.

---

## Nuclear Option

If nothing else works, start completely fresh:

```bash
# 1. Stop everything and remove all volumes
docker compose down -v

# 2. Verify no containers remain
docker compose ps -a

# 3. Rebuild and start from scratch
docker compose up -d --build

# 4. Wait ~90 seconds, then verify
docker compose ps
```

`docker compose down -v` removes:
- All containers
- All networks
- **All named volumes** (`app-db-data`, `keycloak-db-data`, `kong-db-data`)
- All data in those volumes (todos, Keycloak users, Kong configuration)

After `down -v`, follow the steps in [getting-started.md](getting-started.md) to reconfigure and verify the stack.

### Partial Reset

If you want to reset just one layer:

```bash
# Reset only the app database (keeps Keycloak users and Kong config)
docker compose down
docker volume rm todo-auth_app-db-data
docker compose up -d

# Reset only Keycloak (keeps todos and Kong config)
docker compose down
docker volume rm todo-auth_keycloak-db-data
docker compose up -d

# Reset only Kong (keeps todos and Keycloak users)
docker compose down
docker volume rm todo-auth_kong-db-data
docker compose up -d
```

---

## Cross-Reference

| Topic | Document |
|-------|----------|
| Setup from scratch | [getting-started.md](getting-started.md) |
| System architecture and Docker topology | [architecture.md](architecture.md) |
| OIDC authentication flow and token management | [auth-flow.md](auth-flow.md) |
| End-to-end request path | [request-lifecycle.md](request-lifecycle.md) |
| Kong routing, JWT plugin, and error responses | [kong-routing.md](kong-routing.md) |
