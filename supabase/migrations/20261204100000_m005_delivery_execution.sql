-- Routely M005: expose only the delivery actions supported by the current security foundations.
-- Booking remains unavailable while address persistence is gated. Dispatch, assignment, payment,
-- custody and completion commands are intentionally not introduced by this migration.

BEGIN;

DO $preflight$
DECLARE
  v_owner oid;
BEGIN
  SELECT n.nspowner
    INTO v_owner
    FROM pg_catalog.pg_namespace n
   WHERE n.nspname = 'private';

  IF v_owner IS NULL
     OR v_owner <> (SELECT r.oid FROM pg_catalog.pg_roles r WHERE r.rolname = current_user)
     OR EXISTS (
       SELECT 1
         FROM pg_catalog.pg_namespace n
        WHERE n.nspname IN ('core', 'finance', 'ops', 'audit', 'private', 'dispatch')
          AND n.nspowner <> v_owner
     ) THEN
    RAISE EXCEPTION 'M005: run as the existing Routely schema owner; this migration will not adopt or re-own schemas';
  END IF;

  IF NOT EXISTS (
    SELECT 1
      FROM pg_catalog.pg_roles r
     WHERE r.rolname = current_user
       AND (r.rolsuper OR r.rolbypassrls)
  ) THEN
    RAISE EXCEPTION 'M005: migration owner must bypass forced RLS';
  END IF;

  IF pg_catalog.to_regprocedure('extensions.digest(bytea,text)') IS NULL THEN
    RAISE EXCEPTION 'M005: pgcrypto digest from the extensions schema is required';
  END IF;
END
$preflight$;

INSERT INTO core.permissions (
  code, domain, description, is_sensitive, is_high_privilege, is_delegable
)
VALUES (
  'dispatch.manage',
  'dispatch',
  'Authorize scoped dispatch interventions',
  true,
  true,
  false
);

-- Deliberately do not map dispatch.manage to a role. A separate approved authorization change
-- must grant it before operations dispatch can be enabled.

CREATE FUNCTION private.guard_delivery_assignment_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_status text;
BEGIN
  IF NEW.status <> 'active' OR NEW.ended_at IS NOT NULL THEN
    RAISE EXCEPTION 'new delivery assignments must begin active'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT d.status
    INTO v_status
    FROM dispatch.deliveries d
   WHERE d.id = NEW.delivery_id
   FOR UPDATE;

  IF NOT FOUND OR v_status <> 'Searching' THEN
    RAISE EXCEPTION 'only a Searching delivery may receive an assignment'
      USING ERRCODE = 'check_violation';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.guard_delivery_assignment_insert()
  FROM PUBLIC, anon, authenticated, service_role,
       payments_worker, webhook_ingest, reconciliation_worker, notification_worker;

CREATE TRIGGER delivery_assignments_insert_guard
  BEFORE INSERT ON dispatch.delivery_assignments
  FOR EACH ROW EXECUTE FUNCTION private.guard_delivery_assignment_insert();

CREATE FUNCTION private.guard_parcel_custody_state_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_status text;
BEGIN
  SELECT d.status
    INTO v_status
    FROM dispatch.deliveries d
   WHERE d.parcel_id = NEW.parcel_id
   ORDER BY d.is_terminal ASC, d.created_at DESC, d.id DESC
   LIMIT 1
   FOR UPDATE;

  IF FOUND AND v_status = 'Cancelled' THEN
    RAISE EXCEPTION 'custody cannot be initialized after delivery cancellation'
      USING ERRCODE = 'check_violation';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.guard_parcel_custody_state_insert()
  FROM PUBLIC, anon, authenticated, service_role,
       payments_worker, webhook_ingest, reconciliation_worker, notification_worker;

CREATE TRIGGER parcel_custody_state_insert_guard
  BEFORE INSERT ON dispatch.parcel_custody_state
  FOR EACH ROW EXECUTE FUNCTION private.guard_parcel_custody_state_insert();

CREATE FUNCTION public.request_my_delivery_booking(
  p_quotation_id uuid,
  p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := private.require_actor(true);
  v_quotation_id uuid;
  v_validity text;
BEGIN
  PERFORM private.require_quotation_customer(v_actor);

  IF p_quotation_id IS NULL
     OR nullif(btrim(p_idempotency_key), '') IS NULL
     OR char_length(btrim(p_idempotency_key)) > 128 THEN
    RAISE EXCEPTION 'a customer-owned quotation and idempotency key are required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  SELECT q.id
    INTO v_quotation_id
    FROM finance.quotations q
   WHERE q.id = p_quotation_id
     AND q.requester_profile_id = v_actor
   FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'quotation not found'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  v_validity := private.quotation_validity(v_quotation_id, v_actor);

  IF v_validity = 'expired' THEN
    RETURN jsonb_build_object('status', 'unavailable', 'reason', 'quotation_expired');
  ELSIF v_validity = 'superseded' THEN
    RETURN jsonb_build_object('status', 'unavailable', 'reason', 'quotation_superseded');
  ELSIF v_validity <> 'valid' THEN
    RAISE EXCEPTION 'quotation validity could not be established'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  -- No delivery, parcel, address, or idempotency record is written on this gated path.
  RETURN jsonb_build_object(
    'status', 'unavailable',
    'reason', 'address_persistence_unavailable'
  );
END;
$function$;

CREATE FUNCTION public.cancel_my_delivery(
  p_delivery_id uuid,
  p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := private.require_actor(true);
  v_key text := nullif(btrim(p_idempotency_key), '');
  v_request_hash text;
  v_idempotency ops.idempotency_records%ROWTYPE;
  v_status text;
  v_parcel_id uuid;
  v_delivery_id uuid;
BEGIN
  PERFORM private.require_quotation_customer(v_actor);

  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'delivery cancellation requires READ COMMITTED isolation'
      USING ERRCODE = 'invalid_transaction_state';
  END IF;

  IF p_delivery_id IS NULL OR v_key IS NULL OR char_length(v_key) > 128 THEN
    RAISE EXCEPTION 'a delivery and idempotency key are required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  v_request_hash := encode(
    extensions.digest(
      convert_to(jsonb_build_object('delivery_id', p_delivery_id)::text, 'UTF8'),
      'sha256'
    ),
    'hex'
  );

  INSERT INTO ops.idempotency_records (scope, key, request_hash, expires_at)
  VALUES (
    'delivery-cancel:' || v_actor::text,
    v_key,
    v_request_hash,
    clock_timestamp() + interval '1 day'
  )
  ON CONFLICT (scope, key) DO NOTHING;

  SELECT i.*
    INTO v_idempotency
    FROM ops.idempotency_records i
   WHERE i.scope = 'delivery-cancel:' || v_actor::text
     AND i.key = v_key
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'delivery cancellation idempotency record could not be established'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  IF v_idempotency.request_hash <> v_request_hash THEN
    RAISE EXCEPTION 'idempotency key was already used for a different delivery'
      USING ERRCODE = 'unique_violation';
  END IF;

  IF v_idempotency.response_ref IS NOT NULL THEN
    RETURN jsonb_build_object(
      'status', 'cancelled',
      'delivery_id', v_idempotency.response_ref::uuid
    );
  END IF;

  SELECT d.id, d.parcel_id, d.status
    INTO v_delivery_id, v_parcel_id, v_status
    FROM dispatch.deliveries d
   WHERE d.id = p_delivery_id
     AND d.requester_profile_id = v_actor
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'delivery not found'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF v_status NOT IN ('Scheduled', 'Searching')
     OR NOT EXISTS (
       SELECT 1
         FROM dispatch.delivery_status_transitions t
        WHERE t.from_status = v_status
          AND t.to_status = 'Cancelled'
     ) THEN
    RAISE EXCEPTION 'delivery is not in a customer-cancellable state'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
       SELECT 1
         FROM dispatch.parcel_custody_state s
        WHERE s.parcel_id = v_parcel_id
     )
     OR EXISTS (
       SELECT 1
         FROM dispatch.delivery_assignments a
        WHERE a.delivery_id = v_delivery_id
     ) THEN
    RAISE EXCEPTION 'delivery cannot be cancelled after assignment history or custody begins'
      USING ERRCODE = 'check_violation';
  END IF;

  UPDATE dispatch.deliveries
     SET status = 'Cancelled'
   WHERE id = v_delivery_id
     AND status = v_status;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'delivery changed before cancellation'
      USING ERRCODE = 'serialization_failure';
  END IF;

  UPDATE ops.idempotency_records
     SET response_ref = v_delivery_id::text
   WHERE id = v_idempotency.id;

  RETURN jsonb_build_object(
    'status', 'cancelled',
    'delivery_id', v_delivery_id
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.request_my_delivery_booking(uuid, text)
  FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.cancel_my_delivery(uuid, text)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.request_my_delivery_booking(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_my_delivery(uuid, text) TO authenticated;

COMMENT ON FUNCTION public.request_my_delivery_booking(uuid, text) IS
  'Validates the authenticated customer and owned quotation, then fails closed without creating a delivery while address persistence is disabled.';
COMMENT ON FUNCTION public.cancel_my_delivery(uuid, text) IS
  'Idempotently cancels the caller-owned Scheduled or Searching delivery only before any assignment history or custody; status and audit events are written atomically.';
COMMENT ON FUNCTION private.guard_parcel_custody_state_insert() IS
  'Serializes initial parcel custody state against cancellation and rejects initialization after cancellation.';

COMMIT;
