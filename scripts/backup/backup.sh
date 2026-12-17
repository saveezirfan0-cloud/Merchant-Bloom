#!/usr/bin/env bash
# Independent backup of the Merchant Bloom database — does not rely on Supabase's
# own backups or on anyone's hosting account. Run it from any machine you control.
#
#   DATABASE_URL=postgresql://...  ./scripts/backup/backup.sh [output-dir]
#
# Produces <output-dir>/merchant-bloom_<UTC timestamp>.dump (pg_dump custom format,
# compressed) plus a .sha256 checksum and a .manifest with row counts and totals
# used by the restore test.
set -euo pipefail
: "${DATABASE_URL:?Set DATABASE_URL (Supabase: Project Settings → Database → Connection string, session pooler or direct)}"
OUT_DIR="${1:-./backups}"
mkdir -p "$OUT_DIR"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
FILE="$OUT_DIR/merchant-bloom_${STAMP}.dump"

# public = all business data; auth.users/identities = logins (hashed passwords),
# so a restore brings every user back with the same password.
pg_dump "$DATABASE_URL" \
  --format=custom --compress=9 --no-owner --no-privileges \
  --table='public.*' \
  --table=auth.users --table=auth.identities \
  --file="$FILE"

psql "$DATABASE_URL" -X -A -t -v ON_ERROR_STOP=1 -f "$(dirname "$0")/manifest.sql" > "$FILE.manifest"
(cd "$OUT_DIR" && sha256sum "$(basename "$FILE")" > "$(basename "$FILE").sha256")

echo "Backup written: $FILE ($(du -h "$FILE" | cut -f1))"
echo "Manifest:"; sed 's/^/  /' "$FILE.manifest"
