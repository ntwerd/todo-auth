# Todo App with Keycloak Auth

A full-stack todo application with OIDC authentication, API gateway JWT validation, and a BFF (Backend-for-Frontend) architecture.

## Architecture at a Glance

The app uses a **BFF pattern**: the browser talks exclusively to Next.js, which handles OIDC via Keycloak and proxies API calls through Kong API Gateway. Kong validates JWT tokens on every request before forwarding to the NestJS API. PostgreSQL backs both the application data and Keycloak.

For full details, see [docs/architecture.md](docs/architecture.md).

## Tech Stack

- **Next.js 15** — BFF / UI layer with server-side OIDC
- **Auth.js v5** — OpenID Connect client
- **Keycloak 26** — Identity Provider (IdP)
- **Kong 3.9** — API Gateway with JWT validation
- **NestJS** — CRUD API
- **Prisma** — ORM
- **PostgreSQL 16** — Database
- **Docker Compose** — Local orchestration

## Prerequisites

- [Docker](https://docs.docker.com/get-docker/)
- [Docker Compose](https://docs.docker.com/compose/install/)
- Git

## Quick Start

```bash
git clone <repo-url> && cd todo-auth
cp .env.example .env   # fill in AUTH_KEYCLOAK_SECRET and AUTH_SECRET
docker compose up -d
```

The app is available at **http://localhost:3000**.

For the full setup walkthrough, see [docs/getting-started.md](docs/getting-started.md).

## Default Ports

| Port | Service          |
|------|------------------|
| 3000 | Next.js (BFF)    |
| 3001 | NestJS API       |
| 8000 | Kong Proxy       |
| 8001 | Kong Admin       |
| 8080 | Keycloak         |

## Test User

| Field    | Value        |
|----------|--------------|
| Username | `testuser`   |
| Password | `testpassword` |

## Documentation

| Document | Description |
|----------|-------------|
| [Architecture](docs/architecture.md) | System context, Docker topology, data model, and service dependency diagrams |
| [Auth Flow](docs/auth-flow.md) | OIDC authentication and JWT validation flow |
| [Request Lifecycle](docs/request-lifecycle.md) | End-to-end request path from browser to database |
| [Kong Routing](docs/kong-routing.md) | API gateway configuration and route rules |
| [Getting Started](docs/getting-started.md) | Full setup and configuration guide |
| [Debugging](docs/debugging.md) | Troubleshooting common issues |
