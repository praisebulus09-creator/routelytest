-- Run only against the disposable local Supabase stack after M005.
DO $preflight$
BEGIN
  IF current_setting('routely.verify_mode', true) IS DISTINCT FROM 'supabase' THEN
    RAISE EXCEPTION 'M005 verification requires routely.verify_mode=supabase';
  END IF;
  IF current_user <> 'postgres'
     OR current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'M005 verification requires postgres at READ COMMITTED';
  END IF;
END;
$preflight$;

BEGIN;

CREATE TEMP TABLE m005_ctx (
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
    'm005-' || p_key || '-' || v_id::text || '@example.test',
    p_phone,
    clock_timestamp(),
    clock_timestamp(),
    false
  );
  INSERT INTO pg_temp.m005_ctx (key, id) VALUES (p_key, v_id);
  RETURN v_id;
END;
$function$;

CREATE FUNCTION pg_temp.call_as(p_user uuid, p_sql text)
RETURNS text
LANGUAGE plpgsql
AS $function$
DECLARE
  v_result text;
  v_state text;
  v_message text;
BEGIN
  PERFORM pg_temp.set_actor(p_user);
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

DO $security$
DECLARE
  v_admin uuid;
  v_customer uuid;
  v_other_customer uuid;
  v_quote_valid uuid;
  v_quote_superseded uuid;
  v_quote_expiring uuid;
  v_unknown_quote uuid := gen_random_uuid();
  v_delivery uuid;
  v_other_delivery uuid;
  v_requested_delivery uuid;
  v_conflict_delivery uuid;
  v_assignment_delivery uuid;
  v_assignment_parcel uuid;
  v_custody_delivery uuid;
  v_custody_parcel uuid;
  v_inactive_delivery uuid;
  v_result_text text;
  v_result jsonb;
  v_delivery_count bigint;
  v_key text := 'm005-cancel-idempotency';
  v_conflict_key text := 'm005-cancel-conflicting-request';
BEGIN
  PERFORM pg_temp.assert_true(
    EXISTS (
      SELECT 1 FROM core.permissions
       WHERE code = 'dispatch.manage'
         AND is_sensitive
         AND is_high_privilege
         AND NOT is_delegable
    ),
    'dispatch.manage is registered as sensitive and non-delegable'
  );
  PERFORM pg_temp.assert_true(
    NOT EXISTS (
      SELECT 1
        FROM core.role_permissions rp
        JOIN core.permissions p ON p.id = rp.permission_id
       WHERE p.code = 'dispatch.manage'
    ),
    'no staff role receives dispatch.manage without a separate approved grant'
  );
  PERFORM pg_temp.assert_true(
    has_function_privilege('authenticated', 'public.request_my_delivery_booking(uuid,text)', 'EXECUTE')
      AND has_function_privilege('authenticated', 'public.cancel_my_delivery(uuid,text)', 'EXECUTE')
      AND NOT has_function_privilege('anon', 'public.request_my_delivery_booking(uuid,text)', 'EXECUTE')
      AND NOT has_function_privilege('anon', 'public.cancel_my_delivery(uuid,text)', 'EXECUTE')
      AND NOT has_function_privilege('service_role', 'public.request_my_delivery_booking(uuid,text)', 'EXECUTE')
      AND NOT has_function_privilege('service_role', 'public.cancel_my_delivery(uuid,text)', 'EXECUTE'),
    'M005 customer RPCs are executable only by authenticated'
  );
  PERFORM pg_temp.assert_true(
    NOT EXISTS (
      SELECT 1
      FROM unnest(ARRAY[
        'dispatch.parcels',
        'dispatch.deliveries',
        'dispatch.delivery_assignments',
        'dispatch.delivery_events',
        'dispatch.parcel_custody_state',
        'dispatch.parcel_custody_transfers',
        'dispatch.custody_transfer_confirmations',
        'finance.quotations',
        'finance.pricing_rules',
        'ops.idempotency_records'
      ]) AS protected_table(table_name)
      WHERE EXISTS (
        SELECT 1
        FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) AS client_role(role_name)
        WHERE has_table_privilege(client_role.role_name, protected_table.table_name, 'SELECT')
           OR has_table_privilege(client_role.role_name, protected_table.table_name, 'INSERT')
           OR has_table_privilege(client_role.role_name, protected_table.table_name, 'UPDATE')
           OR has_table_privilege(client_role.role_name, protected_table.table_name, 'DELETE')
           OR has_table_privilege(client_role.role_name, protected_table.table_name, 'TRUNCATE')
      )
    ),
    'client roles retain no direct access to protected dispatch, pricing, quote, or idempotency tables'
  );
  PERFORM pg_temp.assert_true(
    NOT EXISTS (
      SELECT 1
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public'
         AND p.proname IN ('request_my_delivery_booking', 'cancel_my_delivery')
         AND (
           p.proowner <> (SELECT oid FROM pg_roles WHERE rolname = current_user)
           OR NOT p.prosecdef
           OR NOT COALESCE(p.proconfig, ARRAY[]::text[]) @> ARRAY['search_path=""']
         )
    ),
    'M005 customer RPCs are owner-owned SECURITY DEFINER functions with an empty search_path'
  );
  PERFORM pg_temp.assert_true(
    NOT EXISTS (
      SELECT 1
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      CROSS JOIN LATERAL aclexplode(
        COALESCE(p.proacl, acldefault('f', p.proowner))
      ) acl
      WHERE n.nspname = 'public'
        AND p.proname IN ('request_my_delivery_booking', 'cancel_my_delivery')
        AND acl.grantee = 0
        AND acl.privilege_type = 'EXECUTE'
    ),
    'PUBLIC has no EXECUTE privilege on M005 customer RPCs'
  );
  PERFORM pg_temp.assert_true(
    EXISTS (
      SELECT 1
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      JOIN pg_trigger t ON t.tgfoid = p.oid
      WHERE n.nspname = 'private'
        AND p.proname = 'guard_delivery_assignment_insert'
        AND t.tgname = 'delivery_assignments_insert_guard'
        AND p.proowner = (SELECT oid FROM pg_roles WHERE rolname = current_user)
        AND NOT p.prosecdef
        AND COALESCE(p.proconfig, ARRAY[]::text[]) @> ARRAY['search_path=""']
    )
      AND NOT has_function_privilege(
        'authenticated',
        'private.guard_delivery_assignment_insert()',
        'EXECUTE'
      )
      AND NOT has_function_privilege(
        'anon',
        'private.guard_delivery_assignment_insert()',
        'EXECUTE'
      )
      AND NOT has_function_privilege(
        'service_role',
        'private.guard_delivery_assignment_insert()',
        'EXECUTE'
      ),
    'assignment gate is an ungranted, fixed-search-path invoker trigger'
  );
  PERFORM pg_temp.assert_true(
      EXISTS (
        SELECT 1
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        JOIN pg_trigger t ON t.tgfoid = p.oid
        WHERE n.nspname = 'private'
          AND p.proname = 'guard_parcel_custody_state_insert'
          AND t.tgname = 'parcel_custody_state_insert_guard'
          AND p.proowner = (SELECT oid FROM pg_roles WHERE rolname = current_user)
          AND NOT p.prosecdef
          AND COALESCE(p.proconfig, ARRAY[]::text[]) @> ARRAY['search_path=""']
      )
        AND NOT has_function_privilege(
          'authenticated',
          'private.guard_parcel_custody_state_insert()',
          'EXECUTE'
        )
        AND NOT has_function_privilege(
          'anon',
          'private.guard_parcel_custody_state_insert()',
          'EXECUTE'
        )
        AND NOT has_function_privilege(
          'service_role',
          'private.guard_parcel_custody_state_insert()',
          'EXECUTE'
        ),
      'custody initialization guard is an ungranted, fixed-search-path invoker trigger'
  );
  PERFORM pg_temp.check_result('m005_privilege_boundaries', 'PASS');

  v_admin := pg_temp.mk_user('admin', '+2348000000501');
  PERFORM pg_temp.set_actor(v_admin);
  PERFORM private.bootstrap_first_administrator(
    v_admin,
    'M005 isolated verification',
    'M005-TEST-BOOTSTRAP',
    'Disposable M005 SQL verification fixture'
  );
  v_customer := pg_temp.mk_user('customer', '+2348000000502');
  v_other_customer := pg_temp.mk_user('other-customer', '+2348000000503');

  v_result_text := pg_temp.call_as(
    v_admin,
    $$SELECT public.admin_publish_delivery_pricing_rule(
        10000, 1001, 3600, 'M005 disposable price version one'
      )::text$$
  );
  PERFORM pg_temp.assert_true(v_result_text = '1', 'test administrator can publish a quote fixture');

  PERFORM pg_temp.set_actor(v_customer);
  v_quote_valid := (
    private.issue_quotation(
      'm005-quote-valid',
      'Temporary pickup location',
      'Temporary destination',
      'Test parcel',
      1501
    ) ->> 'quotation_id'
  )::uuid;

  SELECT count(*) INTO v_delivery_count FROM dispatch.deliveries;
  v_result_text := pg_temp.call_as(
    v_customer,
    format(
      'SELECT public.request_my_delivery_booking(%L::uuid, %L)::text',
      v_quote_valid,
      'm005-booking-valid'
    )
  );
  v_result := v_result_text::jsonb;
  PERFORM pg_temp.assert_true(
    v_result ->> 'status' = 'unavailable'
      AND v_result ->> 'reason' = 'address_persistence_unavailable'
      AND (SELECT count(*) FROM dispatch.deliveries) = v_delivery_count
      AND NOT EXISTS (SELECT 1 FROM dispatch.parcels),
    'valid quote fails closed without persisting an address, parcel, or delivery'
  );

  v_result_text := pg_temp.call_as(
    v_customer,
    format(
      'SELECT public.request_my_delivery_booking(%L::uuid, %L)::text',
      v_unknown_quote,
      'm005-booking-unknown-quote'
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:42501:%'
      AND v_result_text NOT ILIKE '%' || v_unknown_quote::text || '%'
      AND NOT EXISTS (
        SELECT 1
        FROM ops.idempotency_records
        WHERE scope = 'delivery-booking:' || v_customer::text
          AND key = 'm005-booking-unknown-quote'
      ),
    'unknown quotations are denied without disclosure or an idempotency write'
  );

  v_result_text := pg_temp.call_as(
    v_other_customer,
    format(
      'SELECT public.request_my_delivery_booking(%L::uuid, %L)::text',
      v_quote_valid,
      'm005-cross-customer-booking'
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:42501:%'
      AND v_result_text NOT ILIKE '%' || v_quote_valid::text || '%',
    'another customer cannot use or enumerate the quotation'
  );

  v_result_text := pg_temp.call_as(
    v_admin,
    $$SELECT public.admin_publish_delivery_pricing_rule(
        12000, 1201, 3600, 'M005 disposable price version two'
      )::text$$
  );
  PERFORM pg_temp.assert_true(v_result_text = '2', 'second test pricing version is published');
  PERFORM pg_temp.set_actor(v_customer);
  v_quote_superseded := (
    private.issue_quotation(
      'm005-quote-superseded',
      'Temporary pickup location',
      'Temporary destination',
      'Test parcel',
      1501
    ) ->> 'quotation_id'
  )::uuid;
  v_result_text := pg_temp.call_as(
    v_customer,
    format(
      'SELECT public.request_my_delivery_booking(%L::uuid, %L)::text',
      v_quote_valid,
      'm005-booking-superseded'
    )
  );
  v_result := v_result_text::jsonb;
  PERFORM pg_temp.assert_true(
    v_result ->> 'reason' = 'quotation_superseded',
    'superseded quotation cannot be booked'
  );

  v_result_text := pg_temp.call_as(
    v_admin,
    $$SELECT public.admin_publish_delivery_pricing_rule(
        14000, 1401, 1, 'M005 disposable one-second price version'
      )::text$$
  );
  PERFORM pg_temp.assert_true(v_result_text = '3', 'short-lived pricing version is published');
  PERFORM pg_temp.set_actor(v_customer);
  v_quote_expiring := (
    private.issue_quotation(
      'm005-quote-expiring',
      'Temporary pickup location',
      'Temporary destination',
      'Expiry test parcel',
      1000
    ) ->> 'quotation_id'
  )::uuid;
  PERFORM pg_sleep(1.1);
  v_result_text := pg_temp.call_as(
    v_customer,
    format(
      'SELECT public.request_my_delivery_booking(%L::uuid, %L)::text',
      v_quote_expiring,
      'm005-booking-expired'
    )
  );
  v_result := v_result_text::jsonb;
  PERFORM pg_temp.assert_true(
    v_result ->> 'reason' = 'quotation_expired',
    'expired quotation cannot be booked'
  );
  PERFORM pg_temp.check_result('m005_booking_fails_closed', 'PASS');

  PERFORM pg_temp.set_actor(v_customer);
  INSERT INTO dispatch.parcels (parcel_code, created_by_profile_id)
  VALUES ('M005-CANCEL-' || gen_random_uuid()::text, v_customer)
  RETURNING id INTO v_delivery;
  INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
  VALUES (v_delivery, v_customer)
  RETURNING id INTO v_delivery;
  UPDATE dispatch.deliveries
     SET status = 'Scheduled'
   WHERE id = v_delivery;

  v_result_text := pg_temp.call_as(
    v_customer,
    format(
      'SELECT public.cancel_my_delivery(%L::uuid, %L)::text',
      v_delivery,
      v_key
    )
  );
  v_result := v_result_text::jsonb;
  PERFORM pg_temp.assert_true(
    v_result ->> 'status' = 'cancelled'
      AND v_result ->> 'delivery_id' = v_delivery::text,
    'customer cancels an owned Scheduled delivery'
  );

  v_result_text := pg_temp.call_as(
    v_customer,
    format(
      'SELECT public.cancel_my_delivery(%L::uuid, %L)::text',
      v_delivery,
      v_key
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text::jsonb = v_result,
    'replaying the same cancellation key returns the original result'
  );
  PERFORM pg_temp.assert_true(
    (SELECT count(*) FROM dispatch.delivery_events
      WHERE delivery_id = v_delivery
        AND event_type = 'status_changed'
        AND from_status = 'Scheduled'
        AND to_status = 'Cancelled') = 1
      AND EXISTS (
        SELECT 1 FROM audit.audit_logs
         WHERE resource_kind = 'dispatch_deliveries'
           AND resource_id = v_delivery
           AND after_state ->> 'status' = 'Cancelled'
      ),
    'cancellation and its immutable event/audit evidence commit once'
  );

  v_result_text := pg_temp.call_as_owner(
    v_admin,
    format(
      'INSERT INTO dispatch.delivery_assignments (delivery_id, rider_profile_id) VALUES (%L::uuid, %L::uuid)',
      v_delivery,
      v_other_customer
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:23514:%'
      AND NOT EXISTS (
        SELECT 1
        FROM dispatch.delivery_assignments
        WHERE delivery_id = v_delivery
      )
      AND (SELECT status FROM dispatch.deliveries WHERE id = v_delivery) = 'Cancelled',
    'assignment creation is rejected after cancellation without a partial assignment'
  );
  v_result_text := pg_temp.call_as_owner(
    v_admin,
    format(
      'INSERT INTO dispatch.parcel_custody_state (parcel_id, custodian_profile_id, state_version) VALUES ((SELECT parcel_id FROM dispatch.deliveries WHERE id = %L::uuid), %L::uuid, 1) RETURNING parcel_id::text',
      v_delivery,
      v_other_customer
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:23514:%'
      AND NOT EXISTS (
        SELECT 1
        FROM dispatch.parcel_custody_state
        WHERE parcel_id = (SELECT parcel_id FROM dispatch.deliveries WHERE id = v_delivery)
      )
      AND NOT EXISTS (
        SELECT 1
        FROM audit.audit_logs
        WHERE resource_kind = 'dispatch_parcel_custody_state'
          AND resource_id = (SELECT parcel_id FROM dispatch.deliveries WHERE id = v_delivery)
      )
      AND (SELECT status FROM dispatch.deliveries WHERE id = v_delivery) = 'Cancelled',
    'custody cannot be initialized after cancellation or leave partial audit state'
  );

  PERFORM pg_temp.set_actor(v_customer);
  INSERT INTO dispatch.parcels (parcel_code, created_by_profile_id)
  VALUES ('M005-CONFLICT-' || gen_random_uuid()::text, v_customer)
  RETURNING id INTO v_conflict_delivery;
  INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
  VALUES (v_conflict_delivery, v_customer)
  RETURNING id INTO v_conflict_delivery;
  UPDATE dispatch.deliveries
     SET status = 'Scheduled'
   WHERE id = v_conflict_delivery;

  v_result_text := pg_temp.call_as(
    v_customer,
    format(
      'SELECT public.cancel_my_delivery(%L::uuid, %L)::text',
      v_conflict_delivery,
      v_key
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:23505:%'
      AND (SELECT status FROM dispatch.deliveries WHERE id = v_conflict_delivery) = 'Scheduled'
      AND NOT EXISTS (
        SELECT 1
        FROM dispatch.delivery_events
        WHERE delivery_id = v_conflict_delivery
          AND to_status = 'Cancelled'
      )
      AND NOT EXISTS (
        SELECT 1
        FROM audit.audit_logs
        WHERE resource_kind = 'dispatch_deliveries'
          AND resource_id = v_conflict_delivery
          AND after_state ->> 'status' = 'Cancelled'
      )
      AND (
        SELECT count(*)
        FROM ops.idempotency_records
        WHERE scope = 'delivery-cancel:' || v_customer::text
          AND key = v_key
      ) = 1,
    'reusing a cancellation key for another delivery rolls back without partial state'
  );

  v_result_text := pg_temp.call_as(
    v_customer,
    format(
      'SELECT public.cancel_my_delivery(%L::uuid, %L)::text',
      v_delivery,
      v_key || '-different-delivery'
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:23514:%',
    'a new key cannot repeat a terminal cancellation as a new transition'
  );

  PERFORM pg_temp.set_actor(v_customer);
  INSERT INTO dispatch.parcels (parcel_code, created_by_profile_id)
  VALUES ('M005-CROSS-' || gen_random_uuid()::text, v_customer)
  RETURNING id INTO v_other_delivery;
  INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
  VALUES (v_other_delivery, v_customer)
  RETURNING id INTO v_other_delivery;
  UPDATE dispatch.deliveries
     SET status = 'Scheduled'
   WHERE id = v_other_delivery;
  v_result_text := pg_temp.call_as(
    v_other_customer,
    format(
      'SELECT public.cancel_my_delivery(%L::uuid, %L)::text',
      v_other_delivery,
      'm005-cross-customer-cancel'
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:42501:%'
      AND v_result_text NOT ILIKE '%' || v_other_delivery::text || '%',
    'cross-customer cancellation is denied without revealing the delivery'
  );

  PERFORM pg_temp.set_actor(v_customer);
  INSERT INTO dispatch.parcels (parcel_code, created_by_profile_id)
  VALUES ('M005-ASSIGNED-' || gen_random_uuid()::text, v_customer)
  RETURNING id INTO v_assignment_parcel;
  INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
  VALUES (v_assignment_parcel, v_customer)
  RETURNING id INTO v_assignment_delivery;
  UPDATE dispatch.deliveries
     SET status = 'Searching'
   WHERE id = v_assignment_delivery;
  PERFORM pg_temp.set_actor(v_admin);
  INSERT INTO dispatch.delivery_assignments (delivery_id, rider_profile_id)
  VALUES (v_assignment_delivery, v_other_customer);
  v_result_text := pg_temp.call_as(
    v_customer,
    format(
      'SELECT public.cancel_my_delivery(%L::uuid, %L)::text',
      v_assignment_delivery,
      'm005-active-assignment'
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:23514:%'
      AND (SELECT status FROM dispatch.deliveries WHERE id = v_assignment_delivery) = 'Searching'
      AND NOT EXISTS (
        SELECT 1
        FROM dispatch.delivery_events
        WHERE delivery_id = v_assignment_delivery
          AND to_status = 'Cancelled'
      )
      AND NOT EXISTS (
        SELECT 1
        FROM audit.audit_logs
        WHERE resource_kind = 'dispatch_deliveries'
          AND resource_id = v_assignment_delivery
          AND after_state ->> 'status' = 'Cancelled'
      )
      AND NOT EXISTS (
        SELECT 1
        FROM ops.idempotency_records
        WHERE scope = 'delivery-cancel:' || v_customer::text
          AND key = 'm005-active-assignment'
      ),
    'an active assignment blocks cancellation without partial state'
  );

  PERFORM pg_temp.set_actor(v_admin);
  UPDATE dispatch.delivery_assignments
     SET status = 'ended'
   WHERE delivery_id = v_assignment_delivery
     AND status = 'active';
  v_result_text := pg_temp.call_as(
    v_customer,
    format(
      'SELECT public.cancel_my_delivery(%L::uuid, %L)::text',
      v_assignment_delivery,
      'm005-ended-assignment'
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:23514:%'
      AND (SELECT status FROM dispatch.deliveries WHERE id = v_assignment_delivery) = 'Searching'
      AND NOT EXISTS (
        SELECT 1
        FROM ops.idempotency_records
        WHERE scope = 'delivery-cancel:' || v_customer::text
          AND key = 'm005-ended-assignment'
      ),
    'ended assignment history remains ineligible for customer cancellation'
  );

  PERFORM pg_temp.set_actor(v_customer);
  INSERT INTO dispatch.parcels (parcel_code, created_by_profile_id)
  VALUES ('M005-CUSTODY-' || gen_random_uuid()::text, v_customer)
  RETURNING id INTO v_custody_parcel;
  INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
  VALUES (v_custody_parcel, v_customer)
  RETURNING id INTO v_custody_delivery;
  UPDATE dispatch.deliveries
     SET status = 'Scheduled'
   WHERE id = v_custody_delivery;
  PERFORM pg_temp.set_actor(v_admin);
  INSERT INTO dispatch.parcel_custody_state (
    parcel_id, custodian_profile_id, state_version
  )
  VALUES (v_custody_parcel, v_other_customer, 1);
  v_result_text := pg_temp.call_as(
    v_customer,
    format(
      'SELECT public.cancel_my_delivery(%L::uuid, %L)::text',
      v_custody_delivery,
      'm005-active-custody'
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:23514:%'
      AND (SELECT status FROM dispatch.deliveries WHERE id = v_custody_delivery) = 'Scheduled'
      AND NOT EXISTS (
        SELECT 1
        FROM dispatch.delivery_events
        WHERE delivery_id = v_custody_delivery
          AND to_status = 'Cancelled'
      )
      AND NOT EXISTS (
        SELECT 1
        FROM audit.audit_logs
        WHERE resource_kind = 'dispatch_deliveries'
          AND resource_id = v_custody_delivery
          AND after_state ->> 'status' = 'Cancelled'
      )
      AND NOT EXISTS (
        SELECT 1
        FROM ops.idempotency_records
        WHERE scope = 'delivery-cancel:' || v_customer::text
          AND key = 'm005-active-custody'
      ),
    'existing custody state blocks cancellation without partial state'
  );

  PERFORM pg_temp.set_actor(v_customer);
  INSERT INTO dispatch.parcels (parcel_code, created_by_profile_id)
  VALUES ('M005-OUT-OF-ORDER-' || gen_random_uuid()::text, v_customer)
  RETURNING id INTO v_requested_delivery;
  INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
  VALUES (v_requested_delivery, v_customer)
  RETURNING id INTO v_requested_delivery;
  v_result_text := pg_temp.call_as(
    v_customer,
    format(
      'SELECT public.cancel_my_delivery(%L::uuid, %L)::text',
      v_requested_delivery,
      'm005-out-of-order'
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:23514:%'
      AND (SELECT status FROM dispatch.deliveries WHERE id = v_requested_delivery) = 'Requested',
    'Requested delivery cannot bypass the M001 transition matrix'
  );

  PERFORM pg_temp.set_actor(v_other_customer);
  INSERT INTO dispatch.parcels (parcel_code, created_by_profile_id)
  VALUES ('M005-INACTIVE-' || gen_random_uuid()::text, v_other_customer)
  RETURNING id INTO v_inactive_delivery;
  INSERT INTO dispatch.deliveries (parcel_id, requester_profile_id)
  VALUES (v_inactive_delivery, v_other_customer)
  RETURNING id INTO v_inactive_delivery;
  UPDATE dispatch.deliveries
     SET status = 'Scheduled'
   WHERE id = v_inactive_delivery;
  PERFORM pg_temp.set_actor(v_admin);
  UPDATE core.user_role_memberships m
     SET status = 'suspended',
         status_changed_by = v_admin,
         status_changed_at = clock_timestamp()
    FROM core.roles r
   WHERE m.profile_id = v_other_customer
     AND m.role_id = r.id
     AND r.code = 'customer'
     AND m.status = 'approved';
  PERFORM pg_temp.assert_true(
    EXISTS (
      SELECT 1
      FROM core.user_role_memberships m
      JOIN core.roles r ON r.id = m.role_id
      WHERE m.profile_id = v_other_customer
        AND r.code = 'customer'
        AND m.status = 'suspended'
    ),
    'test fixture suspends the secondary customer membership'
  );
  v_result_text := pg_temp.call_as(
    v_other_customer,
    format(
      'SELECT public.cancel_my_delivery(%L::uuid, %L)::text',
      v_inactive_delivery,
      'm005-inactive-customer'
    )
  );
  PERFORM pg_temp.assert_true(
    v_result_text LIKE 'ERR:42501:%'
      AND (SELECT status FROM dispatch.deliveries WHERE id = v_inactive_delivery) = 'Scheduled'
      AND NOT EXISTS (
        SELECT 1
        FROM ops.idempotency_records
        WHERE scope = 'delivery-cancel:' || v_other_customer::text
          AND key = 'm005-inactive-customer'
      ),
    'suspended customer membership blocks cancellation without partial state'
  );
  PERFORM pg_temp.check_result('m005_cancellation_authorization_audit_idempotency', 'PASS');
END;
$security$;

DO $complete$
BEGIN
  RAISE NOTICE 'ROUTELY_CHECK|m005_verification_complete|PASS';
END;
$complete$;

ROLLBACK;
