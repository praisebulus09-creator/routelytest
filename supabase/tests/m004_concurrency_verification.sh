#!/usr/bin/env bash
set -euo pipefail

expected_db_url="postgresql://postgres:postgres@127.0.0.1:54322/postgres"
if [[ "${LOCAL_DB_URL:-}" != "$expected_db_url" ]]; then
  echo "LOCAL_DB_URL must be the fixed disposable loopback database" >&2
  exit 1
fi

if ! command -v psql >/dev/null 2>&1; then
  echo "psql is required for M004 concurrency verification" >&2
  exit 1
fi

tmp_dir="$(mktemp -d)"
idempotency_a_pid=""
idempotency_b_pid=""
revocation_pid=""
stale_quote_pid=""

cleanup() {
  for pid in "$idempotency_a_pid" "$idempotency_b_pid" "$revocation_pid" "$stale_quote_pid"; do
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    fi
  done
  rm -f \
    "$tmp_dir/setup.sql" "$tmp_dir/publish.sql" \
    "$tmp_dir/idempotency-a.sql" "$tmp_dir/idempotency-b.sql" \
    "$tmp_dir/revoke.sql" "$tmp_dir/stale-quote.sql" \
    "$tmp_dir/idempotency-a.log" "$tmp_dir/idempotency-b.log" \
    "$tmp_dir/revoke.log" "$tmp_dir/stale-quote.log"
  rmdir "$tmp_dir"
}
trap cleanup EXIT

psql_local() {
  PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
    psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 "$@"
}

wait_for_activity() {
  local app_name="$1"
  local predicate="$2"
  local blocking_app_name="${3:-}"
  local blocking_predicate=""
  local attempt
  local observed

  if [[ -n "$blocking_app_name" ]]; then
    blocking_predicate="AND EXISTS (
      SELECT 1
      FROM pg_stat_activity blocker
      WHERE blocker.application_name = '$blocking_app_name'
        AND blocker.pid = ANY(pg_blocking_pids(activity.pid))
    )"
  fi

  for ((attempt = 0; attempt < 150; attempt++)); do
    observed="$(psql_local -Atc \
      "SELECT EXISTS (
        SELECT 1
        FROM pg_stat_activity activity
        WHERE activity.application_name = '$app_name'
          AND $predicate
          $blocking_predicate
      )")"
    if [[ "$observed" == "t" ]]; then
      return 0
    fi
    sleep 0.1
  done

  echo "Timed out waiting for $app_name activity: $predicate" >&2
  return 1
}

extract_last_uuid() {
  grep -Eo '[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}' "$1" | tail -n 1 || true
}

admin_id="$(psql_local -Atc \
  "SELECT m.profile_id
     FROM core.internal_staff_memberships m
     JOIN core.roles r ON r.id = m.role_id
     JOIN core.profiles p ON p.id = m.profile_id
    WHERE r.code = 'administrator'
      AND m.status = 'active'
      AND p.account_status = 'active'
    ORDER BY m.valid_from
    LIMIT 1")"
bootstrap_admin="false"
if [[ -z "$admin_id" ]]; then
  admin_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
  bootstrap_admin="true"
fi

customer_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
idempotency_key="$(psql_local -Atc "SELECT 'm004-concurrency-' || gen_random_uuid()")"
stale_key="$(psql_local -Atc "SELECT 'm004-stale-' || gen_random_uuid()")"

cat > "$tmp_dir/setup.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
\if :bootstrap_admin
INSERT INTO auth.users (
  id, aud, role, email, phone, email_confirmed_at, phone_confirmed_at, is_anonymous
)
VALUES (
  :'admin_id',
  'authenticated',
  'authenticated',
  'm004-concurrency-admin-' || :'admin_id' || '@example.test',
  '+2348' || substr(regexp_replace(:'admin_id', '[^0-9]', '', 'g'), 1, 10),
  clock_timestamp(),
  clock_timestamp(),
  false
);
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
) \gset
SELECT set_config('request.jwt.claim.sub', :'admin_id', true) \gset
SELECT private.bootstrap_first_administrator(
  :'admin_id'::uuid,
  'M004 isolated concurrency verification',
  'M004-CONCURRENCY-TEST',
  'Disposable local concurrency fixture'
);
\endif
INSERT INTO auth.users (
  id, aud, role, email, phone, email_confirmed_at, phone_confirmed_at, is_anonymous
)
VALUES (
  :'customer_id',
  'authenticated',
  'authenticated',
  'm004-concurrency-customer-' || :'customer_id' || '@example.test',
  '+2348' || right(regexp_replace(:'customer_id', '[^0-9]', '', 'g'), 10),
  clock_timestamp(),
  clock_timestamp(),
  false
);
COMMIT;
SQL

psql_local \
  -v bootstrap_admin="$bootstrap_admin" \
  -v admin_id="$admin_id" \
  -v customer_id="$customer_id" \
  -f "$tmp_dir/setup.sql"

cat > "$tmp_dir/publish.sql" <<'SQL'
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
) \gset
SELECT set_config('request.jwt.claim.sub', :'admin_id', true) \gset
SET LOCAL ROLE authenticated;
SELECT public.admin_publish_delivery_pricing_rule(
  10000,
  1001,
  3600,
  'M004 disposable concurrency pricing fixture'
);
RESET ROLE;
COMMIT;
SQL
psql_local -v admin_id="$admin_id" -f "$tmp_dir/publish.sql"

membership_id="$(psql_local -Atc \
  "SELECT m.id
     FROM core.user_role_memberships m
     JOIN core.roles r ON r.id = m.role_id
    WHERE m.profile_id = '$customer_id'
      AND r.code = 'customer'
      AND m.status = 'approved'
    ORDER BY m.valid_from
    LIMIT 1")"
if [[ -z "$membership_id" ]]; then
  echo "M004 concurrency customer fixture has no approved Customer membership" >&2
  exit 1
fi

cat > "$tmp_dir/idempotency-a.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
) \gset
SELECT set_config('request.jwt.claim.sub', :'customer_id', true) \gset
SELECT private.issue_quotation(
  :'idempotency_key',
  'Disposable pickup address',
  'Disposable destination',
  'Concurrency test parcel',
  1501
) ->> 'quotation_id' AS quotation_id \gset
\echo :quotation_id
SELECT pg_sleep(3);
COMMIT;
SQL

cat > "$tmp_dir/idempotency-b.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
) \gset
SELECT set_config('request.jwt.claim.sub', :'customer_id', true) \gset
SELECT private.issue_quotation(
  :'idempotency_key',
  'Disposable pickup address',
  'Disposable destination',
  'Concurrency test parcel',
  1501
) ->> 'quotation_id' AS quotation_id \gset
\echo :quotation_id
COMMIT;
SQL

idempotency_a_app="routely_m004_idempotency_a"
idempotency_b_app="routely_m004_idempotency_b"
PGAPPNAME="$idempotency_a_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" -v idempotency_key="$idempotency_key" \
  -f "$tmp_dir/idempotency-a.sql" >"$tmp_dir/idempotency-a.log" 2>&1 &
idempotency_a_pid=$!
if ! wait_for_activity "$idempotency_a_app" "state = 'active' AND query LIKE 'SELECT pg_sleep%'"; then
  cat "$tmp_dir/idempotency-a.log" >&2
  exit 1
fi

PGAPPNAME="$idempotency_b_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" -v idempotency_key="$idempotency_key" \
  -f "$tmp_dir/idempotency-b.sql" >"$tmp_dir/idempotency-b.log" 2>&1 &
idempotency_b_pid=$!
if ! wait_for_activity "$idempotency_b_app" \
  "state = 'active' AND wait_event_type = 'Lock' AND wait_event = 'transactionid' AND query LIKE 'SELECT private.issue_quotation%'" \
  "$idempotency_a_app"; then
  cat "$tmp_dir/idempotency-b.log" >&2
  exit 1
fi

if ! wait "$idempotency_a_pid"; then
  cat "$tmp_dir/idempotency-a.log" >&2
  exit 1
fi
idempotency_a_pid=""
if ! wait "$idempotency_b_pid"; then
  cat "$tmp_dir/idempotency-b.log" >&2
  exit 1
fi
idempotency_b_pid=""

quotation_a="$(extract_last_uuid "$tmp_dir/idempotency-a.log")"
quotation_b="$(extract_last_uuid "$tmp_dir/idempotency-b.log")"
if [[ -z "$quotation_a" || "$quotation_a" != "$quotation_b" ]]; then
  echo "concurrent requests did not return the same quotation id" >&2
  cat "$tmp_dir/idempotency-a.log" "$tmp_dir/idempotency-b.log" >&2
  exit 1
fi

quotation_count="$(psql_local -Atc \
  "SELECT count(*)
     FROM finance.quotations q
     JOIN ops.idempotency_records i ON i.id = q.idempotency_record_id
    WHERE i.scope = 'quotation:$customer_id'
      AND i.key = '$idempotency_key'")"
if [[ "$quotation_count" != "1" ]]; then
  echo "expected one quote for concurrent idempotent requests, found $quotation_count" >&2
  exit 1
fi
echo "ROUTELY_CHECK|m004_concurrent_idempotency|PASS"

cat > "$tmp_dir/revoke.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
) \gset
SELECT set_config('request.jwt.claim.sub', :'admin_id', true) \gset
SET LOCAL ROLE authenticated;
SELECT public.staff_restrict_role_membership(
  :'membership_id'::uuid,
  'revoke',
  'M004 concurrent quotation authorization test'
);
RESET ROLE;
SELECT pg_sleep(3);
COMMIT;
SQL

cat > "$tmp_dir/stale-quote.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
) \gset
SELECT set_config('request.jwt.claim.sub', :'customer_id', true) \gset
SELECT private.issue_quotation(
  :'stale_key',
  'Disposable pickup address',
  'Disposable destination',
  'Stale authorization test parcel',
  1501
) ->> 'quotation_id';
COMMIT;
SQL

revoke_app="routely_m004_membership_revocation"
stale_quote_app="routely_m004_stale_quote"
PGAPPNAME="$revoke_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v admin_id="$admin_id" -v membership_id="$membership_id" \
  -f "$tmp_dir/revoke.sql" >"$tmp_dir/revoke.log" 2>&1 &
revocation_pid=$!
if ! wait_for_activity "$revoke_app" "state = 'active' AND query LIKE 'SELECT pg_sleep%'"; then
  cat "$tmp_dir/revoke.log" >&2
  exit 1
fi

PGAPPNAME="$stale_quote_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" -v stale_key="$stale_key" \
  -f "$tmp_dir/stale-quote.sql" >"$tmp_dir/stale-quote.log" 2>&1 &
stale_quote_pid=$!
if ! wait_for_activity "$stale_quote_app" \
  "state = 'active' AND wait_event_type = 'Lock' AND query LIKE 'SELECT private.issue_quotation%'" \
  "$revoke_app"; then
  cat "$tmp_dir/stale-quote.log" >&2
  exit 1
fi

if ! wait "$revocation_pid"; then
  cat "$tmp_dir/revoke.log" >&2
  exit 1
fi
revocation_pid=""
if wait "$stale_quote_pid"; then
  stale_quote_pid=""
  echo "quotation unexpectedly succeeded after membership revocation" >&2
  exit 1
fi
stale_quote_pid=""
if ! grep -Fq "42501" "$tmp_dir/stale-quote.log"; then
  echo "stale quotation did not fail with SQLSTATE 42501:" >&2
  cat "$tmp_dir/stale-quote.log" >&2
  exit 1
fi

stale_quote_count="$(psql_local -Atc \
  "SELECT count(*)
     FROM ops.idempotency_records
    WHERE scope = 'quotation:$customer_id'
      AND key = '$stale_key'")"
if [[ "$stale_quote_count" != "0" ]]; then
  echo "revoked customer left an idempotency record for a rejected quotation" >&2
  exit 1
fi
echo "ROUTELY_CHECK|m004_revocation_serializes_with_quote|PASS"
echo "ROUTELY_CHECK|m004_concurrency_complete|PASS"
