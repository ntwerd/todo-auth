# Getting Started

This guide walks you through setting up the Todo Auth application from scratch — from cloning the repository to creating your first todo. By the end, you'll have the full stack running locally with Keycloak authentication, Kong API Gateway, and a working todo app.

## Prerequisites

| Requirement | Minimum Version | Check Command |
|-------------|----------------|---------------|
| Docker      | 24.x+          | `docker --version` |
| Docker Compose | 2.20+       | `docker compose version` |
| Git         | 2.x+           | `git --version` |
| curl        | Any            | `curl --version` |
| RAM         | 4 GB free      | — |
| Disk        | 2 GB free      | — |

> **Note:** Docker Desktop (macOS/Windows) includes Docker Compose. On Linux, install the `docker-compose-plugin` package.

## Clone and Configure

```bash
git clone <repository-url> todo-auth
cd todo-auth
```

### Environment Variables

The stack requires two environment variables that have **no defaults**. Create a `.env` file in the project root:

```bash
# Required: Keycloak OIDC client secret (matches realm-export.json)
AUTH_KEYCLOAK_SECRET=todo-app-client-secret-2026

# Required: Auth.js session secret — generate a new one:
AUTH_SECRET=$(openssl rand -base64 32)
```

**Full `.env` example:**

```bash
# ── Required (no defaults) ──────────────────────────────
AUTH_KEYCLOAK_SECRET=todo-app-client-secret-2026
AUTH_SECRET=<output of: openssl rand -base64 32>

# ── Optional (defaults from docker-compose.yml) ─────────
# AUTH_KEYCLOAK_ID=todo-app
# AUTH_KEYCLOAK_ISSUER=http://keycloak:8080/realms/todo-app
# AUTH_URL=http://localhost:3000
# KONG_URL=http://kong:8000
# APP_DB_NAME=todo_app
# APP_DB_USER=app_user
# APP_DB_PASSWORD=app_password
# KEYCLOAK_DB_NAME=keycloak
# KEYCLOAK_DB_USER=keycloak
# KEYCLOAK_DB_PASSWORD=keycloak
# KEYCLOAK_ADMIN=admin
# KEYCLOAK_ADMIN_PASSWORD=admin
# KONG_DB_NAME=kong
# KONG_DB_USER=kong
# KONG_DB_PASSWORD=kong
```

All optional variables have sensible defaults in `docker-compose.yml`. You only need to set the two required secrets.

## Start the Stack

```bash
docker compose up -d
```

### Startup Order

Docker Compose handles dependency ordering automatically. Here's what happens behind the scenes:

1. **Databases start** — `app-db`, `keycloak-db`, and `kong-db` (PostgreSQL 16 Alpine) start and pass health checks (~10s).
2. **Kong migration** — `kong-migration` runs `kong migrations bootstrap` against `kong-db`, then exits.
3. **Keycloak starts** — `keycloak` boots in `start-dev` mode with the pre-configured realm import (~60s).
4. **Kong starts** — `kong` starts after migration completes successfully.
5. **decK sync** — `deck-init` syncs declarative routes from `kong/kong.yaml` to Kong.
6. **JWT setup** — `kong-jwt-init` fetches Keycloak's public key and configures Kong's JWT plugin.
7. **App services** — `next-app` starts after Keycloak is healthy; `nest-api` starts after `app-db` is healthy.

> **⏳ First start takes ~90 seconds** — Keycloak has a 60-second `start_period` in its health check. Subsequent starts are faster because named volumes persist database data.

### Check Container Status

```bash
docker compose ps
```

All running services should show `(healthy)` and init containers (`kong-migration`, `deck-init`, `kong-jwt-init`) should show `Exited (0)`:

| Container | Expected Status | Port |
|-----------|----------------|------|
| app-db | healthy | — (internal only) |
| keycloak-db | healthy | :5433 |
| kong-db | healthy | :5434 |
| keycloak | healthy | :8080 |
| kong | healthy | :8000, :8001 |
| nest-api | healthy | :3001 |
| next-app | healthy | :3000 |
| kong-migration | exited (0) | — |
| deck-init | exited (0) | — |
| kong-jwt-init | exited (0) | — |

If any container isn't healthy after 2 minutes, see the [Debugging Guide](debugging.md).

## Verify It Works

### Automated Health Checks

Run these commands to confirm each layer is responding:

```bash
# Keycloak OIDC discovery
curl -sf http://localhost:8080/realms/todo-app/.well-known/openid-configuration | jq .token_endpoint

# Kong Admin API
curl -sf http://localhost:8001/status | jq .server.connections_handled

# NestJS API (direct, bypasses Kong)
curl -sf http://localhost:3001/todos

# Next.js auth endpoint
curl -sf http://localhost:3000/api/auth/csrf | jq .csrfToken
```

All four should return valid JSON responses.

### Verification Flowchart

The following decision tree walks through the full stack verification:

```mermaid
flowchart TD
    START([Run docker compose ps]) --> KC{Keycloak<br/>healthy?}
    KC -->|No| KC_FIX[Check logs:<br/>docker compose logs keycloak]
    KC -->|Yes| KONG{Kong<br/>healthy?}
    KONG -->|No| KONG_FIX[Check migration:<br/>docker compose logs kong-migration]
    KONG -->|Yes| NEXT{Next.js<br/>healthy?}
    NEXT -->|No| NEXT_FIX[Check env vars:<br/>AUTH_KEYCLOAK_SECRET set?]
    NEXT -->|Yes| NEST{NestJS<br/>healthy?}
    NEST -->|No| NEST_FIX[Check DB:<br/>docker compose logs app-db]
    NEST -->|Yes| LOGIN{Can you<br/>login?}
    LOGIN -->|No| LOGIN_FIX[Check client secret:<br/>AUTH_KEYCLOAK_SECRET matches realm]
    LOGIN -->|Yes| DONE([Stack is ready! 🎉])

    style DONE fill:#4CAF50,color:#fff
    style KC_FIX fill:#FF9800,color:#fff
    style KONG_FIX fill:#FF9800,color:#fff
    style NEXT_FIX fill:#FF9800,color:#fff
    style NEST_FIX fill:#FF9800,color:#fff
    style LOGIN_FIX fill:#FF9800,color:#fff
```

### Browser Verification

1. Open [http://localhost:3000](http://localhost:3000) — you should be redirected to the login page.
2. Click **"Sign in with Keycloak"**.
3. Enter the test user credentials (see [Test User](#test-user) below).
4. After login, you should see the `/todos` page with an empty todo list.

### API Verification

```bash
# Unauthenticated request through Kong → should return 401
curl -s -o /dev/null -w "%{http_code}" http://localhost:8000/todos
# Expected: 401

# Get a JWT token using the test user
TOKEN=$(curl -s -X POST http://localhost:8080/realms/todo-app/protocol/openid-connect/token \
  -d "client_id=todo-app" \
  -d "client_secret=todo-app-client-secret-2026" \
  -d "username=testuser" \
  -d "password=testpassword" \
  -d "grant_type=password" | jq -r .access_token)

# Authenticated request through Kong → should return 200
curl -s -H "Authorization: Bearer $TOKEN" http://localhost:8000/todos | jq .
# Expected: [] (empty array)
```

## Create Your First Todo

### Via Browser

1. Log in at [http://localhost:3000](http://localhost:3000) with the test credentials.
2. On the `/todos` page, type a task in the input field (e.g., "Buy groceries").
3. Press **Enter** or click the **Add** button.
4. The new todo appears in the list with a checkbox.
5. Click the checkbox to toggle completion.
6. Click the **Delete** button to remove it.

### Via API

```bash
# Get a fresh token
TOKEN=$(curl -s -X POST http://localhost:8080/realms/todo-app/protocol/openid-connect/token \
  -d "client_id=todo-app" \
  -d "client_secret=todo-app-client-secret-2026" \
  -d "username=testuser" \
  -d "password=testpassword" \
  -d "grant_type=password" | jq -r .access_token)

# Create a todo
curl -s -X POST http://localhost:8000/todos \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"title":"My first todo"}' | jq .
# Expected: { "id": "...", "title": "My first todo", "completed": false, "userId": "testuser", ... }

# List all todos
curl -s -H "Authorization: Bearer $TOKEN" http://localhost:8000/todos | jq .

# Update a todo
curl -s -X PUT http://localhost:8000/todos/<TODO_ID> \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"title":"Updated title","completed":true}' | jq .

# Delete a todo
curl -s -o /dev/null -w "%{http_code}" -X DELETE http://localhost:8000/todos/<TODO_ID> \
  -H "Authorization: Bearer $TOKEN"
# Expected: 204
```

## Test User

The Keycloak realm is pre-configured with a test user imported from `keycloak/realm-export.json`:

| Field | Value |
|-------|-------|
| Username | `testuser` |
| Password | `testpassword` |
| Email | `testuser@example.com` |
| Role | `user` |
| Account Type | Permanent (not temporary) |

The OIDC client used by Next.js:

| Field | Value |
|-------|-------|
| Client ID | `todo-app` |
| Client Secret | `todo-app-client-secret-2026` |
| Realm | `todo-app` |
| Registration | Enabled |

> **⚠️ Local development only.** These credentials are for the dev-mode Keycloak instance. Never use them in production.

**Keycloak Admin Console** is available at [http://localhost:8080](http://localhost:8080) with `admin` / `admin`.

## Tear Down

```bash
# Stop all containers (preserves data volumes)
docker compose down

# Stop and remove all data volumes (clean slate)
docker compose down -v
```

| Command | Containers | Networks | Named Volumes | Images |
|---------|-----------|----------|---------------|--------|
| `docker compose down` | ✓ stopped | ✓ removed | ✗ preserved | ✗ removed |
| `docker compose down -v` | ✓ stopped | ✓ removed | ✓ removed | ✗ removed |

Named volumes (`app-db-data`, `keycloak-db-data`, `kong-db-data`) persist your data across `docker compose down`. Use `down -v` only when you want a completely fresh start.

## Next Steps

| Document | Description |
|----------|-------------|
| [Architecture](architecture.md) | System context, Docker topology, data model, and service dependency diagrams |
| [Auth Flow](auth-flow.md) | OIDC authentication and JWT validation flow diagrams |
| [Request Lifecycle](request-lifecycle.md) | End-to-end request path from browser to database |
| [Kong Routing](kong-routing.md) | API gateway configuration, route rules, and JWT enforcement |
| [Debugging](debugging.md) | Troubleshooting common issues with debugging flowcharts |
