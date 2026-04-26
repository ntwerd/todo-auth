# Request Lifecycle

This document traces the complete end-to-end path of CRUD operations in the todo-auth project — from browser action through Next.js BFF, through Kong, to NestJS, and back. Each section includes a Mermaid diagram showing the exact flow.

For how authentication tokens are obtained and refreshed, see [auth-flow.md](./auth-flow.md). For Kong's JWT validation and user-identity injection pipeline, see [kong-routing.md](./kong-routing.md).

---

## Overview

Every CRUD request follows the same high-level path:

```
Browser → Next.js Server Action (or Server Component) → Kong :8000 → NestJS :3000 → PostgreSQL → response
```

| Layer | File | Role |
|---|---|---|
| Browser | `next-app/app/todos/todo-list.tsx` | Renders UI, dispatches form submissions |
| BFF (server actions) | `next-app/app/todos/actions.ts` | Extracts access token, proxies to Kong |
| BFF (server component) | `next-app/app/todos/page.tsx` | Fetches initial data with `cache: "no-store"` |
| API gateway | Kong (`kong/kong.yaml`) | JWT validation + user identity injection |
| API server | `nest-api/src/todos/todos.controller.ts` | REST endpoints, reads `X-Authenticated-User` |
| Service layer | `nest-api/src/todos/todos.service.ts` | Prisma queries scoped by `userId` |
| Database | PostgreSQL | Stores `Todo` rows with `userId` foreign key |

All server actions are defined in `next-app/app/todos/actions.ts` with the `"use server"` directive. They return `ActionResult` — a structured `{ success, data?, error? }` object — to the client.

---

## Authentication Gate

Every CRUD request requires a valid access token. The shared `getAccessToken()` helper centralizes token extraction:

```typescript
// next-app/app/todos/actions.ts
async function getAccessToken(): Promise<string> {
  const session = await auth();
  if (!session) throw new Error("Not authenticated");
  if (session.error === "RefreshTokenError") throw new Error("Session expired");
  if (!session.access_token) throw new Error("Not authenticated");
  return session.access_token;
}
```

### Token Acquisition Flow

```mermaid
flowchart TD
    A["Server action invoked"] --> B["getAccessToken()"]
    B --> C["auth() — reads encrypted session cookie"]
    C --> D{"Session exists?"}
    D -- No --> E["throw: Not authenticated"]
    D -- Yes --> F{"session.error ===<br/>RefreshTokenError?"}
    F -- Yes --> G["throw: Session expired"]
    F -- No --> H{"session.access_token<br/>present?"}
    H -- No --> I["throw: Not authenticated"]
    H -- Yes --> J["Return access_token"]
    J --> K["kongUrl(path) — prepend KONG_URL env var"]
    K --> L["makeHeaders(token) — Authorization: Bearer +<br/>Content-Type: application/json"]
    L --> M["fetch(kongUrl, { headers })"]

    style E fill:#FFCDD2,stroke:#C62828
    style G fill:#FFCDD2,stroke:#C62828
    style I fill:#FFCDD2,stroke:#C62828
    style J fill:#C8E6C9,stroke:#2E7D32
    style M fill:#BBDEFB,stroke:#1565C0
```

The `auth()` call may trigger token refresh if the access token has expired (see [auth-flow.md — Token Refresh](./auth-flow.md#token-refresh)). If refresh fails, the session carries `error: "RefreshTokenError"` and the action throws.

---

## Create Todo

Triggered when the user submits the "add todo" form. The `createTodo` server action validates the title client-visible input, POSTs through Kong, and returns the created `Todo`.

```mermaid
sequenceDiagram
    participant B as Browser
    participant SA as Server Action<br/>createTodo()
    participant AJ as Auth.js<br/>auth()
    participant Kong as Kong :8000
    participant Nest as NestJS :3000<br/>TodosController
    participant Svc as TodosService
    participant DB as PostgreSQL

    B->>SA: Form submit — FormData with "title"
    SA->>SA: title = formData.get("title")?.trim()
    alt title is empty
        SA-->>B: { success: false, error: "Title is required" }
    end

    SA->>AJ: auth() → getAccessToken()
    AJ-->>SA: access_token

    SA->>Kong: POST /todos<br/>Authorization: Bearer &lt;access_token&gt;<br/>Content-Type: application/json<br/>Body: { "title": "..." }

    Note over Kong: JWT plugin validates token<br/>Post-function injects X-Authenticated-User
    Kong->>Nest: POST /todos<br/>X-Authenticated-User: &lt;username&gt;<br/>Body: { "title": "..." }

    Nest->>Nest: @Body() → CreateTodoDto validation<br/>(IsString, IsNotEmpty, MaxLength(255))

    Nest->>Svc: create(userId, { title })
    Svc->>DB: INSERT INTO "Todo"<br/>(id, title, userId, completed, createdAt, updatedAt)
    DB-->>Svc: Created row
    Svc-->>Nest: { id, title, completed: false, userId, createdAt, updatedAt }
    Nest-->>Kong: 201 Created — JSON body
    Kong-->>SA: 201 OK — JSON body

    SA->>SA: Parse as Todo
    SA-->>B: { success: true, data: Todo }
```

### Key Details

- **Validation**: `createTodo` checks `title` is non-empty before making the API call. NestJS additionally validates via `CreateTodoDto` (`@IsString()`, `@IsNotEmpty()`, `@MaxLength(255)`).
- **HTTP status**: NestJS returns `201 Created` (via `@HttpCode(201)`).
- **Kong passthrough**: The `X-Authenticated-User` header is set by Kong's post-function plugin (see [kong-routing.md — Post-Function Plugin](./kong-routing.md#post-function-plugin)).
- **Error handling**: If the API returns non-2xx, the action logs `[todos] API error: <status> <statusText>` and returns `{ success: false, error }`.

---

## Read Todos

Reading todos happens in two contexts: initial page load (server component) and subsequent re-fetches (server actions or client revalidation).

### Initial Page Load

The `/todos` page is a Next.js server component that fetches data during rendering:

```mermaid
sequenceDiagram
    participant B as Browser
    participant SC as Server Component<br/>TodosPage
    participant AJ as Auth.js<br/>auth()
    participant Kong as Kong :8000
    participant Nest as NestJS :3000<br/>TodosController
    participant Svc as TodosService
    participant DB as PostgreSQL

    B->>SC: GET /todos (with session cookie)
    SC->>AJ: auth()
    AJ-->>SC: session (user + access_token)

    alt no session or no user
        SC-->>B: redirect("/login")
    end

    SC->>Kong: GET /todos<br/>Authorization: Bearer &lt;access_token&gt;<br/>cache: "no-store"

    Note over Kong: JWT plugin validates token<br/>Post-function injects X-Authenticated-User
    Kong->>Nest: GET /todos<br/>X-Authenticated-User: &lt;username&gt;

    Nest->>Svc: findAll(userId)
    Svc->>DB: SELECT * FROM "Todo"<br/>WHERE "userId" = &lt;userId&gt;<br/>ORDER BY "createdAt" DESC
    DB-->>Svc: Todo[]
    Svc-->>Nest: Todo[]
    Nest-->>Kong: 200 OK — JSON array
    Kong-->>SC: 200 OK — JSON array

    alt fetch failed
        SC->>SC: Catch error, initialTodos = []
    end

    SC-->>B: Rendered HTML with &lt;TodoList initialTodos={...} /&gt;
```

### Read Path Details

| Aspect | Behavior |
|---|---|
| **Authentication** | `auth()` checks session; redirects to `/login` if missing |
| **Cache policy** | `cache: "no-store"` ensures fresh data on every page load |
| **Error resilience** | If the Kong fetch fails, the page renders with an empty list (`initialTodos = []`) |
| **User scope** | `TodosService.findAll(userId)` returns only the authenticated user's todos |
| **Ordering** | Results are ordered by `createdAt` descending (newest first) |
| **Session warning** | If `session.error` is set (e.g., `RefreshTokenError`), the page renders a warning banner |

---

## Update and Delete Todos

Update and delete follow the same pattern — the server action obtains a token, sends the request through Kong, and returns a structured result.

### Update Todo

The `updateTodo` action changes the title; `toggleTodo` changes the `completed` state. Both send `PUT /todos/:id`.

```mermaid
sequenceDiagram
    participant B as Browser
    participant SA as Server Action<br/>updateTodo() / toggleTodo()
    participant AJ as Auth.js<br/>auth()
    participant Kong as Kong :8000
    participant Nest as NestJS :3000<br/>TodosController
    participant Svc as TodosService
    participant DB as PostgreSQL

    B->>SA: updateTodo(id, title)<br/>or toggleTodo(id, completed)
    SA->>AJ: auth() → getAccessToken()
    AJ-->>SA: access_token

    SA->>Kong: PUT /todos/:id<br/>Authorization: Bearer &lt;access_token&gt;<br/>Content-Type: application/json<br/>Body: { "title": "..." } or { "completed": true }

    Note over Kong: JWT plugin validates token<br/>Post-function injects X-Authenticated-User
    Kong->>Nest: PUT /todos/:id<br/>X-Authenticated-User: &lt;username&gt;<br/>Body: UpdateTodoDto

    Nest->>Nest: @Body() → UpdateTodoDto validation<br/>(IsOptional, IsString/IsBoolean, MaxLength)

    Nest->>Svc: update(userId, id, updateTodoDto)
    Svc->>Svc: findOne(userId, id) — ownership check
    Svc->>DB: SELECT * FROM "Todo"<br/>WHERE "id" = :id AND "userId" = :userId
    DB-->>Svc: Todo or null

    alt todo not found (null)
        Svc-->>Nest: throw NotFoundException
        Nest-->>Kong: 404 Not Found
        Kong-->>SA: 404
        SA-->>B: { success: false, error: "404 Not Found" }
    end

    Svc->>DB: UPDATE "Todo" SET ... WHERE "id" = :id
    DB-->>Svc: Updated row
    Svc-->>Nest: Updated Todo
    Nest-->>Kong: 200 OK — JSON body
    Kong-->>SA: 200 OK

    SA->>SA: Parse as Todo
    SA-->>B: { success: true, data: Todo }
```

### Delete Todo

The `deleteTodo` action sends `DELETE /todos/:id` and handles the `204 No Content` response.

```mermaid
sequenceDiagram
    participant B as Browser
    participant SA as Server Action<br/>deleteTodo()
    participant AJ as Auth.js<br/>auth()
    participant Kong as Kong :8000
    participant Nest as NestJS :3000<br/>TodosController
    participant Svc as TodosService
    participant DB as PostgreSQL

    B->>SA: deleteTodo(id)
    SA->>AJ: auth() → getAccessToken()
    AJ-->>SA: access_token

    SA->>Kong: DELETE /todos/:id<br/>Authorization: Bearer &lt;access_token&gt;<br/>(no body)

    Note over Kong: JWT plugin validates token<br/>Post-function injects X-Authenticated-User
    Kong->>Nest: DELETE /todos/:id<br/>X-Authenticated-User: &lt;username&gt;

    Nest->>Svc: remove(userId, id)
    Svc->>Svc: findOne(userId, id) — ownership check
    Svc->>DB: SELECT * FROM "Todo"<br/>WHERE "id" = :id AND "userId" = :userId

    alt todo not found
        Svc-->>Nest: throw NotFoundException
        Nest-->>Kong: 404 Not Found
        Kong-->>SA: 404
        SA-->>B: { success: false, error: "404 Not Found" }
    end

    Svc->>DB: DELETE FROM "Todo" WHERE "id" = :id
    DB-->>Svc: Row deleted
    Svc-->>Nest: void (204)
    Nest-->>Kong: 204 No Content
    Kong-->>SA: 204 No Content

    SA->>SA: res.status === 204 → no body parse
    SA-->>B: { success: true }
```

### Update/Delete Details

| Aspect | Behavior |
|---|---|
| **Ownership check** | `findOne(userId, id)` scopes the lookup by both `id` and `userId` — users cannot modify or delete another user's todos |
| **Update DTO** | `UpdateTodoDto` allows `title` (string, max 255) and `completed` (boolean), both optional |
| **Delete response** | NestJS returns `204 No Content` (`@HttpCode(204)`); the action skips `res.json()` for 204s |
| **Error format** | Non-2xx responses produce `{ success: false, error: "<status> <statusText>" }` |

---

## Error Handling

This flowchart shows every error path that can occur during a CRUD request, from authentication failure through Kong validation to NestJS and database errors.

```mermaid
flowchart TD
    A["Server action invoked"] --> B["getAccessToken()"]

    B --> B1{"auth() returns<br/>session?"}
    B1 -- "No session" --> E1["throw: Not authenticated"]
    B1 -- "Session present" --> B2{"session.error ===<br/>RefreshTokenError?"}
    B2 -- Yes --> E2["throw: Session expired"]
    B2 -- No --> B3{"access_token<br/>present?"}
    B3 -- No --> E3["throw: Not authenticated"]
    B3 -- Yes --> C["fetch(kongUrl, ...)"]

    C --> C1{"Network error?"}
    C1 -- Yes --> E4["catch block →<br/>console.error [todos] &lt;message&gt;<br/>{ success: false, error: message }"]

    C1 -- No --> C2{"HTTP status"}
    C2 -- "401 Unauthorized" --> E5["Kong JWT plugin rejection:<br/>expired, invalid signature,<br/>missing token, wrong issuer"]
    C2 -- "404 Not Found" --> E6["NestJS NotFoundException:<br/>todo not found or not owned<br/>by this user"]
    C2 -- "4xx/5xx other" --> E7["console.error [todos] API error<br/>{ success: false, error: status text }"]
    C2 -- "2xx" --> D["Parse response body"]

    D --> D1{"JSON parse error?"}
    D1 -- Yes --> E4
    D1 -- No --> F["{ success: true, data?: Todo }"]

    style E1 fill:#FFCDD2,stroke:#C62828
    style E2 fill:#FFCDD2,stroke:#C62828
    style E3 fill:#FFCDD2,stroke:#C62828
    style E4 fill:#FFCDD2,stroke:#C62828
    style E5 fill:#FFCDD2,stroke:#C62828
    style E6 fill:#FFF3CD,stroke:#F57F17
    style E7 fill:#FFCDD2,stroke:#C62828
    style F fill:#C8E6C9,stroke:#2E7D32
```

### Error Categories

| Category | Source | Response to Client | Recovery |
|---|---|---|---|
| **Auth failure** | `getAccessToken()` — no session, expired, no token | `{ success: false, error: "Not authenticated" \| "Session expired" }` | Redirect to `/login` |
| **Kong 401** | JWT plugin — missing token, bad signature, expired | `{ success: false, error: "401 Unauthorized" }` | Check token validity; re-login if expired |
| **NestJS 404** | `NotFoundException` from ownership check | `{ success: false, error: "404 Not Found" }` | Refresh todo list (item may have been deleted) |
| **NestJS 4xx** | DTO validation failure (e.g., empty title) | `{ success: false, error: "400 Bad Request" }` | Fix input and retry |
| **Network error** | Kong or NestJS unreachable | `{ success: false, error: "fetch failed" }` | Retry; check Docker containers |
| **Validation** | `createTodo` — empty title | `{ success: false, error: "Title is required" }` | Fix input and retry |

### Logging Convention

All errors are logged server-side with the `[todos]` prefix for grep-ability:

```
[todos] Validation: title is required
[todos] API error: 401 Unauthorized
[todos] Not authenticated
```

---

## Cross-Reference

| Topic | Document |
|---|---|
| OIDC login, token refresh, session management | [auth-flow.md](./auth-flow.md) |
| Kong JWT validation, post-function plugin, init setup | [kong-routing.md](./kong-routing.md) |
| System architecture and Docker topology | [architecture.md](./architecture.md) |
