#!/usr/bin/env bash
# Builds the web version of the app (https://myritmio.com/video/) into infra/site/video/.
# Run on the VPS after `git pull`, as the user that owns /opt/framework:
#
#   ./infra/scripts/build-web.sh
#
# Uses a throwaway Node 22 container, so Node doesn't need to be installed.
# Only DOMAIN and ANON_KEY are read from infra/.env (both are public: they ship in the app too).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENV_FILE="$ROOT/infra/.env"
OUT="$ROOT/infra/site/video"

read_env() { grep -E "^$1=" "$ENV_FILE" | tail -1 | cut -d= -f2- | tr -d '"'"'"; }
DOMAIN="$(read_env DOMAIN)"
ANON_KEY="$(read_env ANON_KEY)"
if [[ -z "$DOMAIN" || -z "$ANON_KEY" ]]; then
  echo "DOMAIN or ANON_KEY missing in infra/.env" >&2
  exit 1
fi

echo "Building the web app for https://$DOMAIN ..."
docker run --rm \
  -u "$(id -u):$(id -g)" \
  -e HOME=/tmp \
  -e EXPO_PUBLIC_API_URL="https://$DOMAIN" \
  -e EXPO_PUBLIC_ANON_KEY="$ANON_KEY" \
  -e EXPO_NO_TELEMETRY=1 \
  -v "$ROOT/mobile":/app -w /app \
  node:22 sh -c "npm ci --no-audit --no-fund --ignore-scripts && npx expo export --platform web --output-dir /tmp/web && rm -rf /app/dist-web && cp -r /tmp/web /app/dist-web"

rm -rf "$OUT.new"
mv "$ROOT/mobile/dist-web" "$OUT.new"
rm -rf "$OUT.old"
[[ -d "$OUT" ]] && mv "$OUT" "$OUT.old"
mv "$OUT.new" "$OUT"
rm -rf "$OUT.old"
echo "Done: $OUT  ->  https://myritmio.com/video/"
