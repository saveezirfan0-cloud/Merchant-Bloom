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
MANIFEST="${DUMP%.gpg}.manifest"
CLEAN="$(mktemp -d)"; trap 'rm -rf "$CLEAN"' EXIT
if [[ "$DUMP" == *.gpg ]]; then
  : "${BACKUP_PASSPHRASE:?This backup is encrypted. Set BACKUP_PASSPHRASE.}"
  (umask 077; gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 3 --output "$CLEAN/plain.dump" --decrypt "$DUMP" 3<<<"$BACKUP_PASSPHRASE")
  DUMP="$CLEAN/plain.dump"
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

# The migrations seed settings, catalog and layout rows; the backup brings the real ones.
PGOPTIONS="-c session_replication_role=replica -c client_min_messages=warning" psql "$TARGET_DATABASE_URL" -X -q -v ON_ERROR_STOP=1 <<'SQL'
do $$ begin
  execute (select 'truncate ' || string_agg(format('%I.%I', schemaname, tablename), ', ') || ' cascade' from pg_tables where schemaname = 'public');
end $$;
SQL

echo "Loading data…"
# session_replication_role=replica suspends triggers for this session only.
# Auth users first (profiles reference them).
PGOPTIONS="-c session_replication_role=replica" pg_restore --data-only --no-owner --no-privileges \
  --disable-triggers --single-transaction --exit-on-error \
  -d "$TARGET_DATABASE_URL" "$DUMP"

# Identity columns must continue after the restored ids.
psql "$TARGET_DATABASE_URL" -X -q -v ON_ERROR_STOP=1 <<'SQL'
do $$ declare c record; begin
  for c in select format('%I.%I', table_schema, table_name) as tbl, column_name as col from information_schema.columns
            where table_schema = 'public' and (is_identity = 'YES' or column_default like 'nextval(%') loop
    execute format('select setval(pg_get_serial_sequence(%L, %L), coalesce(max(%I), 0) + 1, false) from %s', c.tbl, c.col, c.col, c.tbl);
  end loop;
end $$;
SQL

if [ -f "$MANIFEST" ]; then
  psql "$TARGET_DATABASE_URL" -X -A -t -q -v ON_ERROR_STOP=1 -f "$HERE/manifest.sql" > "$CLEAN/manifest"
  if diff -u "$MANIFEST" "$CLEAN/manifest"; then
    echo "RESTORE VERIFIED: all $(wc -l < "$MANIFEST") tables match the backup exactly."
  else
    echo "RESTORE MISMATCH: see the differences above." >&2; exit 1
  fi
else
  echo "No manifest beside this backup, so its contents were not verified." >&2; exit 1
fi
