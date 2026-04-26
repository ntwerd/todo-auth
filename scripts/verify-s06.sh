#!/usr/bin/env bash
#
# verify-s06.sh — Comprehensive E2E integration verification for M001
#
# Validates the entire stack: containers healthy, Kong JWT enforcement,
# authenticated CRUD round-trip through Kong, Next.js auth endpoints,
# Keycloak registration availability, and docker compose down/up
# reproducibility.  Idempotent — safe to run multiple times.
#
# Requires `docker compose up -d` first (or this script will start them).
#
set -euo pipefail

KONG_PROXY="http://localhost:8000"
KONG_ADMIN="http://localhost:8001"
KEYCLOAK_BASE="http://localhost:8080"
KEYCLOAK_OIDC="${KEYCLOAK_BASE}/realms/todo-app/.well-known/openid-configuration"
KEYCLOAK_TOKEN_URL="${KEYCLOAK_BASE}/realms/todo-app/protocol/openid-connect/token"
NEXT_URL="http://localhost:3000"
NESTJS_URL="http://localhost:3001/todos"

CLIENT_ID="todo-app"
CLIENT_SECRET="todo-app-client-secret-2026"
TEST_USER="testuser"
TEST_PASS="testpassword"

POLL_TIMEOUT=120

PASS=0
FAIL=0
RESULTS=()

# ── Helpers ────────────────────────────────────────────────────────────
log_pass() {
  RESULTS+=("✅ $1")
  PASS=$((PASS + 1))
}

log_fail() {
  RESULTS+=("❌ $1")
  FAIL=$((FAIL + 1))
}

# Poll a URL for HTTP success up to POLL_TIMEOUT seconds (5s interval)
poll_url() {
  local url="$1"
  local label="$2"
  local elapsed=0
  while [ "$elapsed" -lt "$POLL_TIMEOUT" ]; do
    if curl -sf -o /dev/null --connect-timeout 5 "$url" 2>/dev/null; then
      return 0
    fi
    sleep 5
    elapsed=$((elapsed + 5))
    echo "  … waiting for ${label} (${elapsed}s)"
  done
  return 1
}

# ── Banner ─────────────────────────────────────────────────────────────
echo "═══════════════════════════════════════════════════════"
echo " M001 E2E Integration Verification (S06)"
echo "═══════════════════════════════════════════════════════"
echo ""

# ═══════════════════════════════════════════════════════════════════════
# GROUP 1: Infrastructure (4 checks)
# ═══════════════════════════════════════════════════════════════════════
echo "── Infrastructure ─────────────────────────────────────"

# Check 1: All containers in target state (healthy or exited-0)
echo "→ Check 1: All containers in target state"
elapsed=0
ALL_READY=false
while [ "$elapsed" -lt "$POLL_TIMEOUT" ]; do
  UNHEALTHY=$(docker compose ps -a --format json 2>/dev/null \
    | python3 -c "
import sys, json
bad = []
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        obj = json.loads(line)
    except json.JSONDecodeError:
        continue
    if isinstance(obj, list):
        items = obj
    else:
        items = [obj]
    for svc in items:
        state = svc.get('Health', svc.get('Status', 'unknown'))
        name = svc.get('Service', svc.get('Name', '?'))
        exitcode = str(svc.get('ExitCode', ''))
        # Running services must be healthy; init containers must exit 0
        if state in ('running',):
            # still starting — no Health field yet
            pass
        elif state in ('healthy',):
            pass
        elif exitcode == '0':
            pass
        elif state in ('exited',) and exitcode != '0':
            bad.append(f'{name} exit={exitcode}')
        else:
            # still unhealthy or unknown
            bad.append(f'{name} state={state}')
if bad:
    print('UNHEALTHY:' + ','.join(bad))
else:
    print('OK')
" 2>/dev/null || echo "UNHEALTHY:parse_error")

  if [ "$UNHEALTHY" = "OK" ]; then
    ALL_READY=true
    break
  fi
  sleep 5
  elapsed=$((elapsed + 5))
  echo "  … polling containers (${elapsed}s)"
done

if [ "$ALL_READY" = "true" ]; then
  log_pass "All containers healthy or exited-0"
else
  log_fail "Containers not ready: ${UNHEALTHY}"
  docker compose ps -a 2>/dev/null | sed 's/^/     /'
fi
echo ""

# Check 2: Keycloak OIDC discovery
echo "→ Check 2: Keycloak OIDC discovery (token_endpoint + end_session_endpoint)"
OIDC_RESP=$(curl -sf --connect-timeout 10 "$KEYCLOAK_OIDC" 2>/dev/null || echo "")
if [ -n "$OIDC_RESP" ]; then
  HAS_ENDPOINTS=$(echo "$OIDC_RESP" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    print('yes' if 'token_endpoint' in d and 'end_session_endpoint' in d else 'no')
except:
    print('no')
" 2>/dev/null || echo "no")
  if [ "$HAS_ENDPOINTS" = "yes" ]; then
    log_pass "OIDC discovery has token_endpoint and end_session_endpoint"
  else
    log_fail "OIDC discovery missing required endpoints"
  fi
else
  log_fail "Keycloak OIDC discovery unreachable at ${KEYCLOAK_OIDC}"
fi
echo ""

# Check 3: Kong admin API
echo "→ Check 3: Kong admin API responding at :8001"
if curl -sf -o /dev/null --connect-timeout 5 "${KONG_ADMIN}/status" 2>/dev/null; then
  log_pass "Kong admin API responding at :8001"
else
  log_fail "Kong admin API not responding at :8001"
fi
echo ""

# Check 4: NestJS responding
echo "→ Check 4: NestJS responding at :3001"
if curl -sf -o /dev/null --connect-timeout 5 "$NESTJS_URL" 2>/dev/null; then
  log_pass "NestJS responding at :3001"
else
  log_fail "NestJS not responding at :3001"
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# GROUP 2: Auth Endpoints (4 checks)
# ═══════════════════════════════════════════════════════════════════════
echo "── Auth Endpoints ─────────────────────────────────────"

# Check 5: Auth.js CSRF endpoint
echo "→ Check 5: Auth.js CSRF endpoint returns csrfToken"
CSRF_RESP=$(curl -sf --connect-timeout 5 "${NEXT_URL}/api/auth/csrf" 2>/dev/null || echo "")
if [ -n "$CSRF_RESP" ]; then
  HAS_CSRF=$(echo "$CSRF_RESP" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    print('yes' if 'csrfToken' in d else 'no')
except:
    print('no')
" 2>/dev/null || echo "no")
  if [ "$HAS_CSRF" = "yes" ]; then
    log_pass "Auth.js CSRF endpoint returns csrfToken"
  else
    log_fail "CSRF response missing csrfToken"
  fi
else
  log_fail "Auth.js CSRF endpoint unreachable"
fi
echo ""

# Check 6: Auth.js providers includes keycloak
echo "→ Check 6: Auth.js providers includes keycloak"
PROVIDERS_RESP=$(curl -sf --connect-timeout 5 "${NEXT_URL}/api/auth/providers" 2>/dev/null || echo "")
if [ -n "$PROVIDERS_RESP" ]; then
  HAS_KC=$(echo "$PROVIDERS_RESP" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    print('yes' if 'keycloak' in d else 'no')
except:
    print('no')
" 2>/dev/null || echo "no")
  if [ "$HAS_KC" = "yes" ]; then
    log_pass "Auth.js providers includes keycloak"
  else
    log_fail "keycloak not in Auth.js providers"
  fi
else
  log_fail "Auth.js providers endpoint unreachable"
fi
echo ""

# Check 7: /todos protected route redirects
echo "→ Check 7: /todos (protected) redirects (307/302)"
TODOS_STATUS=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 \
  "${NEXT_URL}/todos" 2>/dev/null || echo "000")
if [ "$TODOS_STATUS" = "307" ] || [ "$TODOS_STATUS" = "302" ]; then
  log_pass "/todos returns ${TODOS_STATUS} redirect"
else
  log_fail "/todos returns ${TODOS_STATUS} (expected 307 or 302)"
fi
echo ""

# Check 8: /login returns 200
echo "→ Check 8: /login returns 200"
LOGIN_STATUS=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 \
  "${NEXT_URL}/login" 2>/dev/null || echo "000")
if [ "$LOGIN_STATUS" = "200" ]; then
  log_pass "/login returns 200"
else
  log_fail "/login returns ${LOGIN_STATUS} (expected 200)"
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# GROUP 3: Kong JWT Enforcement (2 checks)
# ═══════════════════════════════════════════════════════════════════════
echo "── Kong JWT Enforcement ───────────────────────────────"

# Check 9: Unauthenticated request → 401
echo "→ Check 9: Unauthenticated request to Kong → 401"
STATUS=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 \
  "${KONG_PROXY}/todos" 2>/dev/null || echo "000")
if [ "$STATUS" = "401" ]; then
  log_pass "Unauthenticated request → 401"
else
  log_fail "Unauthenticated request → ${STATUS} (expected 401)"
fi
echo ""

# Check 10: Invalid JWT → 401
echo "→ Check 10: Invalid JWT to Kong → 401"
STATUS=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 \
  -H 'Authorization: Bearer invalid.jwt.token' \
  "${KONG_PROXY}/todos" 2>/dev/null || echo "000")
if [ "$STATUS" = "401" ]; then
  log_pass "Invalid JWT → 401"
else
  log_fail "Invalid JWT → ${STATUS} (expected 401)"
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# GROUP 4: Authenticated CRUD via Kong (6 checks)
# ═══════════════════════════════════════════════════════════════════════
echo "── Authenticated CRUD via Kong ────────────────────────"

# Check 11: Obtain valid JWT via ROPC
echo "→ Check 11: Obtain valid JWT via ROPC"
TOKEN_RESPONSE=$(curl -s --connect-timeout 10 \
  -X POST "${KEYCLOAK_TOKEN_URL}" \
  -d "client_id=${CLIENT_ID}" \
  -d "client_secret=${CLIENT_SECRET}" \
  -d "username=${TEST_USER}" \
  -d "password=${TEST_PASS}" \
  -d "grant_type=password" 2>/dev/null || echo '{"error":"curl_failed"}')

ACCESS_TOKEN=$(echo "$TOKEN_RESPONSE" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
    if "access_token" in d:
        print(d["access_token"])
    else:
        print("ERROR:" + d.get("error_description", d.get("error", "unknown")))
except Exception as e:
    print("ERROR:" + str(e))
' 2>/dev/null)

if [[ "$ACCESS_TOKEN" != ERROR:* ]] && [ -n "$ACCESS_TOKEN" ]; then
  log_pass "Obtained valid JWT from Keycloak"
else
  log_fail "Failed to obtain JWT: ${ACCESS_TOKEN}"
  echo "  └─ Token response: ${TOKEN_RESPONSE}" | head -c 500 | sed 's/^/     /'
fi
echo ""

# Check 12: JWT contains preferred_username=testuser
echo "→ Check 12: JWT contains preferred_username=${TEST_USER}"
TODO_ID=""
if [[ "$ACCESS_TOKEN" != ERROR:* ]] && [ -n "$ACCESS_TOKEN" ]; then
  JWT_PAYLOAD=$(echo "$ACCESS_TOKEN" | python3 -c '
import sys, base64, json
token = sys.stdin.read().strip()
parts = token.split(".")
if len(parts) < 2:
    print("ERROR:bad_token_format")
    sys.exit(0)
b64 = parts[1]
b64 += "=" * (4 - len(b64) % 4) if len(b64) % 4 else ""
try:
    decoded = base64.urlsafe_b64decode(b64).decode("utf-8")
    print(decoded)
except Exception as e:
    print("ERROR:" + str(e))
' 2>/dev/null || echo "ERROR:decode_failed")

  if [[ "$JWT_PAYLOAD" != ERROR:* ]]; then
    HAS_USERNAME=$(echo "$JWT_PAYLOAD" | python3 -c "
import sys, json
d = json.loads(sys.stdin.read())
print(d.get('preferred_username', ''))
" 2>/dev/null || echo "")
    if [ "$HAS_USERNAME" = "$TEST_USER" ]; then
      log_pass "JWT contains preferred_username=${TEST_USER}"
    else
      log_fail "JWT preferred_username='${HAS_USERNAME}' (expected '${TEST_USER}')"
    fi
  else
    log_fail "Failed to decode JWT payload: ${JWT_PAYLOAD}"
  fi
else
  log_fail "JWT claim check skipped (no valid token)"
fi
echo ""

# Check 13: POST /todos → 201 with userId=testuser
echo "→ Check 13: POST /todos via Kong → 201 with userId=${TEST_USER}"
if [[ "$ACCESS_TOKEN" != ERROR:* ]] && [ -n "$ACCESS_TOKEN" ]; then
  CREATE_RESP=$(curl -s -w '\n%{http_code}' --connect-timeout 5 \
    -X POST \
    -H "Authorization: Bearer ${ACCESS_TOKEN}" \
    -H "Content-Type: application/json" \
    -d '{"title":"verify-s06-e2e-test"}' \
    "${KONG_PROXY}/todos" 2>/dev/null || echo $'\n000')
  CREATE_STATUS=$(echo "$CREATE_RESP" | tail -1)
  CREATE_BODY=$(echo "$CREATE_RESP" | sed '$d')

  if [ "$CREATE_STATUS" = "201" ]; then
    TODO_ID=$(echo "$CREATE_BODY" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    print(d.get('id', ''))
except:
    print('')
" 2>/dev/null || echo "")
    CREATE_USERID=$(echo "$CREATE_BODY" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    print(d.get('userId', ''))
except:
    print('')
" 2>/dev/null || echo "")
    if [ "$CREATE_USERID" = "$TEST_USER" ] && [ -n "$TODO_ID" ]; then
      log_pass "POST /todos → 201 with userId=${TEST_USER} (id=${TODO_ID})"
    else
      log_fail "POST /todos → 201 but userId='${CREATE_USERID}' or missing id"
      echo "  └─ Body: ${CREATE_BODY}" | head -c 300 | sed 's/^/     /'
    fi
  else
    log_fail "POST /todos → ${CREATE_STATUS} (expected 201)"
    echo "  └─ Body: ${CREATE_BODY}" | head -c 300 | sed 's/^/     /'
  fi
else
  log_fail "POST /todos skipped (no valid token)"
fi
echo ""

# Check 14: GET /todos → 200, includes created todo
echo "→ Check 14: GET /todos → 200, includes created todo"
if [[ "$ACCESS_TOKEN" != ERROR:* ]] && [ -n "$ACCESS_TOKEN" ]; then
  FETCH_RESP=$(curl -s -w '\n%{http_code}' --connect-timeout 5 \
    -H "Authorization: Bearer ${ACCESS_TOKEN}" \
    "${KONG_PROXY}/todos" 2>/dev/null || echo $'\n000')
  FETCH_STATUS=$(echo "$FETCH_RESP" | tail -1)
  FETCH_BODY=$(echo "$FETCH_RESP" | sed '$d')

  if [ "$FETCH_STATUS" = "200" ]; then
    HAS_TODO=$(echo "$FETCH_BODY" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    for item in d:
        if item.get('title') == 'verify-s06-e2e-test':
            print('yes')
            break
    else:
        print('no')
except:
    print('no')
" 2>/dev/null || echo "no")
    if [ "$HAS_TODO" = "yes" ]; then
      log_pass "GET /todos → 200, includes created todo"
    else
      log_fail "GET /todos → 200 but created todo not found"
    fi
  else
    log_fail "GET /todos → ${FETCH_STATUS} (expected 200)"
  fi
else
  log_fail "GET /todos skipped (no valid token)"
fi
echo ""

# Check 15: PUT /todos/:id → 200, title updated
echo "→ Check 15: PUT /todos/:id → 200, title updated"
if [[ "$ACCESS_TOKEN" != ERROR:* ]] && [ -n "$ACCESS_TOKEN" ] && [ -n "$TODO_ID" ]; then
  UPDATE_RESP=$(curl -s -w '\n%{http_code}' --connect-timeout 5 \
    -X PUT \
    -H "Authorization: Bearer ${ACCESS_TOKEN}" \
    -H "Content-Type: application/json" \
    -d '{"title":"verify-s06-e2e-updated"}' \
    "${KONG_PROXY}/todos/${TODO_ID}" 2>/dev/null || echo $'\n000')
  UPDATE_STATUS=$(echo "$UPDATE_RESP" | tail -1)
  UPDATE_BODY=$(echo "$UPDATE_RESP" | sed '$d')

  if [ "$UPDATE_STATUS" = "200" ]; then
    UPDATED_TITLE=$(echo "$UPDATE_BODY" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    print(d.get('title', ''))
except:
    print('')
" 2>/dev/null || echo "")
    if [ "$UPDATED_TITLE" = "verify-s06-e2e-updated" ]; then
      log_pass "PUT /todos/:id → 200, title updated to '${UPDATED_TITLE}'"
    else
      log_fail "PUT /todos/:id → 200 but title='${UPDATED_TITLE}'"
    fi
  else
    log_fail "PUT /todos/:id → ${UPDATE_STATUS} (expected 200)"
  fi
else
  log_fail "PUT /todos/:id skipped (no token or no todo ID)"
fi
echo ""

# Check 16: PUT /todos/:id → 200, completed=true
echo "→ Check 16: PUT /todos/:id → 200, completed toggled to true"
if [[ "$ACCESS_TOKEN" != ERROR:* ]] && [ -n "$ACCESS_TOKEN" ] && [ -n "$TODO_ID" ]; then
  TOGGLE_RESP=$(curl -s -w '\n%{http_code}' --connect-timeout 5 \
    -X PUT \
    -H "Authorization: Bearer ${ACCESS_TOKEN}" \
    -H "Content-Type: application/json" \
    -d '{"completed":true}' \
    "${KONG_PROXY}/todos/${TODO_ID}" 2>/dev/null || echo $'\n000')
  TOGGLE_STATUS=$(echo "$TOGGLE_RESP" | tail -1)
  TOGGLE_BODY=$(echo "$TOGGLE_RESP" | sed '$d')

  if [ "$TOGGLE_STATUS" = "200" ]; then
    IS_COMPLETED=$(echo "$TOGGLE_BODY" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    print(str(d.get('completed', False)).lower())
except:
    print('false')
" 2>/dev/null || echo "false")
    if [ "$IS_COMPLETED" = "true" ]; then
      log_pass "PUT /todos/:id → 200, completed=true"
    else
      log_fail "PUT /todos/:id → 200 but completed=${IS_COMPLETED}"
    fi
  else
    log_fail "PUT /todos/:id → ${TOGGLE_STATUS} (expected 200)"
  fi
else
  log_fail "Toggle completion skipped (no token or no todo ID)"
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# GROUP 5: Cleanup + Delete verification (2 checks)
# ═══════════════════════════════════════════════════════════════════════
echo "── Cleanup + Delete ───────────────────────────────────"

# Check 17: DELETE /todos/:id → 204
echo "→ Check 17: DELETE /todos/:id → 204"
if [[ "$ACCESS_TOKEN" != ERROR:* ]] && [ -n "$ACCESS_TOKEN" ] && [ -n "$TODO_ID" ]; then
  DEL_STATUS=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 \
    -X DELETE \
    -H "Authorization: Bearer ${ACCESS_TOKEN}" \
    "${KONG_PROXY}/todos/${TODO_ID}" 2>/dev/null || echo "000")
  if [ "$DEL_STATUS" = "204" ] || [ "$DEL_STATUS" = "200" ]; then
    log_pass "DELETE /todos/:id → ${DEL_STATUS}"
  else
    log_fail "DELETE /todos/:id → ${DEL_STATUS} (expected 204)"
  fi
else
  log_fail "DELETE skipped (no token or no todo ID)"
fi
echo ""

# Check 18: GET /todos → deleted todo no longer present
echo "→ Check 18: GET /todos → deleted todo no longer present"
if [[ "$ACCESS_TOKEN" != ERROR:* ]] && [ -n "$ACCESS_TOKEN" ]; then
  VERIFY_RESP=$(curl -s -w '\n%{http_code}' --connect-timeout 5 \
    -H "Authorization: Bearer ${ACCESS_TOKEN}" \
    "${KONG_PROXY}/todos" 2>/dev/null || echo $'\n000')
  VERIFY_STATUS=$(echo "$VERIFY_RESP" | tail -1)
  VERIFY_BODY=$(echo "$VERIFY_RESP" | sed '$d')

  if [ "$VERIFY_STATUS" = "200" ]; then
    STILL_PRESENT=$(echo "$VERIFY_BODY" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    for item in d:
        if item.get('id') == '${TODO_ID}':
            print('yes')
            break
    else:
        print('no')
except:
    print('no')
" 2>/dev/null || echo "no")
    if [ "$STILL_PRESENT" = "no" ]; then
      log_pass "GET /todos → deleted todo no longer present"
    else
      log_fail "GET /todos → deleted todo still present"
    fi
  else
    log_fail "GET /todos → ${VERIFY_STATUS} (expected 200)"
  fi
else
  log_fail "Verify deletion skipped (no valid token)"
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# GROUP 6: Keycloak Registration (1 check)
# ═══════════════════════════════════════════════════════════════════════
echo "── Keycloak Registration ──────────────────────────────"

# Check 19: Realm allows registration — verify via OIDC registration endpoint
echo "→ Check 19: Keycloak realm registration available"
REG_STATUS=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 \
  "${KEYCLOAK_BASE}/realms/todo-app/protocol/openid-connect/registrations?client_id=${CLIENT_ID}&redirect_uri=http://localhost:3000/api/auth/callback/keycloak" 2>/dev/null || echo "000")
if [ "$REG_STATUS" = "200" ] || [ "$REG_STATUS" = "302" ]; then
  log_pass "Keycloak registration endpoint reachable (${REG_STATUS})"
else
  # Fallback: check via admin API using internal container network
  REG_FALLBACK=$(docker compose run --rm --no-deps kong-jwt-init /bin/sh -c '
    ADMIN_TOKEN=$(curl -s -X POST "http://keycloak:8080/realms/master/protocol/openid-connect/token" \
      -d "client_id=admin-cli" -d "username=admin" -d "password=admin" -d "grant_type=password" \
      | sed -n "s/.*\"access_token\":\"\\([^\"]*\\)\".*/\\1/p")
    curl -sf -H "Authorization: Bearer $ADMIN_TOKEN" \
      "http://keycloak:8080/admin/realms/todo-app" 2>/dev/null \
      | grep -o "\"registrationAllowed\":[^,}]*" | head -1
  ' 2>/dev/null || echo "")
  if echo "$REG_FALLBACK" | grep -q "true"; then
    log_pass "Keycloak realm registrationAllowed=true (via admin API)"
  else
    log_fail "Keycloak registration not available (endpoint=${REG_STATUS}, admin=${REG_FALLBACK})"
  fi
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# GROUP 7: Reproducibility (2 checks)
# ═══════════════════════════════════════════════════════════════════════
echo "── Reproducibility (docker compose down + up) ─────────"

# Check 20: docker compose down exits 0
echo "→ Check 20: docker compose down → exit 0"
DOWN_OUTPUT=$(docker compose down 2>&1) && DOWN_EXIT=$? || DOWN_EXIT=$?
if [ "$DOWN_EXIT" -eq 0 ]; then
  log_pass "docker compose down → exit 0"
else
  log_fail "docker compose down → exit ${DOWN_EXIT}"
  echo "  └─ ${DOWN_OUTPUT}" | head -c 500 | sed 's/^/     /'
fi
echo ""

# Check 21: docker compose up -d + poll + re-run critical checks
echo "→ Check 21: docker compose up -d → full stack reproducible"
UP_OUTPUT=$(docker compose up -d 2>&1) && UP_EXIT=$? || UP_EXIT=$?
if [ "$UP_EXIT" -ne 0 ]; then
  log_fail "docker compose up -d → exit ${UP_EXIT}"
  echo "  └─ ${UP_OUTPUT}" | head -c 500 | sed 's/^/     /'
else
  # Poll for Keycloak OIDC discovery
  echo "  … polling Keycloak OIDC discovery"
  KC_READY=false
  elapsed=0
  while [ "$elapsed" -lt "$POLL_TIMEOUT" ]; do
    if curl -sf -o /dev/null --connect-timeout 5 "$KEYCLOAK_OIDC" 2>/dev/null; then
      KC_READY=true
      break
    fi
    sleep 5
    elapsed=$((elapsed + 5))
    echo "  … Keycloak OIDC (${elapsed}s)"
  done

  # Poll for Kong admin API
  KONG_READY=false
  elapsed=0
  while [ "$elapsed" -lt "$POLL_TIMEOUT" ]; do
    if curl -sf -o /dev/null --connect-timeout 5 "${KONG_ADMIN}/status" 2>/dev/null; then
      KONG_READY=true
      break
    fi
    sleep 5
    elapsed=$((elapsed + 5))
    echo "  … Kong admin (${elapsed}s)"
  done

  REPRO_OK=true
  if [ "$KC_READY" != "true" ]; then
    REPRO_OK=false
  fi
  if [ "$KONG_READY" != "true" ]; then
    REPRO_OK=false
  fi

  # Re-acquire JWT and quick CRUD round-trip
  if [ "$REPRO_OK" = "true" ]; then
    REPRO_TOKEN=$(curl -s --connect-timeout 10 \
      -X POST "${KEYCLOAK_TOKEN_URL}" \
      -d "client_id=${CLIENT_ID}" \
      -d "client_secret=${CLIENT_SECRET}" \
      -d "username=${TEST_USER}" \
      -d "password=${TEST_PASS}" \
      -d "grant_type=password" 2>/dev/null | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
    print(d.get("access_token", "ERROR:no_token"))
except:
    print("ERROR:parse_failed")
' 2>/dev/null || echo "ERROR:curl_failed")

    if [[ "$REPRO_TOKEN" != ERROR:* ]] && [ -n "$REPRO_TOKEN" ]; then
      # Quick CRUD: create + delete
      REPRO_CREATE=$(curl -s -w '\n%{http_code}' --connect-timeout 5 \
        -X POST \
        -H "Authorization: Bearer ${REPRO_TOKEN}" \
        -H "Content-Type: application/json" \
        -d '{"title":"repro-check"}' \
        "${KONG_PROXY}/todos" 2>/dev/null || echo $'\n000')
      REPRO_CREATE_STATUS=$(echo "$REPRO_CREATE" | tail -1)
      REPRO_CREATE_BODY=$(echo "$REPRO_CREATE" | sed '$d')
      REPRO_TODO_ID=$(echo "$REPRO_CREATE_BODY" | python3 -c "
import sys, json
try:
    print(json.loads(sys.stdin.read()).get('id', ''))
except:
    print('')
" 2>/dev/null || echo "")

      if [ "$REPRO_CREATE_STATUS" = "201" ] && [ -n "$REPRO_TODO_ID" ]; then
        # Cleanup
        curl -s -o /dev/null -X DELETE \
          -H "Authorization: Bearer ${REPRO_TOKEN}" \
          "${KONG_PROXY}/todos/${REPRO_TODO_ID}" 2>/dev/null || true
        log_pass "docker compose up -d → stack reproducible (JWT + CRUD OK)"
      else
        log_fail "Reproducibility: JWT acquired but CRUD failed (POST → ${REPRO_CREATE_STATUS})"
      fi
    else
      log_fail "Reproducibility: Keycloak/Kong up but JWT acquisition failed"
    fi
  else
    log_fail "Reproducibility: services not ready after polling (KC=${KC_READY}, Kong=${KONG_READY})"
  fi
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# Summary
# ═══════════════════════════════════════════════════════════════════════
echo "═══════════════════════════════════════════════════════"
echo " Results"
echo "═══════════════════════════════════════════════════════"
for r in "${RESULTS[@]}"; do
  echo "  $r"
done
echo ""
echo "  Passed: $PASS  |  Failed: $FAIL  |  Total: $((PASS + FAIL))"
echo "═══════════════════════════════════════════════════════"

if [ "$FAIL" -eq 0 ]; then
  echo "🎉 All ${PASS} checks passed!"
  exit 0
else
  echo "⚠️  ${FAIL} check(s) failed."
  exit 1
fi

# ═══════════════════════════════════════════════════════════════════════
# Manual Browser Verification (not automated)
# ═══════════════════════════════════════════════════════════════════════
#
# These steps require a human to exercise in the browser:
#
# 1.  Visit http://localhost:3000 → should redirect to /login
# 2.  Click "Sign in with Keycloak"
# 3.  Login with testuser / testpassword
# 4.  See /todos page (authenticated)
# 5.  Create a new todo item
# 6.  Toggle the todo's completion checkbox
# 7.  Edit the todo's title
# 8.  Delete the todo
# 9.  Sign out (click logout)
# 10. Visit http://localhost:3000/todos → redirected to /login
#
