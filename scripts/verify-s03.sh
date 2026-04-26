#!/usr/bin/env bash
#
# verify-s03.sh — Integration verification for S03 NestJS Todo CRUD API
#
# Exercises full CRUD cycle + negative tests against the running Docker
# container.  Requires `docker compose up -d` first.
#
set -euo pipefail

BASE_URL="http://localhost:3001"
AUTH_HEADER="X-Authenticated-User: test-user"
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
    local health
    health=$(docker compose ps nest-api --format '{{.Health}}' 2>/dev/null | head -1)
    if [ "$health" = "healthy" ]; then
      return 0
    fi
    sleep 5
    ((elapsed += 5))
  done
  echo "⚠️  Timed out waiting for nest-api after ${TIMEOUT}s"
  docker compose ps nest-api
  return 1
}

# ── Banner ─────────────────────────────────────────────────────────────
echo "═══════════════════════════════════════════════════"
echo " S03 NestJS Todo API Verification"
echo "═══════════════════════════════════════════════════"
echo ""

# ── 1. Container health ────────────────────────────────────────────────
echo "→ Waiting for nest-api to be healthy..."
if wait_for_healthy; then
  echo "  nest-api is healthy."
else
  echo "  nest-api failed to become healthy (continuing checks)."
fi
echo ""

# ── 2. Check: GET /todos returns empty list ────────────────────────────
echo "→ Check 1: GET /todos returns empty list"
STATUS=$(curl -sf -o /tmp/s03-list.json -w '%{http_code}' -H "$AUTH_HEADER" "$BASE_URL/todos" 2>/dev/null || echo "000")
BODY=$(cat /tmp/s03-list.json 2>/dev/null || echo "[]")
if [ "$STATUS" = "200" ] && [ "$BODY" = "[]" ]; then
  RESULTS+=("✅ GET /todos → 200 with empty array")
  ((PASS++))
else
  RESULTS+=("❌ GET /todos → $STATUS (expected 200 with [])")
  ((FAIL++))
fi

# ── 3. Check: POST /todos creates a todo ───────────────────────────────
echo "→ Check 2: POST /todos creates a todo"
STATUS=$(curl -sf -o /tmp/s03-create.json -w '%{http_code}' \
  -X POST -H "$AUTH_HEADER" -H "Content-Type: application/json" \
  -d '{"title":"Integration test todo"}' \
  "$BASE_URL/todos" 2>/dev/null || echo "000")
TODO_ID=$(jq -r '.id // empty' /tmp/s03-create.json 2>/dev/null || echo "")
HAS_USER_ID=$(jq -r '.userId // empty' /tmp/s03-create.json 2>/dev/null || echo "")
IS_COMPLETED=$(jq -r '.completed // empty' /tmp/s03-create.json 2>/dev/null || echo "")
if [ "$STATUS" = "201" ] && [ -n "$TODO_ID" ] && [ "$HAS_USER_ID" = "test-user" ] && [ "$IS_COMPLETED" = "false" ]; then
  RESULTS+=("✅ POST /todos → 201 with id, userId, completed=false")
  ((PASS++))
else
  RESULTS+=("❌ POST /todos → $STATUS (expected 201 with id/userId/completed)")
  ((FAIL++))
fi

# ── 4. Check: GET /todos returns the created todo ──────────────────────
echo "→ Check 3: GET /todos returns array with created todo"
STATUS=$(curl -sf -o /tmp/s03-list2.json -w '%{http_code}' -H "$AUTH_HEADER" "$BASE_URL/todos" 2>/dev/null || echo "000")
COUNT=$(jq '. | length' /tmp/s03-list2.json 2>/dev/null || echo "0")
FIRST_TITLE=$(jq -r '.[0].title // empty' /tmp/s03-list2.json 2>/dev/null || echo "")
if [ "$STATUS" = "200" ] && [ "$COUNT" -ge 1 ] && [ "$FIRST_TITLE" = "Integration test todo" ]; then
  RESULTS+=("✅ GET /todos → 200 with created todo in array")
  ((PASS++))
else
  RESULTS+=("❌ GET /todos → $STATUS count=$COUNT (expected ≥1 with title)")
  ((FAIL++))
fi

# ── 5. Check: PUT /todos/:id updates title and completed ───────────────
echo "→ Check 4: PUT /todos/:id updates title and completed"
if [ -n "$TODO_ID" ]; then
  STATUS=$(curl -sf -o /tmp/s03-update.json -w '%{http_code}' \
    -X PUT -H "$AUTH_HEADER" -H "Content-Type: application/json" \
    -d '{"title":"Updated title","completed":true}' \
    "$BASE_URL/todos/$TODO_ID" 2>/dev/null || echo "000")
  UPD_TITLE=$(jq -r '.title // empty' /tmp/s03-update.json 2>/dev/null || echo "")
  UPD_COMP=$(jq -r '.completed // empty' /tmp/s03-update.json 2>/dev/null || echo "")
  if [ "$STATUS" = "200" ] && [ "$UPD_TITLE" = "Updated title" ] && [ "$UPD_COMP" = "true" ]; then
    RESULTS+=("✅ PUT /todos/:id → 200 with updated title & completed=true")
    ((PASS++))
  else
    RESULTS+=("❌ PUT /todos/:id → $STATUS (expected 200 with updated fields)")
    ((FAIL++))
  fi
else
  RESULTS+=("❌ PUT /todos/:id — skipped (no todo ID from create)")
  ((FAIL++))
fi

# ── 6. Check: DELETE /todos/:id ────────────────────────────────────────
echo "→ Check 5: DELETE /todos/:id → 204"
if [ -n "$TODO_ID" ]; then
  STATUS=$(curl -sf -o /dev/null -w '%{http_code}' \
    -X DELETE -H "$AUTH_HEADER" \
    "$BASE_URL/todos/$TODO_ID" 2>/dev/null || echo "000")
  if [ "$STATUS" = "204" ]; then
    RESULTS+=("✅ DELETE /todos/:id → 204")
    ((PASS++))
  else
    RESULTS+=("❌ DELETE /todos/:id → $STATUS (expected 204)")
    ((FAIL++))
  fi
else
  RESULTS+=("❌ DELETE /todos/:id — skipped (no todo ID)")
  ((FAIL++))
fi

# ── 7. Check: GET /todos returns empty again ───────────────────────────
echo "→ Check 6: GET /todos returns empty after delete"
STATUS=$(curl -sf -o /tmp/s03-list3.json -w '%{http_code}' -H "$AUTH_HEADER" "$BASE_URL/todos" 2>/dev/null || echo "000")
BODY=$(cat /tmp/s03-list3.json 2>/dev/null || echo "[]")
if [ "$STATUS" = "200" ] && [ "$BODY" = "[]" ]; then
  RESULTS+=("✅ GET /todos → 200 with empty array after delete")
  ((PASS++))
else
  RESULTS+=("❌ GET /todos after delete → $STATUS (expected 200 with [])")
  ((FAIL++))
fi

# ── 8. Check: POST with empty body → 422 ──────────────────────────────
echo "→ Check 7: POST with empty body → 422"
STATUS=$(curl -sf -o /dev/null -w '%{http_code}' \
  -X POST -H "$AUTH_HEADER" -H "Content-Type: application/json" \
  -d '{}' \
  "$BASE_URL/todos" 2>/dev/null || echo "000")
if [ "$STATUS" = "422" ] || [ "$STATUS" = "400" ]; then
  RESULTS+=("✅ POST {} → $STATUS (validation error)")
  ((PASS++))
else
  RESULTS+=("❌ POST {} → $STATUS (expected 422 or 400)")
  ((FAIL++))
fi

# ── 9. Check: POST with missing title → 422 ────────────────────────────
echo "→ Check 8: POST with missing title → 422"
STATUS=$(curl -sf -o /dev/null -w '%{http_code}' \
  -X POST -H "$AUTH_HEADER" -H "Content-Type: application/json" \
  -d '{"extra":"field"}' \
  "$BASE_URL/todos" 2>/dev/null || echo "000")
if [ "$STATUS" = "422" ] || [ "$STATUS" = "400" ]; then
  RESULTS+=("✅ POST {extra:field} → $STATUS (validation error)")
  ((PASS++))
else
  RESULTS+=("❌ POST {extra:field} → $STATUS (expected 422 or 400)")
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

# Cleanup temp files
rm -f /tmp/s03-*.json

if [ "$FAIL" -eq 0 ]; then
  echo "🎉 All checks passed!"
  exit 0
else
  echo "⚠️  Some checks failed."
  exit 1
fi
