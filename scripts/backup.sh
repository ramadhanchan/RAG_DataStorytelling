#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

BACKUP_DIR="${BACKUP_DIR:-$ROOT/backups}"
RETENTION_DAYS="${RETENTION_DAYS:-7}"
STAMP="$(date +%Y%m%d_%H%M%S)"
WORK="$(mktemp -d)"
TARGET="$BACKUP_DIR/rag_$STAMP.tar.gz"

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

mkdir -p "$BACKUP_DIR"

echo "[1/4] Dump SQLite secara konsisten"
if [[ ! -f data/sales.db ]]; then
  echo "data/sales.db tidak ada, lewati" >&2
elif command -v sqlite3 >/dev/null 2>&1; then
  sqlite3 data/sales.db ".backup '$WORK/sales.db'"
else
  echo "sqlite3 tidak terpasang di host, memakai container backend" >&2
  docker compose exec -T backend python -c "
import sqlite3, sys
src = sqlite3.connect('/app/data/sales.db')
out = sqlite3.connect('/tmp/sales_backup.db')
src.backup(out)
out.close(); src.close()
sys.stdout.buffer.write(open('/tmp/sales_backup.db','rb').read())
" > "$WORK/sales.db"
fi

echo "[2/4] Salin indeks Chroma"
if [[ -d data/chroma ]]; then
  cp -a data/chroma "$WORK/chroma"
else
  echo "data/chroma tidak ada, lewati" >&2
fi

echo "[3/4] Arsipkan"
tar -czf "$TARGET" -C "$WORK" .
sha256sum "$TARGET" > "$TARGET.sha256"
echo "selesai: $TARGET ($(du -h "$TARGET" | cut -f1))"

echo "[4/4] Rotasi arsip lebih dari ${RETENTION_DAYS} hari"
find "$BACKUP_DIR" -name 'rag_*.tar.gz*' -type f -mtime "+$RETENTION_DAYS" -print -delete || true

echo "catatan: .env TIDAK ikut dibackup karena berisi API key."
