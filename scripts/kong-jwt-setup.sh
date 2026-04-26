#!/bin/sh
# Kong JWT Setup — configures Kong to validate Keycloak JWTs
# Runs as an init container after Keycloak and Kong are healthy.
# Uses curl to call Kong Admin API and Keycloak endpoints.

set -e

KEYCLOAK_URL="${KEYCLOAK_URL:-http://keycloak:8080}"
KONG_ADMIN_URL="${KONG_ADMIN_URL:-http://kong:8001}"
REALM="todo-app"
ISSUER_URL="http://localhost:8080/realms/${REALM}"

echo "[kong-jwt-init] Starting JWT configuration..."
echo "[kong-jwt-init] Keycloak URL: ${KEYCLOAK_URL}"
echo "[kong-jwt-init] Kong Admin URL: ${KONG_ADMIN_URL}"
echo "[kong-jwt-init] JWT Issuer (key): ${ISSUER_URL}"

# ── Step 1: Wait for Keycloak OIDC discovery endpoint ──────────────
echo "[kong-jwt-init] Waiting for Keycloak OIDC discovery endpoint..."
RETRIES=0
MAX_RETRIES=60
WAIT_INTERVAL=2

while [ ${RETRIES} -lt ${MAX_RETRIES} ]; do
  HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" \
    --connect-timeout 5 \
    "${KEYCLOAK_URL}/realms/${REALM}/.well-known/openid-configuration" 2>/dev/null) || true

  if [ "${HTTP_CODE}" = "200" ]; then
    echo "[kong-jwt-init] Keycloak OIDC discovery endpoint ready (attempt $((RETRIES + 1)))."
    break
  fi

  RETRIES=$((RETRIES + 1))
  echo "[kong-jwt-init] Not ready yet (HTTP ${HTTP_CODE:-N/A}), retry ${RETRIES}/${MAX_RETRIES}..."
  sleep ${WAIT_INTERVAL}
done

if [ ${RETRIES} -ge ${MAX_RETRIES} ]; then
  echo "[kong-jwt-init] ERROR: Keycloak OIDC discovery endpoint not ready after ${MAX_RETRIES} retries. Exiting."
  exit 1
fi

# ── Step 2: Fetch Keycloak RSA public key ──────────────────────────
echo "[kong-jwt-init] Fetching Keycloak realm public key..."
REALM_JSON=$(curl -sf --connect-timeout 5 \
  "${KEYCLOAK_URL}/realms/${REALM}")

if [ -z "${REALM_JSON}" ]; then
  echo "[kong-jwt-init] ERROR: Empty response from Keycloak realm endpoint. Exiting."
  exit 1
fi

PUBLIC_KEY=$(echo "${REALM_JSON}" | sed -n 's/.*"public_key"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')

if [ -z "${PUBLIC_KEY}" ]; then
  echo "[kong-jwt-init] ERROR: Could not extract public_key from realm response. Exiting."
  echo "[kong-jwt-init] Response was: ${REALM_JSON}" | head -c 500
  exit 1
fi

echo "[kong-jwt-init] Public key fetched successfully."

# Format as PEM with 64-char line wrapping
PEM_KEY=$(printf '%s\n' \
  "-----BEGIN PUBLIC KEY-----" \
  "$(echo "${PUBLIC_KEY}" | fold -w 64)" \
  "-----END PUBLIC KEY-----")

# ── Step 3: Wait for Kong Admin API ───────────────────────────────
echo "[kong-jwt-init] Waiting for Kong Admin API..."
KONG_RETRIES=0
KONG_MAX_RETRIES=30

while [ ${KONG_RETRIES} -lt ${KONG_MAX_RETRIES} ]; do
  HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" \
    --connect-timeout 5 \
    "${KONG_ADMIN_URL}" 2>/dev/null) || true

  if [ "${HTTP_CODE}" = "200" ]; then
    echo "[kong-jwt-init] Kong Admin API ready."
    break
  fi

  KONG_RETRIES=$((KONG_RETRIES + 1))
  echo "[kong-jwt-init] Kong not ready (HTTP ${HTTP_CODE:-N/A}), retry ${KONG_RETRIES}/${KONG_MAX_RETRIES}..."
  sleep 2
done

if [ ${KONG_RETRIES} -ge ${KONG_MAX_RETRIES} ]; then
  echo "[kong-jwt-init] ERROR: Kong Admin API not ready. Exiting."
  exit 1
fi

# ── Step 4: Create Kong consumer (idempotent) ─────────────────────
echo "[kong-jwt-init] Creating Kong consumer 'keycloak-issuer'..."
CONSUMER_USERNAME="keycloak-issuer"

# Delete existing consumer if present (idempotent)
curl -sf --connect-timeout 5 \
  -X DELETE \
  "${KONG_ADMIN_URL}/consumers/${CONSUMER_USERNAME}" 2>/dev/null || true

# Create consumer
CONSUMER_RESP=$(curl -sf --connect-timeout 5 \
  -X POST \
  "${KONG_ADMIN_URL}/consumers" \
  --data-urlencode "username=${CONSUMER_USERNAME}" 2>&1)

if [ $? -ne 0 ]; then
  echo "[kong-jwt-init] ERROR: Failed to create Kong consumer. Response: ${CONSUMER_RESP}"
  exit 1
fi
echo "[kong-jwt-init] Consumer '${CONSUMER_USERNAME}' created."

# ── Step 5: Create JWT credential for the consumer ─────────────────
echo "[kong-jwt-init] Creating JWT credential..."
JWT_RESP=$(curl -sf --connect-timeout 5 \
  -X POST \
  "${KONG_ADMIN_URL}/consumers/${CONSUMER_USERNAME}/jwt" \
  --data-urlencode "algorithm=RS256" \
  --data-urlencode "key=${ISSUER_URL}" \
  --data-urlencode "rsa_public_key=${PEM_KEY}" 2>&1)

if [ $? -ne 0 ]; then
  echo "[kong-jwt-init] ERROR: Failed to create JWT credential. Response: ${JWT_RESP}"
  exit 1
fi
echo "[kong-jwt-init] JWT credential created (iss=${ISSUER_URL})."

# ── Step 6: Create jwt plugin on todo-api service ──────────────────
echo "[kong-jwt-init] Configuring jwt plugin on todo-api service..."

# Delete existing jwt plugin if present (idempotent)
# Note: Kong 3.9's ?name= filter returns unrelated plugins when no match exists.
# We fetch all plugins and verify the name field matches before deleting.
ALL_PLUGINS=$(curl -sf --connect-timeout 5 \
  "${KONG_ADMIN_URL}/services/todo-api/plugins" 2>/dev/null || echo '{"data":[]}')

# Extract plugin ID where name=jwt. Split JSON objects by },{ and grep for the name.
JWT_PLUGIN_ID=$(echo "${ALL_PLUGINS}" | sed 's/},{/}\n{/g' | grep '"name":"jwt"' | grep -o '"id":"[^"]*"' | head -1 | sed 's/"id":"//;s/"//')

# If awk approach didn't find it, the plugin doesn't exist — that's fine
if [ -n "${JWT_PLUGIN_ID}" ]; then
  curl -sf --connect-timeout 5 \
    -X DELETE \
    "${KONG_ADMIN_URL}/plugins/${JWT_PLUGIN_ID}" 2>/dev/null || true
  echo "[kong-jwt-init] Removed existing jwt plugin (${JWT_PLUGIN_ID})."
fi

JWT_PLUGIN_RESP=$(curl -sf --connect-timeout 5 \
  -X POST \
  "${KONG_ADMIN_URL}/services/todo-api/plugins" \
  --data-urlencode "name=jwt" \
  --data-urlencode "config.claims_to_verify[1]=exp" \
  --data-urlencode "config.key_claim_name=iss" 2>&1)

if [ $? -ne 0 ]; then
  echo "[kong-jwt-init] ERROR: Failed to create jwt plugin. Response: ${JWT_PLUGIN_RESP}"
  exit 1
fi
echo "[kong-jwt-init] JWT plugin configured."

# ── Step 7: Create post-function plugin for X-Authenticated-User header ─
echo "[kong-jwt-init] Configuring post-function plugin on todo-api service..."

# Delete existing post-function plugin if present (idempotent)
# Re-fetch all plugins (state changed after step 6)
ALL_PLUGINS=$(curl -sf --connect-timeout 5 \
  "${KONG_ADMIN_URL}/services/todo-api/plugins" 2>/dev/null || echo '{"data":[]}')

PF_PLUGIN_ID=$(echo "${ALL_PLUGINS}" | sed 's/},{/}\n{/g' | grep '"name":"post-function"' | grep -o '"id":"[^"]*"' | head -1 | sed 's/"id":"//;s/"//')

if [ -n "${PF_PLUGIN_ID}" ]; then
  curl -sf --connect-timeout 5 \
    -X DELETE \
    "${KONG_ADMIN_URL}/plugins/${PF_PLUGIN_ID}" 2>/dev/null || true
  echo "[kong-jwt-init] Removed existing post-function plugin (${PF_PLUGIN_ID})."
fi

# Lua code for extracting preferred_username from JWT payload
LUA_CODE='local auth = kong.request.get_header('\''Authorization'\'')
if auth then
  local token = auth:match('\''Bearer%s+(.+)'\'')
  if token then
    local parts = {}
    for p in token:gmatch('\''[^%.]+'\'') do parts[#parts+1] = p end
    if parts[2] then
      local b64 = parts[2]:gsub('\''-'\'','\''+'\''):gsub('\''_'\'','\''/'\'')
      local pad = #b64 % 4
      if pad > 0 then b64 = b64 .. string.rep('\''='\'', 4 - pad) end
      local json_str = ngx.decode_base64(b64)
      if json_str then
        local username = json_str:match('\''"preferred_username":%s*"([^"]+)"'\'')
        if username then
          kong.service.request.set_header('\''X-Authenticated-User'\'', username)
        end
      end
    end
  end
end'

PF_PLUGIN_RESP=$(curl -sf --connect-timeout 5 \
  -X POST \
  "${KONG_ADMIN_URL}/services/todo-api/plugins" \
  --data-urlencode "name=post-function" \
  --data-urlencode "config.access=${LUA_CODE}" 2>&1)

if [ $? -ne 0 ]; then
  echo "[kong-jwt-init] ERROR: Failed to create post-function plugin. Response: ${PF_PLUGIN_RESP}"
  exit 1
fi
echo "[kong-jwt-init] Post-function plugin configured."

echo "[kong-jwt-init] ✅ JWT validation setup complete."
echo "[kong-jwt-init] Consumer: ${CONSUMER_USERNAME}"
echo "[kong-jwt-init] JWT issuer key: ${ISSUER_URL}"
echo "[kong-jwt-init] Plugins: jwt (verify exp + iss), post-function (inject X-Authenticated-User)"
