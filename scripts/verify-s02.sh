#!/usr/bin/env bash
#
# verify-s02.sh — Integration verification for S02 Next.js BFF auth flow
#
# Validates that the Next.js BFF is wired correctly with Auth.js v5
# Keycloak provider: container is healthy, OIDC discovery works,
# Auth.js endpoints respond, route protection redirects unauthenticated
# users, and the login page is accessible.
#
# Requires `docker compose up -d` first.
#
set -euo pipefail

NEXT_URL="http://localhost:3000"
KEYCLOAK_BASE="http://localhost:8080"
KEYCLOAK_OIDC="${KEYCLOAK_BASE}/realms/todo-app/.well-known/openid-configuration"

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
echo " S02 Next.js BFF Auth Flow Verification"
echo "═══════════════════════════════════════════════════"
echo ""

# ── Check 1: next-app container is running ─────────────────────────
echo "→ Check 1: next-app container is running"
NEXT_STATE=$(docker compose ps next-app --format json 2>/dev/null \
  | python3 -c "
import sys, json
for line in sys.stdin:
    obj = json.loads(line)
    if isinstance(obj, list):
        for item in obj:
            print(item.get('Health', item.get('Status', 'unknown')))
    else:
        print(obj.get('Health', obj.get('Status', 'unknown')))
" 2>/dev/null | head -1 || echo "not_found")

if [ "$NEXT_STATE" = "healthy" ] || [ "$NEXT_STATE" = "running" ]; then
  log_pass "next-app container is ${NEXT_STATE}"
else
  log_fail "next-app container state: ${NEXT_STATE} (expected healthy/running)"
  echo "  └─ Logs:"
  docker compose logs next-app --tail 20 2>/dev/null | sed 's/^/     /'
fi
echo ""

# ── Check 2: Keycloak OIDC discovery ──────────────────────────────
echo "→ Check 2: Keycloak OIDC discovery endpoint"
OIDC_RESP=$(curl -sf --connect-timeout 5 "$KEYCLOAK_OIDC" 2>/dev/null || echo "")
if [ -n "$OIDC_RESP" ]; then
  HAS_TOKEN=$(echo "$OIDC_RESP" | python3 -c "
import sys, json
try:
    d = json.loads(sys.stdin.read())
    print('yes' if 'token_endpoint' in d and 'end_session_endpoint' in d else 'no')
except:
    print('no')
" 2>/dev/null || echo "no")

  if [ "$HAS_TOKEN" = "yes" ]; then
    log_pass "OIDC discovery has token_endpoint and end_session_endpoint"
  else
    log_fail "OIDC discovery missing required fields"
    echo "  └─ Response: ${OIDC_RESP}" | head -c 500 | sed 's/^/     /'
  fi
else
  log_fail "Keycloak OIDC discovery unreachable at ${KEYCLOAK_OIDC}"
fi
echo ""

# ── Check 3: Next.js responds ─────────────────────────────────────
echo "→ Check 3: Next.js responds on port 3000"
check "Next.js HTTP response (200 or redirect)" \
  curl -sf -o /dev/null --connect-timeout 5 "$NEXT_URL"
echo ""

# ── Check 4: Auth.js CSRF endpoint ────────────────────────────────
echo "→ Check 4: Auth.js CSRF endpoint"
CSRF_RESP=$(curl -sf --connect-timeout 5 "$NEXT_URL/api/auth/csrf" 2>/dev/null || echo "")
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
    log_fail "CSRF response missing csrfToken field"
    echo "  └─ Response: ${CSRF_RESP}" | head -c 300 | sed 's/^/     /'
  fi
else
  log_fail "Auth.js CSRF endpoint unreachable"
fi
echo ""

# ── Check 5: Auth.js providers lists keycloak ──────────────────────
echo "→ Check 5: Auth.js providers lists keycloak"
PROVIDERS_RESP=$(curl -sf --connect-timeout 5 "$NEXT_URL/api/auth/providers" 2>/dev/null || echo "")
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
    log_fail "keycloak not found in Auth.js providers"
    echo "  └─ Response: ${PROVIDERS_RESP}" | head -c 500 | sed 's/^/     /'
  fi
else
  log_fail "Auth.js providers endpoint unreachable"
fi
echo ""

# ── Check 6: Route protection — /dashboard redirects ──────────────
echo "→ Check 6: /dashboard redirects (307/302)"
DASH_STATUS=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 \
  "$NEXT_URL/dashboard" 2>/dev/null || echo "000")
if [ "$DASH_STATUS" = "307" ] || [ "$DASH_STATUS" = "302" ]; then
  log_pass "/dashboard returns ${DASH_STATUS} redirect"
else
  log_fail "/dashboard returns ${DASH_STATUS} (expected 307 or 302)"
fi
echo ""

# ── Check 7: Login page accessible ────────────────────────────────
echo "→ Check 7: Login page returns 200"
LOGIN_STATUS=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 \
  "$NEXT_URL/login" 2>/dev/null || echo "000")
if [ "$LOGIN_STATUS" = "200" ]; then
  log_pass "/login returns 200"
else
  log_fail "/login returns ${LOGIN_STATUS} (expected 200)"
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
