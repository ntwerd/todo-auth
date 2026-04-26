#!/usr/bin/env bash
#
# verify-s01.sh — Integration verification for S01 infrastructure stack
#
# Checks that all containers are healthy, Keycloak is serving the todo-app
# realm, Kong has decK-synced services/routes, and all PostgreSQL instances
# accept connections.  Idempotent — safe to run multiple times.
#
set -euo pipefail

TIMEOUT="${TIMEOUT:-120}"
PASS=0
FAIL=0
RESULTS=()

# ── Helpers ────────────────────────────────────────────────────────────
check() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then
    RESULTS+=("✅ $label")
    ((PASS++))
    return 0
  else
    RESULTS+=("❌ $label")
    ((FAIL++))
    return 1
  fi
}

wait_for_healthy() {
  local elapsed=0
  while [ $elapsed -lt $TIMEOUT ]; do
    local unhealthy
    unhealthy=$(docker compose ps -a --format '{{.Service}} {{.Health}} {{.State}}' 2>/dev/null \
      | grep -v -E '(healthy|exited)' || true)
    if [ -z "$unhealthy" ]; then
      return 0
    fi
    sleep 5
    ((elapsed += 5))
  done
  echo "⚠️  Timed out waiting for containers after ${TIMEOUT}s"
  docker compose ps -a
  return 1
}

# ── Banner ─────────────────────────────────────────────────────────────
echo "═══════════════════════════════════════════════════"
echo " S01 Infrastructure Verification"
echo "═══════════════════════════════════════════════════"
echo ""

# ── 1. Container health ────────────────────────────────────────────────
echo "→ Waiting for all containers to reach target state..."
if wait_for_healthy; then
  echo "  All containers healthy/complete."
else
  echo "  Some containers failed to reach target state (continuing checks)."
fi
echo ""

# ── 2. Keycloak checks ────────────────────────────────────────────────
echo "→ Keycloak"

# Admin console (302 redirect → 200 with -L)
check "Admin console (http://localhost:8080/admin/)" \
  curl -sfL -o /dev/null http://localhost:8080/admin/

# Realm import verified via OIDC discovery
check "todo-app realm OIDC config" \
  curl -sf -o /dev/null http://localhost:8080/realms/todo-app/.well-known/openid-configuration
echo ""

# ── 3. Kong checks ────────────────────────────────────────────────────
echo "→ Kong Gateway"

check "Admin API status (http://localhost:8001/status)" \
  curl -sf -o /dev/null http://localhost:8001/status

SERVICES=$(curl -sf http://localhost:8001/services 2>/dev/null | jq '.data | length' 2>/dev/null || echo "0")
if [ "$SERVICES" -ge 1 ]; then
  check "Services count ≥ 1 ($SERVICES found)" true
else
  RESULTS+=("❌ Services count ≥ 1 (found $SERVICES)")
  ((FAIL++))
fi

ROUTES=$(curl -sf http://localhost:8001/routes 2>/dev/null | jq '.data | length' 2>/dev/null || echo "0")
if [ "$ROUTES" -ge 1 ]; then
  check "Routes count ≥ 1 ($ROUTES found)" true
else
  RESULTS+=("❌ Routes count ≥ 1 (found $ROUTES)")
  ((FAIL++))
fi
echo ""

# ── 4. PostgreSQL checks ──────────────────────────────────────────────
echo "→ PostgreSQL"

check "app-db accepting connections" \
  docker compose exec -T app-db pg_isready -U app_user -d todo_app

check "keycloak-db accepting connections" \
  docker compose exec -T keycloak-db pg_isready -U keycloak -d keycloak

check "kong-db accepting connections" \
  docker compose exec -T kong-db pg_isready -U kong -d kong
echo ""

# ── 5. decK sync verification ─────────────────────────────────────────
echo "→ decK init"
DECK_EXIT=$(docker compose ps -a deck-init --format '{{.State}}' 2>/dev/null | head -1)
if [ "$DECK_EXIT" = "exited" ]; then
  DECK_CODE=$(docker compose ps -a deck-init --format '{{.ExitCode}}' 2>/dev/null | head -1)
  if [ "$DECK_CODE" = "0" ]; then
    check "decK sync completed (exit 0)" true
  else
    RESULTS+=("❌ decK sync exit code $DECK_CODE")
    ((FAIL++))
  fi
else
  RESULTS+=("❌ decK container state: $DECK_EXIT")
  ((FAIL++))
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
