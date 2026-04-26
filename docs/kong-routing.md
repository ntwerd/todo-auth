# Kong API Gateway Routing

This document describes how **Kong API Gateway** (OSS 3.9) is configured in the todo-auth project to act as a reverse proxy, JWT validation gate, and user-identity injector for the NestJS API.

For system-level context (service topology, startup order, Docker networking), see [architecture.md](./architecture.md).

---

## Overview

Kong sits between the Next.js BFF and the NestJS API, providing three functions:

| Function | How |
|---|---|
| **Reverse proxy** | Routes `GET/POST/PUT/DELETE /todos` to the NestJS upstream |
| **JWT validation** | Verifies RS256 tokens issued by Keycloak using the `jwt` plugin |
| **User identity injection** | Extracts `preferred_username` from the JWT payload and sets the `X-Authenticated-User` header via a `post-function` plugin |

Kong OSS does **not** include the `openid-connect` plugin (enterprise-only). Instead, we use the `jwt` plugin with Keycloak's RSA public key configured as a consumer credential, plus a `post-function` plugin that parses the JWT payload in Lua.

```
next-app ──Bearer JWT──▶ Kong :8000 ──X-Authenticated-User──▶ nest-api :3000
                              │
                              └── validates signature via Keycloak public key
```

---

## Declarative Configuration

The base Kong configuration is defined in `kong/kong.yaml` and synced by the `deck-init` init container using decK.

```yaml
# kong/kong.yaml
_format_version: "3.0"
_transform: true

services:
  - name: todo-api
    url: http://nest-api:3000        # Docker network DNS → NestJS container
    routes:
      - name: todos-route
        paths:
          - /todos
        strip_path: false            # /todos reaches NestJS as /todos
```

**Key settings:**

| Field | Value | Why |
|---|---|---|
| `services[].name` | `todo-api` | Referenced by JWT and post-function plugins |
| `services[].url` | `http://nest-api:3000` | Resolves via Docker `app-network` DNS |
| `routes[].paths` | `/todos` | Only `/todos` traffic is routed through Kong |
| `strip_path` | `false` | NestJS controller expects `/todos` prefix |

After `deck-init` syncs this file, the service and route exist in Kong but have **no authentication**. The JWT and post-function plugins are added dynamically by `kong-jwt-setup.sh` (see [Init Container Setup](#init-container-setup)).

---

## JWT Validation Plugin

The `jwt` plugin validates every request against Keycloak's RS256 public key before it reaches the NestJS upstream.

### Plugin Configuration

| Parameter | Value | Purpose |
|---|---|---|
| `name` | `jwt` | Kong's built-in JWT plugin |
| `config.claims_to_verify` | `["exp"]` | Rejects expired tokens |
| `config.key_claim_name` | `iss` | Matches JWT `iss` claim to consumer credential `key` |
| Consumer | `keycloak-issuer` | Holds the RSA public key credential |
| Credential `key` | `http://localhost:8080/realms/todo-app` | Must match the JWT `iss` claim exactly |
| Credential `algorithm` | `RS256` | Keycloak signs with RS256 |
| Credential `rsa_public_key` | Keycloak realm public key (PEM) | Fetched at startup from `/realms/todo-app` |

### How Validation Works

1. Kong reads the `Authorization: Bearer <token>` header.
2. It decodes the JWT header to find the `kid`, then matches the `iss` claim against consumer credential keys (because `key_claim_name=iss`).
3. It verifies the RS256 signature using the stored public key.
4. It checks the `exp` claim is in the future (`claims_to_verify=exp`).
5. If any check fails, Kong returns `401 Unauthorized` — the request never reaches NestJS.

> **Note:** The JWT plugin does **not** fetch keys from a JWKS endpoint. The RSA public key is stored as a consumer credential at init time. If the Keycloak realm key rotates, `kong-jwt-init` must be restarted to re-fetch the new key.

---

## Post-Function Plugin

After the `jwt` plugin validates the token, the `post-function` plugin runs a Lua script in the **access phase** to extract `preferred_username` from the JWT payload and inject it as the `X-Authenticated-User` header.

### Why a Post-Function Plugin?

Kong's `jwt` plugin validates the token but does **not** expose decoded claims as headers. The NestJS API needs the authenticated user's identity to scope database queries. The post-function plugin bridges this gap.

### Lua Implementation Constraints

- **No `require()`**: Kong's Lua sandbox blocks `require()`, so `cjson` (the standard JSON parser) is unavailable. The script uses `string.match` instead.
- **Manual base64 decoding**: The script splits the JWT on `.`, base64-decodes the payload segment, and pattern-matches `"preferred_username":"..."`.
- **Base64url correction**: JWT uses base64url encoding (`-` → `+`, `_` → `/`), so the script corrects these characters and adds padding before decoding.

### Script Logic (Pseudocode)

```
Read Authorization header
  └─ Extract Bearer token via pattern match
      └─ Split token on "." → [header, payload, signature]
          └─ Base64url-decode payload segment
              └─ Pattern-match "preferred_username":"<value>"
                  └─ Set X-Authenticated-User header to <value>
```

The NestJS `TodosController` reads this header:

```typescript
// nest-api/src/todos/todos.controller.ts
@Get()
findAll(@Headers('x-authenticated-user') userId: string) {
  return this.todoService.findAll(userId ?? '');
}
```

> **Important:** Keycloak 26 uses lightweight access tokens by default, which omit `preferred_username`. The project's `realm-export.json` includes an `oidc-usermodel-property-mapper` protocol mapper that adds `preferred_username` to access tokens. Without this mapper, the post-function script would find no match and `X-Authenticated-User` would not be set.

---

## Init Container Setup

The `kong-jwt-init` init container runs `scripts/kong-jwt-setup.sh` to configure JWT validation and user identity injection. It runs after both Keycloak and Kong are healthy (see the startup dependency graph in [architecture.md](./architecture.md)).

### 7-Step Process

```mermaid
sequenceDiagram
    participant Init as kong-jwt-init
    participant KC as Keycloak :8080
    participant Kong as Kong Admin :8001

    Note over Init,Kong: Step 1 — Wait for Keycloak OIDC discovery
    Init->>KC: GET /realms/todo-app/.well-known/openid-configuration
    KC-->>Init: 200 OK (retry loop, up to 60 × 2s)

    Note over Init,Kong: Step 2 — Fetch RSA public key
    Init->>KC: GET /realms/todo-app
    KC-->>Init: Realm JSON with public_key field
    Note right of Init: Format as PEM with 64-char wrapping

    Note over Init,Kong: Step 3 — Wait for Kong Admin API
    Init->>Kong: GET /
    Kong-->>Init: 200 OK (retry loop, up to 30 × 2s)

    Note over Init,Kong: Step 4 — Create consumer
    Init->>Kong: DELETE /consumers/keycloak-issuer (cleanup)
    Init->>Kong: POST /consumers (username=keycloak-issuer)
    Kong-->>Init: 201 Created

    Note over Init,Kong: Step 5 — Create JWT credential
    Init->>Kong: POST /consumers/keycloak-issuer/jwt
    Note right of Init: algorithm=RS256<br/>key=http://localhost:8080/realms/todo-app<br/>rsa_public_key=<PEM>
    Kong-->>Init: 201 Created

    Note over Init,Kong: Step 6 — Create JWT plugin on service
    Init->>Kong: GET /services/todo-api/plugins (find existing)
    Init->>Kong: DELETE /plugins/<id> (if exists)
    Init->>Kong: POST /services/todo-api/plugins
    Note right of Init: name=jwt<br/>config.claims_to_verify[1]=exp<br/>config.key_claim_name=iss
    Kong-->>Init: 201 Created

    Note over Init,Kong: Step 7 — Create post-function plugin
    Init->>Kong: GET /services/todo-api/plugins (find existing)
    Init->>Kong: DELETE /plugins/<id> (if exists)
    Init->>Kong: POST /services/todo-api/plugins
    Note right of Init: name=post-function<br/>config.access=<Lua script>
    Kong-->>Init: 201 Created

    Note over Init: JWT validation setup complete
```

### Idempotency

Each step is idempotent. Before creating a plugin or credential, the script deletes any existing instance. This allows the init container to be safely restarted without duplicating configuration.

> **Gotcha:** Kong 3.9's Admin API `?name=` filter is unreliable — querying `/plugins?name=jwt` can return unrelated plugins when no JWT plugin exists. The script works around this by fetching all plugins and using `sed` + `grep` to match the `"name":"jwt"` field before extracting the ID.

---

## Request Pipeline

This flowchart shows the complete path of a `/todos` request through Kong's plugin chain, from ingress to the NestJS upstream.

```mermaid
flowchart TD
    A["Client request<br/>GET/POST/PUT/DELETE /todos<br/>Authorization: Bearer &lt;JWT&gt;"] --> B["Kong Router<br/>matches /todos → todos-route"]

    B --> C{"JWT Plugin<br/>Authorization header present?"}
    C -- No --> ERR1["401 Unauthorized<br/>No token provided"]
    C -- Yes --> D{"Decode JWT<br/>Match iss claim to<br/>consumer credential key"}
    D -- No match --> ERR2["401 Unauthorized<br/>Invalid issuer"]
    D -- Match --> E{"Verify RS256<br/>signature against<br/>stored public key"}
    E -- Invalid --> ERR3["401 Unauthorized<br/>Invalid signature"]
    E -- Valid --> F{"Check exp claim<br/>(claims_to_verify=exp)"}
    F -- Expired --> ERR4["401 Unauthorized<br/>Token expired"}
    F -- Valid --> G["Post-Function Plugin<br/>Lua access phase"]

    G --> H{"Extract Bearer token<br/>from Authorization header"}
    H --> I{"Split JWT on '.'<br/>Base64url-decode payload"}
    I --> J{"Pattern-match<br/>preferred_username"}
    J -- Found --> K["Set X-Authenticated-User<br/>header to username"]
    J -- Not found --> L["No header set<br/>(NestJS receives undefined → '')"]
    K --> M["Proxy to upstream<br/>http://nest-api:3000"]
    L --> M

    M --> N["NestJS TodosController<br/>@Headers('x-authenticated-user') userId<br/>→ TodosService.findAll(userId)"]

    style ERR1 fill:#FFCDD2,stroke:#C62828
    style ERR2 fill:#FFCDD2,stroke:#C62828
    style ERR3 fill:#FFCDD2,stroke:#C62828
    style ERR4 fill:#FFCDD2,stroke:#C62828
    style K fill:#C8E6C9,stroke:#2E7D32
    style M fill:#C8E6C9,stroke:#2E7D32
    style N fill:#BBDEFB,stroke:#1565C0
```

### Pipeline Order

The plugins execute in Kong's standard order: authentication plugins (`jwt`) run before transformation plugins (`post-function`). This ensures the token is validated before any header injection occurs.

| Step | Phase | Plugin | Action |
|---|---|---|---|
| 1 | Routing | Kong core | Match request path to `todos-route` |
| 2 | Authentication | `jwt` | Verify JWT signature, issuer, expiry |
| 3 | Transformation | `post-function` | Extract username, inject `X-Authenticated-User` |
| 4 | Proxy | Kong core | Forward to `http://nest-api:3000` with modified headers |

### Error Responses

All JWT validation failures return `401 Unauthorized` before the request reaches NestJS. The response body comes from Kong's default error template — NestJS never sees invalid requests.

| Failure | Response |
|---|---|
| Missing `Authorization` header | `401 { "message": "No Authorization header found" }` |
| Token not matching any credential | `401 { "message": "No matching key found for issuer" }` |
| Invalid RS256 signature | `401 { "message": "Signature verification failed" }` |
| Expired `exp` claim | `401 { "message": "Token is expired" }` |
