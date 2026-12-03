#!/usr/bin/env bash
set -euo pipefail

expected_db_url="postgresql://postgres:postgres@127.0.0.1:54322/postgres"
if [[ "${LOCAL_DB_URL:-}" != "$expected_db_url" ]]; then
  echo "LOCAL_DB_URL must be the fixed disposable loopback database" >&2
  exit 1
fi

if ! command -v psql >/dev/null 2>&1; then
  echo "psql is required for M005 concurrency verification" >&2
  exit 1
fi

tmp_dir="$(mktemp -d)"
cancel_a_pid=""
cancel_b_pid=""
quote_lock_pid=""
booking_a_pid=""
booking_b_pid=""
conflict_a_pid=""
conflict_b_pid=""
assignment_writer_pid=""
assignment_cancel_pid=""
cancel_first_pid=""
assignment_after_cancel_pid=""
custody_lock_pid=""
custody_cancel_pid=""
custody_insert_pid=""
custody_insert_cancel_pid=""
custody_cancel_first_pid=""
custody_insert_after_cancel_pid=""

cleanup() {
  for pid in "$cancel_a_pid" "$cancel_b_pid" "$quote_lock_pid" "$booking_a_pid" "$booking_b_pid" \
    "$conflict_a_pid" "$conflict_b_pid" "$assignment_writer_pid" "$assignment_cancel_pid" \
    "$cancel_first_pid" "$assignment_after_cancel_pid" "$custody_lock_pid" "$custody_cancel_pid" \
    "$custody_insert_pid" "$custody_insert_cancel_pid" "$custody_cancel_first_pid" \
    "$custody_insert_after_cancel_pid"; do
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    fi
  done
  rm -f \
    "$tmp_dir/setup.sql" "$tmp_dir/publish.sql" "$tmp_dir/cancel-a.sql" \
    "$tmp_dir/cancel-b.sql" "$tmp_dir/quote-lock.sql" \
    "$tmp_dir/booking-a.sql" "$tmp_dir/booking-b.sql" \
    "$tmp_dir/setup.log" "$tmp_dir/publish.log" "$tmp_dir/cancel-a.log" \
    "$tmp_dir/cancel-b.log" "$tmp_dir/quote-lock.log" \
    "$tmp_dir/booking-a.log" "$tmp_dir/booking-b.log" \
    "$tmp_dir/conflict-a.sql" "$tmp_dir/conflict-b.sql" \
    "$tmp_dir/conflict-a.log" "$tmp_dir/conflict-b.log" \
    "$tmp_dir/assignment-writer.sql" "$tmp_dir/assignment-cancel.sql" \
    "$tmp_dir/assignment-writer.log" "$tmp_dir/assignment-cancel.log" \
    "$tmp_dir/cancel-first.sql" "$tmp_dir/assignment-after-cancel.sql" \
    "$tmp_dir/cancel-first.log" "$tmp_dir/assignment-after-cancel.log" \
    "$tmp_dir/custody-lock.sql" "$tmp_dir/custody-cancel.sql" \
    "$tmp_dir/custody-lock.log" "$tmp_dir/custody-cancel.log" \
    "$tmp_dir/custody-insert.sql" "$tmp_dir/custody-insert-cancel.sql" \
    "$tmp_dir/custody-cancel-first.sql" "$tmp_dir/custody-insert-after-cancel.sql" \
    "$tmp_dir/custody-insert.log" "$tmp_dir/custody-insert-cancel.log" \
    "$tmp_dir/custody-cancel-first.log" "$tmp_dir/custody-insert-after-cancel.log"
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
  local attempt
  local observed
  local blocking_predicate=""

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
        SELECT 1 FROM pg_stat_activity activity
        WHERE activity.application_name = '$app_name'
          AND $predicate $blocking_predicate
      )")"
    if [[ "$observed" == "t" ]]; then
      return 0
    fi
    sleep 0.1
  done

  echo "Timed out waiting for $app_name activity: $predicate" >&2
  return 1
}

admin_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
customer_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
delivery_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
parcel_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
conflict_delivery_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
conflict_parcel_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
conflict_other_delivery_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
conflict_other_parcel_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
assignment_delivery_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
assignment_parcel_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
cancel_first_delivery_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
cancel_first_parcel_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
custody_delivery_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
custody_parcel_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
custody_insert_first_delivery_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
custody_insert_history_delivery_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
custody_insert_first_parcel_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
custody_cancel_first_delivery_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
custody_cancel_first_parcel_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
idempotency_key="$(psql_local -Atc "SELECT 'm005-cancel-' || gen_random_uuid()")"
booking_key_a="$(psql_local -Atc "SELECT 'm005-booking-a-' || gen_random_uuid()")"
booking_key_b="$(psql_local -Atc "SELECT 'm005-booking-b-' || gen_random_uuid()")"
conflict_key="$(psql_local -Atc "SELECT 'm005-conflict-' || gen_random_uuid()")"
assignment_cancel_key="$(psql_local -Atc "SELECT 'm005-assignment-cancel-' || gen_random_uuid()")"
cancel_first_key="$(psql_local -Atc "SELECT 'm005-cancel-first-' || gen_random_uuid()")"
custody_cancel_key="$(psql_local -Atc "SELECT 'm005-custody-cancel-' || gen_random_uuid()")"
custody_insert_cancel_key="$(psql_local -Atc "SELECT 'm005-custody-insert-cancel-' || gen_random_uuid()")"
custody_cancel_first_key="$(psql_local -Atc "SELECT 'm005-custody-cancel-first-' || gen_random_uuid()")"
parcel_code="M005-CONCURRENT-${parcel_id}"

cat > "$tmp_dir/setup.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
INSERT INTO auth.users (
  id, aud, role, email, phone, email_confirmed_at, phone_confirmed_at, is_anonymous
)
VALUES
  (:'admin_id', 'authenticated', 'authenticated',
   'm005-concurrency-admin-' || :'admin_id' || '@example.test',
   '+2348000000501', clock_timestamp(), clock_timestamp(), false),
  (:'customer_id', 'authenticated', 'authenticated',
   'm005-concurrency-customer-' || :'customer_id' || '@example.test',
   '+2348000000502', clock_timestamp(), clock_timestamp(), false);
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'admin_id', true);
SELECT private.bootstrap_first_administrator(
  :'admin_id'::uuid,
  'M005 isolated concurrency verification',
  'M005-CONCURRENCY-TEST',
  'Disposable local concurrency fixture'
);
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'customer_id', true);
INSERT INTO dispatch.parcels (id, parcel_code, created_by_profile_id)
VALUES (:'parcel_id'::uuid, :'parcel_code', :'customer_id'::uuid);
INSERT INTO dispatch.deliveries (id, parcel_id, requester_profile_id)
VALUES (:'delivery_id'::uuid, :'parcel_id'::uuid, :'customer_id'::uuid);
UPDATE dispatch.deliveries SET status = 'Scheduled' WHERE id = :'delivery_id'::uuid;
INSERT INTO dispatch.parcels (id, parcel_code, created_by_profile_id)
VALUES (:'conflict_parcel_id'::uuid, 'M005-CONFLICT-' || :'conflict_parcel_id', :'customer_id'::uuid);
INSERT INTO dispatch.deliveries (id, parcel_id, requester_profile_id)
VALUES (:'conflict_delivery_id'::uuid, :'conflict_parcel_id'::uuid, :'customer_id'::uuid);
UPDATE dispatch.deliveries SET status = 'Scheduled' WHERE id = :'conflict_delivery_id'::uuid;
INSERT INTO dispatch.parcels (id, parcel_code, created_by_profile_id)
VALUES (:'conflict_other_parcel_id'::uuid, 'M005-CONFLICT-OTHER-' || :'conflict_other_parcel_id', :'customer_id'::uuid);
INSERT INTO dispatch.deliveries (id, parcel_id, requester_profile_id)
VALUES (:'conflict_other_delivery_id'::uuid, :'conflict_other_parcel_id'::uuid, :'customer_id'::uuid);
UPDATE dispatch.deliveries SET status = 'Scheduled' WHERE id = :'conflict_other_delivery_id'::uuid;
INSERT INTO dispatch.parcels (id, parcel_code, created_by_profile_id)
VALUES (:'assignment_parcel_id'::uuid, 'M005-ASSIGN-' || :'assignment_parcel_id', :'customer_id'::uuid);
INSERT INTO dispatch.deliveries (id, parcel_id, requester_profile_id)
VALUES (:'assignment_delivery_id'::uuid, :'assignment_parcel_id'::uuid, :'customer_id'::uuid);
UPDATE dispatch.deliveries SET status = 'Searching' WHERE id = :'assignment_delivery_id'::uuid;
INSERT INTO dispatch.parcels (id, parcel_code, created_by_profile_id)
VALUES (:'cancel_first_parcel_id'::uuid, 'M005-CANCEL-FIRST-' || :'cancel_first_parcel_id', :'customer_id'::uuid);
INSERT INTO dispatch.deliveries (id, parcel_id, requester_profile_id)
VALUES (:'cancel_first_delivery_id'::uuid, :'cancel_first_parcel_id'::uuid, :'customer_id'::uuid);
UPDATE dispatch.deliveries SET status = 'Searching' WHERE id = :'cancel_first_delivery_id'::uuid;
INSERT INTO dispatch.parcels (id, parcel_code, created_by_profile_id)
VALUES (:'custody_parcel_id'::uuid, 'M005-CUSTODY-' || :'custody_parcel_id', :'customer_id'::uuid);
INSERT INTO dispatch.deliveries (id, parcel_id, requester_profile_id)
VALUES (:'custody_delivery_id'::uuid, :'custody_parcel_id'::uuid, :'customer_id'::uuid);
UPDATE dispatch.deliveries SET status = 'Searching' WHERE id = :'custody_delivery_id'::uuid;
INSERT INTO dispatch.parcels (id, parcel_code, created_by_profile_id)
VALUES (:'custody_insert_first_parcel_id'::uuid, 'M005-CUSTODY-INSERT-' || :'custody_insert_first_parcel_id', :'customer_id'::uuid);
INSERT INTO dispatch.deliveries (id, parcel_id, requester_profile_id, created_at)
VALUES (:'custody_insert_history_delivery_id'::uuid, :'custody_insert_first_parcel_id'::uuid, :'customer_id'::uuid, clock_timestamp() + interval '1 minute');
UPDATE dispatch.deliveries
   SET status = 'Scheduled'
 WHERE id = :'custody_insert_history_delivery_id'::uuid;
UPDATE dispatch.deliveries
   SET status = 'Cancelled'
 WHERE id = :'custody_insert_history_delivery_id'::uuid;
INSERT INTO dispatch.deliveries (id, parcel_id, requester_profile_id)
VALUES (:'custody_insert_first_delivery_id'::uuid, :'custody_insert_first_parcel_id'::uuid, :'customer_id'::uuid);
UPDATE dispatch.deliveries SET status = 'Searching' WHERE id = :'custody_insert_first_delivery_id'::uuid;
INSERT INTO dispatch.parcels (id, parcel_code, created_by_profile_id)
VALUES (:'custody_cancel_first_parcel_id'::uuid, 'M005-CUSTODY-CANCEL-FIRST-' || :'custody_cancel_first_parcel_id', :'customer_id'::uuid);
INSERT INTO dispatch.deliveries (id, parcel_id, requester_profile_id)
VALUES (:'custody_cancel_first_delivery_id'::uuid, :'custody_cancel_first_parcel_id'::uuid, :'customer_id'::uuid);
UPDATE dispatch.deliveries SET status = 'Searching' WHERE id = :'custody_cancel_first_delivery_id'::uuid;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'admin_id', true);
INSERT INTO dispatch.parcel_custody_state (parcel_id, custodian_profile_id, state_version)
VALUES (:'custody_parcel_id'::uuid, :'customer_id'::uuid, 1);
COMMIT;
SQL

psql_local \
  -v admin_id="$admin_id" \
  -v customer_id="$customer_id" \
  -v parcel_id="$parcel_id" \
  -v delivery_id="$delivery_id" \
  -v parcel_code="$parcel_code" \
  -v conflict_delivery_id="$conflict_delivery_id" \
  -v conflict_parcel_id="$conflict_parcel_id" \
  -v conflict_other_delivery_id="$conflict_other_delivery_id" \
  -v conflict_other_parcel_id="$conflict_other_parcel_id" \
  -v assignment_delivery_id="$assignment_delivery_id" \
  -v assignment_parcel_id="$assignment_parcel_id" \
  -v cancel_first_delivery_id="$cancel_first_delivery_id" \
  -v cancel_first_parcel_id="$cancel_first_parcel_id" \
  -v custody_delivery_id="$custody_delivery_id" \
  -v custody_parcel_id="$custody_parcel_id" \
  -v custody_insert_first_delivery_id="$custody_insert_first_delivery_id" \
  -v custody_insert_history_delivery_id="$custody_insert_history_delivery_id" \
  -v custody_insert_first_parcel_id="$custody_insert_first_parcel_id" \
  -v custody_cancel_first_delivery_id="$custody_cancel_first_delivery_id" \
  -v custody_cancel_first_parcel_id="$custody_cancel_first_parcel_id" \
  -f "$tmp_dir/setup.sql" >"$tmp_dir/setup.log" 2>&1

cat > "$tmp_dir/publish.sql" <<'SQL'
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'admin_id', true);
SET LOCAL ROLE authenticated;
SELECT public.admin_publish_delivery_pricing_rule(
  10000, 1001, 3600, 'M005 disposable concurrency quote'
);
RESET ROLE;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'customer_id', true);
SELECT private.issue_quotation(
  :'quote_key',
  'Temporary pickup location',
  'Temporary destination',
  'Concurrency test parcel',
  1501
) ->> 'quotation_id' AS quote_id \gset
COMMIT;
\echo :quote_id
SQL

quote_key="m005-concurrency-quote-${customer_id}"
quote_id="$(psql_local \
  -v admin_id="$admin_id" \
  -v customer_id="$customer_id" \
  -v quote_key="$quote_key" \
  -f "$tmp_dir/publish.sql" | grep -Eo '[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}' | tail -n 1)"

cat > "$tmp_dir/cancel-a.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'customer_id', true);
SET LOCAL ROLE authenticated;
SELECT public.cancel_my_delivery(:'delivery_id'::uuid, :'idempotency_key')::text;
RESET ROLE;
SELECT pg_sleep(3);
COMMIT;
SQL

cat > "$tmp_dir/cancel-b.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'customer_id', true);
SET LOCAL ROLE authenticated;
SELECT public.cancel_my_delivery(:'delivery_id'::uuid, :'idempotency_key')::text;
RESET ROLE;
COMMIT;
SQL

cancel_a_app="routely_m005_cancel_a"
cancel_b_app="routely_m005_cancel_b"
PGAPPNAME="$cancel_a_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" -v delivery_id="$delivery_id" \
  -v idempotency_key="$idempotency_key" \
  -f "$tmp_dir/cancel-a.sql" >"$tmp_dir/cancel-a.log" 2>&1 &
cancel_a_pid=$!
if ! wait_for_activity "$cancel_a_app" "state = 'active' AND query LIKE 'SELECT pg_sleep%'"; then
  cat "$tmp_dir/cancel-a.log" >&2
  exit 1
fi

PGAPPNAME="$cancel_b_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" -v delivery_id="$delivery_id" \
  -v idempotency_key="$idempotency_key" \
  -f "$tmp_dir/cancel-b.sql" >"$tmp_dir/cancel-b.log" 2>&1 &
cancel_b_pid=$!
if ! wait_for_activity "$cancel_b_app" \
  "state = 'active' AND wait_event_type = 'Lock' AND query LIKE 'SELECT public.cancel_my_delivery%'" \
  "$cancel_a_app"; then
  cat "$tmp_dir/cancel-b.log" >&2
  exit 1
fi

if ! wait "$cancel_a_pid"; then
  cat "$tmp_dir/cancel-a.log" >&2
  exit 1
fi
cancel_a_pid=""
if ! wait "$cancel_b_pid"; then
  cat "$tmp_dir/cancel-b.log" >&2
  exit 1
fi
cancel_b_pid=""

result_a="$(grep -F '"status": "cancelled"' "$tmp_dir/cancel-a.log" | tail -n 1)"
result_b="$(grep -F '"status": "cancelled"' "$tmp_dir/cancel-b.log" | tail -n 1)"
if [[ -z "$result_a" || "$result_a" != "$result_b" ]]; then
  echo "concurrent cancellation retries did not return the same result" >&2
  cat "$tmp_dir/cancel-a.log" "$tmp_dir/cancel-b.log" >&2
  exit 1
fi

event_count="$(psql_local -Atc \
  "SELECT count(*) FROM dispatch.delivery_events WHERE delivery_id = '$delivery_id' AND to_status = 'Cancelled'")"
idempotency_count="$(psql_local -Atc \
  "SELECT count(*) FROM ops.idempotency_records WHERE scope = 'delivery-cancel:$customer_id' AND key = '$idempotency_key'")"
if [[ "$event_count" != "1" || "$idempotency_count" != "1" ]]; then
  echo "concurrent cancellation produced duplicate event or idempotency records" >&2
  exit 1
fi
echo "ROUTELY_CHECK|m005_concurrent_cancel_idempotency|PASS"

cat > "$tmp_dir/conflict-a.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'customer_id', true);
SET LOCAL ROLE authenticated;
SELECT public.cancel_my_delivery(:'delivery_id'::uuid, :'idempotency_key')::text;
RESET ROLE;
SELECT pg_sleep(3);
COMMIT;
SQL

cat > "$tmp_dir/conflict-b.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'customer_id', true);
SET LOCAL ROLE authenticated;
SELECT public.cancel_my_delivery(:'delivery_id'::uuid, :'idempotency_key')::text;
RESET ROLE;
COMMIT;
SQL

conflict_a_app="routely_m005_conflict_a"
conflict_b_app="routely_m005_conflict_b"
PGAPPNAME="$conflict_a_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" -v delivery_id="$conflict_delivery_id" \
  -v idempotency_key="$conflict_key" \
  -f "$tmp_dir/conflict-a.sql" >"$tmp_dir/conflict-a.log" 2>&1 &
conflict_a_pid=$!
if ! wait_for_activity "$conflict_a_app" "state = 'active' AND query LIKE 'SELECT pg_sleep%'"; then
  cat "$tmp_dir/conflict-a.log" >&2
  exit 1
fi

PGAPPNAME="$conflict_b_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" -v delivery_id="$conflict_other_delivery_id" \
  -v idempotency_key="$conflict_key" \
  -f "$tmp_dir/conflict-b.sql" >"$tmp_dir/conflict-b.log" 2>&1 &
conflict_b_pid=$!
if ! wait_for_activity "$conflict_b_app" \
  "state = 'active' AND wait_event_type = 'Lock' AND query LIKE 'SELECT public.cancel_my_delivery%'" \
  "$conflict_a_app"; then
  cat "$tmp_dir/conflict-b.log" >&2
  exit 1
fi

if ! wait "$conflict_a_pid"; then
  cat "$tmp_dir/conflict-a.log" >&2
  exit 1
fi
conflict_a_pid=""
if wait "$conflict_b_pid"; then
  echo "conflicting idempotency-key reuse unexpectedly succeeded" >&2
  exit 1
fi
conflict_b_pid=""
if ! grep -Eq '23505|already used for a different delivery' "$tmp_dir/conflict-b.log"; then
  echo "conflicting idempotency-key reuse failed for an unexpected reason" >&2
  cat "$tmp_dir/conflict-b.log" >&2
  exit 1
fi

conflict_state="$(psql_local -Atc \
  "SELECT (SELECT status FROM dispatch.deliveries WHERE id = '$conflict_delivery_id') || '|' ||
          (SELECT status FROM dispatch.deliveries WHERE id = '$conflict_other_delivery_id') || '|' ||
          (SELECT count(*) FROM dispatch.delivery_events WHERE delivery_id IN ('$conflict_delivery_id', '$conflict_other_delivery_id') AND to_status = 'Cancelled') || '|' ||
          (SELECT count(*) FROM audit.audit_logs WHERE resource_kind = 'dispatch_deliveries' AND resource_id IN ('$conflict_delivery_id', '$conflict_other_delivery_id') AND after_state ->> 'status' = 'Cancelled') || '|' ||
          (SELECT count(*) FROM ops.idempotency_records WHERE scope = 'delivery-cancel:$customer_id' AND key = '$conflict_key') || '|' ||
          (SELECT response_ref FROM ops.idempotency_records WHERE scope = 'delivery-cancel:$customer_id' AND key = '$conflict_key')")"
if [[ "$conflict_state" != "Cancelled|Scheduled|1|1|1|$conflict_delivery_id" ]]; then
  echo "conflicting idempotency requests left an unexpected state: $conflict_state" >&2
  exit 1
fi
echo "ROUTELY_CHECK|m005_concurrent_conflicting_idempotency|PASS"

cat > "$tmp_dir/assignment-writer.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'admin_id', true);
INSERT INTO dispatch.delivery_assignments (delivery_id, rider_profile_id)
VALUES (:'delivery_id'::uuid, :'customer_id'::uuid);
SELECT pg_sleep(3);
COMMIT;
SQL

cat > "$tmp_dir/assignment-cancel.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'customer_id', true);
SET LOCAL ROLE authenticated;
SELECT public.cancel_my_delivery(:'delivery_id'::uuid, :'idempotency_key')::text;
RESET ROLE;
COMMIT;
SQL

assignment_app="routely_m005_assignment_writer"
assignment_cancel_app="routely_m005_assignment_cancel"
PGAPPNAME="$assignment_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v admin_id="$admin_id" -v customer_id="$customer_id" \
  -v delivery_id="$assignment_delivery_id" \
  -f "$tmp_dir/assignment-writer.sql" >"$tmp_dir/assignment-writer.log" 2>&1 &
assignment_writer_pid=$!
if ! wait_for_activity "$assignment_app" "state = 'active' AND query LIKE 'SELECT pg_sleep%'"; then
  cat "$tmp_dir/assignment-writer.log" >&2
  exit 1
fi

PGAPPNAME="$assignment_cancel_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" -v delivery_id="$assignment_delivery_id" \
  -v idempotency_key="$assignment_cancel_key" \
  -f "$tmp_dir/assignment-cancel.sql" >"$tmp_dir/assignment-cancel.log" 2>&1 &
assignment_cancel_pid=$!
if ! wait_for_activity "$assignment_cancel_app" \
  "state = 'active' AND wait_event_type = 'Lock' AND query LIKE 'SELECT public.cancel_my_delivery%'" \
  "$assignment_app"; then
  cat "$tmp_dir/assignment-cancel.log" >&2
  exit 1
fi
if ! wait "$assignment_writer_pid"; then
  cat "$tmp_dir/assignment-writer.log" >&2
  exit 1
fi
assignment_writer_pid=""
if wait "$assignment_cancel_pid"; then
  echo "cancellation unexpectedly succeeded after concurrent assignment insertion" >&2
  exit 1
fi
assignment_cancel_pid=""
if ! grep -Fq '23514' "$tmp_dir/assignment-cancel.log"; then
  echo "assignment/cancellation race failed for an unexpected reason" >&2
  cat "$tmp_dir/assignment-cancel.log" >&2
  exit 1
fi
assignment_state="$(psql_local -Atc \
  "SELECT (SELECT status FROM dispatch.deliveries WHERE id = '$assignment_delivery_id') || '|' ||
          (SELECT count(*) FROM dispatch.delivery_assignments WHERE delivery_id = '$assignment_delivery_id' AND status = 'active') || '|' ||
          (SELECT count(*) FROM dispatch.delivery_events WHERE delivery_id = '$assignment_delivery_id' AND to_status = 'Cancelled') || '|' ||
          (SELECT count(*) FROM audit.audit_logs WHERE resource_kind = 'dispatch_deliveries' AND resource_id = '$assignment_delivery_id' AND after_state ->> 'status' = 'Cancelled') || '|' ||
          (SELECT count(*) FROM ops.idempotency_records WHERE scope = 'delivery-cancel:$customer_id' AND key = '$assignment_cancel_key')")"
if [[ "$assignment_state" != "Searching|1|0|0|0" ]]; then
  echo "assignment/cancellation race left an unexpected state: $assignment_state" >&2
  exit 1
fi
echo "ROUTELY_CHECK|m005_concurrent_assignment_blocks_cancel|PASS"

cat > "$tmp_dir/cancel-first.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'customer_id', true);
SET LOCAL ROLE authenticated;
SELECT public.cancel_my_delivery(:'delivery_id'::uuid, :'idempotency_key')::text;
RESET ROLE;
SELECT pg_sleep(3);
COMMIT;
SQL

cat > "$tmp_dir/assignment-after-cancel.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'admin_id', true);
INSERT INTO dispatch.delivery_assignments (delivery_id, rider_profile_id)
VALUES (:'delivery_id'::uuid, :'customer_id'::uuid);
COMMIT;
SQL

cancel_first_app="routely_m005_cancel_first"
assignment_after_cancel_app="routely_m005_assignment_after_cancel"
PGAPPNAME="$cancel_first_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" -v delivery_id="$cancel_first_delivery_id" \
  -v idempotency_key="$cancel_first_key" \
  -f "$tmp_dir/cancel-first.sql" >"$tmp_dir/cancel-first.log" 2>&1 &
cancel_first_pid=$!
if ! wait_for_activity "$cancel_first_app" "state = 'active' AND query LIKE 'SELECT pg_sleep%'"; then
  cat "$tmp_dir/cancel-first.log" >&2
  exit 1
fi

PGAPPNAME="$assignment_after_cancel_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v admin_id="$admin_id" -v customer_id="$customer_id" \
  -v delivery_id="$cancel_first_delivery_id" \
  -f "$tmp_dir/assignment-after-cancel.sql" >"$tmp_dir/assignment-after-cancel.log" 2>&1 &
assignment_after_cancel_pid=$!
if ! wait_for_activity "$assignment_after_cancel_app" \
  "state = 'active' AND wait_event_type = 'Lock' AND query LIKE 'INSERT INTO dispatch.delivery_assignments%'" \
  "$cancel_first_app"; then
  cat "$tmp_dir/assignment-after-cancel.log" >&2
  exit 1
fi
if ! wait "$cancel_first_pid"; then
  cat "$tmp_dir/cancel-first.log" >&2
  exit 1
fi
cancel_first_pid=""
if wait "$assignment_after_cancel_pid"; then
  echo "assignment unexpectedly succeeded after cancellation committed" >&2
  exit 1
fi
assignment_after_cancel_pid=""
if ! grep -Fq '23514' "$tmp_dir/assignment-after-cancel.log"; then
  echo "cancellation/assignment race failed for an unexpected reason" >&2
  cat "$tmp_dir/assignment-after-cancel.log" >&2
  exit 1
fi
cancel_first_state="$(psql_local -Atc \
  "SELECT (SELECT status FROM dispatch.deliveries WHERE id = '$cancel_first_delivery_id') || '|' ||
          (SELECT count(*) FROM dispatch.delivery_assignments WHERE delivery_id = '$cancel_first_delivery_id') || '|' ||
          (SELECT count(*) FROM dispatch.delivery_events WHERE delivery_id = '$cancel_first_delivery_id' AND to_status = 'Cancelled') || '|' ||
          (SELECT count(*) FROM audit.audit_logs WHERE resource_kind = 'dispatch_deliveries' AND resource_id = '$cancel_first_delivery_id' AND after_state ->> 'status' = 'Cancelled') || '|' ||
          (SELECT count(*) FROM ops.idempotency_records WHERE scope = 'delivery-cancel:$customer_id' AND key = '$cancel_first_key')")"
if [[ "$cancel_first_state" != "Cancelled|0|1|1|1" ]]; then
  echo "cancellation/assignment race left an unexpected state: $cancel_first_state" >&2
  exit 1
fi
echo "ROUTELY_CHECK|m005_concurrent_cancel_blocks_assignment|PASS"

cat > "$tmp_dir/custody-lock.sql" <<'SQL'
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT parcel_id FROM dispatch.parcel_custody_state
 WHERE parcel_id = :'parcel_id'::uuid
 FOR UPDATE;
SELECT pg_sleep(3);
COMMIT;
SQL

cat > "$tmp_dir/custody-cancel.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'customer_id', true);
SET LOCAL ROLE authenticated;
SELECT public.cancel_my_delivery(:'delivery_id'::uuid, :'idempotency_key')::text;
RESET ROLE;
COMMIT;
SQL

custody_lock_app="routely_m005_custody_lock"
custody_cancel_app="routely_m005_custody_cancel"
PGAPPNAME="$custody_lock_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v parcel_id="$custody_parcel_id" \
  -f "$tmp_dir/custody-lock.sql" >"$tmp_dir/custody-lock.log" 2>&1 &
custody_lock_pid=$!
if ! wait_for_activity "$custody_lock_app" "state = 'active' AND query LIKE 'SELECT pg_sleep%'"; then
  cat "$tmp_dir/custody-lock.log" >&2
  exit 1
fi

PGAPPNAME="$custody_cancel_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" -v delivery_id="$custody_delivery_id" \
  -v idempotency_key="$custody_cancel_key" \
  -f "$tmp_dir/custody-cancel.sql" >"$tmp_dir/custody-cancel.log" 2>&1 &
custody_cancel_pid=$!
if wait "$custody_cancel_pid"; then
  echo "cancellation unexpectedly succeeded while custody state was active" >&2
  exit 1
fi
custody_cancel_pid=""
if ! grep -Fq '23514' "$tmp_dir/custody-cancel.log"; then
  echo "custody/cancellation race failed for an unexpected reason" >&2
  cat "$tmp_dir/custody-cancel.log" >&2
  exit 1
fi
custody_lock_active="$(psql_local -Atc \
  "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE application_name = '$custody_lock_app' AND state = 'active' AND query LIKE 'SELECT pg_sleep%')")"
if [[ "$custody_lock_active" != "t" ]]; then
  echo "custody lock ended before the concurrent cancellation was checked" >&2
  cat "$tmp_dir/custody-lock.log" "$tmp_dir/custody-cancel.log" >&2
  exit 1
fi
if ! wait "$custody_lock_pid"; then
  cat "$tmp_dir/custody-lock.log" >&2
  exit 1
fi
custody_lock_pid=""
custody_state="$(psql_local -Atc \
  "SELECT (SELECT status FROM dispatch.deliveries WHERE id = '$custody_delivery_id') || '|' ||
          (SELECT count(*) FROM dispatch.delivery_events WHERE delivery_id = '$custody_delivery_id' AND to_status = 'Cancelled') || '|' ||
          (SELECT count(*) FROM audit.audit_logs WHERE resource_kind = 'dispatch_deliveries' AND resource_id = '$custody_delivery_id' AND after_state ->> 'status' = 'Cancelled') || '|' ||
          (SELECT count(*) FROM ops.idempotency_records WHERE scope = 'delivery-cancel:$customer_id' AND key = '$custody_cancel_key')")"
if [[ "$custody_state" != "Searching|0|0|0" ]]; then
  echo "custody/cancellation race left an unexpected state: $custody_state" >&2
  exit 1
fi
echo "ROUTELY_CHECK|m005_concurrent_cancel_rejects_locked_custody_state|PASS"

cat > "$tmp_dir/custody-insert.sql" <<'SQL'
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'admin_id', true);
INSERT INTO dispatch.parcel_custody_state (parcel_id, custodian_profile_id, state_version)
VALUES (:'parcel_id'::uuid, :'customer_id'::uuid, 1);
SELECT pg_sleep(3);
COMMIT;
SQL

cat > "$tmp_dir/custody-insert-cancel.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'customer_id', true);
SET LOCAL ROLE authenticated;
SELECT public.cancel_my_delivery(:'delivery_id'::uuid, :'idempotency_key')::text;
RESET ROLE;
COMMIT;
SQL

custody_insert_app="routely_m005_custody_insert"
custody_insert_cancel_app="routely_m005_custody_insert_cancel"
PGAPPNAME="$custody_insert_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v admin_id="$admin_id" -v customer_id="$customer_id" \
  -v parcel_id="$custody_insert_first_parcel_id" \
  -f "$tmp_dir/custody-insert.sql" >"$tmp_dir/custody-insert.log" 2>&1 &
custody_insert_pid=$!
if ! wait_for_activity "$custody_insert_app" "state = 'active' AND query LIKE 'SELECT pg_sleep%'"; then
  cat "$tmp_dir/custody-insert.log" >&2
  exit 1
fi

PGAPPNAME="$custody_insert_cancel_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" \
  -v delivery_id="$custody_insert_first_delivery_id" \
  -v idempotency_key="$custody_insert_cancel_key" \
  -f "$tmp_dir/custody-insert-cancel.sql" >"$tmp_dir/custody-insert-cancel.log" 2>&1 &
custody_insert_cancel_pid=$!
if ! wait_for_activity "$custody_insert_cancel_app" \
  "state = 'active' AND wait_event_type = 'Lock' AND query LIKE 'SELECT public.cancel_my_delivery%'" \
  "$custody_insert_app"; then
  cat "$tmp_dir/custody-insert-cancel.log" >&2
  exit 1
fi
if ! wait "$custody_insert_pid"; then
  cat "$tmp_dir/custody-insert.log" >&2
  exit 1
fi
custody_insert_pid=""
if wait "$custody_insert_cancel_pid"; then
  echo "cancellation unexpectedly succeeded after concurrent custody initialization" >&2
  exit 1
fi
custody_insert_cancel_pid=""
if ! grep -Fq '23514' "$tmp_dir/custody-insert-cancel.log"; then
  echo "custody-initialization/cancellation race failed for an unexpected reason" >&2
  cat "$tmp_dir/custody-insert-cancel.log" >&2
  exit 1
fi
custody_insert_state="$(psql_local -Atc \
  "SELECT (SELECT status FROM dispatch.deliveries WHERE id = '$custody_insert_first_delivery_id') || '|' ||
          (SELECT count(*) FROM dispatch.parcel_custody_state WHERE parcel_id = '$custody_insert_first_parcel_id') || '|' ||
          (SELECT count(*) FROM dispatch.delivery_events WHERE delivery_id = '$custody_insert_first_delivery_id' AND to_status = 'Cancelled') || '|' ||
          (SELECT count(*) FROM audit.audit_logs WHERE resource_kind = 'dispatch_deliveries' AND resource_id = '$custody_insert_first_delivery_id' AND after_state ->> 'status' = 'Cancelled') || '|' ||
          (SELECT count(*) FROM ops.idempotency_records WHERE scope = 'delivery-cancel:$customer_id' AND key = '$custody_insert_cancel_key') || '|' ||
          (SELECT count(*) FROM audit.audit_logs WHERE resource_kind = 'dispatch_parcel_custody_state' AND resource_id = '$custody_insert_first_parcel_id')")"
if [[ "$custody_insert_state" != "Searching|1|0|0|0|1" ]]; then
  echo "custody-initialization-first race left an unexpected state: $custody_insert_state" >&2
  exit 1
fi
echo "ROUTELY_CHECK|m005_concurrent_custody_insert_blocks_cancel|PASS"

cat > "$tmp_dir/custody-cancel-first.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'customer_id', true);
SET LOCAL ROLE authenticated;
SELECT public.cancel_my_delivery(:'delivery_id'::uuid, :'idempotency_key')::text;
RESET ROLE;
SELECT pg_sleep(3);
COMMIT;
SQL

cat > "$tmp_dir/custody-insert-after-cancel.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'admin_id', true);
INSERT INTO dispatch.parcel_custody_state (parcel_id, custodian_profile_id, state_version)
VALUES (:'parcel_id'::uuid, :'customer_id'::uuid, 1);
COMMIT;
SQL

custody_cancel_first_app="routely_m005_custody_cancel_first"
custody_insert_after_cancel_app="routely_m005_custody_after_cancel"
PGAPPNAME="$custody_cancel_first_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" \
  -v delivery_id="$custody_cancel_first_delivery_id" \
  -v idempotency_key="$custody_cancel_first_key" \
  -f "$tmp_dir/custody-cancel-first.sql" >"$tmp_dir/custody-cancel-first.log" 2>&1 &
custody_cancel_first_pid=$!
if ! wait_for_activity "$custody_cancel_first_app" "state = 'active' AND query LIKE 'SELECT pg_sleep%'"; then
  cat "$tmp_dir/custody-cancel-first.log" >&2
  exit 1
fi

PGAPPNAME="$custody_insert_after_cancel_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v admin_id="$admin_id" -v customer_id="$customer_id" \
  -v parcel_id="$custody_cancel_first_parcel_id" \
  -f "$tmp_dir/custody-insert-after-cancel.sql" >"$tmp_dir/custody-insert-after-cancel.log" 2>&1 &
custody_insert_after_cancel_pid=$!
if ! wait_for_activity "$custody_insert_after_cancel_app" \
  "state = 'active' AND wait_event_type = 'Lock' AND query LIKE 'INSERT INTO dispatch.parcel_custody_state%'" \
  "$custody_cancel_first_app"; then
  cat "$tmp_dir/custody-insert-after-cancel.log" >&2
  exit 1
fi
if ! wait "$custody_cancel_first_pid"; then
  cat "$tmp_dir/custody-cancel-first.log" >&2
  exit 1
fi
custody_cancel_first_pid=""
if wait "$custody_insert_after_cancel_pid"; then
  echo "custody initialization unexpectedly succeeded after cancellation committed" >&2
  exit 1
fi
custody_insert_after_cancel_pid=""
if ! grep -Fq '23514' "$tmp_dir/custody-insert-after-cancel.log"; then
  echo "cancellation/custody-initialization race failed for an unexpected reason" >&2
  cat "$tmp_dir/custody-insert-after-cancel.log" >&2
  exit 1
fi
custody_cancel_first_state="$(psql_local -Atc \
  "SELECT (SELECT status FROM dispatch.deliveries WHERE id = '$custody_cancel_first_delivery_id') || '|' ||
          (SELECT count(*) FROM dispatch.parcel_custody_state WHERE parcel_id = '$custody_cancel_first_parcel_id') || '|' ||
          (SELECT count(*) FROM dispatch.delivery_events WHERE delivery_id = '$custody_cancel_first_delivery_id' AND to_status = 'Cancelled') || '|' ||
          (SELECT count(*) FROM audit.audit_logs WHERE resource_kind = 'dispatch_deliveries' AND resource_id = '$custody_cancel_first_delivery_id' AND after_state ->> 'status' = 'Cancelled') || '|' ||
          (SELECT count(*) FROM ops.idempotency_records WHERE scope = 'delivery-cancel:$customer_id' AND key = '$custody_cancel_first_key') || '|' ||
          (SELECT count(*) FROM audit.audit_logs WHERE resource_kind = 'dispatch_parcel_custody_state' AND resource_id = '$custody_cancel_first_parcel_id')")"
if [[ "$custody_cancel_first_state" != "Cancelled|0|1|1|1|0" ]]; then
  echo "cancellation-first custody race left an unexpected state: $custody_cancel_first_state" >&2
  exit 1
fi
echo "ROUTELY_CHECK|m005_concurrent_cancel_blocks_custody_insert|PASS"

delivery_count_before="$(psql_local -Atc 'SELECT count(*) FROM dispatch.deliveries')"
cat > "$tmp_dir/quote-lock.sql" <<'SQL'
BEGIN;
SELECT id FROM finance.quotations WHERE id = :'quote_id'::uuid FOR UPDATE;
SELECT pg_sleep(3);
COMMIT;
SQL

quote_lock_app="routely_m005_quote_lock"
PGAPPNAME="$quote_lock_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v quote_id="$quote_id" -f "$tmp_dir/quote-lock.sql" \
  >"$tmp_dir/quote-lock.log" 2>&1 &
quote_lock_pid=$!
if ! wait_for_activity "$quote_lock_app" "state = 'active' AND query LIKE 'SELECT pg_sleep%'"; then
  cat "$tmp_dir/quote-lock.log" >&2
  exit 1
fi

for suffix in a b; do
  cat > "$tmp_dir/booking-$suffix.sql" <<'SQL'
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT set_config(
  'request.jwt.claims',
  jsonb_build_object('sub', :'customer_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'customer_id', true);
SET LOCAL ROLE authenticated;
SELECT public.request_my_delivery_booking(:'quote_id'::uuid, :'booking_key')::text;
RESET ROLE;
COMMIT;
SQL
done

booking_a_app="routely_m005_booking_a"
booking_b_app="routely_m005_booking_b"
PGAPPNAME="$booking_a_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" -v quote_id="$quote_id" \
  -v booking_key="$booking_key_a" -f "$tmp_dir/booking-a.sql" \
  >"$tmp_dir/booking-a.log" 2>&1 &
booking_a_pid=$!
if ! wait_for_activity "$booking_a_app" \
  "state = 'active' AND wait_event_type = 'Lock' AND query LIKE 'SELECT public.request_my_delivery_booking%'" \
  "$quote_lock_app"; then
  cat "$tmp_dir/booking-a.log" >&2
  exit 1
fi

PGAPPNAME="$booking_b_app" PGOPTIONS="-c routely.verify_mode=supabase -c statement_timeout=15000 -c lock_timeout=10000" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v customer_id="$customer_id" -v quote_id="$quote_id" \
  -v booking_key="$booking_key_b" -f "$tmp_dir/booking-b.sql" \
  >"$tmp_dir/booking-b.log" 2>&1 &
booking_b_pid=$!
if ! wait_for_activity "$booking_b_app" \
  "state = 'active' AND wait_event_type = 'Lock' AND query LIKE 'SELECT public.request_my_delivery_booking%'" \
  "$quote_lock_app"; then
  cat "$tmp_dir/booking-b.log" >&2
  exit 1
fi

if ! wait "$quote_lock_pid"; then
  cat "$tmp_dir/quote-lock.log" >&2
  exit 1
fi
quote_lock_pid=""
if ! wait "$booking_a_pid"; then
  cat "$tmp_dir/booking-a.log" >&2
  exit 1
fi
booking_a_pid=""
if ! wait "$booking_b_pid"; then
  cat "$tmp_dir/booking-b.log" >&2
  exit 1
fi
booking_b_pid=""

for log_file in "$tmp_dir/booking-a.log" "$tmp_dir/booking-b.log"; do
  if ! grep -Fq '"reason": "address_persistence_unavailable"' "$log_file"; then
    echo "concurrent booking did not fail closed:" >&2
    cat "$log_file" >&2
    exit 1
  fi
done

delivery_count_after="$(psql_local -Atc 'SELECT count(*) FROM dispatch.deliveries')"
if [[ "$delivery_count_before" != "$delivery_count_after" ]]; then
  echo "concurrent unavailable booking created a delivery" >&2
  exit 1
fi
echo "ROUTELY_CHECK|m005_concurrent_booking_fail_closed|PASS"
echo "ROUTELY_CHECK|m005_concurrency_complete|PASS"
