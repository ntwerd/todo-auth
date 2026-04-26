# Architecture Overview

This document describes the system architecture of the **Todo Auth** application — a full-stack todo list secured with Keycloak OIDC, fronted by Kong API Gateway, and built with Next.js (BFF) and NestJS (API).

## System Context (C4 Level 1)

The system has one external actor — the **User** — who interacts through a browser. All authentication is handled by Keycloak via OIDC; all API traffic is routed through Kong.

```mermaid
flowchart TB
    User([User]) --> Browser
    Browser --> Next["Next.js BFF<br/>(:3000)"]
    Next -->|"OIDC login / token refresh"| Keycloak["Keycloak<br/>(:8080)"]
    Next -->|"Bearer JWT → /todos"| Kong["Kong Gateway<br/>(:8000)"]
    Kong -->|"Validates JWT via<br/>Keycloak public key"| Keycloak
    Kong -->|"X-Authenticated-User header"| Nest["NestJS API<br/>(:3000 internal)"]
    Nest -->|"Prisma query"| DB[("PostgreSQL<br/>app-db")]

    style User fill:#083B77,color:#fff
    style Keycloak fill:#E87400,color:#fff
    style Kong fill:#00ADD8,color:#fff
```

**Flow:**

1. User opens the app in their browser. Next.js redirects to Keycloak for login.
2. After OIDC authentication, Next.js receives an access token (JWT) stored in the session.
3. Every todo operation sends the JWT as a `Bearer` token through Kong (`:8000`).
4. Kong validates the JWT signature against the Keycloak public key and injects an `X-Authenticated-User` header.
5. NestJS reads the user identity from that header and enforces per-user data isolation.

## Docker Compose Topology

All services run on a shared `app-network` bridge network. Three groups are shown: databases, init containers (one-shot), and long-running services.

```mermaid
flowchart TB
    subgraph databases["Databases"]
        direction TB
        appdb["app-db<br/>postgres:16-alpine"]
        keydb["keycloak-db<br/>postgres:16-alpine<br/>host :5433"]
        kongdb["kong-db<br/>postgres:16-alpine<br/>host :5434"]
    end

    subgraph init["Init Containers (one-shot)"]
        direction TB
        migration["kong-migration<br/>kong:3.9<br/>kong migrations bootstrap"]
        deck["deck-init<br/>kong/deck:v1.40.0<br/>sync kong.yaml"]
        jwtinit["kong-jwt-init<br/>curlimages/curl<br/>kong-jwt-setup.sh"]
    end

    subgraph services["Running Services"]
        direction TB
        keycloak["keycloak<br/>keycloak:26.0<br/>host :8080"]
        nest["nest-api<br/>custom Dockerfile<br/>host :3001 → :3000"]
        kong["kong<br/>kong:3.9<br/>host :8000 :8001"]
        next["next-app<br/>custom Dockerfile<br/>host :3000"]
    end

    appdb --- nest
    keydb --- keycloak
    kongdb --- migration
    migration -->|completed_successfully| kong
    kong --> deck
    kong --> jwtinit
    keycloak --> jwtinit

    style init fill:#FFF3E0,stroke:#E65100
    style databases fill:#E8F5E9,stroke:#2E7D32
    style services fill:#E3F2FD,stroke:#1565C0
```

### Host Port Reference

| Port | Service       | Purpose                          |
|------|---------------|----------------------------------|
| 3000 | next-app      | Next.js BFF (user-facing app)    |
| 3001 | nest-api      | NestJS API (direct, bypasses Kong) |
| 8000 | kong          | Kong Proxy (API gateway)         |
| 8001 | kong          | Kong Admin API                   |
| 8080 | keycloak      | Keycloak (OIDC provider)         |
| 5433 | keycloak-db   | Keycloak PostgreSQL              |
| 5434 | kong-db       | Kong PostgreSQL                  |

> **Note:** `app-db` does not expose a host port — it is only accessible from within the Docker network. `nest-api` maps host `:3001` to container `:3000` (NestJS listens on 3000 internally).

## Data Model

The application has a single `todos` table managed by Prisma. Each todo belongs to a user identified by the `user_id` column, which is populated from the `X-Authenticated-User` header injected by Kong.

```mermaid
erDiagram
    todos {
        UUID id PK
        VARCHAR_255 title
        BOOLEAN completed "default: false"
        VARCHAR user_id "mapped from userId"
        TIMESTAMP created_at "default: now()"
        TIMESTAMP updated_at "auto-updated"
    }
```

**Column mapping (Prisma → PostgreSQL):**

| Prisma Field  | DB Column     | Type             | Notes                       |
|---------------|---------------|------------------|-----------------------------|
| `id`          | `id`          | `UUID`           | Primary key, auto-generated |
| `title`       | `title`       | `VARCHAR(255)`   | Not null                    |
| `completed`   | `completed`   | `BOOLEAN`        | Default `false`             |
| `userId`      | `user_id`     | `VARCHAR`        | `@map("user_id")`           |
| `createdAt`   | `created_at`  | `TIMESTAMP`      | `@default(now())`           |
| `updatedAt`   | `updated_at`  | `TIMESTAMP`      | `@updatedAt`                |

All queries are scoped by `user_id` — no cross-user data access is possible at the service layer.

## Service Dependency Graph

This diagram shows both the **startup dependency chain** (which containers must be healthy before others start) and the **runtime communication paths** (which services call each other during normal operation).

```mermaid
flowchart LR
    subgraph startup["Startup Order"]
        direction TB
        appdb["app-db"] --> nest
        keydb["keycloak-db"] --> keycloak["keycloak"]
        kongdb["kong-db"] --> migration["kong-migration<br/>(init)"]
        migration --> kong["kong"]
        kong --> deck["deck-init<br/>(init)"]
        keycloak --> jwtinit["kong-jwt-init<br/>(init)"]
        kong --> jwtinit
        keycloak --> next["next-app"]
    end

    subgraph runtime["Runtime Calls"]
        direction LR
        next -->|"OIDC + token refresh<br/>:8080"| keycloak
        next -->|"Bearer JWT<br/>:8000"| kong
        kong -->|"JWT validation<br/>public key fetch"| keycloak
        kong -->|"proxy + X-Authenticated-User<br/>:3000 internal"| nest
        nest -->|"Prisma<br/>:5432 internal"| appdb
    end

    style startup fill:#F3E5F5,stroke:#6A1B9A
    style runtime fill:#FFF9C4,stroke:#F57F17
```

**Startup sequence (in order):**

1. All three PostgreSQL databases start and pass health checks.
2. `kong-migration` runs `kong migrations bootstrap` against `kong-db`, then exits.
3. `keycloak` starts in `start-dev` mode with realm import.
4. `kong` starts after migration completes.
5. `deck-init` syncs declarative routes from `kong/kong.yaml` to Kong Admin API.
6. `kong-jwt-init` fetches Keycloak's public key and configures the JWT plugin + post-function plugin on Kong.
7. `next-app` starts after Keycloak is healthy.
8. `nest-api` starts after `app-db` is healthy.

**Runtime request path:**

```
Browser → next-app(:3000) → kong(:8000) → nest-api(:3000 internal) → app-db(:5432 internal)
                    ↘ keycloak(:8080) for OIDC
```
