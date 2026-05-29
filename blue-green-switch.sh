#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════
#  blue-green-switch.sh
#  Waits for GREEN to be healthy, then flips nginx to it.
# ═══════════════════════════════════════════════════════
set -euo pipefail

GREEN_URL="http://localhost:8082/health/ready"
NGINX_CONF="./blue-green/nginx.conf"

echo ""
echo "╔══════════════════════════════════════════╗"
echo "║   Blue-Green Cutover Script              ║"
echo "╚══════════════════════════════════════════╝"
echo ""

# ── Step 1: Poll green until it's ready ─────────────────
echo "⏳  Waiting for GREEN (v2.0) to become healthy..."
RETRIES=20
for i in $(seq 1 $RETRIES); do
  STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$GREEN_URL" 2>/dev/null || echo "000")
  if [ "$STATUS" = "200" ]; then
    echo "✅  GREEN is healthy! (attempt $i/$RETRIES)"
    break
  fi
  echo "   attempt $i/$RETRIES — HTTP $STATUS — retrying in 3s..."
  sleep 3
  if [ $i -eq $RETRIES ]; then
    echo "❌  GREEN never became healthy. Aborting — BLUE stays live."
    exit 1
  fi
done

# ── Step 2: Flip nginx upstream ──────────────────────────
echo ""
echo "🔀  Switching nginx upstream: BLUE → GREEN..."
# Comment out blue, uncomment green
sed -i \
  -e 's|^\s*server app-blue:8080;|        # server app-blue:8080;  # ← switched off|' \
  -e 's|^\s*# server app-green:8080;.*|        server app-green:8080;  # ← GREEN is now live|' \
  "$NGINX_CONF"

# ── Step 3: Reload nginx (zero downtime — no dropped connections) ─
docker-compose -f docker-compose.blue-green.yml exec nginx nginx -s reload
echo "✅  nginx reloaded — GREEN is now live!"

# ── Step 4: Verify ──────────────────────────────────────
echo ""
echo "🔍  Verifying traffic hits GREEN..."
sleep 1
RESPONSE=$(curl -s http://localhost/ 2>/dev/null || echo '{"error":"unreachable"}')
echo "   Response: $RESPONSE"

echo ""
echo "🎉  Cutover complete!"
echo "   ✔ GREEN (v2.0) is live on port 80"
echo "   ✔ BLUE (v1.0) is still running on port 8081 as instant rollback"
echo ""
echo "   To rollback: re-run this script in reverse, or:"
echo "   docker-compose -f docker-compose.blue-green.yml exec nginx nginx -s reload"
