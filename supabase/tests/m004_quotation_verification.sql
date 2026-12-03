-- Run only against the disposable local Supabase stack after M004.
DO $preflight$
BEGIN
  IF current_setting('routely.verify_mode', true) IS DISTINCT FROM 'supabase' THEN
    RAISE EXCEPTION 'M004 verification requires routely.verify_mode=supabase';
  END IF;
END;
$preflight$;

BEGIN;

CREATE TEMP TABLE m004_ctx (
  key text PRIMARY KEY,
  id uuid NOT NULL
);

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
    jsonb_build_object('sub', p_user, 'role', 'authenticated')::text,
    true
  );
  PERFORM set_config('request.jwt.claim.sub', p_user::text, true);
END;
$function$;

CREATE FUNCTION pg_temp.mk_user(p_key text, p_phone text)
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
    'm004-' || p_key || '-' || v_id::text || '@example.test',
    p_phone,
    clock_timestamp(),
    clock_timestamp(),
    false
  );
  INSERT INTO pg_temp.m004_ctx (key, id) VALUES (p_key, v_id);
  RETURN v_id;
END;
$function$;

CREATE FUNCTION pg_temp.call_as(
  p_user uuid,
  p_sql text,
  p_claim_role text DEFAULT 'authenticated',
  p_spoof_admin boolean DEFAULT false
)
RETURNS text
LANGUAGE plpgsql
AS $function$
DECLARE
  v_result text;
  v_state text;
  v_message text;
  v_claims jsonb;
BEGIN
  v_claims := jsonb_build_object(
    'sub', p_user,
    'role', p_claim_role,
    'app_metadata', CASE WHEN p_spoof_admin THEN jsonb_build_object('role', 'administrator') ELSE '{}'::jsonb END,
    'user_metadata', CASE WHEN p_spoof_admin THEN jsonb_build_object('role', 'administrator') ELSE '{}'::jsonb END
  );
  PERFORM set_config('request.jwt.claims', v_claims::text, true);
  PERFORM set_config('request.jwt.claim.sub', COALESCE(p_user::text, ''), true);

  EXECUTE 'SET LOCAL ROLE authenticated';
  BEGIN
    EXECUTE p_sql INTO v_result;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_message = MESSAGE_TEXT;
    v_result := 'ERR:' || v_state || ':' || v_message;
  END;
  RESET ROLE;

  PERFORM set_config('request.jwt.claims', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  RETURN COALESCE(v_result, 'NULL');
END;
$function$;

CREATE FUNCTION pg_temp.call_as_owner(p_user uuid, p_sql text)
RETURNS text
LANGUAGE plpgsql
AS $function$
DECLARE
  v_result text;
  v_state text;
  v_message text;
BEGIN
  PERFORM pg_temp.set_actor(p_user);
  BEGIN
    EXECUTE p_sql INTO v_result;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_message = MESSAGE_TEXT;
    v_result := 'ERR:' || v_state || ':' || v_message;
  END;
  PERFORM set_config('request.jwt.claims', '', true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  RETURN COALESCE(v_result, 'NULL');
END;
$function$;

CREATE FUNCTION pg_temp.fail_m004_export()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
BEGIN
  RAISE EXCEPTION 'forced M004 export failure' USING ERRCODE = 'P0001';
END;
$function$;

DO $mode$
BEGIN
  PERFORM pg_temp.assert_true(
    current_user = 'postgres'
      AND current_setting('transaction_isolation') = 'read committed',
    'verification runs as the Supabase migration owner at READ COMMITTED'
  );
  PERFORM pg_temp.assert_true(
    to_regprocedure('extensions.hmac(bytea,bytea,text)') IS NOT NULL
      AND to_regprocedure('extensions.gen_random_bytes(integer)') IS NOT NULL,
    'pgcrypto HMAC functions are installed in the extensions schema'
  );
  PERFORM pg_temp.check_result('m004_mode_supabase', 'PASS');
END;
$mode$;

DO $objects$
DECLARE
  v_table text;
  v_role text;
BEGIN
  FOREACH v_table IN ARRAY ARRAY[
    'finance.pricing_rules',
    'finance.quotations',
    'private.quotation_fingerprint_key'
  ] LOOP
    PERFORM pg_temp.assert_true(
      to_regclass(v_table) IS NOT NULL,
      v_table || ' exists'
    );
    PERFORM pg_temp.assert_true(
      (
        SELECT c.relrowsecurity AND c.relforcerowsecurity
          FROM pg_class c
         WHERE c.oid = v_table::regclass
      ),
      v_table || ' has RLS enabled and forced'
    );
    PERFORM pg_temp.assert_true(
      pg_get_userbyid((SELECT c.relowner FROM pg_class c WHERE c.oid = v_table::regclass)) = current_user,
      v_table || ' is owned by the migration owner'
    );
    PERFORM pg_temp.assert_true(
      NOT EXISTS (
        SELECT 1
          FROM pg_class c,
               aclexplode(COALESCE(c.relacl, acldefault('r', c.relowner))) a
         WHERE c.oid = v_table::regclass
           AND a.grantee <> c.relowner
      ),
      v_table || ' has no table grants to other roles'
    );
    PERFORM pg_temp.assert_true(
      NOT EXISTS (
        SELECT 1
          FROM pg_attribute a
         WHERE a.attrelid = v_table::regclass
           AND a.attacl IS NOT NULL
      ),
      v_table || ' has no column grants'
    );
    PERFORM pg_temp.assert_true(
      NOT EXISTS (
        SELECT 1
          FROM pg_policies p
         WHERE p.schemaname || '.' || p.tablename = v_table
      ),
      v_table || ' has no RLS policies (default deny)'
    );
  END LOOP;

  FOREACH v_role IN ARRAY ARRAY[
    'anon', 'authenticated', 'service_role',
    'payments_worker', 'webhook_ingest', 'reconciliation_worker', 'notification_worker'
  ] LOOP
    PERFORM pg_temp.assert_true(
      NOT has_table_privilege(v_role, 'finance.pricing_rules', 'SELECT')
        AND NOT has_table_privilege(v_role, 'finance.pricing_rules', 'INSERT,UPDATE,DELETE,TRUNCATE')
        AND NOT has_table_privilege(v_role, 'finance.quotations', 'SELECT')
        AND NOT has_table_privilege(v_role, 'finance.quotations', 'INSERT,UPDATE,DELETE,TRUNCATE')
        AND NOT has_table_privilege(
          v_role,
          'private.quotation_fingerprint_key',
          'SELECT,INSERT,UPDATE,DELETE,TRUNCATE'
        ),
      v_role || ' has no direct M004 table access'
    );
  END LOOP;

  PERFORM pg_temp.assert_true(
    (SELECT count(*) = 1 FROM private.quotation_fingerprint_key WHERE octet_length(key_material) = 32),
    'one installation-specific HMAC key exists and has the expected length'
  );
  PERFORM pg_temp.assert_true(
    NOT EXISTS (
      SELECT 1
        FROM information_schema.columns
       WHERE table_schema = 'finance'
         AND table_name = 'quotations'
         AND column_name IN ('pickup_address', 'destination_address', 'parcel_description', 'client_distance')
    ),
    'quotation snapshots contain no address, parcel description, or client distance columns'
  );
  PERFORM pg_temp.assert_true(
    (
      SELECT count(*) = 8 AND bool_and(t.tgenabled = 'O')
        FROM pg_trigger t
       WHERE NOT t.tgisinternal
         AND t.tgname IN (
           'pricing_rules_guard_update',
           'pricing_rules_audit_mutation',
           'pricing_rules_reject_truncate',
           'quotations_reject_mutation',
           'quotations_audit_insert',
           'quotations_reject_truncate',
           'quotation_fingerprint_key_reject_mutation',
           'quotation_fingerprint_key_reject_truncate'
         )
    ),
    'all eight M004 immutability and audit triggers are installed and enabled'
  );
  PERFORM pg_temp.check_result('m004_objects_rls_grants', 'PASS');
END;
$objects$;

DO $functions$
DECLARE
  v_private_count integer;
  v_public_count integer;
BEGIN
  SELECT count(*)
    INTO v_private_count
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'private'
     AND p.proname IN (
       'guard_pricing_rule_update',
       'audit_pricing_rule_mutation',
       'guard_quotation_mutation',
       'audit_quotation_insert',
       'reject_fingerprint_key_mutation',
       'require_quotation_customer',
       'require_pricing_administrator',
       'quotation_validity',
       'quotation_payload',
       'issue_quotation'
     );

  PERFORM pg_temp.assert_true(v_private_count = 10, 'all ten M004 private functions exist exactly once');
  PERFORM pg_temp.assert_true(
    NOT EXISTS (
      SELECT 1
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'private'
         AND p.proname IN (
           'guard_pricing_rule_update',
           'audit_pricing_rule_mutation',
           'guard_quotation_mutation',
           'audit_quotation_insert',
           'reject_fingerprint_key_mutation',
           'require_quotation_customer',
           'require_pricing_administrator',
           'quotation_validity',
           'quotation_payload',
           'issue_quotation'
         )
         AND (
           p.proowner <> (SELECT oid FROM pg_roles WHERE rolname = current_user)
           OR p.prosecdef
           OR NOT EXISTS (
             SELECT 1
               FROM unnest(COALESCE(p.proconfig, ARRAY[]::text[])) setting
              WHERE setting ~ '^search_path=(""|'''')?$'
           )
           OR has_function_privilege('anon', p.oid, 'EXECUTE')
           OR has_function_privilege('authenticated', p.oid, 'EXECUTE')
           OR has_function_privilege('service_role', p.oid, 'EXECUTE')
           OR has_function_privilege('payments_worker', p.oid, 'EXECUTE')
           OR has_function_privilege('webhook_ingest', p.oid, 'EXECUTE')
           OR has_function_privilege('reconciliation_worker', p.oid, 'EXECUTE')
           OR has_function_privilege('notification_worker', p.oid, 'EXECUTE')
           OR EXISTS (
             SELECT 1
               FROM aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) a
              WHERE a.grantee = 0 AND a.privilege_type = 'EXECUTE'
           )
         )
    ),
    'M004 private functions are owner-only, invoker-only and search_path-pinned'
  );

  SELECT count(*)
    INTO v_public_count
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.proname IN (
       'request_my_quotation',
       'get_my_quotation',
       'admin_publish_delivery_pricing_rule'
     );

  PERFORM pg_temp.assert_true(v_public_count = 3, 'all three M004 public RPCs exist exactly once');
  PERFORM pg_temp.assert_true(
    NOT EXISTS (
      SELECT 1
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public'
         AND p.proname IN (
           'request_my_quotation',
           'get_my_quotation',
           'admin_publish_delivery_pricing_rule'
         )
         AND (
           p.proowner <> (SELECT oid FROM pg_roles WHERE rolname = current_user)
           OR NOT p.prosecdef
           OR NOT EXISTS (
             SELECT 1
               FROM unnest(COALESCE(p.proconfig, ARRAY[]::text[])) setting
              WHERE setting ~ '^search_path=(""|'''')?$'
           )
           OR NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
           OR has_function_privilege('anon', p.oid, 'EXECUTE')
           OR has_function_privilege('service_role', p.oid, 'EXECUTE')
           OR has_function_privilege('payments_worker', p.oid, 'EXECUTE')
           OR has_function_privilege('webhook_ingest', p.oid, 'EXECUTE')
           OR has_function_privilege('reconciliation_worker', p.oid, 'EXECUTE')
           OR has_function_privilege('notification_worker', p.oid, 'EXECUTE')
           OR EXISTS (
             SELECT 1
               FROM aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) a
              WHERE a.grantee NOT IN (
                p.proowner,
                (SELECT oid FROM pg_roles WHERE rolname = 'authenticated')
              )
                AND a.privilege_type = 'EXECUTE'
           )
         )
    ),
    'M004 public RPCs are owner-owned SECURITY DEFINER functions with an empty search_path and authenticated-only EXECUTE'
  );
  PERFORM pg_temp.assert_true(
    NOT has_function_privilege(
      'authenticated',
      'private.issue_quotation(text,text,text,text,bigint)',
      'EXECUTE'
    ),
    'authenticated cannot call the internal distance-bearing issuance function'
  );
  PERFORM pg_temp.assert_true(
    pg_get_function_arguments(
      'public.request_my_quotation(text,text,text,text)'::regprocedure
    ) !~* '(distance|price|fee|currency)',
    'customer request RPC exposes no client-controlled distance or pricing parameter'
  );
  PERFORM pg_temp.check_result('m004_function_security', 'PASS');
END;
$functions$;

DO $permission$
BEGIN
  PERFORM pg_temp.assert_true(
    (
      SELECT p.is_sensitive AND p.is_high_privilege AND NOT p.is_delegable
        FROM core.permissions p
       WHERE p.code = 'pricing.manage'
    ),
    'pricing.manage is sensitive, high privilege, and non-delegable'
  );
  PERFORM pg_temp.assert_true(
    (
      SELECT count(*) = 1
        FROM core.role_permissions rp
        JOIN core.roles r ON r.id = rp.role_id
        JOIN core.permissions p ON p.id = rp.permission_id
       WHERE p.code = 'pricing.manage'
         AND r.code = 'administrator'
         AND rp.valid_from <= clock_timestamp()
         AND (rp.valid_until IS NULL OR rp.valid_until > clock_timestamp())
    ),
    'only the active administrator role holds pricing.manage'
  );
  PERFORM pg_temp.check_result('m004_pricing_permission', 'PASS');
END;
$permission$;

DO $fixtures$
DECLARE
  v_admin uuid;
  v_customer uuid;
  v_other_customer uuid;
  v_result jsonb;
  v_rule_version text;
  v_quote_id uuid;
  v_quote_again uuid;
  v_quote_after_expiry uuid;
  v_membership_id uuid;
  v_before_quote_count bigint;
  v_before_audit_count bigint;
  v_result_text text;
BEGIN
  SELECT m.profile_id
    INTO v_admin
    FROM core.internal_staff_memberships m
    JOIN core.roles r ON r.id = m.role_id
    JOIN core.profiles p ON p.id = m.profile_id
   WHERE r.code = 'administrator'
     AND m.status = 'active'
     AND p.account_status = 'active'
     AND private.has_verified_contact(m.profile_id)
   ORDER BY m.valid_from
   LIMIT 1;

  IF v_admin IS NULL THEN
    v_admin := pg_temp.mk_user('admin', '+2348000000301');
    PERFORM pg_temp.set_actor(v_admin);
    PERFORM private.bootstrap_first_administrator(
      v_admin,
      'M004 isolated verification',
      'M004-TEST-BOOTSTRAP',
      'Disposable M004 SQL verification fixture'
    );
  END IF;

  v_customer := pg_temp.mk_user('customer', '+2348000000302');
  v_other_customer := pg_temp.mk_user('other_customer', '+2348000000303');
  INSERT INTO pg_temp.m004_ctx (key, id)
  VALUES ('admin', v_admin)
  ON CONFLICT (key) DO UPDATE SET id = EXCLUDED.id;

  PERFORM pg_temp.assert_true(
    (
      SELECT count(*) = 0
        FROM finance.pricing_rules
       WHERE rule_key = 'delivery_standard'
         AND valid_until IS NULL
    ),
    'M004 does not seed an unapproved pricing rule'
  );

  v_result_text := pg_temp.call_as(
    v_customer,
    $$SELECT public.request_my_quotation(
        'm004-unconfigured',
        'Temporary pickup location',
        'Temporary destination',
        'Test parcel'
      )::text$$
  );
  v_result := v_result_text::jsonb;
  PERFORM pg_temp.assert_true(
    v_result ->> 'status' = 'unavailable'
      AND v_result ->> 'reason' = 'pricing_not_configured',
    'customer quote requests fail closed without published pricing'
  );
  PERFORM pg_temp.assert_true(
    NOT EXISTS (SELECT 1 FROM finance.quotations)
      AND NOT EXISTS (SELECT 1 FROM ops.idempotency_records WHERE scope LIKE 'quotation:%'),
    'unavailable requests create neither a quotation nor an idempotency record'
  );
  PERFORM pg_temp.check_result('m004_no_seeded_pricing_fail_closed', 'PASS');

  v_result_text := pg_temp.call_as(
    v_customer,
    $$SELECT public.admin_publish_delivery_pricing_rule(10000, 1001, 3600, 'unauthorized')::text$$
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:42501:%',
    'customer cannot publish pricing'
  );

  v_result_text := pg_temp.call_as(
    v_customer,
    $$SELECT public.admin_publish_delivery_pricing_rule(10000, 1001, 3600, 'spoofed')::text$$,
    'service_role',
    true
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:42501:%',
    'caller-controlled role and user metadata do not authorize pricing changes'
  );

  v_result_text := pg_temp.call_as(
    v_customer,
    $$SELECT public.request_my_quotation(
        'm004-tampered-distance',
        'Temporary pickup location',
        'Temporary destination',
        'Test parcel',
        1501
      )::text$$
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:42883:%',
    'client cannot add a distance argument to the quotation request RPC'
  );
  v_result_text := pg_temp.call_as(
    v_customer,
    $$SELECT count(*)::text FROM finance.pricing_rules$$
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:42501:%',
    'customer cannot read pricing tables directly'
  );
  v_result_text := pg_temp.call_as(
    v_customer,
    $$INSERT INTO finance.pricing_rules DEFAULT VALUES RETURNING id::text$$
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:42501:%',
    'customer cannot write pricing tables directly'
  );

  v_result_text := pg_temp.call_as(
    v_admin,
    $$SELECT public.admin_publish_delivery_pricing_rule(-1, 1001, 3600, 'invalid')::text$$
  );
  PERFORM pg_temp.assert_true(v_result_text LIKE 'ERR:22023:%', 'negative prices are rejected');
  v_result_text := pg_temp.call_as(
    v_admin,
    $$SELECT public.admin_publish_delivery_pricing_rule(10000, -1, 3600, 'invalid')::text$$
  );
  PERFORM pg_temp.assert_true(v_result_text LIKE 'ERR:22023:%', 'negative distance rates are rejected');
  v_result_text := pg_temp.call_as(
    v_admin,
    $$SELECT public.admin_publish_delivery_pricing_rule(10000, 1001, 86401, 'invalid')::text$$
  );
  PERFORM pg_temp.assert_true(v_result_text LIKE 'ERR:22023:%', 'validity above 24 hours is rejected');
  v_result_text := pg_temp.call_as(
    v_admin,
    $$SELECT public.admin_publish_delivery_pricing_rule(10000, 1001, 0, 'invalid')::text$$
  );
  PERFORM pg_temp.assert_true(v_result_text LIKE 'ERR:22023:%', 'zero quote validity is rejected');

  v_rule_version := pg_temp.call_as(
    v_admin,
    $$SELECT public.admin_publish_delivery_pricing_rule(
        10000, 1001, 3600, 'M004 deterministic test rule version one'
      )::text$$
  );
  PERFORM pg_temp.assert_true(v_rule_version = '1', 'authorized administrator publishes version one');
  PERFORM pg_temp.assert_true(
    (
      SELECT count(*) = 1
        FROM audit.audit_logs a
        JOIN audit.audit_export_outbox o ON o.audit_log_id = a.id
       WHERE a.action = 'pricing_rule.published'
         AND a.resource_kind = 'pricing_rule'
         AND a.after_state ->> 'version_no' = '1'
    ),
    'pricing publication and its export-outbox evidence are atomic'
  );
  PERFORM pg_temp.check_result('m004_admin_pricing_and_audit', 'PASS');

  v_result_text := pg_temp.call_as(
    v_customer,
    $$SELECT public.request_my_quotation(
        'm004-distance-missing',
        'Temporary pickup location',
        'Temporary destination',
        'Test parcel'
      )::text$$
  );
  v_result := v_result_text::jsonb;
  PERFORM pg_temp.assert_true(
    v_result ->> 'status' = 'unavailable'
      AND v_result ->> 'reason' = 'distance_source_unavailable'
      AND NOT (v_result ? 'total_fee_minor'),
    'customer receives no fabricated price while the trusted distance source is absent'
  );
  PERFORM pg_temp.assert_true(
    NOT EXISTS (
      SELECT 1 FROM finance.quotations
       WHERE requester_profile_id = v_customer
    ),
    'public customer request RPC does not create a quotation without trusted distance'
  );
  PERFORM pg_temp.check_result('m004_customer_quote_fail_closed', 'PASS');

  PERFORM pg_temp.set_actor(v_customer);
  v_result_text := pg_temp.call_as_owner(
    v_customer,
    $$SELECT private.issue_quotation(
        'm004-invalid-distance',
        'Temporary pickup location',
        'Temporary destination',
        'Test parcel',
        0
      )::text$$
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:22023:%',
    'internal issuance rejects non-positive route distance'
  );

  PERFORM pg_temp.set_actor(v_customer);
  INSERT INTO pg_temp.m004_ctx (key, id)
  SELECT 'quote_one',
         (private.issue_quotation(
           'm004-idempotency-one',
           'Temporary pickup location',
           'Temporary destination',
           'Test parcel',
           1501
         ) ->> 'quotation_id')::uuid;

  v_quote_id := (SELECT id FROM pg_temp.m004_ctx WHERE key = 'quote_one');
  v_quote_again := (
    private.issue_quotation(
      'm004-idempotency-one',
      'Temporary pickup location',
      'Temporary destination',
      'Test parcel',
      1501
    ) ->> 'quotation_id'
  )::uuid;

  PERFORM pg_temp.assert_true(v_quote_id = v_quote_again, 'same idempotency key and payload return the original quote');
  PERFORM pg_temp.assert_true(
    (
      SELECT q.distance_fee_minor = 1503
         AND q.total_fee_minor = 11503
         AND q.currency_code = 'NGN'
         AND q.pricing_rule_version = 1
         AND q.expires_at > q.issued_at
        FROM finance.quotations q
       WHERE q.id = v_quote_id
    ),
    'server calculation snapshots NGN base and distance fees with ceil-to-kobo rounding'
  );
  PERFORM pg_temp.assert_true(
    (
      SELECT count(*) = 1
        FROM finance.quotations q
        JOIN ops.idempotency_records i ON i.id = q.idempotency_record_id
       WHERE q.id = v_quote_id
         AND i.response_ref = q.id::text
         AND i.request_hash ~ '^[0-9a-f]{64}$'
         AND i.scope = 'quotation:' || v_customer::text
    ),
    'quote and HMAC-only idempotency reference are linked'
  );
  PERFORM pg_temp.assert_true(
    (
      SELECT count(*) = 1
        FROM audit.audit_logs a
        JOIN audit.audit_export_outbox o ON o.audit_log_id = a.id
       WHERE a.action = 'quotation.issued'
         AND a.resource_id = v_quote_id
         AND a.after_state ->> 'total_fee_minor' = '11503'
    ),
    'quotation insertion and audit export evidence are atomic'
  );
  PERFORM pg_temp.assert_true(
    (
      SELECT count(*) = 1
        FROM (
          SELECT DISTINCT a.after_state::text AS audit_state
            FROM audit.audit_logs a
           WHERE a.resource_id = v_quote_id
        ) states
       WHERE audit_state NOT ILIKE '%Temporary pickup location%'
         AND audit_state NOT ILIKE '%Temporary destination%'
         AND audit_state NOT ILIKE '%Test parcel%'
    ),
    'address and parcel inputs are absent from quotation audit state'
  );

  v_result_text := pg_temp.call_as(
    v_customer,
    format('SELECT public.get_my_quotation(%L::uuid)::text', v_quote_id)
  );
  v_result := v_result_text::jsonb;
  PERFORM pg_temp.assert_true(
    v_result ->> 'quotation_id' = v_quote_id::text
      AND v_result ->> 'validity' = 'valid'
      AND v_result ->> 'total_fee_minor' = '11503',
    'customer retrieves its own server-created quotation snapshot'
  );
  v_result_text := pg_temp.call_as(
    v_other_customer,
    format('SELECT public.get_my_quotation(%L::uuid)::text', v_quote_id)
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:42501:%',
    'a different customer cannot retrieve another customer quotation'
  );
  PERFORM pg_temp.assert_true(
    v_result_text NOT ILIKE '%' || v_quote_id::text || '%',
    'cross-customer denial does not reveal the quotation identifier'
  );
  PERFORM pg_temp.check_result('m004_quote_calculation_idempotency_ownership', 'PASS');

  v_result_text := pg_temp.call_as(
    v_customer,
    $$SELECT private.issue_quotation(
        'm004-client-direct',
        'Temporary pickup location',
        'Temporary destination',
        'Test parcel',
        1501
      )::text$$
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:42501:%',
    'authenticated customer cannot call the distance-bearing internal issuance function'
  );

  v_result_text := pg_temp.call_as_owner(
    v_customer,
    $$SELECT private.issue_quotation(
        'm004-idempotency-one',
        'Different pickup location',
        'Temporary destination',
        'Test parcel',
        1501
      )::text$$
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:23505:%',
    'idempotency key reuse with a different payload is rejected'
  );
  PERFORM pg_temp.assert_fails(
    format('UPDATE finance.quotations SET total_fee_minor = 1 WHERE id = %L::uuid', v_quote_id),
    '23001',
    'issued quote cannot be edited'
  );
  PERFORM pg_temp.assert_fails(
    format('UPDATE finance.pricing_rules SET base_fee_minor = 1 WHERE version_no = 1'),
    '23001',
    'published price terms cannot be edited'
  );

  v_before_quote_count := (SELECT count(*) FROM finance.quotations);
  v_before_audit_count := (
    SELECT count(*) FROM audit.audit_logs WHERE action = 'quotation.issued'
  );
  EXECUTE 'CREATE TRIGGER m004_force_export_failure
    BEFORE INSERT ON audit.audit_export_outbox
    FOR EACH ROW EXECUTE FUNCTION pg_temp.fail_m004_export()';

  v_result_text := pg_temp.call_as_owner(
    v_customer,
    $$SELECT private.issue_quotation(
        'm004-audit-atomicity-failure',
        'Temporary pickup location',
        'Temporary destination',
        'Test parcel',
        1501
      )::text$$
  );

  EXECUTE 'DROP TRIGGER m004_force_export_failure ON audit.audit_export_outbox';
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:P0001:%'
      AND (SELECT count(*) FROM finance.quotations) = v_before_quote_count
      AND (SELECT count(*) FROM audit.audit_logs WHERE action = 'quotation.issued') = v_before_audit_count
      AND NOT EXISTS (
        SELECT 1
          FROM ops.idempotency_records
         WHERE scope = 'quotation:' || v_customer::text
           AND key = 'm004-audit-atomicity-failure'
      ),
    'audit/export failure rolls back quote, audit log, and idempotency record together'
  );
  PERFORM pg_temp.check_result('m004_immutable_and_atomic_audit', 'PASS');

  v_rule_version := pg_temp.call_as(
    v_admin,
    $$SELECT public.admin_publish_delivery_pricing_rule(
        20000, 2001, 3600, 'M004 deterministic test rule version two'
      )::text$$
  );
  PERFORM pg_temp.assert_true(v_rule_version = '2', 'new pricing version is monotonic');
  PERFORM pg_temp.assert_true(
    (private.quotation_payload(v_quote_id, v_customer) ->> 'validity') = 'superseded'
      AND (SELECT total_fee_minor = 11503 FROM finance.quotations WHERE id = v_quote_id),
    'new pricing supersedes but does not rewrite an issued snapshot'
  );

  PERFORM pg_temp.set_actor(v_customer);
  v_quote_after_expiry := (
    private.issue_quotation(
      'm004-expiring-quote',
      'Temporary pickup location',
      'Temporary destination',
      'Expiring test parcel',
      1000
    ) ->> 'quotation_id'
  )::uuid;
  v_rule_version := pg_temp.call_as(
    v_admin,
    $$SELECT public.admin_publish_delivery_pricing_rule(
        20000, 2001, 1, 'M004 deterministic one-second expiry test rule'
      )::text$$
  );
  PERFORM pg_sleep(1.1);
  v_result := private.quotation_payload(v_quote_after_expiry, v_customer);
  PERFORM pg_temp.assert_true(
    v_rule_version = '3'
      AND v_result ->> 'validity' = 'expired',
    'quotation expiry uses a validation-time clock and remains expired after a pricing change'
  );
  PERFORM pg_temp.assert_true(
    (
      SELECT count(*) = 5
        FROM audit.audit_logs a
        JOIN audit.audit_export_outbox o ON o.audit_log_id = a.id
       WHERE a.action IN ('pricing_rule.published', 'pricing_rule.closed')
    ),
    'every pricing publication and prior-version closure has one export-outbox row'
  );
  PERFORM pg_temp.check_result('m004_pricing_versioning_and_expiry', 'PASS');
END;
$fixtures$;

DO $complete$
BEGIN
  PERFORM pg_temp.check_result('m004_verification_complete', 'PASS');
END;
$complete$;

ROLLBACK;
