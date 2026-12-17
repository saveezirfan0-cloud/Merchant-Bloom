#!/usr/bin/env bash
# Builds a throwaway database from the real migrations + seed and runs the
# acceptance tests against it.
#
#   PGHOST/PGUSER/PGPASSWORD/PGPORT  -> a PostgreSQL 15+ server (superuser)
#   TEST_DB                           -> database name to (re)create (default mb_test)
set -euo pipefail
cd "$(dirname "$0")/../.."

TEST_DB="${TEST_DB:-mb_test}"
PSQL=(psql -v ON_ERROR_STOP=1 -q -X)

"${PSQL[@]}" -d postgres -c "drop database if exists ${TEST_DB} with (force)" -c "create database ${TEST_DB}"
PGOPTIONS="-c client_min_messages=warning" "${PSQL[@]}" -d "$TEST_DB" -f tests/db/00_supabase_auth_stub.sql
for f in supabase/migrations/*.sql; do
  echo "applying $f"
  PGOPTIONS="-c client_min_messages=warning" "${PSQL[@]}" -d "$TEST_DB" -f "$f"
done
echo "seeding demo data"
"${PSQL[@]}" -d "$TEST_DB" -f supabase/seed.sql > /dev/null
for f in tests/db/[1-9]*.sql; do
  "${PSQL[@]}" -d "$TEST_DB" -f "$f" 2>&1 | grep -vE "^\s*$" | sed -e "s/^psql:[^ ]* NOTICE:  //" -e "s/^NOTICE:  //"
  [ "${PIPESTATUS[0]}" -eq 0 ] || { echo "FAILED in $f"; exit 1; }
done
echo ""
echo "ALL DATABASE TESTS PASSED"
