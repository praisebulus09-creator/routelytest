CREATE TABLE dispatch.parcels (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  parcel_code text NOT NULL UNIQUE,
  created_by_profile_id uuid NOT NULL REFERENCES core.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT parcels_code_nonblank CHECK (length(btrim(parcel_code)) BETWEEN 1 AND 64)
);

CREATE TABLE dispatch.deliveries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  parcel_id uuid NOT NULL REFERENCES dispatch.parcels(id) ON DELETE RESTRICT,
  requester_profile_id uuid NOT NULL REFERENCES core.profiles(id) ON DELETE RESTRICT,
  status text NOT NULL DEFAULT 'Requested',
  is_terminal boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT deliveries_status_catalog_fk
    FOREIGN KEY (status, is_terminal)
    REFERENCES dispatch.delivery_status_catalog(code, is_terminal)
    ON UPDATE RESTRICT ON DELETE RESTRICT,
  CONSTRAINT deliveries_id_parcel_unique UNIQUE (id, parcel_id)
);

CREATE UNIQUE INDEX deliveries_one_active_journey_per_parcel
  ON dispatch.deliveries (parcel_id)
  WHERE NOT is_terminal;

CREATE TABLE dispatch.delivery_assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  delivery_id uuid NOT NULL REFERENCES dispatch.deliveries(id) ON DELETE RESTRICT,
  rider_profile_id uuid NOT NULL REFERENCES core.profiles(id) ON DELETE RESTRICT,
  status text NOT NULL DEFAULT 'active',
  assigned_at timestamptz NOT NULL DEFAULT now(),
  ended_at timestamptz,
  CONSTRAINT delivery_assignments_status_check
    CHECK (status IN ('active', 'ended')),
  CONSTRAINT delivery_assignments_end_state_check
    CHECK ((status = 'active' AND ended_at IS NULL) OR (status <> 'active' AND ended_at IS NOT NULL))
);

CREATE UNIQUE INDEX delivery_assignments_one_active_rider_per_delivery
  ON dispatch.delivery_assignments (delivery_id)
  WHERE status = 'active';

CREATE INDEX delivery_assignments_rider_history_idx
  ON dispatch.delivery_assignments (rider_profile_id, assigned_at DESC);

CREATE TABLE dispatch.parcel_custody_state (
  parcel_id uuid PRIMARY KEY REFERENCES dispatch.parcels(id) ON DELETE RESTRICT,
  custodian_profile_id uuid NOT NULL REFERENCES core.profiles(id) ON DELETE RESTRICT,
  state_version bigint NOT NULL CHECK (state_version > 0),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE dispatch.parcel_custody_transfers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  delivery_id uuid NOT NULL,
  parcel_id uuid NOT NULL,
  from_profile_id uuid NOT NULL REFERENCES core.profiles(id) ON DELETE RESTRICT,
  to_profile_id uuid NOT NULL REFERENCES core.profiles(id) ON DELETE RESTRICT,
  expected_state_version bigint NOT NULL CHECK (expected_state_version > 0),
  resulting_state_version bigint NOT NULL,
  status text NOT NULL DEFAULT 'pending',
  created_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz,
  CONSTRAINT custody_transfers_delivery_parcel_fk
    FOREIGN KEY (delivery_id, parcel_id)
    REFERENCES dispatch.deliveries(id, parcel_id)
    ON UPDATE RESTRICT ON DELETE RESTRICT,
  CONSTRAINT custody_transfers_distinct_profiles_check
    CHECK (from_profile_id <> to_profile_id),
  CONSTRAINT custody_transfers_version_check
    CHECK (resulting_state_version = expected_state_version + 1),
  CONSTRAINT custody_transfers_status_check
    CHECK (
      (status = 'pending' AND completed_at IS NULL)
      OR (status = 'completed' AND completed_at IS NOT NULL)
    ),
  CONSTRAINT custody_transfers_state_fk
    FOREIGN KEY (parcel_id)
    REFERENCES dispatch.parcel_custody_state(parcel_id)
    ON UPDATE RESTRICT ON DELETE RESTRICT,
  CONSTRAINT custody_transfers_resulting_version_unique
    UNIQUE (parcel_id, resulting_state_version),
  CONSTRAINT custody_transfers_id_delivery_unique UNIQUE (id, delivery_id)
);

CREATE UNIQUE INDEX custody_transfers_one_pending_per_parcel
  ON dispatch.parcel_custody_transfers (parcel_id)
  WHERE status = 'pending';

CREATE TABLE dispatch.custody_transfer_confirmations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  transfer_id uuid NOT NULL REFERENCES dispatch.parcel_custody_transfers(id) ON DELETE RESTRICT,
  confirming_party text NOT NULL,
  profile_id uuid NOT NULL REFERENCES core.profiles(id) ON DELETE RESTRICT,
  confirmed_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT custody_transfer_confirmations_party_check
    CHECK (confirming_party IN ('outgoing', 'incoming')),
  CONSTRAINT custody_transfer_confirmations_party_unique
    UNIQUE (transfer_id, confirming_party),
  CONSTRAINT custody_transfer_confirmations_profile_unique
    UNIQUE (transfer_id, profile_id)
);

CREATE TABLE dispatch.delivery_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  delivery_id uuid NOT NULL REFERENCES dispatch.deliveries(id) ON DELETE RESTRICT,
  sequence_no bigint NOT NULL CHECK (sequence_no > 0),
  event_type text NOT NULL,
  from_status text,
  to_status text,
  custody_transfer_id uuid,
  actor_profile_id uuid NOT NULL REFERENCES core.profiles(id) ON DELETE RESTRICT,
  server_recorded_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT delivery_events_sequence_unique UNIQUE (delivery_id, sequence_no),
  CONSTRAINT delivery_events_custody_transfer_fk
    FOREIGN KEY (custody_transfer_id, delivery_id)
    REFERENCES dispatch.parcel_custody_transfers(id, delivery_id)
    ON UPDATE RESTRICT ON DELETE RESTRICT,
  CONSTRAINT delivery_events_transition_fk
    FOREIGN KEY (from_status, to_status)
    REFERENCES dispatch.delivery_status_transitions(from_status, to_status)
    ON UPDATE RESTRICT ON DELETE RESTRICT,
  CONSTRAINT delivery_events_payload_check
    CHECK (
      (
        event_type = 'delivery_created'
        AND from_status IS NULL
        AND to_status = 'Requested'
        AND custody_transfer_id IS NULL
      )
      OR (
        event_type = 'status_changed'
        AND from_status IS NOT NULL
        AND to_status IS NOT NULL
        AND custody_transfer_id IS NULL
      )
      OR (
        event_type = 'custody_transferred'
        AND from_status IS NULL
        AND to_status IS NULL
        AND custody_transfer_id IS NOT NULL
      )
    )
);

CREATE INDEX delivery_events_timeline_idx
  ON dispatch.delivery_events (delivery_id, sequence_no);

CREATE INDEX deliveries_requester_history_idx
  ON dispatch.deliveries (requester_profile_id, created_at DESC);

CREATE OR REPLACE FUNCTION private.audit_dispatch_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid;
  v_row jsonb;
  v_resource_id uuid;
BEGIN
  v_actor_id := private.require_actor(true);
  v_row := to_jsonb(NEW);
  v_resource_id := COALESCE(
    NULLIF(v_row ->> 'id', '')::uuid,
    NULLIF(v_row ->> 'parcel_id', '')::uuid
  );

  PERFORM private.write_audit(
    v_actor_id,
    'user',
    'dispatch.' || TG_TABLE_NAME || '.' || lower(TG_OP),
    'dispatch.' || TG_TABLE_NAME,
    v_resource_id,
    NULL,
    CASE WHEN TG_OP = 'INSERT' THEN NULL ELSE to_jsonb(OLD) END,
    v_row
  );

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.reject_dispatch_history_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  RAISE EXCEPTION 'dispatch history is append-only'
    USING ERRCODE = '55000';
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_parcel_creator()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NEW.created_by_profile_id <> private.require_actor(true) THEN
    RAISE EXCEPTION 'parcel creator must match the authenticated actor'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_delivery_requester()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NEW.requester_profile_id <> private.require_actor(true) THEN
    RAISE EXCEPTION 'delivery requester must match the authenticated actor'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_delivery_identity()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NEW.id <> OLD.id
    OR NEW.parcel_id <> OLD.parcel_id
    OR NEW.requester_profile_id <> OLD.requester_profile_id
    OR NEW.created_at <> OLD.created_at THEN
    RAISE EXCEPTION 'delivery identity is immutable'
      USING ERRCODE = '55000';
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_delivery_assignment_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NEW.id <> OLD.id
    OR NEW.delivery_id <> OLD.delivery_id
    OR NEW.rider_profile_id <> OLD.rider_profile_id
    OR NEW.assigned_at <> OLD.assigned_at
    OR OLD.status <> 'active'
    OR NEW.status <> 'ended' THEN
    RAISE EXCEPTION 'assignment identity is immutable and active assignments may only end'
      USING ERRCODE = '55000';
  END IF;

  NEW.ended_at := clock_timestamp();
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_delivery_status_transition()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_is_terminal boolean;
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status
    AND NOT EXISTS (
      SELECT 1
      FROM dispatch.delivery_status_transitions t
      WHERE t.from_status = OLD.status
        AND t.to_status = NEW.status
    ) THEN
    RAISE EXCEPTION 'delivery status transition is not permitted'
      USING ERRCODE = '23514',
            CONSTRAINT = 'delivery_status_transition_allowed';
  END IF;

  SELECT c.is_terminal
  INTO v_is_terminal
  FROM dispatch.delivery_status_catalog c
  WHERE c.code = NEW.status;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'delivery status is not in the reference catalog'
      USING ERRCODE = '23503',
            CONSTRAINT = 'deliveries_status_catalog_fk';
  END IF;

  NEW.is_terminal := v_is_terminal;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.append_delivery_event()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid;
  v_event_type text;
  v_from_status text;
  v_to_status text;
BEGIN
  v_actor_id := private.require_actor(true);

  IF TG_OP = 'INSERT' THEN
    v_event_type := 'delivery_created';
    v_from_status := NULL;
    v_to_status := NEW.status;
  ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
    v_event_type := 'status_changed';
    v_from_status := OLD.status;
    v_to_status := NEW.status;
  ELSE
    RETURN NEW;
  END IF;

  INSERT INTO dispatch.delivery_events (
    delivery_id,
    sequence_no,
    event_type,
    from_status,
    to_status,
    actor_profile_id
  )
  SELECT
    NEW.id,
    COALESCE(MAX(e.sequence_no), 0) + 1,
    v_event_type,
    v_from_status,
    v_to_status,
    v_actor_id
  FROM dispatch.delivery_events e
  WHERE e.delivery_id = NEW.id;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_custody_transfer()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid;
  v_custodian_profile_id uuid;
  v_state_version bigint;
  v_delivery_terminal boolean;
BEGIN
  v_actor_id := private.require_actor(true);

  IF NEW.status <> 'pending'
    OR NEW.expected_state_version IS NULL
    OR NEW.resulting_state_version IS NULL
    OR NEW.completed_at IS NOT NULL THEN
    RAISE EXCEPTION 'custody transfers must begin pending'
      USING ERRCODE = '23514';
  END IF;

  IF v_actor_id <> NEW.from_profile_id
    OR NOT private.has_role_membership(NEW.from_profile_id, 'rider')
    OR NOT private.has_role_membership(NEW.to_profile_id, 'rider') THEN
    RAISE EXCEPTION 'only an active Rider may initiate a Rider-to-Rider transfer'
      USING ERRCODE = '42501';
  END IF;

  -- Acquire any existing transfer lock before custody state to avoid lock inversion with completion.
  PERFORM 1
  FROM dispatch.parcel_custody_transfers t
  WHERE t.parcel_id = NEW.parcel_id
    AND t.status = 'pending'
  FOR UPDATE;

  IF FOUND THEN
    RAISE EXCEPTION 'the parcel already has a pending custody transfer'
      USING ERRCODE = '23505',
            CONSTRAINT = 'custody_transfers_one_pending_per_parcel';
  END IF;

  SELECT s.custodian_profile_id, s.state_version
  INTO v_custodian_profile_id, v_state_version
  FROM dispatch.parcel_custody_state s
  WHERE s.parcel_id = NEW.parcel_id
  FOR UPDATE;

  IF NOT FOUND
    OR v_custodian_profile_id <> NEW.from_profile_id
    OR v_state_version <> NEW.expected_state_version THEN
    RAISE EXCEPTION 'custody state is stale or does not match the transfer'
      USING ERRCODE = '40001';
  END IF;

  SELECT d.is_terminal
  INTO v_delivery_terminal
  FROM dispatch.deliveries d
  WHERE d.id = NEW.delivery_id
    AND d.parcel_id = NEW.parcel_id
  FOR UPDATE;

  IF NOT FOUND OR v_delivery_terminal THEN
    RAISE EXCEPTION 'custody transfer requires a non-terminal delivery'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_custody_confirmation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid;
  v_from_profile_id uuid;
  v_to_profile_id uuid;
  v_status text;
  v_expected_profile_id uuid;
BEGIN
  v_actor_id := private.require_actor(true);

  SELECT t.from_profile_id, t.to_profile_id, t.status
  INTO v_from_profile_id, v_to_profile_id, v_status
  FROM dispatch.parcel_custody_transfers t
  WHERE t.id = NEW.transfer_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'custody transfer not found'
      USING ERRCODE = '42501';
  END IF;

  v_expected_profile_id := CASE NEW.confirming_party
    WHEN 'outgoing' THEN v_from_profile_id
    WHEN 'incoming' THEN v_to_profile_id
    ELSE NULL
  END;

  IF v_status <> 'pending'
    OR NEW.profile_id <> v_expected_profile_id
    OR NEW.profile_id <> v_actor_id
    OR NOT private.has_role_membership(NEW.profile_id, 'rider') THEN
    RAISE EXCEPTION 'confirmation must come from the corresponding active rider'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_custody_transfer_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid;
BEGIN
  IF NEW.id <> OLD.id
    OR NEW.delivery_id <> OLD.delivery_id
    OR NEW.parcel_id <> OLD.parcel_id
    OR NEW.from_profile_id <> OLD.from_profile_id
    OR NEW.to_profile_id <> OLD.to_profile_id
    OR NEW.expected_state_version <> OLD.expected_state_version
    OR NEW.resulting_state_version <> OLD.resulting_state_version
    OR NEW.created_at <> OLD.created_at
    OR OLD.status <> 'pending'
    OR NEW.status <> 'completed' THEN
    RAISE EXCEPTION 'custody transfer identity is immutable and only pending transfers may complete'
      USING ERRCODE = '55000';
  END IF;

  v_actor_id := private.require_actor(true);
  IF NOT EXISTS (
    SELECT 1
    FROM dispatch.custody_transfer_confirmations c
    WHERE c.transfer_id = NEW.id
      AND c.profile_id = v_actor_id
  ) THEN
    RAISE EXCEPTION 'only a confirming party may complete the transfer'
      USING ERRCODE = '42501';
  END IF;

  NEW.completed_at := clock_timestamp();
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.validate_completed_custody_transfer()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_outgoing_count integer;
  v_incoming_count integer;
BEGIN
  IF NEW.status <> 'completed' THEN
    RETURN NULL;
  END IF;

  SELECT
    count(*) FILTER (
      WHERE c.confirming_party = 'outgoing'
        AND c.profile_id = NEW.from_profile_id
    ),
    count(*) FILTER (
      WHERE c.confirming_party = 'incoming'
        AND c.profile_id = NEW.to_profile_id
    )
  INTO v_outgoing_count, v_incoming_count
  FROM dispatch.custody_transfer_confirmations c
  WHERE c.transfer_id = NEW.id;

  IF v_outgoing_count <> 1 OR v_incoming_count <> 1 THEN
    RAISE EXCEPTION 'completed custody transfer requires distinct outgoing and incoming confirmations'
      USING ERRCODE = '23514',
            CONSTRAINT = 'custody_transfer_requires_bilateral_confirmation';
  END IF;

  RETURN NULL;
END;
$function$;

CREATE OR REPLACE FUNCTION private.apply_completed_custody_transfer()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid;
  v_updated_count integer;
  v_delivery_terminal boolean;
BEGIN
  IF OLD.status = 'pending' AND NEW.status = 'completed' THEN
    v_actor_id := private.require_actor(true);

    SELECT d.is_terminal
    INTO v_delivery_terminal
    FROM dispatch.deliveries d
    WHERE d.id = NEW.delivery_id
      AND d.parcel_id = NEW.parcel_id
    FOR UPDATE;

    IF NOT FOUND OR v_delivery_terminal THEN
      RAISE EXCEPTION 'custody transfer requires a non-terminal delivery'
        USING ERRCODE = '42501';
    END IF;

    UPDATE dispatch.parcel_custody_state s
    SET custodian_profile_id = NEW.to_profile_id,
        state_version = NEW.resulting_state_version,
        updated_at = clock_timestamp()
    WHERE s.parcel_id = NEW.parcel_id
      AND s.custodian_profile_id = NEW.from_profile_id
      AND s.state_version = NEW.expected_state_version;

    GET DIAGNOSTICS v_updated_count = ROW_COUNT;
    IF v_updated_count <> 1 THEN
      RAISE EXCEPTION 'custody state changed before transfer completion'
        USING ERRCODE = '40001';
    END IF;

    INSERT INTO dispatch.delivery_events (
      delivery_id,
      sequence_no,
      event_type,
      custody_transfer_id,
      actor_profile_id
    )
    SELECT
      NEW.delivery_id,
      COALESCE(MAX(e.sequence_no), 0) + 1,
      'custody_transferred',
      NEW.id,
      v_actor_id
    FROM dispatch.delivery_events e
    WHERE e.delivery_id = NEW.delivery_id;
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_custody_state_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM dispatch.parcel_custody_transfers t
    WHERE t.parcel_id = OLD.parcel_id
      AND t.status = 'completed'
      AND t.from_profile_id = OLD.custodian_profile_id
      AND t.to_profile_id = NEW.custodian_profile_id
      AND t.expected_state_version = OLD.state_version
      AND t.resulting_state_version = NEW.state_version
  ) THEN
    RAISE EXCEPTION 'custody state may change only through a completed transfer'
      USING ERRCODE = '23514',
            CONSTRAINT = 'custody_state_requires_completed_transfer';
  END IF;

  NEW.updated_at := clock_timestamp();
  RETURN NEW;
END;
$function$;

CREATE TRIGGER parcels_creator_guard
  BEFORE INSERT ON dispatch.parcels
  FOR EACH ROW EXECUTE FUNCTION private.guard_parcel_creator();

CREATE TRIGGER parcels_audit
  AFTER INSERT ON dispatch.parcels
  FOR EACH ROW EXECUTE FUNCTION private.audit_dispatch_mutation();

CREATE TRIGGER deliveries_requester_guard
  BEFORE INSERT ON dispatch.deliveries
  FOR EACH ROW EXECUTE FUNCTION private.guard_delivery_requester();

CREATE TRIGGER deliveries_identity_guard
  BEFORE UPDATE ON dispatch.deliveries
  FOR EACH ROW EXECUTE FUNCTION private.guard_delivery_identity();

CREATE TRIGGER deliveries_status_transition_guard
  BEFORE UPDATE OF status, is_terminal ON dispatch.deliveries
  FOR EACH ROW EXECUTE FUNCTION private.guard_delivery_status_transition();

CREATE TRIGGER deliveries_updated_at
  BEFORE UPDATE ON dispatch.deliveries
  FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();

CREATE TRIGGER deliveries_audit
  AFTER INSERT OR UPDATE ON dispatch.deliveries
  FOR EACH ROW EXECUTE FUNCTION private.audit_dispatch_mutation();

CREATE TRIGGER deliveries_event
  AFTER INSERT OR UPDATE OF status ON dispatch.deliveries
  FOR EACH ROW EXECUTE FUNCTION private.append_delivery_event();

CREATE TRIGGER delivery_assignments_audit
  AFTER INSERT OR UPDATE ON dispatch.delivery_assignments
  FOR EACH ROW EXECUTE FUNCTION private.audit_dispatch_mutation();

CREATE TRIGGER delivery_assignments_update_guard
  BEFORE UPDATE ON dispatch.delivery_assignments
  FOR EACH ROW EXECUTE FUNCTION private.guard_delivery_assignment_update();

CREATE TRIGGER parcel_custody_state_audit
  AFTER INSERT OR UPDATE ON dispatch.parcel_custody_state
  FOR EACH ROW EXECUTE FUNCTION private.audit_dispatch_mutation();

CREATE TRIGGER parcel_custody_state_update_guard
  BEFORE UPDATE ON dispatch.parcel_custody_state
  FOR EACH ROW EXECUTE FUNCTION private.guard_custody_state_update();

CREATE TRIGGER parcel_custody_transfers_insert_guard
  BEFORE INSERT ON dispatch.parcel_custody_transfers
  FOR EACH ROW EXECUTE FUNCTION private.guard_custody_transfer();

CREATE TRIGGER parcel_custody_transfers_update_guard
  BEFORE UPDATE ON dispatch.parcel_custody_transfers
  FOR EACH ROW EXECUTE FUNCTION private.guard_custody_transfer_update();

CREATE TRIGGER parcel_custody_transfers_audit
  AFTER INSERT OR UPDATE ON dispatch.parcel_custody_transfers
  FOR EACH ROW EXECUTE FUNCTION private.audit_dispatch_mutation();

CREATE TRIGGER parcel_custody_transfers_apply
  AFTER UPDATE OF status ON dispatch.parcel_custody_transfers
  FOR EACH ROW EXECUTE FUNCTION private.apply_completed_custody_transfer();

CREATE CONSTRAINT TRIGGER parcel_custody_transfers_confirmation_check
  AFTER INSERT OR UPDATE ON dispatch.parcel_custody_transfers
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION private.validate_completed_custody_transfer();

CREATE TRIGGER custody_transfer_confirmations_guard
  BEFORE INSERT ON dispatch.custody_transfer_confirmations
  FOR EACH ROW EXECUTE FUNCTION private.guard_custody_confirmation();

CREATE TRIGGER custody_transfer_confirmations_audit
  AFTER INSERT ON dispatch.custody_transfer_confirmations
  FOR EACH ROW EXECUTE FUNCTION private.audit_dispatch_mutation();

CREATE TRIGGER delivery_events_audit
  AFTER INSERT ON dispatch.delivery_events
  FOR EACH ROW EXECUTE FUNCTION private.audit_dispatch_mutation();

CREATE TRIGGER delivery_events_immutable
  BEFORE UPDATE OR DELETE ON dispatch.delivery_events
  FOR EACH ROW EXECUTE FUNCTION private.reject_dispatch_history_mutation();

CREATE TRIGGER parcels_immutable
  BEFORE UPDATE OR DELETE ON dispatch.parcels
  FOR EACH ROW EXECUTE FUNCTION private.reject_dispatch_history_mutation();

CREATE TRIGGER custody_transfer_confirmations_immutable
  BEFORE UPDATE OR DELETE ON dispatch.custody_transfer_confirmations
  FOR EACH ROW EXECUTE FUNCTION private.reject_dispatch_history_mutation();

CREATE TRIGGER deliveries_reject_delete
  BEFORE DELETE ON dispatch.deliveries
  FOR EACH ROW EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER delivery_assignments_reject_delete
  BEFORE DELETE ON dispatch.delivery_assignments
  FOR EACH ROW EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER parcel_custody_state_reject_delete
  BEFORE DELETE ON dispatch.parcel_custody_state
  FOR EACH ROW EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER parcel_custody_transfers_reject_delete
  BEFORE DELETE ON dispatch.parcel_custody_transfers
  FOR EACH ROW EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER parcels_reject_truncate
  BEFORE TRUNCATE ON dispatch.parcels
  FOR EACH STATEMENT EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER deliveries_reject_truncate
  BEFORE TRUNCATE ON dispatch.deliveries
  FOR EACH STATEMENT EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER delivery_assignments_reject_truncate
  BEFORE TRUNCATE ON dispatch.delivery_assignments
  FOR EACH STATEMENT EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER delivery_events_reject_truncate
  BEFORE TRUNCATE ON dispatch.delivery_events
  FOR EACH STATEMENT EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER parcel_custody_state_reject_truncate
  BEFORE TRUNCATE ON dispatch.parcel_custody_state
  FOR EACH STATEMENT EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER parcel_custody_transfers_reject_truncate
  BEFORE TRUNCATE ON dispatch.parcel_custody_transfers
  FOR EACH STATEMENT EXECUTE FUNCTION private.reject_mutation();

CREATE TRIGGER custody_transfer_confirmations_reject_truncate
  BEFORE TRUNCATE ON dispatch.custody_transfer_confirmations
  FOR EACH STATEMENT EXECUTE FUNCTION private.reject_mutation();

ALTER TABLE dispatch.parcels ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatch.parcels FORCE ROW LEVEL SECURITY;
ALTER TABLE dispatch.deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatch.deliveries FORCE ROW LEVEL SECURITY;
ALTER TABLE dispatch.delivery_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatch.delivery_assignments FORCE ROW LEVEL SECURITY;
ALTER TABLE dispatch.delivery_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatch.delivery_events FORCE ROW LEVEL SECURITY;
ALTER TABLE dispatch.parcel_custody_state ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatch.parcel_custody_state FORCE ROW LEVEL SECURITY;
ALTER TABLE dispatch.parcel_custody_transfers ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatch.parcel_custody_transfers FORCE ROW LEVEL SECURITY;
ALTER TABLE dispatch.custody_transfer_confirmations ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatch.custody_transfer_confirmations FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
  dispatch.parcels,
  dispatch.deliveries,
  dispatch.delivery_assignments,
  dispatch.delivery_events,
  dispatch.parcel_custody_state,
  dispatch.parcel_custody_transfers,
  dispatch.custody_transfer_confirmations
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_my_deliveries()
RETURNS TABLE (
  delivery_id uuid,
  status text,
  is_terminal boolean,
  created_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid;
  v_is_customer boolean;
  v_is_rider boolean;
BEGIN
  v_actor_id := private.require_actor(true);
  v_is_customer := private.has_role_membership(v_actor_id, 'customer');
  v_is_rider := private.has_role_membership(v_actor_id, 'rider');

  IF NOT v_is_customer AND NOT v_is_rider THEN
    RAISE EXCEPTION 'an active Customer or Rider membership is required'
      USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT d.id, d.status, d.is_terminal, d.created_at
  FROM dispatch.deliveries d
  WHERE (
      v_is_customer
      AND d.requester_profile_id = v_actor_id
    )
    OR (
      v_is_rider
      AND EXISTS (
        SELECT 1
        FROM dispatch.delivery_assignments a
        WHERE a.delivery_id = d.id
          AND a.rider_profile_id = v_actor_id
      )
    )
  ORDER BY d.created_at DESC, d.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_delivery_events(p_delivery_id uuid)
RETURNS TABLE (
  event_id uuid,
  sequence_no bigint,
  event_type text,
  from_status text,
  to_status text,
  server_recorded_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor_id uuid;
  v_is_customer boolean;
  v_is_rider boolean;
BEGIN
  v_actor_id := private.require_actor(true);
  v_is_customer := private.has_role_membership(v_actor_id, 'customer');
  v_is_rider := private.has_role_membership(v_actor_id, 'rider');

  IF NOT EXISTS (
    SELECT 1
    FROM dispatch.deliveries d
    WHERE d.id = p_delivery_id
      AND (
        (v_is_customer AND d.requester_profile_id = v_actor_id)
        OR (
          v_is_rider
          AND EXISTS (
            SELECT 1
            FROM dispatch.delivery_assignments a
            WHERE a.delivery_id = d.id
              AND a.rider_profile_id = v_actor_id
          )
        )
      )
  ) THEN
    RAISE EXCEPTION 'delivery not found or not authorized'
      USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT
    e.id,
    e.sequence_no,
    e.event_type,
    e.from_status,
    e.to_status,
    e.server_recorded_at
  FROM dispatch.delivery_events e
  WHERE e.delivery_id = p_delivery_id
  ORDER BY e.sequence_no;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_my_deliveries() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_my_delivery_events(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_deliveries() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_delivery_events(uuid) TO authenticated;

REVOKE ALL ON FUNCTION private.audit_dispatch_mutation() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.reject_dispatch_history_mutation() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_parcel_creator() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_delivery_requester() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_delivery_identity() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_delivery_assignment_update() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_delivery_status_transition() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.append_delivery_event() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_custody_transfer() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_custody_confirmation() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_custody_transfer_update() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.validate_completed_custody_transfer() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.apply_completed_custody_transfer() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_custody_state_update() FROM PUBLIC, anon, authenticated, service_role;
