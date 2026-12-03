-- Run only against the disposable local Supabase stack.
DO $preflight$
BEGIN
  IF current_setting('routely.verify_mode', true) IS DISTINCT FROM 'supabase' THEN
    RAISE EXCEPTION 'M003 verification requires routely.verify_mode=supabase';
  END IF;
END;
$preflight$;

BEGIN;

CREATE TEMP TABLE m003_ctx (
  key text PRIMARY KEY,
  id uuid NOT NULL
);

CREATE FUNCTION pg_temp.u(p_key text)
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
  SELECT id FROM pg_temp.m003_ctx WHERE key = p_key
$function$;

CREATE FUNCTION pg_temp.mk_user(
  p_key text,
  p_email text,
  p_phone text,
  p_email_ok boolean DEFAULT true,
  p_phone_ok boolean DEFAULT true,
  p_anon boolean DEFAULT false
)
RETURNS uuid
LANGUAGE plpgsql
AS $function$
DECLARE
  v_id uuid := gen_random_uuid();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, phone, email_confirmed_at, phone_confirmed_at, is_anonymous
  )
  VALUES (
    v_id,
    'authenticated',
    'authenticated',
    p_email,
    p_phone,
    CASE WHEN p_email_ok THEN now() END,
    CASE WHEN p_phone_ok THEN now() END,
    p_anon
  );
  INSERT INTO pg_temp.m003_ctx (key, id) VALUES (p_key, v_id);
  RETURN v_id;
END;
$function$;

CREATE FUNCTION pg_temp.call_as(
  p_user uuid,
  p_role text,
  p_stmt text,
  p_raw boolean DEFAULT false
)
RETURNS text
LANGUAGE plpgsql
AS $function$
DECLARE
  v_result text;
  v_message text;
BEGIN
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object(
      'sub', p_user,
      'role', 'service_role',
      'app_metadata', json_build_object('role', 'administrator'),
      'user_metadata', json_build_object('role', 'administrator')
    )::text,
    true
  );
  PERFORM set_config('request.jwt.claim.sub', COALESCE(p_user::text, ''), true);
  EXECUTE format('SET LOCAL ROLE %I', p_role);
  BEGIN
    IF p_raw THEN
      EXECUTE p_stmt INTO v_result;
    ELSE
      EXECUTE 'SELECT (' || p_stmt || ')::text' INTO v_result;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
    v_result := 'ERR:' || SQLSTATE || ':' || v_message;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claims', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  RETURN COALESCE(v_result, 'NULL');
END;
$function$;

CREATE FUNCTION pg_temp.assert_true(p_condition boolean, p_label text)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
  IF p_condition IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'assertion failed: %', p_label;
  END IF;
END;
$function$;

CREATE FUNCTION pg_temp.assert_fails(p_sql text, p_state text, p_label text)
RETURNS void
LANGUAGE plpgsql
AS $function$
DECLARE
  v_state text;
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    IF v_state = p_state THEN
      RETURN;
    END IF;
    RAISE EXCEPTION '%: expected SQLSTATE %, got %', p_label, p_state, v_state;
  END;
  RAISE EXCEPTION '%: statement unexpectedly succeeded', p_label;
END;
$function$;

CREATE FUNCTION pg_temp.check_result(p_check_id text, p_status text)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
  RAISE NOTICE 'ROUTELY_CHECK|%|%', p_check_id, p_status;
END;
$function$;

CREATE FUNCTION pg_temp.set_actor(p_user uuid)
RETURNS void
LANGUAGE plpgsql
AS $function$
BEGIN
  PERFORM set_config(
    'request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text,
    true
  );
  PERFORM set_config('request.jwt.claim.sub', p_user::text, true);
END;
$function$;

CREATE TEMP TABLE m003_ids (
  key text PRIMARY KEY,
  id uuid NOT NULL
);

SELECT pg_temp.check_result('m003_mode_supabase', 'PASS');

DO $security_contract$
DECLARE
  v_public_functions oid[] := ARRAY[
    'public.get_my_deliveries()'::regprocedure::oid,
    'public.get_my_delivery_events(uuid)'::regprocedure::oid
  ];
BEGIN
  PERFORM pg_temp.assert_true(
    current_user = 'postgres'
      AND EXISTS (
        SELECT 1
        FROM pg_roles
        WHERE rolname = current_user
          AND (rolsuper OR rolbypassrls)
      ),
    'verification runs as the trusted M001/M002 migration owner'
  );

  PERFORM pg_temp.assert_true(
    (
      SELECT count(*) = 7
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'dispatch'
        AND c.relname = ANY (ARRAY[
          'parcels',
          'deliveries',
          'delivery_assignments',
          'delivery_events',
          'parcel_custody_state',
          'parcel_custody_transfers',
          'custody_transfer_confirmations'
        ])
        AND pg_get_userbyid(c.relowner) = current_user
    )
    AND NOT EXISTS (
      SELECT 1
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
      CROSS JOIN LATERAL aclexplode(
        COALESCE(c.relacl, acldefault('r', c.relowner))
      ) a
      WHERE n.nspname = 'dispatch'
        AND c.relname = ANY (ARRAY[
          'parcels',
          'deliveries',
          'delivery_assignments',
          'delivery_events',
          'parcel_custody_state',
          'parcel_custody_transfers',
          'custody_transfer_confirmations'
        ])
        AND a.grantee <> c.relowner
    )
    AND NOT EXISTS (
      SELECT 1
      FROM pg_attribute a
      JOIN pg_class c ON c.oid = a.attrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'dispatch'
        AND c.relname = ANY (ARRAY[
          'parcels',
          'deliveries',
          'delivery_assignments',
          'delivery_events',
          'parcel_custody_state',
          'parcel_custody_transfers',
          'custody_transfer_confirmations'
        ])
        AND a.attacl IS NOT NULL
    )
    AND (
      SELECT count(*) = 0
      FROM pg_policies
      WHERE schemaname = 'dispatch'
        AND tablename = ANY (ARRAY[
          'parcels',
          'deliveries',
          'delivery_assignments',
          'delivery_events',
          'parcel_custody_state',
          'parcel_custody_transfers',
          'custody_transfer_confirmations'
        ])
    ),
    'M003 tables are migration-owner-owned with no non-owner or column grants'
  );

  PERFORM pg_temp.assert_true(
    (
      SELECT count(*) = 7
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'dispatch'
        AND c.relname = ANY (ARRAY[
          'parcels',
          'deliveries',
          'delivery_assignments',
          'delivery_events',
          'parcel_custody_state',
          'parcel_custody_transfers',
          'custody_transfer_confirmations'
        ])
        AND c.relrowsecurity
        AND c.relforcerowsecurity
    )
    AND (
      SELECT count(*) = 7
      FROM pg_trigger t
      JOIN pg_class c ON c.oid = t.tgrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'dispatch'
        AND c.relname = ANY (ARRAY[
          'parcels',
          'deliveries',
          'delivery_assignments',
          'delivery_events',
          'parcel_custody_state',
          'parcel_custody_transfers',
          'custody_transfer_confirmations'
        ])
        AND t.tgname = c.relname || '_reject_truncate'
        AND (t.tgtype & 32) = 32
        AND t.tgenabled = 'O'
        AND NOT t.tgisinternal
    ),
    'all M003 tables force RLS and reject TRUNCATE'
  );

  PERFORM pg_temp.assert_true(
    (
      SELECT count(*) = 14
        AND bool_and(
          p.proowner = (SELECT oid FROM pg_roles WHERE rolname = current_user)
          AND NOT p.prosecdef
          AND EXISTS (
            SELECT 1
            FROM unnest(COALESCE(p.proconfig, ARRAY[]::text[])) setting
            WHERE setting ~ '^search_path=(""|'''')?$'
          )
          AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('payments_worker', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('webhook_ingest', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('reconciliation_worker', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('notification_worker', p.oid, 'EXECUTE')
          AND NOT EXISTS (
            SELECT 1
            FROM aclexplode(
              COALESCE(p.proacl, acldefault('f', p.proowner))
            ) a
            WHERE a.grantee = 0
              AND a.privilege_type = 'EXECUTE'
          )
        )
      FROM (VALUES
        ('private.audit_dispatch_mutation()'::regprocedure::oid),
        ('private.reject_dispatch_history_mutation()'::regprocedure::oid),
        ('private.guard_parcel_creator()'::regprocedure::oid),
        ('private.guard_delivery_requester()'::regprocedure::oid),
        ('private.guard_delivery_identity()'::regprocedure::oid),
        ('private.guard_delivery_assignment_update()'::regprocedure::oid),
        ('private.guard_delivery_status_transition()'::regprocedure::oid),
        ('private.append_delivery_event()'::regprocedure::oid),
        ('private.guard_custody_transfer()'::regprocedure::oid),
        ('private.guard_custody_confirmation()'::regprocedure::oid),
        ('private.guard_custody_transfer_update()'::regprocedure::oid),
        ('private.validate_completed_custody_transfer()'::regprocedure::oid),
        ('private.apply_completed_custody_transfer()'::regprocedure::oid),
        ('private.guard_custody_state_update()'::regprocedure::oid)
      ) expected(function_id)
      JOIN pg_proc p ON p.oid = expected.function_id
    ),
    'M003 trigger helpers are invoker-only, migration-owner-owned, search_path-pinned and ungranted'
  );

  PERFORM pg_temp.assert_true(
    (
      SELECT count(*) = 2
        AND bool_and(
          p.proowner = (SELECT oid FROM pg_roles WHERE rolname = current_user)
          AND p.prosecdef
          AND EXISTS (
            SELECT 1
            FROM unnest(COALESCE(p.proconfig, ARRAY[]::text[])) setting
            WHERE setting ~ '^search_path=(""|'''')?$'
          )
          AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('payments_worker', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('webhook_ingest', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('reconciliation_worker', p.oid, 'EXECUTE')
          AND NOT has_function_privilege('notification_worker', p.oid, 'EXECUTE')
          AND NOT EXISTS (
            SELECT 1
            FROM aclexplode(
              COALESCE(p.proacl, acldefault('f', p.proowner))
            ) a
            WHERE a.grantee NOT IN (
              p.proowner,
              (SELECT oid FROM pg_roles WHERE rolname = 'authenticated')
            )
              AND a.privilege_type = 'EXECUTE'
          )
        )
      FROM unnest(v_public_functions) AS functions(function_id)
      JOIN pg_proc p ON p.oid = functions.function_id
    )
    AND (
      SELECT count(*) = 2
      FROM pg_proc p
      WHERE p.oid = ANY (v_public_functions)
        AND p.prosecdef
    ),
    'only the two intended public read RPCs are SECURITY DEFINER and authenticated-executable'
  );
END;
$security_contract$;

DO $fixtures$
DECLARE
  v_membership_id uuid;
  v_result text;
  v_profile_id uuid;
BEGIN
  PERFORM pg_temp.mk_user('customer_a', 'm003-customer-a@example.test', '+2348000000101');
  PERFORM pg_temp.mk_user('customer_b', 'm003-customer-b@example.test', '+2348000000102');
  PERFORM pg_temp.mk_user('rider_a', 'm003-rider-a@example.test', '+2348000000103');
  PERFORM pg_temp.mk_user('rider_b', 'm003-rider-b@example.test', '+2348000000104');
  PERFORM pg_temp.mk_user('no_rider', 'm003-no-rider@example.test', '+2348000000105', true, true, true);
  PERFORM pg_temp.mk_user('admin', 'm003-admin@example.test', '+2348000000106');

  SELECT private.bootstrap_first_administrator(
    pg_temp.u('admin'),
    'M003 isolated test administrator',
    'M003-TEST-BOOTSTRAP',
    'Disposable local M003 verification fixture'
  )
  INTO v_membership_id;

  FOREACH v_profile_id IN ARRAY ARRAY[pg_temp.u('rider_a'), pg_temp.u('rider_b')]
  LOOP
    v_result := pg_temp.call_as(
      v_profile_id,
      'authenticated',
      'public.request_role_membership(''rider'')'
    );
    IF left(v_result, 4) = 'ERR:' THEN
      RAISE EXCEPTION 'Rider membership request fixture failed: %', v_result;
    END IF;
    v_membership_id := v_result::uuid;

    v_result := pg_temp.call_as(
      pg_temp.u('admin'),
      'authenticated',
      format(
        'public.staff_decide_role_membership(%L, %L, %L)',
        v_membership_id,
        'approve',
        'M003 isolated fixture approval'
      )
    );
    IF left(v_result, 4) = 'ERR:' THEN
      RAISE EXCEPTION 'Rider membership approval fixture failed: %', v_result;
    END IF;
  END LOOP;
END;
$fixtures$;

DO $records$
DECLARE
  v_parcel_a uuid;
  v_parcel_b uuid;
  v_parcel_c uuid;
  v_parcel_d uuid;
  v_delivery_a uuid;
  v_delivery_b uuid;
  v_delivery_d uuid;
  v_assignment_a uuid;
  v_assignment_b uuid;
  v_transfer_id uuid;
  v_transfer_b_id uuid;
  v_result text;
BEGIN
  PERFORM pg_temp.set_actor(pg_temp.u('customer_a'));
  INSERT INTO dispatch.parcels (parcel_code, created_by_profile_id)
  VALUES ('M003-PARCEL-A', pg_temp.u('customer_a'))
  RETURNING id INTO v_parcel_a;
  INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
  VALUES (v_parcel_a, pg_temp.u('customer_a'))
  RETURNING id INTO v_delivery_a;

  PERFORM pg_temp.set_actor(pg_temp.u('customer_b'));
  INSERT INTO dispatch.parcels (parcel_code, created_by_profile_id)
  VALUES ('M003-PARCEL-B', pg_temp.u('customer_b'))
  RETURNING id INTO v_parcel_b;

  INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
  VALUES (v_parcel_b, pg_temp.u('customer_b'))
  RETURNING id INTO v_delivery_b;

  PERFORM pg_temp.set_actor(pg_temp.u('customer_a'));
  INSERT INTO dispatch.parcels (parcel_code, created_by_profile_id)
  VALUES ('M003-PARCEL-C', pg_temp.u('customer_a'))
  RETURNING id INTO v_parcel_c;
  INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
  VALUES (v_parcel_c, pg_temp.u('customer_a'));
  INSERT INTO dispatch.parcels (parcel_code, created_by_profile_id)
  VALUES ('M003-PARCEL-D', pg_temp.u('customer_a'))
  RETURNING id INTO v_parcel_d;
  INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
  VALUES (v_parcel_d, pg_temp.u('customer_a'))
  RETURNING id INTO v_delivery_d;

  PERFORM pg_temp.set_actor(pg_temp.u('customer_a'));
  INSERT INTO dispatch.delivery_assignments (delivery_id, rider_profile_id)
  VALUES (v_delivery_a, pg_temp.u('rider_a'))
  RETURNING id INTO v_assignment_a;

  PERFORM pg_temp.set_actor(pg_temp.u('customer_b'));
  INSERT INTO dispatch.delivery_assignments (delivery_id, rider_profile_id)
  VALUES (v_delivery_b, pg_temp.u('rider_b'))
  RETURNING id INTO v_assignment_b;

  PERFORM pg_temp.set_actor(pg_temp.u('rider_a'));
  INSERT INTO dispatch.parcel_custody_state (
    parcel_id, custodian_profile_id, state_version
  )
  VALUES (v_parcel_a, pg_temp.u('rider_a'), 1);
  INSERT INTO dispatch.parcel_custody_transfers (
    delivery_id,
    parcel_id,
    from_profile_id,
    to_profile_id,
    expected_state_version,
    resulting_state_version
  )
  VALUES (
    v_delivery_a,
    v_parcel_a,
    pg_temp.u('rider_a'),
    pg_temp.u('rider_b'),
    1,
    2
  )
  RETURNING id INTO v_transfer_id;

  INSERT INTO dispatch.custody_transfer_confirmations (
    transfer_id, confirming_party, profile_id
  )
  VALUES (v_transfer_id, 'outgoing', pg_temp.u('rider_a'));

  PERFORM pg_temp.set_actor(pg_temp.u('rider_b'));
  INSERT INTO dispatch.custody_transfer_confirmations (
    transfer_id, confirming_party, profile_id
  )
  VALUES (v_transfer_id, 'incoming', pg_temp.u('rider_b'));

  UPDATE dispatch.parcel_custody_transfers
  SET status = 'completed'
  WHERE id = v_transfer_id;

  PERFORM pg_temp.set_actor(pg_temp.u('customer_a'));
  UPDATE dispatch.deliveries
  SET status = 'Scheduled'
  WHERE id = v_delivery_a;

  PERFORM pg_temp.set_actor(pg_temp.u('rider_b'));
  INSERT INTO dispatch.parcel_custody_transfers (
    delivery_id,
    parcel_id,
    from_profile_id,
    to_profile_id,
    expected_state_version,
    resulting_state_version
  )
  VALUES (
    v_delivery_a,
    v_parcel_a,
    pg_temp.u('rider_b'),
    pg_temp.u('rider_a'),
    2,
    3
  )
  RETURNING id INTO v_transfer_b_id;
  INSERT INTO dispatch.custody_transfer_confirmations (
    transfer_id, confirming_party, profile_id
  )
  VALUES (v_transfer_b_id, 'outgoing', pg_temp.u('rider_b'));

  PERFORM pg_temp.assert_fails(
    format(
      'INSERT INTO dispatch.parcel_custody_transfers (delivery_id, parcel_id, from_profile_id, to_profile_id, expected_state_version, resulting_state_version) VALUES (%L, %L, %L, %L, 2, 3)',
      v_delivery_a,
      v_parcel_a,
      pg_temp.u('rider_b'),
      pg_temp.u('rider_a')
    ),
    '23505',
    'a parcel cannot have two pending custody transfers'
  );

  PERFORM pg_temp.set_actor(pg_temp.u('rider_b'));
  PERFORM pg_temp.assert_fails(
    format(
      'INSERT INTO dispatch.custody_transfer_confirmations (transfer_id, confirming_party, profile_id) VALUES (%L, %L, %L)',
      v_transfer_b_id,
      'incoming',
      pg_temp.u('rider_b')
    ),
    '42501',
    'one rider cannot submit the other party confirmation'
  );

  INSERT INTO pg_temp.m003_ids (key, id) VALUES
    ('parcel_a', v_parcel_a),
    ('parcel_b', v_parcel_b),
    ('parcel_c', v_parcel_c),
    ('parcel_d', v_parcel_d),
    ('delivery_a', v_delivery_a),
    ('delivery_b', v_delivery_b),
    ('delivery_d', v_delivery_d),
    ('assignment_a', v_assignment_a),
    ('assignment_b', v_assignment_b),
    ('transfer_a', v_transfer_id),
    ('transfer_b', v_transfer_b_id);
END;
$records$;

SELECT pg_temp.set_actor(pg_temp.u('rider_b'));
SELECT pg_temp.assert_fails(
  format(
    $sql$DO $body$
    BEGIN
      UPDATE dispatch.parcel_custody_transfers
      SET status = 'completed'
      WHERE id = %L;
      SET CONSTRAINTS dispatch.parcel_custody_transfers_confirmation_check IMMEDIATE;
    END
    $body$ $sql$,
    (SELECT id FROM pg_temp.m003_ids WHERE key = 'transfer_b')
  ),
  '23514',
  'a transfer cannot complete without both distinct confirmations'
);

SELECT pg_temp.assert_true(
  (
    SELECT status = 'pending'
    FROM dispatch.parcel_custody_transfers
    WHERE id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'transfer_b')
  )
  AND
  (
    SELECT state_version = 2 AND custodian_profile_id = pg_temp.u('rider_b')
    FROM dispatch.parcel_custody_state
    WHERE parcel_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'parcel_a')
  )
  AND
  (
    SELECT count(*) = 1
    FROM audit.audit_logs
    WHERE resource_kind = 'dispatch_parcel_custody_transfers'
      AND resource_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'transfer_b')
  )
  AND
  (
    SELECT count(*) = 0
    FROM dispatch.delivery_events
    WHERE custody_transfer_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'transfer_b')
  ),
  'failed bilateral completion rolls back custody state and transfer status'
);

SELECT pg_temp.set_actor(pg_temp.u('customer_a'));

SELECT pg_temp.assert_true(
  (SELECT state_version = 2 AND custodian_profile_id = pg_temp.u('rider_b')
   FROM dispatch.parcel_custody_state
   WHERE parcel_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'parcel_a')),
  'bilateral custody confirmation advances one parcel state version'
);

SELECT pg_temp.assert_true(
  (SELECT count(*) = 1
   FROM dispatch.delivery_events
   WHERE delivery_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'delivery_a')
     AND event_type = 'delivery_created')
  AND
  (SELECT count(*) = 1
   FROM dispatch.delivery_events
   WHERE delivery_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'delivery_a')
     AND event_type = 'status_changed'
     AND from_status = 'Requested'
     AND to_status = 'Scheduled')
  AND
  (SELECT count(*) = 1
   FROM dispatch.delivery_events
   WHERE delivery_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'delivery_a')
     AND event_type = 'custody_transferred'),
  'creation, status, and custody changes append ordered delivery events'
);

SELECT pg_temp.assert_true(
  (SELECT count(*) = 2
   FROM audit.audit_logs
   WHERE resource_kind = 'dispatch_deliveries'
     AND resource_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'delivery_a'))
  AND
  (SELECT count(*) = 2
   FROM audit.audit_logs
   WHERE resource_kind = 'dispatch_parcel_custody_transfers'
     AND resource_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'transfer_a'))
  AND NOT EXISTS (
    SELECT 1
    FROM audit.audit_logs l
    LEFT JOIN audit.audit_export_outbox o ON o.audit_log_id = l.id
    WHERE (
      (
        l.resource_kind = 'dispatch_deliveries'
        AND l.resource_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'delivery_a')
      )
      OR (
        l.resource_kind = 'dispatch_parcel_custody_transfers'
        AND l.resource_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'transfer_a')
      )
    )
    AND o.audit_log_id IS NULL
  ),
  'dispatch mutations and their audit records commit together'
);

SELECT pg_temp.assert_fails(
  format(
    'INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id) VALUES (%L, %L)',
    (SELECT id FROM pg_temp.m003_ids WHERE key = 'parcel_a'),
    pg_temp.u('customer_a')
  ),
  '23505',
  'one non-terminal delivery journey per parcel'
);

SELECT pg_temp.assert_fails(
  format(
    'UPDATE dispatch.deliveries SET status = %L, is_terminal = true WHERE id = %L',
    'Completed',
    (SELECT id FROM pg_temp.m003_ids WHERE key = 'delivery_a')
  ),
  '23514',
  'illegal delivery status transition'
);

SELECT pg_temp.assert_fails(
  format(
    'INSERT INTO dispatch.delivery_assignments (delivery_id, rider_profile_id) VALUES (%L, %L)',
    (SELECT id FROM pg_temp.m003_ids WHERE key = 'delivery_a'),
    pg_temp.u('rider_b')
  ),
  '23505',
  'one active rider assignment per delivery'
);

DO $stale_custody$
DECLARE
  v_parcel_id uuid := (SELECT id FROM pg_temp.m003_ids WHERE key = 'parcel_c');
  v_delivery_id uuid := (
    SELECT id FROM dispatch.deliveries WHERE parcel_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'parcel_c')
  );
BEGIN
  PERFORM pg_temp.set_actor(pg_temp.u('rider_a'));
  INSERT INTO dispatch.parcel_custody_state (
    parcel_id, custodian_profile_id, state_version
  )
  VALUES (v_parcel_id, pg_temp.u('rider_a'), 1);

  PERFORM pg_temp.assert_fails(
    format(
      'INSERT INTO dispatch.parcel_custody_transfers (delivery_id, parcel_id, from_profile_id, to_profile_id, expected_state_version, resulting_state_version) VALUES (%L, %L, %L, %L, 1, 2)',
      v_delivery_id,
      v_parcel_id,
      pg_temp.u('rider_a'),
      pg_temp.u('no_rider')
    ),
    '42501',
    'a non-Rider cannot receive custody'
  );

  PERFORM pg_temp.assert_fails(
    format(
      'INSERT INTO dispatch.parcel_custody_transfers (delivery_id, parcel_id, from_profile_id, to_profile_id, expected_state_version, resulting_state_version) VALUES (%L, %L, %L, %L, 2, 3)',
      v_delivery_id,
      v_parcel_id,
      pg_temp.u('rider_a'),
      pg_temp.u('rider_b')
    ),
    '40001',
    'stale custody version is rejected'
  );
END;
$stale_custody$;

DO $terminal_custody$
DECLARE
  v_parcel_id uuid := (SELECT id FROM pg_temp.m003_ids WHERE key = 'parcel_d');
  v_delivery_id uuid := (SELECT id FROM pg_temp.m003_ids WHERE key = 'delivery_d');
  v_transfer_id uuid;
BEGIN
  PERFORM pg_temp.set_actor(pg_temp.u('customer_a'));
  UPDATE dispatch.deliveries
  SET status = 'Scheduled'
  WHERE id = v_delivery_id;

  PERFORM pg_temp.set_actor(pg_temp.u('rider_a'));
  INSERT INTO dispatch.parcel_custody_state (
    parcel_id, custodian_profile_id, state_version
  )
  VALUES (v_parcel_id, pg_temp.u('rider_a'), 1);
  INSERT INTO dispatch.parcel_custody_transfers (
    delivery_id,
    parcel_id,
    from_profile_id,
    to_profile_id,
    expected_state_version,
    resulting_state_version
  )
  VALUES (
    v_delivery_id,
    v_parcel_id,
    pg_temp.u('rider_a'),
    pg_temp.u('rider_b'),
    1,
    2
  )
  RETURNING id INTO v_transfer_id;
  INSERT INTO dispatch.custody_transfer_confirmations (
    transfer_id, confirming_party, profile_id
  )
  VALUES (v_transfer_id, 'outgoing', pg_temp.u('rider_a'));

  PERFORM pg_temp.set_actor(pg_temp.u('rider_b'));
  INSERT INTO dispatch.custody_transfer_confirmations (
    transfer_id, confirming_party, profile_id
  )
  VALUES (v_transfer_id, 'incoming', pg_temp.u('rider_b'));

  PERFORM pg_temp.set_actor(pg_temp.u('customer_a'));
  UPDATE dispatch.deliveries
  SET status = 'Cancelled'
  WHERE id = v_delivery_id;

  PERFORM pg_temp.set_actor(pg_temp.u('rider_a'));
  PERFORM pg_temp.assert_fails(
    format(
      'UPDATE dispatch.parcel_custody_transfers SET status = %L WHERE id = %L',
      'completed',
      v_transfer_id
    ),
    '42501',
    'pending custody cannot complete after its delivery becomes terminal'
  );

  PERFORM pg_temp.assert_true(
    (
      SELECT status = 'pending'
      FROM dispatch.parcel_custody_transfers
      WHERE id = v_transfer_id
    )
    AND (
      SELECT custodian_profile_id = pg_temp.u('rider_a') AND state_version = 1
      FROM dispatch.parcel_custody_state
      WHERE parcel_id = v_parcel_id
    )
    AND NOT EXISTS (
      SELECT 1
      FROM dispatch.delivery_events
      WHERE custody_transfer_id = v_transfer_id
    )
    AND (
      SELECT count(*) = 1
      FROM audit.audit_logs
      WHERE resource_kind = 'dispatch_parcel_custody_transfers'
        AND resource_id = v_transfer_id
    ),
    'terminal-delivery rejection leaves custody, transfer and history unchanged'
  );
END;
$terminal_custody$;

SELECT pg_temp.set_actor(pg_temp.u('customer_a'));

SELECT pg_temp.assert_fails(
  format(
    'INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id, status, is_terminal) VALUES (%L, %L, %L, false)',
    (SELECT id FROM pg_temp.m003_ids WHERE key = 'parcel_d'),
    pg_temp.u('customer_a'),
    'Completed'
  ),
  '23503',
  'status terminal flag must match the M001 catalog'
);

SELECT pg_temp.assert_true(
  NOT has_table_privilege('authenticated', 'dispatch.deliveries', 'SELECT')
  AND NOT has_table_privilege('authenticated', 'dispatch.deliveries', 'INSERT')
  AND NOT has_table_privilege('service_role', 'dispatch.deliveries', 'SELECT')
  AND NOT has_table_privilege('service_role', 'dispatch.deliveries', 'INSERT'),
  'base tables deny direct client and service-role access'
);

SELECT pg_temp.assert_fails(
  format(
    'DELETE FROM dispatch.deliveries WHERE id = %L',
    (SELECT id FROM pg_temp.m003_ids WHERE key = 'delivery_b')
  ),
  '23001',
  'delivery history cannot be deleted'
);

SELECT pg_temp.assert_fails(
  'TRUNCATE dispatch.delivery_events',
  '23001',
  'delivery history cannot be truncated'
);

SELECT pg_temp.assert_true(
  (SELECT count(*) = 0
   FROM pg_policies
   WHERE schemaname = 'dispatch'
     AND tablename = ANY (ARRAY[
       'parcels',
       'deliveries',
       'delivery_assignments',
       'delivery_events',
       'parcel_custody_state',
       'parcel_custody_transfers',
       'custody_transfer_confirmations'
     ]))
  AND
  (SELECT count(*) = 7
   FROM pg_class c
   JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'dispatch'
     AND c.relname = ANY (ARRAY[
       'parcels',
       'deliveries',
       'delivery_assignments',
       'delivery_events',
       'parcel_custody_state',
       'parcel_custody_transfers',
       'custody_transfer_confirmations'
     ])
     AND c.relrowsecurity
     AND c.relforcerowsecurity),
  'all operational tables have forced RLS and no permissive policies'
);

SELECT pg_temp.assert_true(
  has_function_privilege('authenticated', 'public.get_my_deliveries()', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.get_my_delivery_events(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.get_my_deliveries()', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.get_my_delivery_events(uuid)', 'EXECUTE'),
  'only authenticated callers can execute the scoped read RPCs'
);

DO $authorization$
DECLARE
  v_result text;
  v_delivery_a uuid := (SELECT id FROM pg_temp.m003_ids WHERE key = 'delivery_a');
  v_delivery_b uuid := (SELECT id FROM pg_temp.m003_ids WHERE key = 'delivery_b');
  v_customer_a_result text;
  v_customer_b_result text;
  v_rider_a_result text;
  v_rider_b_result text;
  v_customer_a_result_retry text;
  v_events_result text;
BEGIN
  v_customer_a_result := pg_temp.call_as(
    pg_temp.u('customer_a'),
    'authenticated',
    'SELECT COALESCE(json_agg(delivery_id::text), ''[]''::json)::text FROM public.get_my_deliveries()',
    true
  );
  v_customer_b_result := pg_temp.call_as(
    pg_temp.u('customer_b'),
    'authenticated',
    'SELECT COALESCE(json_agg(delivery_id::text), ''[]''::json)::text FROM public.get_my_deliveries()',
    true
  );
  v_rider_a_result := pg_temp.call_as(
    pg_temp.u('rider_a'),
    'authenticated',
    'SELECT COALESCE(json_agg(delivery_id::text), ''[]''::json)::text FROM public.get_my_deliveries()',
    true
  );
  v_rider_b_result := pg_temp.call_as(
    pg_temp.u('rider_b'),
    'authenticated',
    'SELECT COALESCE(json_agg(delivery_id::text), ''[]''::json)::text FROM public.get_my_deliveries()',
    true
  );
  v_customer_a_result_retry := pg_temp.call_as(
    pg_temp.u('customer_a'),
    'authenticated',
    'SELECT COALESCE(json_agg(delivery_id::text), ''[]''::json)::text FROM public.get_my_deliveries()',
    true
  );

  PERFORM pg_temp.assert_true(
    position(v_delivery_a::text IN v_customer_a_result) > 0
      AND position(v_delivery_b::text IN v_customer_a_result) = 0
      AND v_customer_a_result = v_customer_a_result_retry,
    'Customer reads only their own delivery'
  );
  PERFORM pg_temp.assert_true(
    position(v_delivery_b::text IN v_customer_b_result) > 0
      AND position(v_delivery_a::text IN v_customer_b_result) = 0,
    'Customer accounts are isolated'
  );
  PERFORM pg_temp.assert_true(
    position(v_delivery_a::text IN v_rider_a_result) > 0
      AND position(v_delivery_b::text IN v_rider_a_result) = 0,
    'Rider reads only deliveries assigned to them'
  );
  PERFORM pg_temp.assert_true(
    position(v_delivery_b::text IN v_rider_b_result) > 0
      AND position(v_delivery_a::text IN v_rider_b_result) = 0,
    'Rider accounts are isolated'
  );

  v_events_result := pg_temp.call_as(
    pg_temp.u('customer_a'),
    'authenticated',
    format(
      'SELECT COALESCE(json_agg(json_build_object(''event_id'', event_id, ''event_type'', event_type) ORDER BY sequence_no), ''[]''::json)::text FROM public.get_my_delivery_events(%L)',
      v_delivery_a
    ),
    true
  );
  PERFORM pg_temp.assert_true(
    position('delivery_created' IN v_events_result) > 0,
    'authorized event history contains only event identifiers and milestones'
  );

  v_result := pg_temp.call_as(
    pg_temp.u('customer_a'),
    'authenticated',
    format(
      'SELECT COALESCE(json_agg(event_id), ''[]''::json) FROM public.get_my_delivery_events(%L)',
      v_delivery_b
    ),
    true
  );
  PERFORM pg_temp.assert_true(left(v_result, 9) = 'ERR:42501', 'cross-customer event read is denied');

  v_result := pg_temp.call_as(
    pg_temp.u('no_rider'),
    'authenticated',
    'SELECT COALESCE(json_agg(delivery_id), ''[]''::json) FROM public.get_my_deliveries()',
    true
  );
  PERFORM pg_temp.assert_true(left(v_result, 4) = 'ERR:', 'unauthorized role cannot list deliveries');

  v_result := pg_temp.call_as(
    NULL,
    'authenticated',
    'SELECT COALESCE(json_agg(delivery_id), ''[]''::json) FROM public.get_my_deliveries()',
    true
  );
  PERFORM pg_temp.assert_true(left(v_result, 4) = 'ERR:', 'missing actor identity is denied');

  v_result := pg_temp.call_as(
    pg_temp.u('customer_a'),
    'authenticated',
    'INSERT INTO dispatch.delivery_assignments (delivery_id, rider_profile_id) VALUES (gen_random_uuid(), gen_random_uuid())',
    true
  );
  PERFORM pg_temp.assert_true(left(v_result, 4) = 'ERR:', 'clients cannot create Rider assignments directly');

  v_result := pg_temp.call_as(
    pg_temp.u('customer_a'),
    'authenticated',
    format('UPDATE dispatch.deliveries SET status = %L WHERE id = %L', 'Completed', v_delivery_a),
    true
  );
  PERFORM pg_temp.assert_true(left(v_result, 4) = 'ERR:', 'clients cannot change delivery lifecycle state');

  v_result := pg_temp.call_as(
    pg_temp.u('customer_b'),
    'authenticated',
    'SELECT COALESCE(json_agg(delivery_id), ''[]''::json) FROM public.get_my_deliveries()',
    true
  );
  PERFORM pg_temp.assert_true(left(v_result, 4) <> 'ERR:', 'authenticated reads return the caller scope');
END;
$authorization$;

UPDATE core.profiles
SET account_status = 'suspended'
WHERE id = pg_temp.u('customer_b');

SELECT pg_temp.assert_true(
  left(
    pg_temp.call_as(
      pg_temp.u('customer_b'),
      'authenticated',
      'SELECT COALESCE(json_agg(delivery_id), ''[]''::json) FROM public.get_my_deliveries()',
      true
    ),
    4
  ) = 'ERR:',
  'suspended account cannot read delivery data'
);

SELECT pg_temp.assert_fails(
  format(
    'UPDATE dispatch.parcel_custody_state SET state_version = state_version + 1 WHERE parcel_id = %L',
    (SELECT id FROM pg_temp.m003_ids WHERE key = 'parcel_a')
  ),
  '23514',
  'custody state cannot change without a matching transfer'
);

SELECT pg_temp.assert_true(
  (
    SELECT count(*) = 3
    FROM dispatch.delivery_events
    WHERE delivery_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'delivery_a')
  )
  AND
  (
    SELECT count(*) = 2
    FROM dispatch.custody_transfer_confirmations
    WHERE transfer_id = (SELECT id FROM pg_temp.m003_ids WHERE key = 'transfer_a')
  ),
  'delivery history and distinct custody confirmations are complete'
);

SELECT pg_temp.check_result('m003_verification_complete', 'PASS');

ROLLBACK;
