#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

ARCHIVE="${1:-}"
if [[ -z "$ARCHIVE" || ! -f "$ARCHIVE" ]]; then
  echo "Pakai: $0 <file.tar.gz>" >&2
  exit 1
fi

if [[ -f "$ARCHIVE.sha256" ]]; then
  echo "[1/4] Verifikasi checksum"
  ( cd "$(dirname "$ARCHIVE")" && sha256sum -c "$(basename "$ARCHIVE").sha256" )
else
  echo "[1/4] Checksum tidak ditemukan, dilewati" >&2
fi

echo "[2/4] Hentikan stack agar tidak ada penulisan saat restore"
docker compose down

STAMP="$(date +%Y%m%d_%H%M%S)"
echo "[3/4] Simpan kondisi saat ini ke data/.pre-restore_$STAMP"
mkdir -p "data/.pre-restore_$STAMP"
[[ -f data/sales.db ]] && cp -a data/sales.db "data/.pre-restore_$STAMP/" || true
[[ -d data/chroma ]] && cp -a data/chroma "data/.pre-restore_$STAMP/chroma" || true

echo "[4/4] Ekstrak arsip"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
tar -xzf "$ARCHIVE" -C "$WORK"

rm -rf data/chroma
mkdir -p data/chroma
[[ -f "$WORK/sales.db" ]] && cp -a "$WORK/sales.db" data/sales.db
[[ -d "$WORK/chroma" ]] && cp -a "$WORK/chroma/." data/chroma/

echo "Restore selesai. Jalankan 'make up' lalu periksa: make health"
