#!/usr/bin/env bash
# Half-finished work goes through a real backup and restore, then every job runs again.
# Run after run.sh (it copies the test database that run.sh built). Same PG* variables;
# needs pg_dump/pg_restore of the server's version.
set -euo pipefail
cd "$(dirname "$0")/../.."
TEST_DB="${TEST_DB:-mb_test}" SRC=mb_restore_src DST=mb_restore_dst WORK="$(mktemp -d)"
url() { echo "postgresql://${PGUSER}:${PGPASSWORD}@${PGHOST}:${PGPORT:-5432}/$1"; }
sql() { psql -X -q -v ON_ERROR_STOP=1 "$@"; }
clean() { sql -d postgres -c "drop database if exists $SRC with (force)" -c "drop database if exists $DST with (force)" 2>/dev/null; }
clean; trap 'clean; rm -rf "$WORK"' EXIT
sql -d postgres -c "create database $SRC template $TEST_DB" -c "create database $DST"
# The plain-Postgres stub has no identities table; a Supabase project does.
IDENT='create table if not exists auth.identities (id uuid primary key default gen_random_uuid(), user_id uuid references auth.users(id))'
sql -d "$SRC" -c "$IDENT"
sql -d "$SRC" -f tests/db/restore/before.sql 2>&1 | grep -v '^\s*$' | sed 's/.*NOTICE:  //'
DATABASE_URL="$(url $SRC)" bash scripts/backup/backup.sh "$WORK" > /dev/null
PGOPTIONS="-c client_min_messages=warning" sql -d "$DST" -f tests/db/00_supabase_auth_stub.sql -c "$IDENT"
TARGET_DATABASE_URL="$(url $DST)" bash scripts/backup/restore.sh "$(find "$WORK" -name '*.dump')" | tail -1
sql -d "$DST" -f tests/db/restore/after.sql 2>&1 | grep -v '^\s*$' | sed 's/.*NOTICE:  //'
echo "RESTORE SCENARIO PASSED"
