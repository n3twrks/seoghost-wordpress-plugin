#!/usr/bin/env bash
# WordPress local de test (Playground : WordPress + SQLite dans Node, sans Docker).
# Monte le plugin du repo et les helpers de test. http://127.0.0.1:9400 (admin connecté).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$ROOT/dev/playground/out"
exec npx @wp-playground/cli@latest server \
  --port=9400 \
  --mount="$ROOT/seoghost-connector:/wordpress/wp-content/plugins/seoghost-connector" \
  --mount="$ROOT/dev/mu-plugins:/wordpress/wp-content/mu-plugins" \
  --mount="$ROOT/dev/playground/out:/wordpress/wp-content/dev-out" \
  --blueprint="$ROOT/dev/playground/blueprint.json"
