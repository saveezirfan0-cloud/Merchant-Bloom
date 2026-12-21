#!/usr/bin/env bash
# Independent backup of the Merchant Bloom database. It does not rely on Supabase's
# own backups or on anyone's hosting account. Run it from any machine you control.
#
#   DATABASE_URL=postgresql://...  ./scripts/backup/backup.sh [output-dir]
#
# Produces <output-dir>/merchant-bloom_<UTC time>.dump (compressed), a .sha256 checksum
# and a .manifest (row count + content hash of every table) used by the restore check.
# Dump and manifest come from the same database snapshot, so live edits cannot make them differ.
#
# Optional:
#   BACKUP_PASSPHRASE  encrypt the dump (AES-256); the file becomes .dump.gpg
#   BACKUP_REMOTE      rclone target for an off-site copy, e.g. "b2:merchant-bloom-backups"
#   BACKUP_KEEP_DAYS   delete local backup files older than this many days
#   BACKUP_HEARTBEAT=1 tell the app a backup finished (feeds the missed-backup alert)
#
# Files in the vault are stored encrypted inside the database, so they are in the dump.
# Their key (VAULT_ENCRYPTION_KEY) is not. Keep it somewhere else, or they cannot be opened.
set -euo pipefail
: "${DATABASE_URL:?Set DATABASE_URL (Supabase: Project Settings → Database → Connection string, session pooler or direct)}"
OUT_DIR="${1:-./backups}"
HERE="$(cd "$(dirname "$0")" && pwd)"
umask 077
mkdir -p "$OUT_DIR"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
FILE="$OUT_DIR/merchant-bloom_${STAMP}.dump"
MANIFEST="$FILE.manifest"

# One psql session holds the snapshot open while pg_dump reads from it.
coproc SNAP_SESSION { psql "$DATABASE_URL" -X -A -t -q -v ON_ERROR_STOP=1; }
SNAP_PID=$SNAP_SESSION_PID
exec {SNAP_OUT}<&"${SNAP_SESSION[0]}" {SNAP_IN}>&"${SNAP_SESSION[1]}"
echo "begin isolation level repeatable read read only; select pg_export_snapshot();" >&"$SNAP_IN"
read -r -t 60 SNAPSHOT <&"$SNAP_OUT" || { echo "Could not open a snapshot on the database." >&2; exit 1; }

# public = all business data; auth.users/identities = logins (hashed passwords),
# so a restore brings every user back with the same password.
pg_dump "$DATABASE_URL" --snapshot="$SNAPSHOT" \
  --format=custom --compress=9 --no-owner --no-privileges \
  --table='public.*' --table=auth.users --table=auth.identities \
  --file="$FILE"

printf '%s\n' "\\o '$MANIFEST'" "\\i '$HERE/manifest.sql'" "\\o" "commit;" "\\q" >&"$SNAP_IN"
exec {SNAP_IN}>&-
wait "$SNAP_PID"
[ -s "$MANIFEST" ] || { echo "The manifest is empty. This backup cannot be verified." >&2; exit 1; }

if [ -n "${BACKUP_PASSPHRASE:-}" ]; then
  gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-fd 3 --symmetric --cipher-algo AES256 \
    --output "$FILE.gpg" "$FILE" 3<<<"$BACKUP_PASSPHRASE"
  rm -f "$FILE"
  FILE="$FILE.gpg"
fi
(cd "$OUT_DIR" && sha256sum "$(basename "$FILE")" > "$(basename "$FILE").sha256")

if [ -n "${BACKUP_REMOTE:-}" ]; then
  for f in "$FILE" "$FILE.sha256" "$MANIFEST"; do rclone copy "$f" "$BACKUP_REMOTE"; done
  echo "Off-site copy: $BACKUP_REMOTE"
fi
if [ -n "${BACKUP_KEEP_DAYS:-}" ]; then
  find "$OUT_DIR" -maxdepth 1 -name 'merchant-bloom_*' -mtime "+$BACKUP_KEEP_DAYS" -delete
fi
if [ "${BACKUP_HEARTBEAT:-}" = "1" ]; then
  psql "$DATABASE_URL" -X -q -v ON_ERROR_STOP=1 -c "select public.record_heartbeat('backup', true)" >/dev/null
fi

echo "Backup written: $FILE ($(du -h "$FILE" | cut -f1))"
[ -n "${BACKUP_PASSPHRASE:-}" ] || echo "Not encrypted. Set BACKUP_PASSPHRASE before copying it anywhere."
echo "Tables fingerprinted: $(wc -l < "$MANIFEST")"
