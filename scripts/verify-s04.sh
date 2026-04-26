#!/usr/bin/env bash
#
# verify-s04.sh — Integration verification for S04 Kong JWT validation
#
# Validates the complete JWT flow: unauthenticated requests return 401,
# invalid JWTs return 401, valid JWTs proxy to NestJS and return data,
# and the JWT contains the expected user identity claims.
#
# Requires `docker compose up -d` first.
#
set -euo pipefail

KONG_PROXY="http://localhost:8000"
KONG_ADMIN="http://localhost:8001"
KEYCLOAK_BASE="http://localhost:8080"
KEYCLOAK_TOKEN_URL="${KEYCLOAK_BASE}/realms/todo-app/protocol/openid-connect/token"

REALM="todo-app"
CLIENT_ID="todo-app"
CLIENT_SECRET="CHANGEME"
TEST_USER="testuser"
TEST_PASS="testpassword"

PASS=0
FAIL=0
RESULTS=()

# ── Helpers ────────────────────────────────────────────────────────────
check() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then
    RESULTS+=("✅ $label")
    PASS=$((PASS + 1))
    return 0
  else
    RESULTS+=("❌ $label")
    FAIL=$((FAIL + 1))
    return 1
  fi
}

log_pass() {
  RESULTS+=("✅ $1")
  PASS=$((PASS + 1))
}

log_fail() {
  RESULTS+=("❌ $1")
  FAIL=$((FAIL + 1))
}

# ── Banner ─────────────────────────────────────────────────────────────
echo "═══════════════════════════════════════════════════"
echo " S04 Kong JWT Validation Verification"
echo "═══════════════════════════════════════════════════"
echo ""

# ── Check 1: kong-jwt-init container exited 0 ──────────────────────
echo "→ Check 1: kong-jwt-init container exited with code 0"
INIT_STATE=$(docker compose ps kong-jwt-init --format json 2>/dev/null | python3 -c "
import sys, json
for line in sys.stdin:
    obj = json.loads(line)
    # docker compose ps --format json may yield one object or a list
    if isinstance(obj, list):
        for item in obj:
            print(item.get('Health', item.get('Status', 'unknown')))
    else:
        print(obj.get('Health', obj.get('Status', 'unknown')))
" 2>/dev/null | head -1 || echo "not_found")

# Try exit code directly
EXIT_CODE=$(docker inspect kong-jwt-init --format '{{.State.ExitCode}}' 2>/dev/null || echo "missing")

if [ "$EXIT_CODE" = "0" ]; then
  log_pass "kong-jwt-init container exited 0"
else
  log_fail "kong-jwt-init container exit code: ${EXIT_CODE} (expected 0)"
  echo "  └─ Logs:"
  docker compose logs kong-jwt-init 2>/dev/null | tail -20 | sed 's/^/     /'
fi
echo ""

# ── Check 2: Unauthenticated request returns 401 ───────────────────
echo "→ Check 2: Unauthenticated request returns 401"
STATUS=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 \
  "${KONG_PROXY}/todos" 2>/dev/null || echo "000")
if [ "$STATUS" = "401" ]; then
  log_pass "Unauthenticated request → 401"
else
  log_fail "Unauthenticated request → ${STATUS} (expected 401)"
fi
echo ""

# ── Check 3: Invalid JWT returns 401 ───────────────────────────────
echo "→ Check 3: Invalid JWT returns 401"
STATUS=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 \
  -H 'Authorization: Bearer invalid.jwt.token' \
  "${KONG_PROXY}/todos" 2>/dev/null || echo "000")
if [ "$STATUS" = "401" ]; then
  log_pass "Invalid JWT → 401"
else
  log_fail "Invalid JWT → ${STATUS} (expected 401)"
fi
echo ""

# ── Check 4: Obtain valid JWT from Keycloak ────────────────────────
echo "→ Check 4: Obtain valid JWT from Keycloak (ROPC grant)"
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

# ── Check 5: JWT contains preferred_username claim ─────────────────
echo "→ Check 5: JWT contains preferred_username claim"
if [[ "$ACCESS_TOKEN" != ERROR:* ]] && [ -n "$ACCESS_TOKEN" ]; then
  JWT_PAYLOAD=$(echo "$ACCESS_TOKEN" | python3 -c '
import sys, base64, json
token = sys.stdin.read().strip()
parts = token.split(".")
if len(parts) < 2:
    print("ERROR:bad_token_format")
    sys.exit(0)
b64 = parts[1]
# Add padding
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
u = d.get('preferred_username', '')
print(u)
" 2>/dev/null || echo "")

    if [ "$HAS_USERNAME" = "$TEST_USER" ]; then
      log_pass "JWT contains preferred_username=${TEST_USER}"
    else
      log_fail "JWT preferred_username='${HAS_USERNAME}' (expected '${TEST_USER}')"
      echo "  └─ JWT payload: ${JWT_PAYLOAD}" | head -c 500 | sed 's/^/     /'
    fi
  else
    log_fail "Failed to decode JWT payload: ${JWT_PAYLOAD}"
  fi
else
  log_fail "JWT claim check skipped (no valid token)"
fi
echo ""

# ── Check 6: Valid JWT proxies to NestJS and returns data ──────────
echo "→ Check 6: Valid JWT proxies to NestJS → 200 with JSON array"
if [[ "$ACCESS_TOKEN" != ERROR:* ]] && [ -n "$ACCESS_TOKEN" ]; then
  RESP=$(curl -s -w '\n%{http_code}' --connect-timeout 5 \
    -H "Authorization: Bearer ${ACCESS_TOKEN}" \
    "${KONG_PROXY}/todos" 2>/dev/null || echo $'\n000')
  STATUS=$(echo "$RESP" | tail -1)
  BODY=$(echo "$RESP" | sed '$d')

  if [ "$STATUS" = "200" ]; then
    # Verify it's a JSON array
    IS_ARRAY=$(echo "$BODY" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    print('yes' if isinstance(d, list) else 'no')
except:
    print('no')
" 2>/dev/null || echo "no")

    if [ "$IS_ARRAY" = "yes" ]; then
      log_pass "Valid JWT → 200 with JSON array"
    else
      log_fail "Valid JWT → 200 but response is not a JSON array: ${BODY}" | head -c 300
    fi
  else
    log_fail "Valid JWT → ${STATUS} (expected 200)"
    echo "  └─ Response body: ${BODY}" | head -c 500 | sed 's/^/     /'
  fi
else
  log_fail "Proxy check skipped (no valid token)"
fi
echo ""

# ── Check 7: X-Authenticated-User header injection + user-scoped data ─
echo "→ Check 7: X-Authenticated-User header injection (user-scoped data)"
if [[ "$ACCESS_TOKEN" != ERROR:* ]] && [ -n "$ACCESS_TOKEN" ]; then
  # Create a todo via Kong proxy with the valid JWT
  CREATE_RESP=$(curl -s -w '\n%{http_code}' --connect-timeout 5 \
    -X POST \
    -H "Authorization: Bearer ${ACCESS_TOKEN}" \
    -H "Content-Type: application/json" \
    -d '{"title":"verify-s04-test"}' \
    "${KONG_PROXY}/todos" 2>/dev/null || echo $'\n000')
  CREATE_STATUS=$(echo "$CREATE_RESP" | tail -1)
  CREATE_BODY=$(echo "$CREATE_RESP" | sed '$d')

  TODO_ID=""
  if [ "$CREATE_STATUS" = "201" ]; then
    TODO_ID=$(echo "$CREATE_BODY" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    print(d.get('id', ''))
except:
    print('')
" 2>/dev/null || echo "")
  fi

  # Fetch todos and verify userId
  FETCH_RESP=$(curl -s -w '\n%{http_code}' --connect-timeout 5 \
    -H "Authorization: Bearer ${ACCESS_TOKEN}" \
    "${KONG_PROXY}/todos" 2>/dev/null || echo $'\n000')
  FETCH_STATUS=$(echo "$FETCH_RESP" | tail -1)
  FETCH_BODY=$(echo "$FETCH_RESP" | sed '$d')

  HAS_USER_SCOPE=""
  if [ "$FETCH_STATUS" = "200" ]; then
    HAS_USER_SCOPE=$(echo "$FETCH_BODY" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    for item in d:
        if item.get('title') == 'verify-s04-test' and item.get('userId') == '${TEST_USER}':
            print('yes')
            break
    else:
        print('no')
except:
    print('no')
" 2>/dev/null || echo "no")
  fi

  if [ "$HAS_USER_SCOPE" = "yes" ]; then
    log_pass "X-Authenticated-User injected — todo has userId=${TEST_USER}"
  else
    log_fail "X-Authenticated-User check failed (create=${CREATE_STATUS}, fetch=${FETCH_STATUS}, userScope=${HAS_USER_SCOPE})"
    echo "  └─ Create body: ${CREATE_BODY}" | head -c 300 | sed 's/^/     /'
    echo "  └─ Fetch body: ${FETCH_BODY}" | head -c 500 | sed 's/^/     /'
  fi

  # ── Check 8: Cleanup test data ────────────────────────────────────
  echo "→ Check 8: Cleanup test todo"
  if [ -n "$TODO_ID" ]; then
    DEL_STATUS=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 \
      -X DELETE \
      -H "Authorization: Bearer ${ACCESS_TOKEN}" \
      "${KONG_PROXY}/todos/${TODO_ID}" 2>/dev/null || echo "000")
    if [ "$DEL_STATUS" = "204" ] || [ "$DEL_STATUS" = "200" ]; then
      log_pass "Test todo deleted (${DEL_STATUS})"
    else
      log_fail "Failed to delete test todo → ${DEL_STATUS} (id=${TODO_ID})"
    fi
  else
    log_fail "Cleanup skipped (no todo ID — create may have failed)"
  fi
else
  log_fail "User scope check skipped (no valid token)"
  log_fail "Cleanup skipped (no valid token)"
fi
echo ""

# ── Summary ────────────────────────────────────────────────────────────
echo "═══════════════════════════════════════════════════"
echo " Results"
echo "═══════════════════════════════════════════════════"
for r in "${RESULTS[@]}"; do
  echo "  $r"
done
echo ""
echo "  Passed: $PASS  |  Failed: $FAIL"
echo "═══════════════════════════════════════════════════"

if [ "$FAIL" -eq 0 ]; then
  echo "🎉 All checks passed!"
  exit 0
else
  echo "⚠️  Some checks failed."
  exit 1
fi
