#!/usr/bin/env bash
# Deploy bertahap dengan rollback otomatis bila health check gagal.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

COMPOSE_FILES=(-f docker-compose.yml -f deploy/docker-compose.prod.yml)
ENV_FILE="deploy/.env.prod"
SERVICES=(backend frontend)
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-180}"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "File $ENV_FILE tidak ada. Salin dari deploy/.env.prod.example" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

if [[ -z "${DOMAIN:-}" || -z "${ACME_EMAIL:-}" ]]; then
  echo "DOMAIN dan ACME_EMAIL wajib diisi di $ENV_FILE" >&2
  exit 1
fi

compose() { docker compose --env-file "$ENV_FILE" "${COMPOSE_FILES[@]}" "$@"; }

wait_healthy() {
  local deadline=$((SECONDS + HEALTH_TIMEOUT)) unhealthy
  while (( SECONDS < deadline )); do
    unhealthy="$(compose ps --format '{{.Service}} {{.Health}}' \
      | awk '$2 != "" && $2 != "healthy" {print $1}')"
    if [[ -z "$unhealthy" ]]; then
      return 0
    fi
    sleep 5
  done
  echo "Service belum sehat: $unhealthy" >&2
  return 1
}

echo "[1/6] Validasi konfigurasi"
compose config --quiet
echo "  OK"

echo "[2/6] Cek image terakhir yang terbukti sehat (:last-good)"
ROLLBACK_OK=1
for svc in "${SERVICES[@]}"; do
  if docker image inspect "rag-datastorytelling-$svc:last-good" >/dev/null 2>&1; then
    echo "  $svc: tersedia"
  else
    echo "  $svc: belum ada, rollback tidak tersedia"
    ROLLBACK_OK=0
  fi
done

echo "[3/6] Build"
compose build

echo "[4/6] Naikkan stack"
# `up -d` bisa gagal lebih awal karena depends_on: service_healthy.
# Kegagalan itu bukan alasan berhenti — rollback di bawah yang menangani.
UP_FAILED=0
compose up -d --remove-orphans || UP_FAILED=1

echo "[5/6] Tunggu sehat (maks ${HEALTH_TIMEOUT}s)"
if (( UP_FAILED == 0 )) && wait_healthy; then
  echo "  semua service healthy"
  echo "[6/6] Tandai image ini sebagai :last-good"
  for svc in "${SERVICES[@]}"; do
    docker tag "rag-datastorytelling-$svc:latest" "rag-datastorytelling-$svc:last-good"
    echo "  $svc: :last-good diperbarui"
  done
  echo ""
  echo "Selesai."
  echo "  curl -I https://$DOMAIN"
  echo "  curl -s https://$DOMAIN/api/ingests | head -c 200"
  exit 0
fi

echo "" >&2
echo "--- status ---" >&2
compose ps >&2
echo "--- log terakhir ---" >&2
compose logs --tail=40 >&2

if (( ROLLBACK_OK == 1 )); then
  echo "" >&2
  echo "ROLLBACK: mengembalikan :last-good" >&2
  for svc in "${SERVICES[@]}"; do
    docker tag "rag-datastorytelling-$svc:last-good" "rag-datastorytelling-$svc:latest"
  done
  compose up -d --force-recreate --no-build "${SERVICES[@]}" >&2 || true
  if wait_healthy; then
    echo "Rollback berhasil, versi terakhir yang sehat jalan kembali." >&2
  else
    echo "Rollback GAGAL. Perlu intervensi manual." >&2
  fi
else
  echo "Belum ada :last-good (deploy pertama). Tidak ada yang bisa dirollback." >&2
  echo "Perbaiki penyebabnya lalu deploy ulang, atau hentikan stack dengan:" >&2
  echo "  docker compose -f docker-compose.yml -f deploy/docker-compose.prod.yml down" >&2
fi
exit 1
