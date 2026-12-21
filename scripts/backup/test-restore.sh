#!/usr/bin/env bash
# Automated backup → restore drill. Backs up SOURCE, restores into a brand-new
# scratch database on SCRATCH_SERVER_URL, verifies the manifest matches, then
# checks the security rules still work on the restored copy. Drops the scratch DB.
#
#   SOURCE_DATABASE_URL=postgresql://...  SCRATCH_SERVER_URL=postgresql://user:pw@host:5432/postgres \
#     ./scripts/backup/test-restore.sh
set -euo pipefail
: "${SOURCE_DATABASE_URL:?}"; : "${SCRATCH_SERVER_URL:?}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
WORK="$(mktemp -d)"
SCRATCH_DB="mb_restore_test_$(date +%s)"
SCRATCH_URL="${SCRATCH_SERVER_URL%/*}/${SCRATCH_DB}"
trap 'psql "$SCRATCH_SERVER_URL" -X -q -c "drop database if exists $SCRATCH_DB with (force)" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT

echo "== 1. Backup source"
DATABASE_URL="$SOURCE_DATABASE_URL" "$HERE/backup.sh" "$WORK" >/dev/null
DUMP="$(find "$WORK" -name '*.dump' -o -name '*.dump.gpg')"
echo "   $(basename "$DUMP") $(du -h "$DUMP" | cut -f1)"

echo "== 2. Create empty scratch database $SCRATCH_DB"
psql "$SCRATCH_SERVER_URL" -X -q -c "create database $SCRATCH_DB"
# A plain Postgres needs Supabase's auth schema + roles (a new Supabase project already has them).
if [ "$(psql "$SCRATCH_URL" -X -A -t -c "select to_regclass('auth.users') is null")" = "t" ]; then
  PGOPTIONS="-c client_min_messages=warning" psql "$SCRATCH_URL" -X -q -v ON_ERROR_STOP=1 -f "$ROOT/tests/db/00_supabase_auth_stub.sql"
  # Use the source's exact auth.users / auth.identities definitions (minus triggers,
  # which the migrations recreate).
  psql "$SCRATCH_URL" -X -q -c "drop table auth.users cascade"
  pg_dump "$SOURCE_DATABASE_URL" --schema-only --no-owner --no-privileges --table=auth.users --table=auth.identities \
    | grep -v '^CREATE TRIGGER' | PGOPTIONS="-c client_min_messages=warning" psql "$SCRATCH_URL" -X -q -v ON_ERROR_STOP=1 >/dev/null
fi

echo "== 3. Restore + verify manifest"
TARGET_DATABASE_URL="$SCRATCH_URL" "$HERE/restore.sh" "$DUMP"

echo "== 4. Security rules still enforced on the restored copy"
psql "$SCRATCH_URL" -X -A -t -v ON_ERROR_STOP=1 <<'SQL'
do $$
declare v_iso uuid; v_partner uuid; v_visible int; v_foreign int;
begin
  select id, iso_partner_id into v_iso, v_partner from public.profiles where role = 'iso' and active limit 1;
  if v_iso is null then raise notice 'no ISO users in backup — skipping RLS spot check'; return; end if;
  perform set_config('request.jwt.claims', json_build_object('sub', v_iso, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*), count(*) filter (where iso_partner_id is distinct from v_partner) into v_visible, v_foreign from public.merchants;
  reset role;
  if v_foreign > 0 or v_visible = 0 then raise exception 'RLS check failed on restored copy (% visible, % foreign)', v_visible, v_foreign; end if;
  raise notice 'ISO user sees % own merchants and 0 others on the restored copy', v_visible;
end $$;
do $$ begin
  begin update public.residual_lines set original_amount = 0 where true; raise exception 'immutability guard missing';
  exception when sqlstate 'P0001' then raise notice 'Immutability guard active on restored copy'; end;
end $$;
SQL
ANSWER="$(psql "$SCRATCH_URL" -X -A -t -c "select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity")"
[ "$ANSWER" = "0" ] || { echo "$ANSWER restored tables have no row-level security" >&2; exit 1; }
echo "BACKUP/RESTORE TEST PASSED"
