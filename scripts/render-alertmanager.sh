#!/usr/bin/env bash
# Render monitoring/alertmanager.yml dari template + monitoring/.env.
# Alertmanager tidak bisa membaca environment variable di dalam config,
# jadi nilai Telegram harus disubstitusi sebelum container start.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

ENV_FILE="monitoring/.env"
TMPL="monitoring/alertmanager.yml.tmpl"
OUT="monitoring/alertmanager.yml"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "File $ENV_FILE tidak ada. Salin dari monitoring/.env.example" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

if [[ -z "${TELEGRAM_BOT_TOKEN:-}" || -z "${TELEGRAM_CHAT_ID:-}" ]]; then
  # Tanpa kredensial, template mentah tidak valid (chat_id placeholder).
  # Tulis config minimal yang valid agar Alertmanager tetap bisa start.
  cat > "$OUT" <<'YAML'
global:
  resolve_timeout: 5m

route:
  receiver: default
  group_by: ["alertname", "severity"]

receivers:
  - name: default
YAML
  echo "TELEGRAM_BOT_TOKEN / TELEGRAM_CHAT_ID kosong di $ENV_FILE." >&2
  echo "Alertmanager ditulis tanpa notifikasi. Isi kredensial lalu jalankan ulang." >&2
  exit 0
fi

sed -e "s|__TELEGRAM_BOT_TOKEN__|${TELEGRAM_BOT_TOKEN}|" \
    -e "s|__TELEGRAM_CHAT_ID__|${TELEGRAM_CHAT_ID}|" \
    "$TMPL" > "$OUT"

chmod 600 "$OUT"
echo "Ditulis: $OUT (mode 600, berisi token bot)"
