#!/usr/bin/env bash
# Restores a backup made by backup.sh into an EMPTY target database that already
# has the Supabase auth schema (a new Supabase project — hosted or self-hosted).
#
#   TARGET_DATABASE_URL=postgresql://...  ./scripts/backup/restore.sh backups/merchant-bloom_XXXX.dump
#
# Steps: verify checksum → apply migrations (schema, RLS, triggers) → load data
# with triggers suspended (so immutability guards don't block the reload) →
# compare against the backup's manifest.
set -euo pipefail
: "${TARGET_DATABASE_URL:?Set TARGET_DATABASE_URL}"
DUMP="${1:?Usage: restore.sh <file.dump>}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"

if [ -f "$DUMP.sha256" ]; then
  (cd "$(dirname "$DUMP")" && sha256sum -c "$(basename "$DUMP").sha256")
fi

if [ "$(psql "$TARGET_DATABASE_URL" -X -A -t -c "select to_regclass('public.residual_lines') is not null")" = "t" ] \
   && [ "$(psql "$TARGET_DATABASE_URL" -X -A -t -c "select exists(select 1 from public.residual_lines)")" = "t" ]; then
  echo "Target already contains residual data — refusing to overwrite. Restore into an empty database." >&2
  exit 1
fi

echo "Applying schema migrations…"
for f in "$ROOT"/supabase/migrations/*.sql; do
  PGOPTIONS="-c client_min_messages=warning" psql "$TARGET_DATABASE_URL" -X -q -v ON_ERROR_STOP=1 -f "$f"
done

# The migrations seed a default settings row; the backup brings the real one.
PGOPTIONS="-c session_replication_role=replica" psql "$TARGET_DATABASE_URL" -X -q -v ON_ERROR_STOP=1 -c "delete from public.app_settings" >/dev/null 2>&1 || true

echo "Loading data…"
# session_replication_role=replica suspends triggers for this session only.
# Auth users first (profiles reference them).
PGOPTIONS="-c session_replication_role=replica" pg_restore --data-only --no-owner --no-privileges \
  --disable-triggers --single-transaction --exit-on-error \
  -d "$TARGET_DATABASE_URL" "$DUMP"

# Identity columns must continue after the restored ids.
psql "$TARGET_DATABASE_URL" -X -q -v ON_ERROR_STOP=1 <<'SQL' >/dev/null
select setval(pg_get_serial_sequence('public.residual_corrections', 'id'), coalesce(max(id), 0) + 1, false) from public.residual_corrections;
select setval(pg_get_serial_sequence('public.audit_log', 'id'), coalesce(max(id), 0) + 1, false) from public.audit_log;
select setval(pg_get_serial_sequence('public.rate_limit_hits', 'id'), coalesce(max(id), 0) + 1, false) from public.rate_limit_hits;
select setval(pg_get_serial_sequence('public.correction_requests', 'id'), coalesce(max(id), 0) + 1, false) from public.correction_requests;
select setval(pg_get_serial_sequence('public.merchant_change_requests', 'id'), coalesce(max(id), 0) + 1, false) from public.merchant_change_requests;
SQL

if [ -f "$DUMP.manifest" ]; then
  psql "$TARGET_DATABASE_URL" -X -A -t -v ON_ERROR_STOP=1 -f "$HERE/manifest.sql" > /tmp/mb_restore_manifest.$$
  if diff -u "$DUMP.manifest" /tmp/mb_restore_manifest.$$; then
    echo "RESTORE VERIFIED: restored data matches the backup manifest exactly."
  else
    echo "RESTORE MISMATCH — see diff above." >&2; exit 1
  fi
  rm -f /tmp/mb_restore_manifest.$$
fi
