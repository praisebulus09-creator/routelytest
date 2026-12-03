-- Routely M004: fail-closed, server-authoritative delivery quotations.
-- No pricing values or route provider are seeded. Customer quote requests remain unavailable
-- until an administrator publishes a rule and a trusted route-distance source is integrated.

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
        WHERE n.nspname IN ('core', 'finance', 'ops', 'audit', 'private')
          AND n.nspowner <> v_owner
     ) THEN
    RAISE EXCEPTION 'M004: run as the existing Routely schema owner; this migration will not adopt or re-own schemas';
  END IF;

  IF NOT EXISTS (
    SELECT 1
      FROM pg_catalog.pg_roles r
     WHERE r.rolname = current_user
       AND (r.rolsuper OR r.rolbypassrls)
  ) THEN
    RAISE EXCEPTION 'M004: migration owner must bypass forced RLS';
  END IF;

  IF pg_catalog.to_regnamespace('extensions') IS NULL THEN
    RAISE EXCEPTION 'M004: the Supabase extensions schema is required';
  END IF;
END
$preflight$;

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

DO $extension$
BEGIN
  IF pg_catalog.to_regprocedure('extensions.hmac(bytea,bytea,text)') IS NULL
     OR pg_catalog.to_regprocedure('extensions.gen_random_bytes(integer)') IS NULL THEN
    RAISE EXCEPTION 'M004: pgcrypto must provide hmac and gen_random_bytes from the extensions schema';
  END IF;
END
$extension$;

INSERT INTO core.permissions (
  code, domain, description, is_sensitive, is_high_privilege, is_delegable
)
VALUES (
  'pricing.manage',
  'finance',
  'Publish versioned NGN delivery pricing rules',
  true,
  true,
  false
);

INSERT INTO core.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM core.roles r
  CROSS JOIN core.permissions p
 WHERE r.code = 'administrator'
   AND p.code = 'pricing.manage';

CREATE TABLE private.quotation_fingerprint_key (
  key_id smallint NOT NULL DEFAULT 1,
  key_material bytea NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT quotation_fingerprint_key_pkey PRIMARY KEY (key_id),
  CONSTRAINT quotation_fingerprint_key_singleton CHECK (key_id = 1),
  CONSTRAINT quotation_fingerprint_key_length CHECK (pg_catalog.octet_length(key_material) = 32)
);

COMMENT ON TABLE private.quotation_fingerprint_key IS
  'Private installation-specific HMAC key. Used only to fingerprint transient quotation inputs; never returned or included in audit payloads.';

INSERT INTO private.quotation_fingerprint_key (key_id, key_material)
VALUES (1, extensions.gen_random_bytes(32));

CREATE TABLE finance.pricing_rules (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  rule_key text NOT NULL DEFAULT 'delivery_standard',
  version_no integer NOT NULL,
  currency_code char(3) NOT NULL DEFAULT 'NGN',
  base_fee_minor bigint NOT NULL,
  per_kilometer_fee_minor bigint NOT NULL,
  quote_validity_seconds integer NOT NULL,
  valid_from timestamptz NOT NULL,
  valid_until timestamptz,
  created_by_profile_id uuid NOT NULL,
  change_reason text NOT NULL,
  close_reason text,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT pricing_rules_pkey PRIMARY KEY (id),
  CONSTRAINT pricing_rules_version_key UNIQUE (rule_key, version_no),
  CONSTRAINT pricing_rules_id_version_key UNIQUE (id, version_no),
  CONSTRAINT pricing_rules_profile_fkey
    FOREIGN KEY (created_by_profile_id) REFERENCES core.profiles (id) ON DELETE RESTRICT,
  CONSTRAINT pricing_rules_currency_fkey
    FOREIGN KEY (currency_code) REFERENCES finance.currencies (code) ON DELETE RESTRICT,
  CONSTRAINT pricing_rules_key_valid CHECK (rule_key = 'delivery_standard'),
  CONSTRAINT pricing_rules_version_positive CHECK (version_no > 0),
  CONSTRAINT pricing_rules_ngn_only CHECK (currency_code = 'NGN'),
  CONSTRAINT pricing_rules_base_fee_nonnegative CHECK (base_fee_minor >= 0),
  CONSTRAINT pricing_rules_distance_fee_nonnegative CHECK (per_kilometer_fee_minor >= 0),
  CONSTRAINT pricing_rules_validity_bounded CHECK (quote_validity_seconds BETWEEN 1 AND 86400),
  CONSTRAINT pricing_rules_validity_window
    CHECK (valid_until IS NULL OR valid_until > valid_from),
  CONSTRAINT pricing_rules_reason_valid
    CHECK (btrim(change_reason) <> '' AND char_length(change_reason) <= 1000),
  CONSTRAINT pricing_rules_close_reason_matches
    CHECK (
      (valid_until IS NULL AND close_reason IS NULL)
      OR (valid_until IS NOT NULL AND close_reason IS NOT NULL
          AND btrim(close_reason) <> '' AND char_length(close_reason) <= 1000)
    )
);

COMMENT ON TABLE finance.pricing_rules IS
  'Immutable, administrator-published NGN pricing versions. A new version closes the prior version; no commercial values are seeded. Fees are stored in kobo, and partial-kilometer charges round up to the next kobo.';

CREATE UNIQUE INDEX pricing_rules_one_open_version
  ON finance.pricing_rules (rule_key)
  WHERE valid_until IS NULL;

CREATE INDEX pricing_rules_effective_lookup
  ON finance.pricing_rules (rule_key, valid_from DESC, version_no DESC);

CREATE TABLE finance.quotations (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  requester_profile_id uuid NOT NULL,
  idempotency_record_id uuid NOT NULL,
  request_fingerprint bytea NOT NULL,
  pricing_rule_id uuid NOT NULL,
  pricing_rule_version integer NOT NULL,
  currency_code char(3) NOT NULL DEFAULT 'NGN',
  base_fee_minor bigint NOT NULL,
  per_kilometer_fee_minor bigint NOT NULL,
  distance_meters bigint NOT NULL,
  distance_fee_minor bigint NOT NULL,
  total_fee_minor bigint NOT NULL,
  issued_at timestamptz NOT NULL,
  expires_at timestamptz NOT NULL,
  CONSTRAINT quotations_pkey PRIMARY KEY (id),
  CONSTRAINT quotations_idempotency_key UNIQUE (idempotency_record_id),
  CONSTRAINT quotations_requester_fkey
    FOREIGN KEY (requester_profile_id) REFERENCES core.profiles (id) ON DELETE RESTRICT,
  CONSTRAINT quotations_idempotency_fkey
    FOREIGN KEY (idempotency_record_id) REFERENCES ops.idempotency_records (id) ON DELETE RESTRICT,
  CONSTRAINT quotations_pricing_rule_fkey
    FOREIGN KEY (pricing_rule_id, pricing_rule_version)
    REFERENCES finance.pricing_rules (id, version_no) ON DELETE RESTRICT,
  CONSTRAINT quotations_currency_fkey
    FOREIGN KEY (currency_code) REFERENCES finance.currencies (code) ON DELETE RESTRICT,
  CONSTRAINT quotations_fingerprint_length CHECK (pg_catalog.octet_length(request_fingerprint) = 32),
  CONSTRAINT quotations_ngn_only CHECK (currency_code = 'NGN'),
  CONSTRAINT quotations_base_fee_nonnegative CHECK (base_fee_minor >= 0),
  CONSTRAINT quotations_rate_nonnegative CHECK (per_kilometer_fee_minor >= 0),
  CONSTRAINT quotations_distance_positive CHECK (distance_meters > 0),
  CONSTRAINT quotations_distance_fee_nonnegative CHECK (distance_fee_minor >= 0),
  CONSTRAINT quotations_total_consistent CHECK (
    base_fee_minor <= 9223372036854775807::bigint - distance_fee_minor
    AND total_fee_minor = base_fee_minor + distance_fee_minor
  ),
  CONSTRAINT quotations_expiry_after_issue CHECK (expires_at > issued_at)
);

COMMENT ON TABLE finance.quotations IS
  'Immutable server-calculated quotation snapshot. No address, parcel description, delivery, client-provided price, or client-provided distance is stored.';

CREATE INDEX quotations_requester_issued_idx
  ON finance.quotations (requester_profile_id, issued_at DESC);

CREATE INDEX quotations_request_fingerprint_idx
  ON finance.quotations (requester_profile_id, request_fingerprint, issued_at DESC);

CREATE FUNCTION private.guard_pricing_rule_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'pricing rule versions cannot be deleted'
      USING ERRCODE = 'restrict_violation';
  END IF;

  IF (to_jsonb(NEW) - 'valid_until' - 'close_reason')
       IS DISTINCT FROM (to_jsonb(OLD) - 'valid_until' - 'close_reason')
     OR OLD.valid_until IS NOT NULL
     OR NEW.valid_until IS NULL
     OR OLD.close_reason IS NOT NULL
     OR NEW.close_reason IS NULL
     OR NEW.valid_until <= OLD.valid_from
     OR NEW.valid_until > clock_timestamp() THEN
    RAISE EXCEPTION 'only an open pricing version may be closed once with a reason'
      USING ERRCODE = 'restrict_violation';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE FUNCTION private.audit_pricing_rule_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := private.require_actor(true);
BEGIN
  IF TG_OP = 'INSERT' THEN
    PERFORM private.write_audit(
      v_actor,
      'staff',
      'pricing_rule.published',
      'pricing_rule',
      NEW.id,
      NEW.change_reason,
      NULL,
      jsonb_build_object(
        'version_no', NEW.version_no,
        'currency_code', NEW.currency_code,
        'base_fee_minor', NEW.base_fee_minor,
        'per_kilometer_fee_minor', NEW.per_kilometer_fee_minor,
        'quote_validity_seconds', NEW.quote_validity_seconds,
        'valid_from', NEW.valid_from
      )
    );
  ELSE
    PERFORM private.write_audit(
      v_actor,
      'staff',
      'pricing_rule.closed',
      'pricing_rule',
      OLD.id,
      NEW.close_reason,
      jsonb_build_object('version_no', OLD.version_no, 'valid_until', OLD.valid_until),
      jsonb_build_object(
        'version_no', NEW.version_no,
        'valid_until', NEW.valid_until,
        'close_reason', NEW.close_reason
      )
    );
  END IF;

  RETURN NULL;
END;
$function$;

CREATE FUNCTION private.guard_quotation_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  RAISE EXCEPTION 'issued quotations are immutable'
    USING ERRCODE = 'restrict_violation';
END;
$function$;

CREATE FUNCTION private.audit_quotation_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := private.require_actor(true);
BEGIN
  IF NEW.requester_profile_id IS DISTINCT FROM v_actor THEN
    RAISE EXCEPTION 'quotation actor does not match the authenticated requester'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  PERFORM private.write_audit(
    v_actor,
    'user',
    'quotation.issued',
    'quotation',
    NEW.id,
    NULL,
    NULL,
    jsonb_build_object(
      'pricing_rule_id', NEW.pricing_rule_id,
      'pricing_rule_version', NEW.pricing_rule_version,
      'currency_code', NEW.currency_code,
      'base_fee_minor', NEW.base_fee_minor,
      'per_kilometer_fee_minor', NEW.per_kilometer_fee_minor,
      'distance_meters', NEW.distance_meters,
      'distance_fee_minor', NEW.distance_fee_minor,
      'total_fee_minor', NEW.total_fee_minor,
      'issued_at', NEW.issued_at,
      'expires_at', NEW.expires_at
    )
  );

  RETURN NULL;
END;
$function$;

CREATE FUNCTION private.reject_fingerprint_key_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  RAISE EXCEPTION 'quotation fingerprint key is immutable'
    USING ERRCODE = 'restrict_violation';
END;
$function$;

CREATE TRIGGER pricing_rules_guard_update
  BEFORE UPDATE OR DELETE ON finance.pricing_rules
  FOR EACH ROW EXECUTE FUNCTION private.guard_pricing_rule_update();

CREATE TRIGGER pricing_rules_audit_mutation
  AFTER INSERT OR UPDATE ON finance.pricing_rules
  FOR EACH ROW EXECUTE FUNCTION private.audit_pricing_rule_mutation();

CREATE TRIGGER pricing_rules_reject_truncate
  BEFORE TRUNCATE ON finance.pricing_rules
  FOR EACH STATEMENT EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER quotations_reject_mutation
  BEFORE UPDATE OR DELETE ON finance.quotations
  FOR EACH ROW EXECUTE FUNCTION private.guard_quotation_mutation();

CREATE TRIGGER quotations_audit_insert
  AFTER INSERT ON finance.quotations
  FOR EACH ROW EXECUTE FUNCTION private.audit_quotation_insert();

CREATE TRIGGER quotations_reject_truncate
  BEFORE TRUNCATE ON finance.quotations
  FOR EACH STATEMENT EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER quotation_fingerprint_key_reject_mutation
  BEFORE UPDATE OR DELETE ON private.quotation_fingerprint_key
  FOR EACH ROW EXECUTE FUNCTION private.reject_fingerprint_key_mutation();

CREATE TRIGGER quotation_fingerprint_key_reject_truncate
  BEFORE TRUNCATE ON private.quotation_fingerprint_key
  FOR EACH STATEMENT EXECUTE FUNCTION private.reject_mutation();

ALTER TABLE finance.pricing_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.pricing_rules FORCE ROW LEVEL SECURITY;
ALTER TABLE finance.quotations ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.quotations FORCE ROW LEVEL SECURITY;
ALTER TABLE private.quotation_fingerprint_key ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.quotation_fingerprint_key FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE finance.pricing_rules, finance.quotations,
  private.quotation_fingerprint_key
  FROM PUBLIC, anon, authenticated, service_role,
       payments_worker, webhook_ingest, reconciliation_worker, notification_worker;

CREATE FUNCTION private.require_quotation_customer(p_actor uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'quotation operations require READ COMMITTED isolation'
      USING ERRCODE = 'invalid_transaction_state';
  END IF;

  PERFORM 1
    FROM core.profiles p
   WHERE p.id = p_actor
     AND p.account_status = 'active'
   FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'active customer account required'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  PERFORM 1
    FROM core.user_role_memberships m
    JOIN core.roles r ON r.id = m.role_id
   WHERE m.profile_id = p_actor
     AND m.role_kind = 'customer_facing'
     AND m.status = 'approved'
     AND m.valid_from <= clock_timestamp()
     AND (m.valid_until IS NULL OR m.valid_until > clock_timestamp())
     AND r.code = 'customer'
     AND r.is_active
   LIMIT 1
   FOR SHARE OF m;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'active customer membership required'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
END;
$function$;

CREATE FUNCTION private.require_pricing_administrator(p_actor uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'pricing administration requires READ COMMITTED isolation'
      USING ERRCODE = 'invalid_transaction_state';
  END IF;

  PERFORM private.require_staff_permission(p_actor, 'pricing.manage');

  PERFORM 1
    FROM core.profiles p
   WHERE p.id = p_actor
     AND p.account_status = 'active'
   FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'active pricing administrator required'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  PERFORM 1
    FROM core.internal_staff_memberships m
    JOIN core.roles r ON r.id = m.role_id
    JOIN core.role_permissions rp ON rp.role_id = r.id
    JOIN core.permissions pm ON pm.id = rp.permission_id
   WHERE m.profile_id = p_actor
     AND m.status = 'active'
     AND m.scope_type = 'platform'
     AND m.scope_ref IS NULL
     AND m.valid_from <= clock_timestamp()
     AND (m.valid_until IS NULL OR m.valid_until > clock_timestamp())
     AND r.code = 'administrator'
     AND r.is_active
     AND rp.valid_from <= clock_timestamp()
     AND (rp.valid_until IS NULL OR rp.valid_until > clock_timestamp())
     AND pm.code = 'pricing.manage'
   LIMIT 1
   FOR SHARE OF m, rp;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'current pricing.manage permission required'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  PERFORM 1
    FROM core.profile_contact_points c
   WHERE c.profile_id = p_actor
     AND c.is_current
     AND c.verified_at IS NOT NULL
   LIMIT 1
   FOR SHARE OF c;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'verified administrator contact required'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
END;
$function$;

CREATE FUNCTION private.quotation_validity(p_quotation_id uuid, p_actor uuid)
RETURNS text
LANGUAGE sql
VOLATILE
SET search_path = ''
AS $function$
  SELECT CASE
    WHEN q.expires_at <= clock_timestamp() THEN 'expired'
    WHEN r.valid_until IS NOT NULL THEN 'superseded'
    WHEN EXISTS (
      SELECT 1
        FROM finance.quotations newer
       WHERE newer.requester_profile_id = q.requester_profile_id
         AND newer.request_fingerprint = q.request_fingerprint
         AND (newer.issued_at, newer.id) > (q.issued_at, q.id)
    ) THEN 'superseded'
    ELSE 'valid'
  END
    FROM finance.quotations q
    JOIN finance.pricing_rules r
      ON r.id = q.pricing_rule_id
     AND r.version_no = q.pricing_rule_version
   WHERE q.id = p_quotation_id
     AND q.requester_profile_id = p_actor
$function$;

CREATE FUNCTION private.quotation_payload(p_quotation_id uuid, p_actor uuid)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SET search_path = ''
AS $function$
DECLARE
  v_result jsonb;
BEGIN
  SELECT jsonb_build_object(
    'status', 'quoted',
    'quotation_id', q.id,
    'pricing_rule_version', q.pricing_rule_version,
    'currency_code', q.currency_code,
    'base_fee_minor', q.base_fee_minor::text,
    'per_kilometer_fee_minor', q.per_kilometer_fee_minor::text,
    'distance_meters', q.distance_meters::text,
    'distance_fee_minor', q.distance_fee_minor::text,
    'total_fee_minor', q.total_fee_minor::text,
    'issued_at', q.issued_at,
    'expires_at', q.expires_at,
    'validity', private.quotation_validity(q.id, p_actor)
  )
    INTO v_result
    FROM finance.quotations q
   WHERE q.id = p_quotation_id
     AND q.requester_profile_id = p_actor;

  IF v_result IS NULL THEN
    RAISE EXCEPTION 'quotation not found'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  RETURN v_result;
END;
$function$;

CREATE FUNCTION private.issue_quotation(
  p_idempotency_key text,
  p_pickup_address text,
  p_destination_address text,
  p_parcel_description text,
  p_distance_meters bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := private.require_actor(true);
  v_key text := nullif(btrim(p_idempotency_key), '');
  v_pickup text := nullif(btrim(p_pickup_address), '');
  v_destination text := nullif(btrim(p_destination_address), '');
  v_parcel text := nullif(btrim(p_parcel_description), '');
  v_payload text;
  v_key_material bytea;
  v_fingerprint bytea;
  v_idempotency ops.idempotency_records%ROWTYPE;
  v_rule finance.pricing_rules%ROWTYPE;
  v_quotation_id uuid;
  v_issued_at timestamptz;
  v_expires_at timestamptz;
  v_distance_fee numeric;
  v_total numeric;
BEGIN
  PERFORM private.require_quotation_customer(v_actor);

  IF v_key IS NULL OR char_length(v_key) > 128
     OR v_pickup IS NULL OR char_length(v_pickup) > 1000
     OR v_destination IS NULL OR char_length(v_destination) > 1000
     OR v_parcel IS NULL OR char_length(v_parcel) > 500
     OR p_distance_meters IS NULL OR p_distance_meters <= 0 THEN
    RAISE EXCEPTION 'valid quotation inputs and a trusted positive route distance are required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  SELECT k.key_material
    INTO v_key_material
    FROM private.quotation_fingerprint_key k
   WHERE k.key_id = 1;

  IF v_key_material IS NULL THEN
    RAISE EXCEPTION 'quotation fingerprint key is unavailable'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  v_payload := jsonb_build_object(
    'pickup_address', v_pickup,
    'destination_address', v_destination,
    'parcel_description', v_parcel
  )::text;
  v_fingerprint := extensions.hmac(convert_to(v_payload, 'UTF8'), v_key_material, 'sha256');

  INSERT INTO ops.idempotency_records (scope, key, request_hash, expires_at)
  VALUES (
    'quotation:' || v_actor::text,
    v_key,
    encode(v_fingerprint, 'hex'),
    clock_timestamp() + interval '1 day'
  )
  ON CONFLICT (scope, key) DO NOTHING;

  SELECT i.*
    INTO v_idempotency
    FROM ops.idempotency_records i
   WHERE i.scope = 'quotation:' || v_actor::text
     AND i.key = v_key
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'quotation idempotency record could not be established'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  IF v_idempotency.request_hash <> encode(v_fingerprint, 'hex') THEN
    RAISE EXCEPTION 'idempotency key was already used with different quotation inputs'
      USING ERRCODE = 'unique_violation';
  END IF;

  IF v_idempotency.response_ref IS NOT NULL THEN
    RETURN private.quotation_payload(v_idempotency.response_ref::uuid, v_actor);
  END IF;

  SELECT r.*
    INTO v_rule
    FROM finance.pricing_rules r
   WHERE r.rule_key = 'delivery_standard'
     AND r.valid_from <= clock_timestamp()
     AND (r.valid_until IS NULL OR r.valid_until > clock_timestamp())
   ORDER BY r.version_no DESC
   LIMIT 1
   FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'no active delivery pricing rule is configured'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  v_distance_fee := ceil(
    v_rule.per_kilometer_fee_minor::numeric * p_distance_meters::numeric / 1000
  );
  v_total := v_rule.base_fee_minor::numeric + v_distance_fee;

  IF v_distance_fee > 9223372036854775807::numeric
     OR v_total > 9223372036854775807::numeric THEN
    RAISE EXCEPTION 'quotation amount exceeds the supported monetary range'
      USING ERRCODE = 'numeric_value_out_of_range';
  END IF;

  v_issued_at := clock_timestamp();
  v_expires_at := v_issued_at + make_interval(secs => v_rule.quote_validity_seconds);

  INSERT INTO finance.quotations (
    requester_profile_id,
    idempotency_record_id,
    request_fingerprint,
    pricing_rule_id,
    pricing_rule_version,
    currency_code,
    base_fee_minor,
    per_kilometer_fee_minor,
    distance_meters,
    distance_fee_minor,
    total_fee_minor,
    issued_at,
    expires_at
  )
  VALUES (
    v_actor,
    v_idempotency.id,
    v_fingerprint,
    v_rule.id,
    v_rule.version_no,
    v_rule.currency_code,
    v_rule.base_fee_minor,
    v_rule.per_kilometer_fee_minor,
    p_distance_meters,
    v_distance_fee::bigint,
    v_total::bigint,
    v_issued_at,
    v_expires_at
  )
  RETURNING id INTO v_quotation_id;

  UPDATE ops.idempotency_records
     SET response_ref = v_quotation_id::text
   WHERE id = v_idempotency.id;

  RETURN private.quotation_payload(v_quotation_id, v_actor);
END;
$function$;

CREATE FUNCTION public.request_my_quotation(
  p_idempotency_key text,
  p_pickup_address text,
  p_destination_address text,
  p_parcel_description text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := private.require_actor(true);
BEGIN
  PERFORM private.require_quotation_customer(v_actor);

  IF nullif(btrim(p_idempotency_key), '') IS NULL
     OR char_length(btrim(p_idempotency_key)) > 128
     OR nullif(btrim(p_pickup_address), '') IS NULL
     OR char_length(btrim(p_pickup_address)) > 1000
     OR nullif(btrim(p_destination_address), '') IS NULL
     OR char_length(btrim(p_destination_address)) > 1000
     OR nullif(btrim(p_parcel_description), '') IS NULL
     OR char_length(btrim(p_parcel_description)) > 500 THEN
    RAISE EXCEPTION 'valid quotation inputs are required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  IF NOT EXISTS (
    SELECT 1
      FROM finance.pricing_rules r
     WHERE r.rule_key = 'delivery_standard'
       AND r.valid_from <= clock_timestamp()
       AND (r.valid_until IS NULL OR r.valid_until > clock_timestamp())
  ) THEN
    RETURN jsonb_build_object(
      'status', 'unavailable',
      'reason', 'pricing_not_configured'
    );
  END IF;

  RETURN jsonb_build_object(
    'status', 'unavailable',
    'reason', 'distance_source_unavailable'
  );
END;
$function$;

CREATE FUNCTION public.get_my_quotation(p_quotation_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := private.require_actor(true);
BEGIN
  IF p_quotation_id IS NULL THEN
    RAISE EXCEPTION 'quotation id is required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  PERFORM private.require_quotation_customer(v_actor);
  RETURN private.quotation_payload(p_quotation_id, v_actor);
END;
$function$;

CREATE FUNCTION public.admin_publish_delivery_pricing_rule(
  p_base_fee_minor bigint,
  p_per_kilometer_fee_minor bigint,
  p_quote_validity_seconds integer,
  p_reason text
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := private.require_actor(true);
  v_reason text := private.require_reason(p_reason);
  v_now timestamptz;
  v_current_id uuid;
  v_next_version integer;
BEGIN
  PERFORM private.require_pricing_administrator(v_actor);

  IF p_base_fee_minor IS NULL OR p_base_fee_minor < 0
     OR p_per_kilometer_fee_minor IS NULL OR p_per_kilometer_fee_minor < 0
     OR p_quote_validity_seconds IS NULL
     OR p_quote_validity_seconds NOT BETWEEN 1 AND 86400 THEN
    RAISE EXCEPTION 'pricing amounts must be nonnegative and validity must be 1..86400 seconds'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(7230000002);
  v_now := clock_timestamp();

  SELECT r.id
    INTO v_current_id
    FROM finance.pricing_rules r
   WHERE r.rule_key = 'delivery_standard'
     AND r.valid_until IS NULL
   FOR UPDATE;

  SELECT coalesce(max(r.version_no), 0) + 1
    INTO v_next_version
    FROM finance.pricing_rules r
   WHERE r.rule_key = 'delivery_standard';

  IF v_current_id IS NOT NULL THEN
    UPDATE finance.pricing_rules
       SET valid_until = v_now,
           close_reason = v_reason
     WHERE id = v_current_id;
  END IF;

  INSERT INTO finance.pricing_rules (
    rule_key,
    version_no,
    currency_code,
    base_fee_minor,
    per_kilometer_fee_minor,
    quote_validity_seconds,
    valid_from,
    created_by_profile_id,
    change_reason
  )
  VALUES (
    'delivery_standard',
    v_next_version,
    'NGN',
    p_base_fee_minor,
    p_per_kilometer_fee_minor,
    p_quote_validity_seconds,
    v_now,
    v_actor,
    v_reason
  );

  RETURN v_next_version;
END;
$function$;

REVOKE ALL ON FUNCTION private.guard_pricing_rule_update() FROM PUBLIC, anon, authenticated, service_role,
  payments_worker, webhook_ingest, reconciliation_worker, notification_worker;
REVOKE ALL ON FUNCTION private.audit_pricing_rule_mutation() FROM PUBLIC, anon, authenticated, service_role,
  payments_worker, webhook_ingest, reconciliation_worker, notification_worker;
REVOKE ALL ON FUNCTION private.guard_quotation_mutation() FROM PUBLIC, anon, authenticated, service_role,
  payments_worker, webhook_ingest, reconciliation_worker, notification_worker;
REVOKE ALL ON FUNCTION private.audit_quotation_insert() FROM PUBLIC, anon, authenticated, service_role,
  payments_worker, webhook_ingest, reconciliation_worker, notification_worker;
REVOKE ALL ON FUNCTION private.reject_fingerprint_key_mutation() FROM PUBLIC, anon, authenticated, service_role,
  payments_worker, webhook_ingest, reconciliation_worker, notification_worker;
REVOKE ALL ON FUNCTION private.require_quotation_customer(uuid) FROM PUBLIC, anon, authenticated, service_role,
  payments_worker, webhook_ingest, reconciliation_worker, notification_worker;
REVOKE ALL ON FUNCTION private.require_pricing_administrator(uuid) FROM PUBLIC, anon, authenticated, service_role,
  payments_worker, webhook_ingest, reconciliation_worker, notification_worker;
REVOKE ALL ON FUNCTION private.quotation_validity(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role,
  payments_worker, webhook_ingest, reconciliation_worker, notification_worker;
REVOKE ALL ON FUNCTION private.quotation_payload(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role,
  payments_worker, webhook_ingest, reconciliation_worker, notification_worker;
REVOKE ALL ON FUNCTION private.issue_quotation(text, text, text, text, bigint) FROM PUBLIC, anon, authenticated, service_role,
  payments_worker, webhook_ingest, reconciliation_worker, notification_worker;

REVOKE ALL ON FUNCTION public.request_my_quotation(text, text, text, text)
  FROM PUBLIC, anon, service_role, payments_worker, webhook_ingest, reconciliation_worker, notification_worker;
REVOKE ALL ON FUNCTION public.get_my_quotation(uuid)
  FROM PUBLIC, anon, service_role, payments_worker, webhook_ingest, reconciliation_worker, notification_worker;
REVOKE ALL ON FUNCTION public.admin_publish_delivery_pricing_rule(bigint, bigint, integer, text)
  FROM PUBLIC, anon, service_role, payments_worker, webhook_ingest, reconciliation_worker, notification_worker;

GRANT EXECUTE ON FUNCTION public.request_my_quotation(text, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_quotation(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_publish_delivery_pricing_rule(bigint, bigint, integer, text) TO authenticated;

COMMENT ON FUNCTION public.request_my_quotation(text, text, text, text) IS
  'Authenticated, customer-scoped quotation capability check. Fails closed until an approved server-side distance source is available; does not persist addresses or create a quotation.';
COMMENT ON FUNCTION private.issue_quotation(text, text, text, text, bigint) IS
  'Un-granted internal issuance boundary. Accepts route distance only from a future trusted server-side resolver; applies versioned NGN pricing, idempotency, immutable snapshots, and transactional audit.';
COMMENT ON FUNCTION public.admin_publish_delivery_pricing_rule(bigint, bigint, integer, text) IS
  'Publishes a new, audited NGN pricing version for an authorized administrator. The previous version is closed atomically.';

COMMIT;
