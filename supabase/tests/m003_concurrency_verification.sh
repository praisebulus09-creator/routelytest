#!/usr/bin/env bash
set -euo pipefail

expected_db_url="postgresql://postgres:postgres@127.0.0.1:54322/postgres"
if [[ "${LOCAL_DB_URL:-}" != "$expected_db_url" ]]; then
  echo "LOCAL_DB_URL must be the fixed disposable loopback database" >&2
  exit 1
fi

if ! command -v psql >/dev/null 2>&1; then
  echo "psql is required for M003 concurrency verification" >&2
  exit 1
fi

tmp_dir="$(mktemp -d)"
journey_a_pid=""
journey_b_pid=""
confirmation_a_pid=""
confirmation_b_pid=""

cleanup() {
  for pid in "$journey_a_pid" "$journey_b_pid" "$confirmation_a_pid" "$confirmation_b_pid"; do
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    fi
  done
  rm -f \
    "$tmp_dir/journey-a.sql" "$tmp_dir/journey-b.sql" \
    "$tmp_dir/confirmation-a.sql" "$tmp_dir/confirmation-b.sql" \
    "$tmp_dir/incoming.sql" "$tmp_dir/journey-a.log" "$tmp_dir/journey-b.log" \
    "$tmp_dir/confirmation-a.log" "$tmp_dir/confirmation-b.log"
  rmdir "$tmp_dir"
}
trap cleanup EXIT

psql_local() {
  PGOPTIONS="-c routely.verify_mode=supabase" \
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

expect_unique_violation() {
  local label="$1"
  local log_file="$2"
  local constraint="$3"

  if ! grep -Fq "23505" "$log_file" \
    || ! grep -Fq "$constraint" "$log_file"; then
    echo "$label did not fail with the expected unique constraint:" >&2
    cat "$log_file" >&2
    return 1
  fi
}

admin_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
rider_a_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
rider_b_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
race_parcel_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"
custody_parcel_id="$(psql_local -Atc 'SELECT gen_random_uuid()')"

psql_local \
  -v admin_id="$admin_id" \
  -v rider_a_id="$rider_a_id" \
  -v rider_b_id="$rider_b_id" \
  -v race_parcel_id="$race_parcel_id" \
  -v custody_parcel_id="$custody_parcel_id" \
  -f - <<'SQL'
\set VERBOSITY verbose
BEGIN;

INSERT INTO auth.users (
  id, aud, role, email, phone, email_confirmed_at, phone_confirmed_at, is_anonymous
)
VALUES
  (:'admin_id', 'authenticated', 'authenticated',
   'm003-concurrency-admin-' || :'admin_id' || '@example.test',
   '+2348000000201', now(), now(), false),
  (:'rider_a_id', 'authenticated', 'authenticated',
   'm003-concurrency-rider-a-' || :'rider_a_id' || '@example.test',
   '+2348000000202', now(), now(), false),
  (:'rider_b_id', 'authenticated', 'authenticated',
   'm003-concurrency-rider-b-' || :'rider_b_id' || '@example.test',
   '+2348000000203', now(), now(), false);

SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'admin_id', true);
SELECT private.bootstrap_first_administrator(
  :'admin_id'::uuid,
  'M003 disposable concurrency test',
  'M003-CONCURRENCY-TEST',
  'Isolated local concurrency verification'
);

SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', :'rider_a_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'rider_a_id', true);
SELECT public.request_role_membership('rider') AS rider_a_membership_id \gset
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'admin_id', true);
SELECT public.staff_decide_role_membership(
  :'rider_a_membership_id'::uuid,
  'approve',
  'M003 concurrency fixture'
);

SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', :'rider_b_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'rider_b_id', true);
SELECT public.request_role_membership('rider') AS rider_b_membership_id \gset
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', :'admin_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'admin_id', true);
SELECT public.staff_decide_role_membership(
  :'rider_b_membership_id'::uuid,
  'approve',
  'M003 concurrency fixture'
);

INSERT INTO dispatch.parcels (id, parcel_code, created_by_profile_id)
VALUES (
  :'race_parcel_id'::uuid,
  'M003-RACE-' || :'race_parcel_id',
  :'admin_id'::uuid
);

SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', :'rider_a_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'rider_a_id', true);
INSERT INTO dispatch.parcels (id, parcel_code, created_by_profile_id)
VALUES (
  :'custody_parcel_id'::uuid,
  'M003-CUSTODY-RACE-' || :'custody_parcel_id',
  :'rider_a_id'::uuid
);
INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
VALUES (:'custody_parcel_id'::uuid, :'rider_a_id'::uuid);
INSERT INTO dispatch.parcel_custody_state (
  parcel_id, custodian_profile_id, state_version
)
VALUES (:'custody_parcel_id'::uuid, :'rider_a_id'::uuid, 1);
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', :'rider_a_id', 'role', 'authenticated')::text,
  true
);
SELECT set_config('request.jwt.claim.sub', :'rider_a_id', true);
INSERT INTO dispatch.parcel_custody_transfers (
  delivery_id,
  parcel_id,
  from_profile_id,
  to_profile_id,
  expected_state_version,
  resulting_state_version
)
SELECT d.id, d.parcel_id, :'rider_a_id'::uuid, :'rider_b_id'::uuid, 1, 2
FROM dispatch.deliveries d
WHERE d.parcel_id = :'custody_parcel_id'::uuid;

COMMIT;
SQL

transfer_id="$(psql_local -Atc \
  "SELECT id FROM dispatch.parcel_custody_transfers WHERE parcel_id = '$custody_parcel_id'")"

active_journeys_before="$(psql_local -Atc \
  "SELECT count(*) FROM dispatch.deliveries WHERE parcel_id = '$race_parcel_id' AND NOT is_terminal")"
if [[ "$active_journeys_before" != "0" ]]; then
  echo "Expected no active journey before the race, found $active_journeys_before" >&2
  exit 1
fi

cat > "$tmp_dir/journey-a.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SELECT set_config('request.jwt.claims', json_build_object('sub', :'actor_id', 'role', 'authenticated')::text, true);
SELECT set_config('request.jwt.claim.sub', :'actor_id', true);
INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
VALUES (:'parcel_id'::uuid, :'actor_id'::uuid);
SELECT pg_sleep(20);
COMMIT;
SQL

cat > "$tmp_dir/journey-b.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SELECT set_config('request.jwt.claims', json_build_object('sub', :'actor_id', 'role', 'authenticated')::text, true);
SELECT set_config('request.jwt.claim.sub', :'actor_id', true);
INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
VALUES (:'parcel_id'::uuid, :'actor_id'::uuid);
COMMIT;
SQL

journey_a_app="routely_m003_journey_a"
journey_b_app="routely_m003_journey_b"
PGAPPNAME="$journey_a_app" PGOPTIONS="-c routely.verify_mode=supabase" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v actor_id="$admin_id" -v parcel_id="$race_parcel_id" \
  -f "$tmp_dir/journey-a.sql" >"$tmp_dir/journey-a.log" 2>&1 &
journey_a_pid=$!
if ! wait_for_activity "$journey_a_app" "state = 'active' AND query LIKE 'SELECT pg_sleep%'"; then
  cat "$tmp_dir/journey-a.log" >&2
  exit 1
fi

PGAPPNAME="$journey_b_app" PGOPTIONS="-c routely.verify_mode=supabase" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v actor_id="$admin_id" -v parcel_id="$race_parcel_id" \
  -f "$tmp_dir/journey-b.sql" >"$tmp_dir/journey-b.log" 2>&1 &
journey_b_pid=$!
if ! wait_for_activity "$journey_b_app" \
  "state = 'active' AND wait_event_type = 'Lock' AND query LIKE 'INSERT INTO dispatch.deliveries%'" \
  "$journey_a_app"; then
  cat "$tmp_dir/journey-b.log" >&2
  exit 1
fi

if ! wait "$journey_a_pid"; then
  cat "$tmp_dir/journey-a.log" >&2
  exit 1
fi
journey_a_pid=""
if wait "$journey_b_pid"; then
  journey_b_pid=""
  echo "concurrent duplicate active journey unexpectedly succeeded" >&2
  exit 1
fi
journey_b_pid=""
expect_unique_violation \
  "concurrent duplicate active journey" \
  "$tmp_dir/journey-b.log" \
  "deliveries_one_active_journey_per_parcel"

active_journeys="$(psql_local -Atc \
  "SELECT count(*) FROM dispatch.deliveries WHERE parcel_id = '$race_parcel_id' AND NOT is_terminal")"
if [[ "$active_journeys" != "1" ]]; then
  echo "Expected exactly one active journey, found $active_journeys" >&2
  exit 1
fi
echo "ROUTELY_CHECK|m003_concurrent_journey_unique|PASS"

cat > "$tmp_dir/confirmation-a.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SELECT set_config('request.jwt.claims', json_build_object('sub', :'actor_id', 'role', 'authenticated')::text, true);
SELECT set_config('request.jwt.claim.sub', :'actor_id', true);
INSERT INTO dispatch.custody_transfer_confirmations (transfer_id, confirming_party, profile_id)
VALUES (:'transfer_id'::uuid, 'outgoing', :'actor_id'::uuid);
SELECT pg_sleep(20);
COMMIT;
SQL

cat > "$tmp_dir/confirmation-b.sql" <<'SQL'
\set VERBOSITY verbose
BEGIN;
SELECT set_config('request.jwt.claims', json_build_object('sub', :'actor_id', 'role', 'authenticated')::text, true);
SELECT set_config('request.jwt.claim.sub', :'actor_id', true);
INSERT INTO dispatch.custody_transfer_confirmations (transfer_id, confirming_party, profile_id)
VALUES (:'transfer_id'::uuid, 'outgoing', :'actor_id'::uuid);
COMMIT;
SQL

confirmation_a_app="routely_m003_confirmation_a"
confirmation_b_app="routely_m003_confirmation_b"
PGAPPNAME="$confirmation_a_app" PGOPTIONS="-c routely.verify_mode=supabase" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v actor_id="$rider_a_id" -v transfer_id="$transfer_id" \
  -f "$tmp_dir/confirmation-a.sql" >"$tmp_dir/confirmation-a.log" 2>&1 &
confirmation_a_pid=$!
if ! wait_for_activity "$confirmation_a_app" "state = 'active' AND query LIKE 'SELECT pg_sleep%'"; then
  cat "$tmp_dir/confirmation-a.log" >&2
  exit 1
fi

PGAPPNAME="$confirmation_b_app" PGOPTIONS="-c routely.verify_mode=supabase" \
  psql "$LOCAL_DB_URL" -X -v ON_ERROR_STOP=1 \
  -v actor_id="$rider_a_id" -v transfer_id="$transfer_id" \
  -f "$tmp_dir/confirmation-b.sql" >"$tmp_dir/confirmation-b.log" 2>&1 &
confirmation_b_pid=$!
if ! wait_for_activity "$confirmation_b_app" \
  "state = 'active' AND wait_event_type = 'Lock' AND query LIKE 'INSERT INTO dispatch.custody_transfer_confirmations%'" \
  "$confirmation_a_app"; then
  cat "$tmp_dir/confirmation-b.log" >&2
  exit 1
fi

if ! wait "$confirmation_a_pid"; then
  cat "$tmp_dir/confirmation-a.log" >&2
  exit 1
fi
confirmation_a_pid=""
if wait "$confirmation_b_pid"; then
  confirmation_b_pid=""
  echo "concurrent duplicate custody confirmation unexpectedly succeeded" >&2
  exit 1
fi
confirmation_b_pid=""
expect_unique_violation \
  "concurrent duplicate custody confirmation" \
  "$tmp_dir/confirmation-b.log" \
  "custody_transfer_confirmations_party_unique"

cat > "$tmp_dir/incoming.sql" <<'SQL'
BEGIN;
SELECT set_config('request.jwt.claims', json_build_object('sub', :'actor_id', 'role', 'authenticated')::text, true);
SELECT set_config('request.jwt.claim.sub', :'actor_id', true);
INSERT INTO dispatch.custody_transfer_confirmations (transfer_id, confirming_party, profile_id)
VALUES (:'transfer_id'::uuid, 'incoming', :'actor_id'::uuid);
COMMIT;
SQL
psql_local \
  -v actor_id="$rider_b_id" \
  -v transfer_id="$transfer_id" \
  -f "$tmp_dir/incoming.sql"

confirmation_count="$(psql_local -Atc \
  "SELECT count(*) FROM dispatch.custody_transfer_confirmations WHERE transfer_id = '$transfer_id'")"
if [[ "$confirmation_count" != "2" ]]; then
  echo "Expected two distinct custody confirmations, found $confirmation_count" >&2
  exit 1
fi
echo "ROUTELY_CHECK|m003_concurrent_confirmation_serialized|PASS"
echo "ROUTELY_CHECK|m003_concurrency_complete|PASS"
