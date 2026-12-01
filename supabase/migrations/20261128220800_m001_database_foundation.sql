-- Routely M001: secure PostgreSQL foundation.
-- Scope: schemas, privilege baseline, controlled worker roles, shared trigger helpers,
-- currency foundation (NGN), idempotency/outbox infrastructure and delivery status catalogues.
-- Explicitly NOT in scope: any delivery/parcel/payment/ledger business table, chart-of-accounts
-- seed, posting mappings, profiles/roles (M002+), extensions (none required yet), RLS policies.
-- Design reference: docs/architecture/database-schema-blueprint.md (sections 1, 6, 8.1).
--
-- EXECUTION OWNER. This migration must run as the role that will own and create all later Routely
-- objects: `postgres` on Supabase (the CLI and dashboard run migrations as `postgres`, which is not
-- a superuser there but holds CREATEROLE and BYPASSRLS). Default privileges below are bound to
-- that role; running the migration as another role leaves objects later created by `postgres`
-- with the platform's default grants. The owner also needs BYPASSRLS (or superuser) to insert and
-- maintain rows in the FORCE-RLS tables created here, because no RLS policies exist.
--
-- TRANSACTION HANDLING. This file has no explicit BEGIN/COMMIT. The pinned Supabase CLI release
-- (v3.4.0; source: apps/cli/src/command-internal/migration-apply.ts at that tag, execMigrationBatch)
-- batches a file's statements in one implicit transaction together with the
-- supabase_migrations.schema_migrations insert, so the body and its history row commit or roll back
-- together. Only statements that cannot run in a transaction (CREATE INDEX CONCURRENTLY, VACUUM,
-- ALTER SYSTEM, CLUSTER and similar) are run standalone; this file contains none. A file starting
-- `-- pg-delta: transaction=false` is run statement by statement. Re-verify against the exact
-- release whenever the pinned CLI version changes. Running this file with plain psql is not atomic
-- unless `--single-transaction` is used.
--
-- SCOPE OF PRIVILEGE CHANGES. This migration changes only Routely-owned schemas (core, fleet,
-- dispatch, finance, ops, audit, private) and Routely roles. It does not run ALTER DEFAULT PRIVILEGES
-- without IN SCHEMA, does not touch default privileges in `public` or any Supabase-managed schema,
-- and does not modify the ACL of the `public` schema.

-- ---------------------------------------------------------------------------
-- 1. Schemas (blueprint 1.1). Only `public` is ever exposed to the Data API.
-- ---------------------------------------------------------------------------
create schema if not exists core;
create schema if not exists fleet;
create schema if not exists dispatch;
create schema if not exists finance;
create schema if not exists ops;
create schema if not exists audit;
create schema if not exists private;

comment on schema core is 'Routely identity, organizations, authorization. Not exposed to the Data API.';
comment on schema fleet is 'Routely riders, owners, motorcycles, agreements. Not exposed to the Data API.';
comment on schema dispatch is 'Routely parcels, deliveries, custody, evidence. Not exposed to the Data API.';
comment on schema finance is 'Routely pricing, payments, ledger. Not exposed to the Data API.';
comment on schema ops is 'Routely notifications, support, outbox, idempotency. Not exposed to the Data API.';
comment on schema audit is 'Routely security audit and retention. Not exposed to the Data API.';
comment on schema private is 'Routely trusted helpers and commands. Not exposed to the Data API.';

-- Schema ownership: `create schema if not exists` silently adopts an existing schema. Every Routely
-- schema must be owned by the migration owner (current_user); anything else fails the migration.
-- Ownership is never transferred and the schema is never dropped here.
do $schema_owners$
declare
  bad text;
begin
  select string_agg(format('%s (owner %s)', n.nspname, pg_catalog.pg_get_userbyid(n.nspowner)), ', ' order by n.nspname)
    into bad
    from pg_catalog.pg_namespace n
   where n.nspname in ('core', 'fleet', 'dispatch', 'finance', 'ops', 'audit', 'private')
     and n.nspowner <> (select r.oid from pg_catalog.pg_roles r where r.rolname = current_user);
  if bad is not null then
    raise exception 'M001: Routely schemas must be owned by the migration owner % but are not: %. Resolve ownership deliberately; this migration will not adopt, re-own or drop them.',
      current_user, bad;
  end if;
end
$schema_owners$;

-- ---------------------------------------------------------------------------
-- 2. Controlled worker roles (blueprint 6.4). NOLOGIN, no privileges of any kind in M001.
--    Login credentials/membership are provisioned out of band; none are created here.
--    No general-purpose privileged worker role is created.
--    A role that already exists is NOT modified: if it has LOGIN, INHERIT, SUPERUSER, BYPASSRLS,
--    CREATEROLE, CREATEDB or REPLICATION the migration fails so the drift is resolved deliberately.
--    Membership is checked in BOTH directions for every worker role, new or pre-existing, and any
--    unexpected membership fails the migration (nothing is revoked):
--      * worker is a member of another role -> always rejected;
--      * another role is a member of the worker -> rejected, EXCEPT the migration owner holding
--        ADMIN OPTION. PostgreSQL 16+ automatically grants a CREATEROLE (non-superuser) creator
--        such a membership on every role it creates (inherit/set flags depend on the
--        createrole_self_grant setting and are tolerated, since the owner already administers the
--        role). Login roles are provisioned out of band AFTER this migration; one that already
--        holds a worker role is rejected.
-- ---------------------------------------------------------------------------
do $roles$
declare
  r text;
  rec pg_catalog.pg_roles%rowtype;
  violations text;
  owner_oid oid;
begin
  select o.oid into owner_oid from pg_catalog.pg_roles o where o.rolname = current_user;
  foreach r in array array['payments_worker', 'webhook_ingest', 'reconciliation_worker', 'notification_worker']
  loop
    select * into rec from pg_catalog.pg_roles where rolname = r;
    if not found then
      execute format(
        'create role %I nologin nosuperuser nocreatedb nocreaterole noreplication nobypassrls noinherit',
        r);
      select * into rec from pg_catalog.pg_roles where rolname = r;
    else
      violations := concat_ws(', ',
        case when rec.rolcanlogin then 'LOGIN' end,
        case when rec.rolinherit then 'INHERIT' end,
        case when rec.rolsuper then 'SUPERUSER' end,
        case when rec.rolbypassrls then 'BYPASSRLS' end,
        case when rec.rolcreaterole then 'CREATEROLE' end,
        case when rec.rolcreatedb then 'CREATEDB' end,
        case when rec.rolreplication then 'REPLICATION' end);
      if violations <> '' then
        raise exception 'M001: pre-existing role % has unexpected attributes (%). Resolve deliberately; this migration will not silently accept or alter it.',
          r, violations;
      end if;
    end if;

    -- Direction 1: the worker is a member of other roles (it would inherit their privileges).
    select string_agg(g.rolname, ', ' order by g.rolname) into violations
      from pg_catalog.pg_auth_members m
      join pg_catalog.pg_roles g on g.oid = m.roleid
     where m.member = rec.oid;
    if violations is not null then
      raise exception 'M001: worker role % is a member of other role(s): %. Direction: worker -> parent role. Resolve deliberately; nothing was revoked.',
        r, violations;
    end if;

    -- Direction 2: other roles are members of the worker (they would acquire its privileges).
    -- The migration owner holding ADMIN OPTION is the legitimate automatic creator grant.
    select string_agg(format('%s%s', mr.rolname, case when m.admin_option then ' (admin option)' else '' end),
                      ', ' order by mr.rolname) into violations
      from pg_catalog.pg_auth_members m
      join pg_catalog.pg_roles mr on mr.oid = m.member
     where m.roleid = rec.oid
       and not (m.member = owner_oid and m.admin_option);
    if violations is not null then
      raise exception 'M001: role(s) % are members of worker role %. Direction: member role -> worker. Only the migration owner % with ADMIN OPTION is expected. Resolve deliberately; nothing was revoked.',
        violations, r, current_user;
    end if;
  end loop;
end
$roles$;

comment on role payments_worker is 'Routely: payment processing commands. Granted EXECUTE on specific private functions only, in later migrations.';
comment on role webhook_ingest is 'Routely: provider webhook ingestion only. Granted EXECUTE on one ingest function, in later migrations.';
comment on role reconciliation_worker is 'Routely: reconciliation jobs. Granted EXECUTE on specific private functions only, in later migrations.';
comment on role notification_worker is 'Routely: outbox/notification delivery. Granted EXECUTE on specific private functions only, in later migrations.';

-- ---------------------------------------------------------------------------
-- 3. Privilege baseline and default privileges (default deny).
--    Default privileges are bound to the role that runs this migration (see EXECUTION OWNER above):
--    they affect only objects that role creates later, and never objects owned by other roles such as
--    supabase_admin.
--    Only schema-scoped defaults (IN SCHEMA, Routely schemas only) are changed. Global defaults and
--    the defaults Supabase manages in `public`/`storage` are deliberately left alone.
--    LIMITATION: a schema-scoped revoke cannot remove PostgreSQL's implicit PUBLIC EXECUTE on new
--    functions or PUBLIC USAGE on new types. In Routely schemas those are unreachable because PUBLIC,
--    client roles and workers hold no USAGE on the schemas, but defence in depth is explicit:
--    EVERY FUTURE FUNCTION in a Routely schema MUST be followed by
--      revoke all on function <schema>.<fn>(<args>) from public;
--    and then `grant execute` ONLY to the specific approved role(s), plus schema USAGE for that role.
--    The verification suite fails if any Routely-schema function is executable by PUBLIC.
-- ---------------------------------------------------------------------------
do $privileges$
declare
  client_roles text[] := array[]::text[];
  r text;
  s text;
begin
  foreach r in array array['anon', 'authenticated', 'service_role']
  loop
    if exists (select 1 from pg_catalog.pg_roles where rolname = r) then
      client_roles := client_roles || r;
    end if;
  end loop;

  foreach s in array array['core', 'fleet', 'dispatch', 'finance', 'ops', 'audit', 'private']
  loop
    execute format('alter default privileges in schema %I revoke all on tables from public', s);
    execute format('alter default privileges in schema %I revoke all on sequences from public', s);
    execute format('alter default privileges in schema %I revoke execute on functions from public', s);
    foreach r in array client_roles
    loop
      execute format('alter default privileges in schema %I revoke all on tables from %I', s, r);
      execute format('alter default privileges in schema %I revoke all on sequences from %I', s, r);
      execute format('alter default privileges in schema %I revoke execute on functions from %I', s, r);
    end loop;
  end loop;

  -- Internal schemas: no access for PUBLIC or client roles. Worker roles hold nothing either.
  foreach s in array array['core', 'fleet', 'dispatch', 'finance', 'ops', 'audit', 'private']
  loop
    execute format('revoke all on schema %I from public', s);
    execute format('revoke all on all tables in schema %I from public', s);
    execute format('revoke all on all functions in schema %I from public', s);
    foreach r in array client_roles || array['payments_worker', 'webhook_ingest', 'reconciliation_worker', 'notification_worker']
    loop
      execute format('revoke all on schema %I from %I', s, r);
      execute format('revoke all on all tables in schema %I from %I', s, r);
      execute format('revoke all on all sequences in schema %I from %I', s, r);
      execute format('revoke all on all functions in schema %I from %I', s, r);
    end loop;
  end loop;

  -- The `public` schema ACL is Supabase-managed and is NOT modified here. The verification suite
  -- asserts that anon/authenticated/service_role hold no CREATE on it.
end
$privileges$;

-- ---------------------------------------------------------------------------
-- 4. Shared trigger helpers (blueprint 1.2). SECURITY INVOKER, empty search_path.
-- ---------------------------------------------------------------------------
create function private.reject_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception '% on %.% is not permitted: records are immutable', tg_op, tg_table_schema, tg_table_name
    using errcode = 'restrict_violation';
end;
$$;

comment on function private.reject_mutation() is
  'Trigger helper: blocks UPDATE/DELETE/TRUNCATE on immutable or append-only tables.';

create function private.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := pg_catalog.now();
  return new;
end;
$$;

comment on function private.set_updated_at() is
  'Trigger helper: stamps updated_at with server time on mutable tables.';

revoke all on function private.reject_mutation() from public;
revoke all on function private.set_updated_at() from public;

-- ---------------------------------------------------------------------------
-- 5. Currency foundation (blueprint 1.3). NGN is the only seeded currency; no conversion objects.
-- ---------------------------------------------------------------------------
create table finance.currencies (
  code char(3) not null,
  name text not null,
  minor_unit_exponent smallint not null,
  is_transactable boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz,
  constraint currencies_pkey primary key (code),
  constraint currencies_code_format check (code ~ '^[A-Z]{3}$'),
  constraint currencies_exponent_nonnegative check (minor_unit_exponent >= 0),
  constraint currencies_name_not_blank check (btrim(name) <> '')
);

comment on table finance.currencies is
  'Controlled currency list. Initial release seeds NGN only. Amounts elsewhere are bigint minor units with an explicit currency_code. No exchange rates or conversion exist.';

create trigger currencies_set_updated_at
  before update on finance.currencies
  for each row execute function private.set_updated_at();

-- Currencies are never deleted, and the code and minor-unit exponent never change once used.
create trigger currencies_reject_delete
  before delete on finance.currencies
  for each row execute function private.reject_mutation();
create trigger currencies_reject_truncate
  before truncate on finance.currencies
  for each statement execute function private.reject_mutation();
create trigger currencies_reject_identity_change
  before update of code, minor_unit_exponent on finance.currencies
  for each row execute function private.reject_mutation();

insert into finance.currencies (code, name, minor_unit_exponent, is_transactable)
values ('NGN', 'Nigerian naira', 2, true);

-- ---------------------------------------------------------------------------
-- 6. Generic status catalogues (blueprint 1.5). Structure only: vocabularies for account,
--    onboarding, verification, organization etc. are not approved and are seeded by later migrations.
-- ---------------------------------------------------------------------------
create table core.status_catalogs (
  id uuid not null default gen_random_uuid(),
  catalog text not null,
  code text not null,
  is_terminal boolean not null default false,
  is_active_state boolean not null default false,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  constraint status_catalogs_pkey primary key (id),
  constraint status_catalogs_catalog_code_key unique (catalog, code),
  constraint status_catalogs_catalog_format check (catalog ~ '^[a-z][a-z0-9_]*$'),
  constraint status_catalogs_code_format check (code ~ '^[A-Za-z][A-Za-z0-9_]*$')
);

comment on table core.status_catalogs is
  'Controlled status vocabularies other than delivery status. Empty in M001; entries are added by the migration that introduces each status column.';

create trigger status_catalogs_reject_mutation
  before update or delete on core.status_catalogs
  for each row execute function private.reject_mutation();
create trigger status_catalogs_reject_truncate
  before truncate on core.status_catalogs
  for each statement execute function private.reject_mutation();

-- ---------------------------------------------------------------------------
-- 7. Delivery status catalogue and transitions (architecture section 8; blueprint 2.6).
--    `ProofPending` is intentionally absent: it is not an initial-release status.
-- ---------------------------------------------------------------------------
create table dispatch.delivery_status_catalog (
  code text not null,
  is_terminal boolean not null,
  sort_order integer not null,
  created_at timestamptz not null default now(),
  constraint delivery_status_catalog_pkey primary key (code),
  -- Target for the composite FK (status, is_terminal) on dispatch.deliveries (M005).
  constraint delivery_status_catalog_code_terminal_key unique (code, is_terminal),
  constraint delivery_status_catalog_sort_order_key unique (sort_order),
  constraint delivery_status_catalog_code_format check (code ~ '^[A-Z][A-Za-z]*$'),
  constraint delivery_status_catalog_no_proof_pending check (code <> 'ProofPending')
);

comment on table dispatch.delivery_status_catalog is
  'Delivery journey statuses with terminal classification. Terminal: Completed, Returned, Cancelled, Expired, Failed. Failed additionally requires a custody check in the transition function (M005).';

create table dispatch.delivery_status_transitions (
  from_status text not null,
  to_status text not null,
  from_is_terminal boolean not null default false,
  created_at timestamptz not null default now(),
  constraint delivery_status_transitions_pkey primary key (from_status, to_status),
  constraint delivery_status_transitions_from_fkey
    foreign key (from_status, from_is_terminal)
    references dispatch.delivery_status_catalog (code, is_terminal),
  constraint delivery_status_transitions_to_fkey
    foreign key (to_status) references dispatch.delivery_status_catalog (code),
  -- A terminal status can never have an outgoing transition.
  constraint delivery_status_transitions_from_non_terminal check (from_is_terminal = false),
  constraint delivery_status_transitions_no_self check (from_status <> to_status)
);

comment on table dispatch.delivery_status_transitions is
  'Allowed delivery status moves. Necessary, not sufficient: transition functions (M005+) also enforce actor, custody and payment gates.';

create index delivery_status_transitions_to_status_idx
  on dispatch.delivery_status_transitions (to_status);

insert into dispatch.delivery_status_catalog (code, is_terminal, sort_order) values
  ('Requested',     false, 10),
  ('Scheduled',     false, 20),
  ('Searching',     false, 30),
  ('Assigned',      false, 40),
  ('ToPickup',      false, 50),
  ('AtPickup',      false, 60),
  ('PickedUp',      false, 70),
  ('InTransit',     false, 80),
  ('AtDropoff',     false, 90),
  ('ReturnPending', false, 100),
  ('Completed',     true,  110),
  ('Returned',      true,  120),
  ('Cancelled',     true,  130),
  ('Expired',       true,  140),
  ('Failed',        true,  150);

-- Matches the lifecycle diagram in architecture section 8. There is no transition to Failed after
-- pickup, none from InTransit/AtDropoff/PickedUp to Cancelled, and none out of terminal statuses.
insert into dispatch.delivery_status_transitions (from_status, to_status) values
  ('Requested',     'Scheduled'),
  ('Requested',     'Searching'),
  ('Scheduled',     'Searching'),
  ('Scheduled',     'Cancelled'),
  ('Searching',     'Assigned'),
  ('Searching',     'Expired'),
  ('Searching',     'Cancelled'),
  ('Assigned',      'ToPickup'),
  ('Assigned',      'Cancelled'),
  ('Assigned',      'Searching'),
  ('ToPickup',      'AtPickup'),
  ('ToPickup',      'Failed'),
  ('AtPickup',      'PickedUp'),
  ('AtPickup',      'Failed'),
  ('PickedUp',      'InTransit'),
  ('InTransit',     'AtDropoff'),
  ('InTransit',     'ReturnPending'),
  ('AtDropoff',     'Completed'),
  ('AtDropoff',     'ReturnPending'),
  ('ReturnPending', 'Returned');

create trigger delivery_status_catalog_reject_mutation
  before update or delete on dispatch.delivery_status_catalog
  for each row execute function private.reject_mutation();
create trigger delivery_status_catalog_reject_truncate
  before truncate on dispatch.delivery_status_catalog
  for each statement execute function private.reject_mutation();
create trigger delivery_status_transitions_reject_mutation
  before update or delete on dispatch.delivery_status_transitions
  for each row execute function private.reject_mutation();
create trigger delivery_status_transitions_reject_truncate
  before truncate on dispatch.delivery_status_transitions
  for each statement execute function private.reject_mutation();

-- ---------------------------------------------------------------------------
-- 8. Idempotency and transactional outbox infrastructure (blueprint 2.11; R8 system tables).
-- ---------------------------------------------------------------------------
create table ops.idempotency_records (
  id uuid not null default gen_random_uuid(),
  scope text not null,
  key text not null,
  request_hash text not null,
  response_ref text,
  expires_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz,
  constraint idempotency_records_pkey primary key (id),
  constraint idempotency_records_scope_key_key unique (scope, key),
  constraint idempotency_records_scope_not_blank check (btrim(scope) <> ''),
  constraint idempotency_records_key_not_blank check (btrim(key) <> ''),
  constraint idempotency_records_request_hash_not_blank check (btrim(request_hash) <> ''),
  constraint idempotency_records_expiry_after_creation check (expires_at > created_at)
);

comment on table ops.idempotency_records is
  'Server-side idempotency keys. Stores a request hash and a response reference only; never raw payloads, credentials or personal data.';

create index idempotency_records_expires_at_idx on ops.idempotency_records (expires_at);

create trigger idempotency_records_set_updated_at
  before update on ops.idempotency_records
  for each row execute function private.set_updated_at();

create table ops.outbox_events (
  id uuid not null default gen_random_uuid(),
  event_id uuid not null default gen_random_uuid(),
  event_type text not null,
  aggregate_type text not null,
  aggregate_id uuid not null,
  payload jsonb not null default '{}'::jsonb,
  status text not null default 'pending',
  attempts integer not null default 0,
  available_at timestamptz not null default now(),
  processed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz,
  constraint outbox_events_pkey primary key (id),
  constraint outbox_events_event_id_key unique (event_id),
  constraint outbox_events_event_type_not_blank check (btrim(event_type) <> ''),
  constraint outbox_events_aggregate_type_not_blank check (btrim(aggregate_type) <> ''),
  constraint outbox_events_payload_is_object check (jsonb_typeof(payload) = 'object'),
  constraint outbox_events_status_valid check (status in ('pending', 'processing', 'delivered', 'failed')),
  constraint outbox_events_attempts_nonnegative check (attempts >= 0),
  constraint outbox_events_processed_matches_status check ((status = 'delivered') = (processed_at is not null))
);

comment on table ops.outbox_events is
  'Transactional outbox. Written in the same transaction as the business change; consumed by notification_worker through trusted functions (later migrations). Payloads must not contain secrets or unnecessary personal data.';

create index outbox_events_status_created_at_idx on ops.outbox_events (status, created_at);
create index outbox_events_pending_available_idx on ops.outbox_events (available_at) where status = 'pending';

create trigger outbox_events_set_updated_at
  before update on ops.outbox_events
  for each row execute function private.set_updated_at();

-- ---------------------------------------------------------------------------
-- 9. Row Level Security. Every table has RLS enabled and FORCED. No policies are created:
--    with RLS on and no policy, ordinary (non-owner, non-BYPASSRLS) roles see and change nothing.
--    FORCE ROW LEVEL SECURITY makes RLS apply to the table owner too, but it does NOT constrain
--    superusers or roles with BYPASSRLS (on Supabase: `postgres` and `service_role`), nor
--    SECURITY DEFINER functions owned by such roles. The primary barrier in M001 is therefore the
--    absence of any table or schema grant to non-owner roles; RLS is the second layer.
--    The schemas are not exposed, and reference tables will be exposed through narrow, explicit
--    mechanisms (e.g. security-invoker views with policies) in a later migration.
-- ---------------------------------------------------------------------------
alter table finance.currencies enable row level security;
alter table finance.currencies force row level security;
alter table core.status_catalogs enable row level security;
alter table core.status_catalogs force row level security;
alter table dispatch.delivery_status_catalog enable row level security;
alter table dispatch.delivery_status_catalog force row level security;
alter table dispatch.delivery_status_transitions enable row level security;
alter table dispatch.delivery_status_transitions force row level security;
alter table ops.idempotency_records enable row level security;
alter table ops.idempotency_records force row level security;
alter table ops.outbox_events enable row level security;
alter table ops.outbox_events force row level security;
