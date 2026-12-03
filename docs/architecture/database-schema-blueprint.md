# Routely Database Schema Blueprint (Stage 1)

**Status:** Proposed schema blueprint with M001–M004 implemented and PostgreSQL 17.12-verified in [run 47014533268](https://github.com/praisebulus09-creator/routelytest/actions/runs/47014533268) for commit `fac4c03960aeb09f21de48ed10bd61413aad83c2`. M005's migration, SQL verification, and concurrency runner are local assets; API/Entry tests have run locally, but the migration and concurrency suite have not executed on PostgreSQL 17.12. No M005 GitHub Actions run exists for these uncommitted changes. Repository and CI evidence do not establish whether any migration has been applied to hosted Supabase. Section 8.1 distinguishes implemented, application-tested, runtime-verified, deferred, and future items. No SQL is included in this document.

**Authoritative source:** [backend-security-architecture.md](./backend-security-architecture.md). Approved decisions there are treated as settled and are not reopened here. Where this blueprint adds a structure the architecture document does not name, it is marked **[NEW]**. Where it needs information the architecture document does not provide, it is listed in Section 9 rather than invented.

**Platform:** Supabase PostgreSQL with PostGIS. Mobile client: `apps/entry` only (no second mobile app). Admin and Partner are web applications.

## Contents

1. Conventions, schemas and notation
2. Domain table catalogue (Sections 2.1–2.11)
3. Relationships summary
4. ERD (Mermaid)
5. Critical constraints and transaction boundaries
6. RLS and authorization matrix
7. Indexing and query-performance considerations
8. Migration sequencing
9. Unresolved decisions and contradictions

---

## 1. Conventions, schemas and notation

### 1.1 Physical schemas

| Schema | Purpose | Exposed to the Supabase Data API |
|---|---|---|
| `core` | Identity, organizations, authorization, staff | No (base tables); RLS enabled as defence in depth |
| `fleet` | Riders, owners, motorcycles, agreements, arrangements | No |
| `dispatch` | Parcels, deliveries, events, custody, evidence | No |
| `finance` | Pricing, payments, credit, ledger, earnings, payouts | No |
| `ops` | Notifications, support/disputes, SOS, regions, outbox | No |
| `audit` | Security audit, sensitive-access, legal holds | No |
| `private` | Helper functions, triggers, trusted commands | No |
| `public` | Only security-invoker views and thin RPC wrappers intended for clients | Yes |

Rationale: the Data API exposes whatever is in the configured exposed schemas. Keeping base tables out of the exposed schema means a missing or wrong RLS policy cannot directly leak data. RLS is still enabled on **every** base table. The exposed `public` objects are views declared `security_invoker` (so the caller's RLS applies) and RPC functions that run as `SECURITY INVOKER` unless a documented exception exists (Section 6.4).

### 1.2 Standard column set (applies to every table unless stated)

| Column | Type | Rule |
|---|---|---|
| `id` | `uuid` PK, default `gen_random_uuid()` | Surrogate key. Natural keys are enforced by unique constraints. |
| `created_at` | `timestamptz not null default now()` | Server time only. Clients cannot set it (no column grant). |
| `created_by` | `uuid null` FK `core.profiles(id)` | Null only for system actions (then `created_by_system text` is set). |
| `updated_at` | `timestamptz` | Only on mutable tables; set by trigger. |
| `row_version` | `bigint not null default 1` | Only on mutable rows that need optimistic concurrency; incremented by trigger. |

Immutable tables carry no `updated_at`. A `BEFORE UPDATE OR DELETE` trigger (`private.reject_mutation`) raises an error for them, and `UPDATE`/`DELETE`/`TRUNCATE` are revoked from all client roles.

**Justified exceptions.** The standard columns are a default, not a mandate for every table:

- `created_by` / `created_by_system`: not applicable to reference/catalogue tables and system tables (R0/R8: currencies, status catalogues, delivery status catalogue and transitions, idempotency records, outbox events). Their rows are written by migrations or trusted server functions, and `core.profiles` does not exist until M002, so a foreign key cannot exist in M001. Actor attribution for these records is not a user-actor audit record. Distinguish three cases: (a) reference data created by a reviewed migration is attributed by the migration history and version control, not by an actor row; (b) trusted system-generated events (for example outbox rows written inside a business transaction) are attributed through the business record and the audit entries of the command that produced them, once the audit tables exist (M002 onward); (c) idempotency records carry the actor only as a component of `scope`, bound by the trusted server-side implementation (Section 2.11). No audit record is implied for every catalogue or system-table write.
- `row_version`: only for mutable rows that need optimistic concurrency. Immutable and catalogue tables, idempotency records and outbox events do not carry it (the outbox is claimed with row locks and leases, not versions).
- `updated_at`: only on mutable tables (M001: `currencies`, `idempotency_records`, `outbox_events`).
- `retention_class_id`: required only on tables holding personal, location, evidence or financial records once `audit.retention_classes` exists; not applicable to reference or catalogue tables. Retention of idempotency and outbox rows is **not** defined by `expires_at` or `processed_at`: these are timestamps a future cleanup process can use, not a retention policy. Cleanup jobs, retention periods and deletion rules remain to be designed and approved (see Section 1.7 rule 5).

M001 implements `id`, `created_at` and (where mutable) `updated_at` accordingly; the other standard columns are deliberately deferred or exempt, not omitted by accident.

### 1.3 Money and currency

- Amounts are `bigint` **minor units** (for NGN, kobo). Never `float` or `numeric` for money.
- Every monetary row carries `currency_code char(3) not null` with FK to `finance.currencies(code)`.
- `finance.currencies(code, minor_unit_exponent, is_transactable)`. Initial seed: `NGN` only, `is_transactable = true`. A second currency can be added later by inserting a row; no table structure changes.
- Cross-record currency consistency is enforced by composite foreign keys that include `currency_code` (for example `(payment_intent_id, currency_code)` → `payment_intents(id, currency_code)`), so a refund cannot reference an intent of another currency. See Section 5.
- **Source of NGN:** NGN as the sole initial transaction currency, with future multi-currency extensibility, is an approved product-owner decision and is now recorded in the architecture document (§2 charges bullet and §14.1).

### 1.4 Effective dating

- Effective-dated tables use `valid_during tstzrange not null` (or `valid_from`/`valid_to` with a CHECK) with an `EXCLUDE USING gist (<scope columns> WITH =, valid_during WITH &&)` constraint to forbid overlap. This requires the `btree_gist` extension.
- Open-ended ranges are allowed only where the architecture permits a current record.
- History is never deleted: closing a period is an update of `upper(valid_during)` through a trusted function that also writes an event row.

### 1.5 Statuses

The architecture document keeps account status, onboarding status, verification status, role membership and operational availability as **separate concepts**. Each is a separate column or table. Exact status vocabularies are not fully approved, so statuses are `text` constrained by FK to small catalogue tables (`*_status_catalog`) rather than hard-coded PostgreSQL enums. Values marked "proposed" below are examples only and must be confirmed.

### 1.6 Column legend used in the catalogue

Each catalogue row states: purpose and important columns; foreign keys; unique and check constraints; required indexes; and a compact **Governance** cell.

Governance cell notation:

- **T** tenancy: `self` (owner profile), `org` (organization), `deliv` (delivery participants), `staff` (internal only), `ref` (reference data), `sys` (system only).
- **S** sensitivity: `P` personal, `K` identity/KYC, `L` precise location, `$` financial, `A` audit/security, `–` none.
- **DML** who may C/R/U/D. `fn` = trusted server function (Section 6.4); `own` = row owner; `org*` = organization member with a named permission; `staff*` = internal staff with a named permission; `none` = denied to all client roles.
- **Life** lifecycle: `imm` immutable (append-only); `eff` effective-dated; `mut` mutable current-state; `hist` historically retained after change; `ret` has retention/legal-hold handling.
- **RLS** class from Section 6.1 (R0–R8).

Primary key is `id uuid` unless a different PK is stated. `*` after a table name means the row is created only by a trusted function.

### 1.7 Cross-cutting rules

1. **No polymorphic `(type, id)` references** on any record that carries business or financial meaning. Use typed nullable FKs plus an exactly-one CHECK, or typed link tables. The single deliberate exception is the audit evidence stream (Section 2.11), which stores resource kind and id without FKs so audit rows survive deletion or purging of the subject.
2. **Trusted commands** (Section 5.2) are the only write path for state transitions, financial postings, custody, verification and permission changes.
3. **Server time only.** Device-supplied times are stored as untrusted `device_reported_at` columns and never used for ordering or authorization.
4. **Sensitive objects** (identity, motorcycle, delivery evidence) live in private Storage buckets. Tables hold object metadata and a checksum, not public URLs.
5. **Retention** is a property of a table or record class (`retention_class_id`), resolved by `audit.retention_classes`. Durations are not approved and are not specified here.

---

## 2. Domain table catalogue

### 2.1 Reference and configuration

| Table | Purpose / key columns | FKs | Unique / Check | Indexes | Governance |
|---|---|---|---|---|---|
| `finance.currencies` | `code char(3)` **PK**, `minor_unit_exponent smallint`, `is_transactable bool`, `name` | none | `code ~ '^[A-Z]{3}$'`; `minor_unit_exponent >= 0` | PK | T ref · S – · C/U fn(migration/admin) R all authenticated · D none · Life eff/hist · R0 |
| `core.status_catalogs` | Status vocabulary entries: `catalog` (e.g. `account_status`, `onboarding_status`), `code`, `is_terminal`, `is_active_state`, `sort_order` | none | UNIQUE `(catalog, code)` | PK; UNIQUE | ref · – · C/U fn · R authenticated · D none · hist · R0 |
| `core.permissions` | Permission catalogue: `code`, `domain`, `is_sensitive`, `is_high_privilege`, `is_delegable`, `description` | none | UNIQUE `code` | UNIQUE code | ref · – · C/U fn · R authenticated (own scope only through views) · D none · hist · R0 |
| `core.roles` | Role catalogue: `code`, `kind` (`customer_facing` / `internal_staff`), `is_active` | none | UNIQUE `code`; CHECK kind in catalog | UNIQUE code | ref · – · C/U fn · R authenticated · D none · hist · R0 |
| `core.role_permissions` | Role → permission mapping, effective-dated | `role_id`, `permission_id` | UNIQUE `(role_id, permission_id, valid_from)`; EXCLUDE overlap per pair | `(role_id)`, `(permission_id)` | ref · – · C/U fn(admin) · R authenticated · D none · eff · R0 |
| `core.platform_settings` | Versioned, effective-dated non-secret configuration (no values invented here) | none | UNIQUE `(key, valid_from)` | `(key)` | ref · – · C fn(admin) · R staff · U none · D none · eff · R5 |
| `finance.capacity_state_classifications` | Versioned mapping from refund/chargeback state to "counts toward captured capacity" (contents configured later, §9.2) | none | UNIQUE `(subject_kind, state_code, version)`; effective-dated | `(subject_kind, state_code)` | ref · $ · C fn(admin, audited) · R staff · U none · D none · imm/eff · R5 |
| `audit.retention_classes` | Named retention classes (periods unapproved; nullable until approved) | none | UNIQUE `code` | UNIQUE code | ref · – · C/U fn · R staff · D none · hist · R5 |

### 2.2 Accounts, profiles, authentication identities and role memberships

Authentication credentials, OTP state, sessions and passwords stay in Supabase Auth (`auth.users`, `auth.identities`). They are not copied into application tables. Application tables reference `auth.users(id)` only through `core.profiles`.

| Table | Purpose / key columns | FKs | Unique / Check | Indexes | Governance |
|---|---|---|---|---|---|
| `core.profiles` | Application identity: `id` = `auth.users.id` (PK and FK, `ON DELETE RESTRICT`), `display_name`, `given_name`, `family_name`, `preferred_locale`, `account_status` (catalog), `onboarding_status` (catalog), `created_at` | `id` → `auth.users(id)` | CHECK `account_status` in catalog | PK; `(account_status)` | T self/staff · S P · C fn(on signup) R own+staff* U own (display fields only via column grant)/fn(status) · D none · mut/hist/ret · R1 |
| `core.profile_contact_points` | Verified phone/email references: `kind` (`phone`,`email`), `value_normalized`, `value_hash`, `verified_at`, `is_primary`, `valid_during` | `profile_id` | UNIQUE `(kind, value_hash)` where verified and current; CHECK kind; EXCLUDE one current primary per `(profile_id, kind)` | `(profile_id)`, `(kind, value_hash)` | self · P · C fn R own+staff* U fn D none · eff/hist/ret · R1 |
| `core.account_status_events` | Append-only history of account status changes: previous/new status, reason code, actor, authority | `profile_id`, `actor_id` | CHECK new ≠ previous | `(profile_id, created_at desc)` | self/staff · P · C fn R staff*/own(redacted view) U none D none · imm/ret · R4 |
| `core.onboarding_progress` | Per-profile, per-experience onboarding step state (independent of verification): `experience` (customer/rider/owner/agent), `step_code`, `completed_at` | `profile_id` | UNIQUE `(profile_id, experience, step_code)` | `(profile_id)` | self · – · C/U own(via fn) R own+staff* D none · mut · R1 |
| `core.user_role_memberships` | Authoritative for **Customer, Rider, Motorcycle Owner only** (§5.1): `profile_id`, `role_id`, `status`, `granted_by`, `valid_during`, `revoked_at`, `revoked_by`, `reason` | `profile_id`, `role_id`, `granted_by`, `revoked_by` | CHECK role kind = `customer_facing` (via composite FK to `roles(id, kind)`); EXCLUDE overlap per `(profile_id, role_id)`; revoked_at ≥ lower(valid_during) | `(profile_id)`, `(role_id, status)` | self · P · C fn R own+staff* U fn(revoke only) D none · eff/hist · R1 |
| `core.role_selection_preferences` | **UI preference only**: last selected experience; never an authorization input | `profile_id` PK-unique | UNIQUE `profile_id` | PK | self · – · C/U own R own D own · mut · R1 |
| `core.internal_staff_memberships` | **Sole source** for Agent, Operations staff and Admin (§5.1): `profile_id`, `role_id`, `status`, `granted_by`, `second_approver`, `valid_during`, `revoked_at` | `profile_id`, `role_id` | CHECK role kind = `internal_staff`; granted_by ≠ profile_id; EXCLUDE overlap per `(profile_id, role_id)`; sensitive roles require `second_approver` ≠ granter ≠ grantee (CHECK) | `(profile_id)`, `(role_id, status)` | staff · P/A · C fn R staff*(self + authorised) U fn D none · eff/hist · R5 |
| `core.membership_authorization_events` | Append-only audit of every role/membership/grant change (customer-facing, internal and organization): actor, authority, before/after | `actor_id`, typed nullable FKs `user_role_membership_id`, `internal_staff_membership_id`, `organization_membership_id`, `organization_permission_grant_id` (exactly-one CHECK) | exactly-one CHECK | `(created_at)`, per typed FK | staff/org · A · C fn R staff*+org admin(own org) U none D none · imm/ret · R4 |

Notes:

- `internal_staff_memberships` and `user_role_memberships` are kept disjoint by the `roles.kind` composite FK, so one privilege cannot be granted by both tables.
- No table contains passwords, OTPs, tokens or provider secrets.
- Role selection in `apps/entry` writes only `role_selection_preferences`; it never creates a membership (architecture §5.1).

### 2.3 Organizations, capabilities, branches, memberships, permissions and delegation

| Table | Purpose / key columns | FKs | Unique / Check | Indexes | Governance |
|---|---|---|---|---|---|
| `core.organizations` | Stable legal/trading entity: `legal_name`, `trading_name`, `registration_ref` (optional, unapproved format), `status` (organization status, separate from capability/membership status) | none | UNIQUE `(registration_ref)` where not null | `(status)` | org · P · C fn(Routely staff) R org members+staff* U fn D none · mut/hist/ret · R2 |
| `core.organization_capabilities` | One row per independent capability: `organization_id`, `capability` in (`fleet_owner`,`logistics_partner`,`business_customer`), `status`, `valid_during`. Internal staff authorization is **not** a capability (§2.1 item 3) | `organization_id` | UNIQUE `(organization_id, capability)` where current; EXCLUDE overlap; UNIQUE `(id, organization_id)` for composite FKs | `(organization_id)`, `(capability, status)` | org · – · C fn(staff*) R org+staff* U fn(status) D none · eff/hist · R2 |
| `core.organization_representatives` **[NEW]** | Authorized representative verified by Routely before first admin appointment: `organization_id`, `person_name`, `contact_point_id`, `verified_by`, `verified_at`, `evidence_object_id` | `organization_id`, `verified_by` | UNIQUE one current per org | `(organization_id)` | org/staff · P/K · C fn(staff*) R staff* U none D none · imm/hist/ret · R5 |
| `core.organization_branches` | Branch within a capability: `organization_id`, `capability_id`, `name`, `address_ref`, `status`; composite FK `(capability_id, organization_id)` | `organization_id`, `capability_id` | UNIQUE `(organization_id, name)`; UNIQUE `(id, organization_id)` | `(organization_id)`, `(capability_id)` | org · P · C fn/org* R org U org*/fn D none · mut/hist · R2 |
| `core.business_branches` | Business-specific branch detail (1:1) | `branch_id` UNIQUE | UNIQUE `branch_id`; CHECK capability = `business_customer` (composite FK) | PK | org · P · as above · R2 |
| `core.partner_branches` | Logistics-partner branch detail (1:1), operating region, custody-capable flag | `branch_id` UNIQUE | UNIQUE `branch_id`; CHECK capability = `logistics_partner` | PK | org · P · as above · R2 |
| `core.organization_memberships` | Profile membership in an organization: `organization_id`, `profile_id`, `status` (membership status, separate from capability/organization status), `invited_by`, `valid_during` | `organization_id`, `profile_id`, `invited_by` | EXCLUDE overlap per `(organization_id, profile_id)`; UNIQUE `(id, organization_id)` | `(profile_id)`, `(organization_id, status)` | org · P · C fn R org members(own)+org admin U fn D none · eff/hist · R2 |
| `core.organization_permission_grants` | **Single authoritative source of scoped permission** (replaces any separate scopes table): `membership_id`, `permission_id`, `capability_id` (limits), nullable `branch_id`, `fleet_id`, `partner_contract_id` (scope), `granted_by`, `approved_by`, `delegated_from_grant_id`, `valid_during`, `revoked_at` | `membership_id`, `permission_id`, `capability_id`, `branch_id`, `fleet_id`, `partner_contract_id`, `granted_by`, `approved_by`, `delegated_from_grant_id` | composite FKs to keep membership, capability, branch and contract in the same organization; CHECK granted_by ≠ grantee profile; CHECK sensitive/high-privilege permission ⇒ `approved_by` not null and ≠ granter and ≠ grantee; delegation containment enforced by commit-time trigger (child scope ⊆ parent scope, child validity ⊆ parent validity, parent `is_delegable`); EXCLUDE overlap per `(membership_id, permission_id, scope tuple)` | `(membership_id)`, `(permission_id)`, `(delegated_from_grant_id)`, `(branch_id)`, `(partner_contract_id)` | org · A · C fn R org member(own)+org admin(scope)+staff* U fn(revoke/close only) D none · eff/hist/ret · R2 |
| `core.organization_admin_appointments` **[NEW]** | Records the Routely-made first-administrator appointment: `organization_id`, `membership_id`, `representative_id`, `appointed_by` (internal staff), `appointed_at` | all FKs | UNIQUE one initial appointment per organization (`is_initial`); appointed_by must hold an internal staff membership (trigger) | `(organization_id)` | org/staff · A · C fn(staff*) R staff*+org admin U none D none · imm/hist · R4 |
| `core.fleets` | Fleet grouping owned by exactly one of an individual owner or organization: `owner_profile_id` XOR `organization_id`, nullable `capability_id` (`fleet_owner`) | `owner_profile_id`→`fleet.owner_profiles`, `organization_id`, `capability_id` | exactly-one CHECK; capability = `fleet_owner` | `(organization_id)`, `(owner_profile_id)` | org/self · – · C fn R org*/owner U fn D none · mut/hist · R2 |
| `core.fleet_memberships` | Member of a fleet: individual owner XOR organization membership | `fleet_id`, `owner_profile_id`, `organization_membership_id` | exactly-one CHECK; effective-dated | `(fleet_id)` | org · – · C fn R org U fn D none · eff · R2 |
| `core.partner_contracts` | Contract between Routely and a logistics-partner capability: `organization_id`, `capability_id`, `contract_ref`, `valid_during`, `status`; commercial terms are not modelled | `organization_id`, `capability_id` | UNIQUE `(organization_id, contract_ref)`; capability = `logistics_partner` | `(organization_id)`, `(status)` | org/staff · $ · C fn(staff*) R org*+staff* U fn D none · eff/hist/ret · R2 |
| `core.partner_fleet_scopes` | Organization authorized to see/use a shared fleet scope | `organization_id`, `fleet_id` | UNIQUE `(organization_id, fleet_id, valid_from)` | `(fleet_id)` | org · – · C fn R org U fn D none · eff · R2 |
| `core.delivery_organization_scopes` | Binds a delivery to an organization (and contract where partner) so organization members can see it | `delivery_id`, `organization_id`, `partner_contract_id` | UNIQUE `(delivery_id, organization_id)`; partner scope requires contract (CHECK) | `(organization_id, delivery_id)` | org · P · C fn R org* U none D none · imm/hist · R2 |

Notes:

- Capability status, organization status and membership status are three separate columns in three tables.
- Delegation lineage is the self-reference `delegated_from_grant_id`. Revoking a parent grant closes dependent child grants through a trusted function in the same transaction (the closing of children is recorded in `membership_authorization_events`).
- Customer organizations cannot create or grant internal staff roles: no FK path exists from organization tables into `internal_staff_memberships`.
- Partner operator delivery authority requires **all** of capability, contract, membership, branch permission, role permission and delivery/segment assignment (architecture §5). That conjunction is evaluated by `private.can_act_on_segment(...)`; it is not a column.

### 2.4 Internal Routely staff, Agents and assignments

| Table | Purpose / key columns | FKs | Unique / Check | Indexes | Governance |
|---|---|---|---|---|---|
| `ops.operational_regions` | Region definition: `code`, `name`, `boundary geometry(MultiPolygon,4326)`, `status` | none | UNIQUE `code`; `ST_IsValid(boundary)` | GiST `(boundary)` | ref/staff · – · C/U fn(staff*) R authenticated(read of own region) · D none · eff/hist · R0 |
| `core.agent_profiles` | Agent operational data only (**not a permission grant**): `profile_id`, `staff_membership_id`, `display_code`, `status` | `profile_id`, `staff_membership_id` | UNIQUE `profile_id`; staff membership role must be Agent (composite FK to membership+role) | PK; `(staff_membership_id)` | staff · P · C fn R staff*/self U fn D none · mut/hist · R5 |
| `core.agent_region_memberships` | Agent ↔ region | `agent_id`, `region_id` | EXCLUDE overlap per `(agent_id, region_id)` | `(agent_id)`, `(region_id)` | staff · – · fn · eff · R5 |
| `core.agent_authority_scopes` | Narrowing scope for an Agent (task types, region) – **only narrows** an active internal membership | `agent_id`, `region_id` | effective-dated; no permission columns | `(agent_id)` | staff · – · C fn R staff* U fn D none · eff/hist · R5 |
| `core.agent_rider_assignments` | Effective-dated Agent ↔ Rider assignment | `agent_id`, `rider_id`, `scope_id` | EXCLUDE overlap per `(agent_id, rider_id)`; assigner ≠ agent | `(agent_id)`, `(rider_id)` | staff · P · C fn R staff*+assigned agent U fn(close) D none · eff/hist · R5 |
| `core.agent_owner_assignments` | Effective-dated Agent ↔ Owner assignment | `agent_id`, `owner_id`, `scope_id` | as above | `(agent_id)`, `(owner_id)` | staff · P · as above · R5 |
| `core.agent_business_verification_assignments` | Agent assigned to verify a business: `business_account_id`, `agent_id`, `assigned_by`, `status`, `valid_during`, `outcome`, `activation_decision`, `scope_id` | `business_account_id`, `agent_id`, `assigned_by`, `scope_id` | assigned_by ≠ agent; EXCLUDE overlap per `(business_account_id, agent_id)`; activation decision permitted only if a clear conflict check exists (trigger); activation does **not** write organization permission grants | `(business_account_id)`, `(agent_id)` | staff/org · A · C fn(staff*) R staff*+assigned agent U fn D none · eff/hist/ret · R5 |
| `core.business_verification_conflict_checks` | Conflict-of-interest screening: `assignment_id`, `result`, `separate_reviewer_id`, `checked_at`, `reason` | `assignment_id`, `separate_reviewer_id` | if result = conflict ⇒ `separate_reviewer_id` not null and ≠ agent; unique per assignment version | `(assignment_id)` | staff · A · C fn R staff* U none D none · imm · R5 |
| `core.operations_tasks` | Task for Agent/Ops: `task_type`, `agent_id`, `region_id`, nullable `delivery_id`, `status`, `due_at` | `agent_id`, `region_id`, `delivery_id` | status catalog | `(agent_id, status)`, `(region_id, status)` | staff · P · C fn R assigned agent+staff* U fn D none · mut/hist · R5 |
| `audit.historical_access_grants` | Case/resource-scoped, time-limited, read-only access for former members: `grantee_profile_id`, `reviewer_id`, `requested_by`, `reason`, `approved_by`, `valid_during`, `revoked_at`, typed nullable scope FKs (`dispute_id`, `delivery_id`, `organization_id`, `support_case_id`; at least one) | as listed | grantee ≠ approver; approver ≠ requester; `valid_during` bounded; no write capability columns | `(grantee_profile_id, valid_during)` | staff/org · A/P · C fn R grantee+staff* U fn(revoke) D none · eff/imm/ret · R4 |
| `audit.historical_access_audit_events` | Each read/export under a grant | `grant_id`, `actor_id` | append-only | `(grant_id, created_at)` | A · C fn R staff* U none D none · imm/ret · R4 |

Notes:

- `agent_profiles` and the assignment tables **narrow** authority; they never grant it. Authority = active `internal_staff_memberships` row (role Agent) ∧ active scope ∧ active assignment ∧ permitted task.
- Agent self-approval is blocked in the verification decision tables (Section 2.5) by CHECK/trigger comparing reviewer to subject-related profiles.
- Business activation by an assigned Agent and Rider/Owner final Admin activation are separate commands with separate decision tables.

### 2.5 Riders, owners, motorcycles, ownership, assignments, arrangements and agreements

| Table | Purpose / key columns | FKs | Unique / Check | Indexes | Governance |
|---|---|---|---|---|---|
| `fleet.rider_profiles` | Rider operational profile: `profile_id`, `verification_status`, `activation_status` (separate from availability and account status) | `profile_id` | UNIQUE `profile_id`; profile must hold an active Rider membership (trigger) | PK | self/staff · P/K · C fn R own+staff*+assigned agent U fn D none · mut/hist/ret · R3 |
| `fleet.owner_profiles` | Individual motorcycle-owner profile (same pattern). Organization owners use `core.organizations` with `fleet_owner` capability | `profile_id` | UNIQUE `profile_id` | PK | as above · R3 |
| `fleet.verification_submissions` | Rider/Owner verification submission: `subject_profile_id`, `kind`, `submitted_by`, `status`, typed document metadata | `subject_profile_id`, `submitted_by` | status catalog | `(subject_profile_id, kind)` | self/staff · K · C own/fn R own+assigned agent+staff* U fn D none · imm(content)/hist/ret · R3 |
| `fleet.verification_decisions` | Append-only decisions: Agent review then final Admin activation (Rider/Owner) | `submission_id`, `decided_by`, `authority_membership_id` | decided_by ≠ subject and ≠ submitter (CHECK/trigger); Admin decision requires a prior Agent review row; UNIQUE `(submission_id, stage)` | `(submission_id)` | staff · K/A · C fn R staff*+subject(outcome) U none D none · imm/ret · R3 |
| `core.business_accounts` | Business customer profile under a `business_customer` capability: `organization_id`, `capability_id`, `activation_status`, `verified_at` | composite FK `(capability_id, organization_id)` | UNIQUE `capability_id` | `(organization_id)` | org · P · C fn R org+staff* U fn D none · mut/hist/ret · R2 |
| `core.business_verification_submissions` / `core.business_verification_decisions` | Submission and decision for business activation (decision by assigned Agent, with conflict check) | `business_account_id`, `assignment_id`, `decided_by` | decision requires clear conflict check (trigger); no second Admin approval modelled (approved) | `(business_account_id)` | staff/org · K/A · fn · imm/ret · R5 |
| `fleet.motorcycles` | Vehicle identity: `vin`/`chassis_ref`, `plate_number`, `make`, `model`, `year`, `status` | none | UNIQUE `(plate_number)` where current (normalized); UNIQUE `chassis_ref` where not null | `(plate_number)` | staff/owner · K · C fn R legal owner+assigned rider(limited view)+staff* U fn D none · mut/hist/ret · R3 |
| `fleet.motorcycle_verifications` | Verification record with document object refs and decision | `motorcycle_id`, `decided_by` | decided_by not an owner/assigned-agent-conflict (trigger) | `(motorcycle_id)` | staff · K · fn · imm/ret · R3 |
| `fleet.motorcycle_legal_ownerships` | **Effective-dated legal ownership**: `motorcycle_id`, exactly one of `owner_profile_id` / `organization_id` (+`capability_id`), `valid_during`, `evidence_object_id` | `motorcycle_id`, `owner_profile_id`, `organization_id` | exactly-one CHECK; `EXCLUDE USING gist (motorcycle_id WITH =, valid_during WITH &&)` → **no overlapping legal ownership** | `(motorcycle_id, valid_during)`, `(owner_profile_id)`, `(organization_id)` | owner/org · K · C fn R owner+org*+staff* U fn(close only) D none · eff/hist/ret · R3 |
| `fleet.motorcycle_ownership_transfers` | Transfer request/approval linking outgoing and incoming ownership rows: `from_ownership_id`, `to_ownership_id`, `approved_by`, `status` | both ownership FKs | from.motorcycle = to.motorcycle; to.lower = from.upper (commit trigger) | `(motorcycle_id)` | staff · K · fn · imm/hist · R3 |
| `fleet.motorcycle_assignments` | **Effective-dated Rider ↔ motorcycle assignment** (distinct from ownership): `motorcycle_id`, `rider_id`, `assigned_by`, `valid_during`, `status` | `motorcycle_id`, `rider_id` | `EXCLUDE (motorcycle_id, valid_during)` → each motorcycle has at most one active operational rider assignment at a time; a rider may hold assignments to one or more approved motorcycles (no per-rider exclusion; each assignment requires an approved motorcycle) | `(rider_id, valid_during)`, `(motorcycle_id, valid_during)` | org/owner/staff · P · C fn R owner+rider+staff* U fn(close) D none · eff/hist · R3 |
| `fleet.motorcycle_operating_arrangements` | **Approved operating arrangement** for an assignment: `assignment_id`, `arrangement_type` in (`independent_rider`, `individual_owner`, `fleet`), `valid_during`, `approved_by`, nullable `agreement_id`, nullable `fleet_arrangement_id`, nullable `financing_arrangement_id` | typed FKs | CHECK per type: `individual_owner` ⇒ accepted agreement version required; `fleet` ⇒ fleet arrangement required; `independent_rider` ⇒ both null; EXCLUDE overlap per assignment | `(assignment_id, valid_during)` | owner/staff · $ · C fn R parties+staff* U fn(close) D none · eff/hist · R3 |
| `fleet.rider_owner_agreements` | Agreement header between one Rider and one individual Owner for one motorcycle | `rider_id`, `owner_id`, `motorcycle_id` | UNIQUE `(rider_id, owner_id, motorcycle_id, agreement_no)`; rider profile ≠ owner profile (CHECK) | `(rider_id)`, `(owner_id)` | parties · $ · C fn R parties+staff* U fn D none · mut/hist/ret · R3 |
| `fleet.rider_owner_agreement_versions` | **Immutable** version: `agreement_id`, `version_no`, `terms_snapshot jsonb` (schema-validated), `terms_hash`, `effective_from` | `agreement_id` | UNIQUE `(agreement_id, version_no)`; UNIQUE `(id, agreement_id)` | `(agreement_id, version_no desc)` | parties · $ · C fn R parties+staff* U/D none · imm/ret · R3 |
| `fleet.agreement_acceptances` | Acceptance of **exact version** by each required party: `version_id`, `party_role` in (`rider`,`owner`), `accepted_by_profile_id`, `accepted_at` (server), `terms_hash_seen` | `version_id`, `accepted_by_profile_id` | UNIQUE `(version_id, party_role)`; `terms_hash_seen` = version hash (trigger); acceptor must equal the agreement's rider/owner profile for that role; the two acceptors must differ — enforced by **deferred constraint trigger** at commit requiring both rows before an arrangement can reference the version | `(version_id)` | parties · P · C fn(authenticated acceptance) R parties+staff* U/D none · imm/ret · R3 |
| `fleet.fleet_arrangements` | Fleet arrangement header; **terms unresolved** so no commercial columns | `fleet_id`, `motorcycle_id` | effective-dated | `(fleet_id)` | org · $ · fn · eff · R2 |
| `fleet.fleet_financial_arrangement_versions` | Placeholder versioned terms table (columns deferred, §9.3) | `fleet_arrangement_id` | UNIQUE `(arrangement_id, version_no)`; immutable | | org · $ · fn · imm · R2 |
| `fleet.financing_arrangements` | Optional financing obligation on a motorcycle: financier party, status. Terms deferred | `motorcycle_id`, party FKs | effective-dated | `(motorcycle_id)` | owner · $ · fn · eff/ret · R3 |
| `fleet.rider_availability_sessions` | Operational availability (separate from status): `rider_id`, `started_at`, `ended_at`, `status` | `rider_id`, `assignment_id` | one open session per rider (partial UNIQUE where `ended_at is null`) | `(rider_id)` | rider · L · C/U fn R own+dispatch fn D none · mut/hist · R3 |
| `fleet.rider_locations` | Time-series location: `rider_id`, `delivery_id` nullable, `location geography(Point,4326)`, `device_reported_at`, `received_at`, `accuracy_m` | `rider_id`, `delivery_id` | CHECK `ST_IsValid`; partition by time | GiST `(location)`, `(rider_id, received_at desc)` | rider · L · C fn(batch) R own + customer(limited, only for active delivery) + staff* U none D retention only · imm/ret · R3 |
| `fleet.route_deviation_events` | Detected deviation vs `dispatch.route_plans` | `delivery_id`, `route_plan_id` | append-only | `(delivery_id)` | staff/org · L · fn · imm · R4 |
| `ops.emergency_incidents` | SOS/incident: `rider_id`, `delivery_id`, `location`, `status` | `rider_id`, `delivery_id` | | `(status, created_at)` | staff · L/P · C own(fn) R staff*+own U fn D none · mut/hist/ret · R5 |

Notes:

- Legal ownership, Rider assignment and operating arrangement are **three tables**. None is inferred from another.
- Each earning event later snapshots executing rider, assignment, arrangement, ownership and agreement version (Section 2.9).
- Independent rider, individual-owner and fleet arrangements are all representable through `arrangement_type`.

### 2.6 Parcels, deliveries, events, participants, custody, checkpoints

| Table | Purpose / key columns | FKs | Unique / Check | Indexes | Governance |
|---|---|---|---|---|---|
| `dispatch.parcels` | Physical parcel identity: `parcel_code` (opaque), `description_category`, `declared_value_minor` nullable, `currency_code`, `size_class`, `created_by_org_id` nullable | `created_by` | UNIQUE `parcel_code` | `(parcel_code)` | deliv · P · C fn R delivery participants+staff* U fn D none · mut/hist/ret · R6 |
| `dispatch.delivery_groups` | Bulk booking container: `owner_profile_id` XOR `organization_id` | | exactly-one CHECK | `(organization_id)` | org/self · – · fn · mut · R2 |
| `dispatch.recurrence_schedules` / `dispatch.recurrence_occurrences` | Recurring bookings; each occurrence creates its **own** delivery | `schedule_id`, `delivery_id` | UNIQUE `(schedule_id, occurrence_at)` | `(schedule_id)` | org/self · – · fn · mut/hist · R2 |
| `dispatch.customer_addresses` | Saved/addresses: structured address, `location geography(Point,4326)` | `owner_profile_id` or `organization_id` (exactly one) | CHECK exactly-one | GiST `(location)` | self/org · P/L · C/U own/org* R own/org* D own(soft) · mut/hist · R1/R2 |
| `dispatch.deliveries` | **Delivery journey** (the architecture's `DELIVERY_REQUESTS`): `parcel_id` NOT NULL (**exactly one parcel per delivery**), `requester_profile_id`, nullable `organization_id`, nullable `business_account_id`, `delivery_group_id`, `journey_kind` in (`outbound`,`return`), `status`, `is_terminal bool` (composite FK `(status, is_terminal)` → `delivery_status_catalog(code, is_terminal)`, so the flag cannot disagree with the status), `pickup_address`, `dropoff_address`, `quotation_id` (→ `finance.quotations`, UNIQUE) | `parcel_id`, `requester_profile_id`, `organization_id`, `delivery_group_id` | **partial UNIQUE `(parcel_id) WHERE NOT is_terminal`** → at most one non-terminal journey per parcel; CHECK journey_kind=`return` ⇒ a `return_delivery_links` row exists (commit trigger); `parcel_id` immutable (trigger) | `(parcel_id)`, `(requester_profile_id, created_at desc)`, `(organization_id, status)`, `(status)` | deliv · P/L · C fn R participants+org scope+staff* U fn(status transitions only) D none · mut(status)/hist/ret · R6 |
| `dispatch.return_delivery_links` | Links a new return delivery to the original after `ReturnPending`: `original_delivery_id`, `return_delivery_id`, `reason`, `authorized_by` | both → `deliveries` | UNIQUE `return_delivery_id`; same `parcel_id` for both (composite FK on `(id, parcel_id)`); original must be in `ReturnPending` (trigger); return has separate charge and payment authorization | `(original_delivery_id)` | deliv · $ · C fn R participants+staff* U none D none · imm/hist · R6 |
| `dispatch.delivery_participants` | Typed participants: `delivery_id`, `role` (`sender`,`recipient`,`rider`,`partner_operator`,`business_staff`…), `profile_id` nullable, `guest_contact_id` nullable, `organization_id` nullable | typed FKs | CHECK exactly-one identity; UNIQUE `(delivery_id, role, identity)` | `(delivery_id)`, `(profile_id)` | deliv · P · C fn R deliv U none D none · imm/hist · R6 |
| `dispatch.delivery_offers` | Offer to a rider (separate from assignment): `delivery_id`, `rider_id`, `expires_at`, `status`, `offered_at` | `delivery_id`, `rider_id` | UNIQUE open offer per `(delivery_id, rider_id)` | `(rider_id, status)`, `(delivery_id)` | dispatch fn · – · C fn R offered rider+staff* U fn D none · mut/hist · R6 |
| `dispatch.delivery_assignments` | Rider assignment (separate from offer/route): `delivery_id`, `rider_id`, `motorcycle_assignment_id`, `operating_arrangement_id`, `status`, `valid_during` | all FKs | **partial UNIQUE `(delivery_id) WHERE status = 'active'`**; eligibility validated by command (verified rider, active bike, region) | `(rider_id, status)`, `(delivery_id)` | dispatch fn · P · C fn R participants+staff* U fn D none · eff/hist · R6 |
| `dispatch.delivery_segments` | Segment/leg of a delivery (partner handoff scope): `delivery_id`, `sequence`, `from/to` | `delivery_id` | UNIQUE `(delivery_id, sequence)` | `(delivery_id)` | deliv · – · fn · hist · R6 |
| `dispatch.route_plans` | Route plan (separate from assignment/execution): `delivery_id`, `provider_ref`, `geometry geography(LineString,4326)`, `distance_m`, `eta`; retention is source-specific: `imm/hist` describes Routely-owned records only and does not authorize retaining Google-derived geometry, distance, ETA, or other restricted provider content, which remains subject to applicable provider-specific terms and approved retention policy | `delivery_id` | versioned: UNIQUE `(delivery_id, version_no)` | GiST `(geometry)` | deliv · L · C fn R participants+staff* U none D none · imm/hist · R6 |
| `dispatch.delivery_event_submissions` | **Untrusted** offline/device submissions: `delivery_id`, `submitted_by`, `client_event_id`, `payload jsonb`, `device_reported_at`, `received_at`, `validation_status`, `rejection_reason` | `delivery_id`, `submitted_by` | UNIQUE `(submitted_by, client_event_id)` (idempotency) | `(delivery_id)`, `(validation_status)` | rider/org · P/L · C own(fn) R own+staff* U fn(validation fields) D none · hist/ret · R6 |
| `dispatch.delivery_events` | **Canonical**, append-only event stream: `delivery_id`, `sequence_no`, `event_type`, `server_recorded_at`, `authorization_context jsonb` (membership/grant ids used), `submission_id` nullable, `corrects_event_id` nullable | `delivery_id`, `submission_id`, `corrects_event_id` | UNIQUE `(delivery_id, sequence_no)`; created only by validated command; corrections are new events | `(delivery_id, sequence_no)`, `(event_type, server_recorded_at)` | deliv · P/L · C fn only R deliv+org+staff* U/D none · imm/ret · R6 |
| `dispatch.delivery_event_participants` | Explicit actors of each event: `event_id`, `role`, typed identity (profile / guest / organization membership), `authority_grant_id` nullable | `event_id`, typed FKs | exactly-one identity CHECK; UNIQUE `(event_id, role)` | `(event_id)` | deliv · P · fn · imm · R6 |
| `dispatch.parcel_custody_state` | **Current custody**, one row per parcel, versioned: `parcel_id` UNIQUE, `custodian_kind`, typed custodian FKs (`rider_id`, `partner_branch_id`, `participant_id`…), `state_version bigint`, `last_transfer_id` | `parcel_id`, `last_transfer_id` | exactly-one custodian CHECK; version increments only through transfer function with compare-and-set (`WHERE state_version = :expected`) | PK `(parcel_id)` | deliv/org · P · C fn R participants+org+staff* U fn(transfer only) D none · mut(versioned)/hist · R6 |
| `dispatch.parcel_custody_transfers` | **Sole custody-changing record** (append-only): `parcel_id`, `delivery_id`, `from_custody` and `to_custody` (typed), `expected_state_version`, `transfer_type`, `event_id`, `completion_verification_id` nullable, `partner_operator_id`/`branch_id` accountability | `parcel_id`, `delivery_id`, `event_id`, branch/operator FKs | `from_custody` must equal state at `expected_state_version` (trigger in same tx); UNIQUE `(parcel_id, resulting_state_version)`; return deliveries continue from the existing custody so there is **no custody gap across journeys** | `(parcel_id, resulting_state_version)`, `(delivery_id)` | deliv/org · P · C fn only R deliv+org+staff* U/D none · imm/hist/ret · R6 |
| `dispatch.custody_transfer_confirmations` | Required confirmations: `transfer_id`, `confirming_party` (outgoing / incoming), `profile_id`, `method`, `confirmed_at` | `transfer_id` | Rider→Rider transfer requires both riders (commit trigger: count of distinct required confirmations); UNIQUE `(transfer_id, confirming_party)` | `(transfer_id)` | deliv · P · C fn R deliv U none D none · imm · R6 |
| `dispatch.parcel_checkpoints` | Non-custodial milestones: `delivery_id`, `checkpoint_type`, `location`, `event_id` | `delivery_id`, `event_id` | **no FK or trigger path into custody tables**; CHECK checkpoint types exclude custody types | `(delivery_id, created_at)`, GiST `(location)` | deliv · L · C fn R deliv U none D none · imm · R6 |
| `dispatch.delivery_attempts` | Failed attempt record (does **not** change custody): `delivery_id`, `attempt_no`, `reason`, `event_id` | `delivery_id`, `event_id` | UNIQUE `(delivery_id, attempt_no)` | `(delivery_id)` | deliv · P · fn · imm · R6 |
| `dispatch.delivery_disputes` | Dispute on a delivery: `delivery_id`, `opened_by`, `status`, `category`, `opened_at` | `delivery_id`, `opened_by` | | `(delivery_id)`, `(status)` | deliv/staff · P/$ · C participants(fn) R participants+staff* U staff*(fn) D none · mut/hist/ret · R6 |
| `dispatch.dispute_evidence_references` | Evidence references by dispute | `dispute_id`, `evidence_id` | UNIQUE `(dispute_id, evidence_id)` | `(dispute_id)` | deliv/staff · P · fn · imm · R6 |

Notes:

- **Atomic custody transition and completion:** one trusted function, in one transaction, (1) locks `parcel_custody_state` (and the delivery row), (2) validates both custodians and required confirmations, (3) validates OTP/QR evidence, (4) inserts the transfer, confirmations and `delivery_events` row, (5) advances custody state version, (6) moves delivery status, (7) enqueues outbox events. Any failure rolls back everything (Section 5.2).
- `is_terminal` is held on the delivery row and bound to the status by the composite FK to the status catalogue (with a `delivery_status_transitions` table restricting legal moves), because the partial unique index cannot reference another table and a trigger is not needed.
- **First-release statuses (consistent with architecture §8).** Non-terminal: `Requested`, `Scheduled`, `Searching`, `Assigned`, `ToPickup`, `AtPickup`, `PickedUp`, `InTransit`, `AtDropoff`, `ReturnPending`. Terminal: `Completed`, `Returned`, `Cancelled`, `Expired`, `Failed`. **`ProofPending` is not an initial-release selectable status:** it is absent from `delivery_status_catalog` and `delivery_status_transitions`, and no delivery row can hold it. Completion is `AtDropoff → Completed` in one synchronous transaction.
- **Allowed transitions (`delivery_status_transitions` seed, matching architecture §8):** `Requested → Scheduled | Searching`; `Scheduled → Searching | Cancelled`; `Searching → Assigned | Expired | Cancelled`; `Assigned → ToPickup | Cancelled | Searching`; `ToPickup → AtPickup | Failed`; `AtPickup → PickedUp | Failed`; `PickedUp → InTransit`; `InTransit → AtDropoff | ReturnPending`; `AtDropoff → Completed | ReturnPending`; `ReturnPending → Returned`. There is **no** transition to `Failed` from `PickedUp`, `InTransit`, `AtDropoff` or `ReturnPending`, and none to `Cancelled` after pickup.
- **`Failed` and custody.** `Failed` is reachable only before any party has taken custody. The transition function additionally locks and reads the authoritative `parcel_custody_state` (and version) and rejects the move if it shows any operational custodian; eligibility comes from that record, not from a hardcoded list of custodian types. A terminal `Failed` must not make the parcel eligible for a new journey while custody is unresolved: the journey-creation function (new outbound or return journey) also checks the custody record, in addition to the partial unique index on non-terminal journeys. This is an approved product rule (architecture §8). An unresolved exception after custody is taken keeps the delivery non-terminal, leaves `parcel_custody_state` and `parcel_custody_transfers` unchanged, and is recorded as events, `delivery_attempts`, checkpoints and disputes. The parcel's current custodian and custody history therefore always remain visible and accountable. How such an exception is finally resolved (recovery, loss claim) is an unresolved operational policy.
- **Returns and `ReturnPending`:** `ReturnPending` only means a return is pending or authorized; it does **not** mean a return journey exists and does **not** transfer custody. The return is a **new** delivery (`journey_kind = return`) for the **same parcel**, with its own charge and payment authorization, linked by `return_delivery_links`. In one authorized, auditable custody transaction the return delivery is created, the custody transfer is recorded (or the existing custody explicitly continued under a recorded transfer event), and the original moves `ReturnPending → Returned`. Custody history is continuous across both journeys.

### 2.7 Delivery evidence, guest recipients, tracking grants and OTP/QR verification

| Table | Purpose / key columns | FKs | Unique / Check | Indexes | Governance |
|---|---|---|---|---|---|
| `dispatch.guest_contacts` | Guest recipient contact (no account): `delivery_id`, `name`, `phone_encrypted`/`phone_hash`, `consented_at` | `delivery_id` | UNIQUE `(delivery_id, phone_hash)` | `(delivery_id)` | deliv · P · C fn R sender+staff* U none D retention only · imm/ret · R6 |
| `dispatch.recipient_access_grants` | **Separate** delivery-scoped access: `participant_id`, `scope` (tracking/verification), `token_hash`, `expires_at`, `revoked_at`, `max_uses` | `participant_id` | UNIQUE `token_hash`; token is high-entropy and stored **hashed only** | `(participant_id)`, `(expires_at)` | deliv · A · C fn R none-by-client (resolved by fn) U fn(revoke) D none · imm/ret · R7 |
| `dispatch.recipient_verification_challenges` | OTP/QR challenge: `delivery_id`, `participant_id`, `method` (`otp`,`qr`), `secret_hash` (salted/peppered; **no plaintext**), `attempt_count`, `max_attempts`, `expires_at`, `consumed_at` | `delivery_id`, `participant_id` | `attempt_count <= max_attempts`; one active challenge per `(delivery_id, method)` (partial UNIQUE) | `(delivery_id)` | deliv · A · C fn R none-by-client U fn D none · mut/ret · R7 |
| `dispatch.recipient_verification_evidence` | Result of verification attempt: `challenge_id`, `outcome`, `verified_at`, `rider_event_id` | `challenge_id`, `event_id` | append-only | `(challenge_id)` | deliv · A · fn · imm · R7 |
| `dispatch.delivery_evidence` | Evidence metadata (photo, signature, scan): `delivery_id`, `event_id`, `evidence_type`, `storage_object_id`, `sha256`, `captured_at_device`, `uploaded_at` | `delivery_id`, `event_id`, `storage_object_id` | UNIQUE `(delivery_id, sha256, evidence_type)` | `(delivery_id)` | deliv · P/K · C rider(fn) R deliv+staff* U none D none · imm/ret · R6 |
| `core.private_storage_objects` | **Single** private bucket object registry for identity, motorcycle and delivery-evidence objects (replaces the earlier name `dispatch.evidence_storage_objects`): `bucket`, `object_path`, `mime_type`, `byte_size`, `checksum`, `scan_status`, `retention_class_id`, `legal_hold bool`. Created in M003, where its first dependencies exist (Section 8.1); `delivery_evidence.storage_object_id` references it from M009 | | UNIQUE `(bucket, object_path)`; allowed MIME CHECK | `(bucket, object_path)` | sys · P/K · C fn R fn(signed URL) U fn(scan) D fn(retention job only) · imm/ret · R7 |

Notes:

- **Guest contact, access grant, and OTP/QR verification are three separate tables.** Possessing a tracking link does not verify completion; verification does not widen access.
- Raw OTP values and tokens are never stored; failures are rate-limited by `attempt_count` and the idempotency layer.
- **Synchronous completion (first release):** `complete_delivery_with_code(delivery_id, code_or_qr, expected_custody_version, idempotency_key)` is one trusted function and one transaction. It locks the delivery, challenge and custody rows, then checks: caller is the active assigned rider; delivery is `AtDropoff`; challenge unexpired, unconsumed and `attempt_count < max_attempts`; `expected_custody_version` equals current; for `recipient_at_destination` charges, a `succeeded` intent with full capture exists. On a **wrong code** it increments `attempt_count`, appends a failed `recipient_verification_evidence` row and an audit event, makes **no** custody or status change, and **returns a failure result rather than raising**, so the counter commits. On success, in the same transaction: record verification evidence, consume the challenge, insert the custody transfer and confirmations, advance custody version, set `Completed`, append the delivery event, audit and outbox rows. Any failure rolls back everything. Replays with the same idempotency key return the original result.

### 2.8 Pricing, charges, payments, provider events, refunds, chargebacks and reconciliation

| Table | Purpose / key columns | FKs | Unique / Check | Indexes | Governance |
|---|---|---|---|---|---|
| `finance.pricing_rules` | Versioned, effective-dated pricing rules (values not approved; structure only) | | UNIQUE `(rule_key, version_no)`; EXCLUDE overlap | `(rule_key, valid_during)` | ref · $ · C fn(admin) R staff*, fn(quote) U none D none · imm/eff · R5 |
| `finance.quotations` | Server-calculated quote (created **before** the delivery row, no `delivery_id`): `requester_profile_id`, `pricing_rule_id`, `amount_minor`, `currency_code`, `expires_at`, `breakdown jsonb`, `inputs_hash` | `requester_profile_id`, `pricing_rule_id`, `currency_code` | `amount_minor >= 0`; `deliveries.quotation_id` references it (one direction only, no cycle) | `(requester_profile_id)` | requester · $ · C fn R requester+staff* U none · imm · R6 |
| `finance.delivery_charges` | Exact charge with **immutable accepted-price snapshot**: `delivery_id`, `quotation_id` (UNIQUE), `charge_kind` (`delivery`,`return`,`cancellation`; amounts/policies unapproved), `amount_minor`, `currency_code`, `collection_mode` (`sender_prepaid`, `recipient_at_destination`), `payer_kind` (`sender`,`recipient`,`business_account`), exactly one payer identity (`payer_profile_id` / `payer_participant_id` for a guest recipient / `business_account_id`) matching `payer_kind`, `accepted_by_profile_id`, `accepted_at`, `price_snapshot jsonb`, `status` | `delivery_id`, `quotation_id`, `payer_participant_id` | UNIQUE `(id, currency_code)`; UNIQUE one open `delivery` charge per delivery (partial); CHECK `payer_kind`↔identity column; CHECK `payer_kind = 'recipient'` ⇔ `collection_mode = 'recipient_at_destination'` (and the converse for sender/business); `amount_minor`, `payer_*`, `collection_mode`, `price_snapshot` immutable by trigger (only `status` changes); `amount_minor` must equal the quotation amount; return charge references the **return** delivery; corrections via adjustments | `(delivery_id)`, `(business_account_id)`, `(payer_participant_id)` | deliv/org · $ · C fn only (booking command) R payer+requester+org*+staff* U fn(status) D none · imm(amount, payer, mode)/hist/ret · R6 |
| `finance.payment_intents` | **One collection attempt** with **exactly one target**: `delivery_charge_id` XOR `invoice_id`, `attempt_no`, `collection_method` (`provider_checkout`, `virtual_account`), `amount_minor`, `currency_code`, `provider`, `provider_reference`, `idempotency_key`, `status` (controlled: `created`, `pending`, `succeeded`, `failed`, `expired`, `cancelled`, `uncertain`), `captured_amount_minor`, `superseded_by_id` | composite FKs `(delivery_charge_id, currency_code)` and `(invoice_id, currency_code)` | **CHECK `num_nonnulls(delivery_charge_id, invoice_id) = 1`**; UNIQUE `(provider, provider_reference)`; UNIQUE `idempotency_key`; UNIQUE `(id, currency_code)`; UNIQUE `(delivery_charge_id, attempt_no)`; **partial UNIQUE `(delivery_charge_id) WHERE status IN ('created','pending','uncertain')`** (one live attempt; a retry needs the prior attempt terminal or reconciled); **partial UNIQUE `(delivery_charge_id) WHERE status = 'succeeded'`** (no double collection); `amount_minor` must equal the charge amount for delivery targets; `captured_amount_minor` changes only by the verified-capture function; invoice settlement amounts live **only** in `invoice_payment_applications` | `(delivery_charge_id)`, `(invoice_id)`, `(status)` | payer · $ · C fn R payer+staff* U fn(provider verification only) D none · mut(status, captured)/hist/ret · R6 |
| `finance.provider_transactions` | **Verified inbound provider credits** (the only evidence of money received): `provider`, `provider_txn_ref`, `provider_event_id` → `provider_events`, `virtual_account_id` nullable, `payment_intent_id` nullable until matched, `amount_minor`, `currency_code`, `provider_reported_at`, `match_status` (`matched_full`, `underpaid`, `overpaid`, `duplicate`, `unmatched`, `late`, `after_cancellation`, `uncertain`; controlled vocabulary), `verified_by_provider_query bool` | `provider_event_id`, `virtual_account_id`, `payment_intent_id` | UNIQUE `(provider, provider_txn_ref)` (duplicate transfers and replays cannot create a second row); `match_status` set only by the verification function; a row may increase `captured_amount_minor` only when `match_status` permits and `amount/currency/reference` match; never created from a client, screenshot, SMS or rider input | `(payment_intent_id)`, `(virtual_account_id)`, `(match_status)` | sys · $ · C fn(worker) only R staff* U fn(match fields once) D none · imm/ret · R5 |
| `finance.provider_events` | Raw verified webhook/provider events: `provider`, `provider_event_id`, `signature_verified`, `payload jsonb`, `received_at`, `processing_status`, `association_status` (`unmatched`, `associated`), and **optional** typed references `payment_intent_id`, `chargeback_id`, `refund_id`, `settlement_line_id` | typed FKs, all nullable | UNIQUE `(provider, provider_event_id)` (replay-safe); CHECK `num_nonnulls(<typed fks>) <= 1` and `association_status = 'associated'` ⇔ exactly one is set, so a verified event with no reliable association stays **unmatched** and is never forced onto a payment intent; the association is set once, later, by the reconciliation/association function (no other column of the event changes; payload immutable); **no FK into earning tables**: callbacks never create earning events | `(provider, received_at)`, `(payment_intent_id)`, partial `(association_status) WHERE association_status = 'unmatched'` | sys · $/A · C fn(webhook endpoint) R staff* U fn(processing_status) D none · imm(payload)/ret · R5 |
| `finance.provider_virtual_accounts` | **Virtual-account request lifecycle** (delivery-linked, one per `virtual_account` payment intent): `payment_intent_id`, `provider`, `request_idempotency_key`, `provider_account_ref`, `account_number_encrypted` + `account_number_hash`, `bank_name`, `expected_amount_minor`, `currency_code`, `requested_by_profile_id` (rider, recorded as trigger of the request only), `requested_at`, `expires_at`, `status` (`requested`, `active`, `failed`, `expired`, `uncertain`, `closed`) | `payment_intent_id` (composite with currency) | UNIQUE `(provider, provider_account_ref)`; UNIQUE `request_idempotency_key`; UNIQUE `payment_intent_id` (one account per attempt); `expected_amount_minor` = intent amount (trigger); account number/amount/payer never writable by clients; `active` requires `expires_at` and `provider_account_ref` | `(payment_intent_id)`, `(status, expires_at)` | payer/sys · $/K · C fn(trusted request command) R payer+assigned rider (display fields only, via fn)+staff* U fn(provider outcome) D none · mut(status)/hist/ret · R6 |
| `finance.refunds` | Refund linked to the **original payment and original payer**: `payment_intent_id`, `payer_kind`/payer identity copied from the charge (CHECK equals the charge payer), `currency_code`, `amount_minor`, `reason`, `status` (`requested`, `pending`, `succeeded`, `failed`, `uncertain`, `cancelled`), `provider_refund_ref`, `idempotency_key`, `authorized_by`, `last_provider_attempt_at` | composite `(payment_intent_id, currency_code)`; `ledger_transaction_id` via sources | UNIQUE `idempotency_key`; UNIQUE `(provider, provider_refund_ref)`; `amount_minor > 0`; **cumulative capacity** enforced through `payment_capacity_entries` under payment-intent row lock; the original intent, provider transaction and capture ledger transaction are never edited | `(payment_intent_id)`, `(status)` | staff/org · $ · C fn R payer+staff* U fn(status only) D none · mut(status)/hist/ret · R5 |
| `finance.payment_capacity_entries` | Reserves captured payment capacity for refunds **and** chargebacks: `payment_intent_id`, exactly one of `refund_id` / `chargeback_id`, `state_code`, `counted_amount_minor`, `classification_id` | `payment_intent_id`, `refund_id`, `chargeback_id`, `classification_id` | exactly-one CHECK; UNIQUE `(refund_id, sequence_no)`/`(chargeback_id, sequence_no)`; **sum of counted entries ≤ `captured_amount_minor`** verified by the writing function after `SELECT … FOR UPDATE` on the `payment_intents` row, and re-verified by a deferred constraint trigger | `(payment_intent_id)` | sys · $ · C fn only R staff* U none D none · imm · R5 |
| `finance.chargebacks` | Chargeback case: `payment_intent_id`, `provider_event_id`, `amount_minor`, `currency_code`, `state_code` (controlled vocabulary; values configured before chargeback handling is enabled, §9.2), `opened_at` | `payment_intent_id`, `provider_event_id` | UNIQUE `(provider, provider_case_ref)`; composite currency FK | `(payment_intent_id)` | staff · $ · C fn R staff* U fn D none · mut(state)/hist/ret · R5 |
| `finance.chargeback_transitions` | Append-only state history: `chargeback_id`, `previous_state`, `new_state`, `actor_id`, `authority`, `reason`, `evidence_refs`, `idempotency_key` | `chargeback_id`, `actor_id` | UNIQUE `idempotency_key`; UNIQUE `(chargeback_id, sequence_no)` | `(chargeback_id)` | staff · $/A · fn · imm/ret · R5 |
| `finance.chargeback_recovery_links` | Links to refund/earning-recovery records (outcomes not assumed) | `chargeback_id`, nullable `refund_id`, `distribution_id`, `adjustment_id` | at least one target; typed | `(chargeback_id)` | staff · $ · fn · imm · R5 |
| `finance.provider_settlements` / `provider_settlement_lines` | Provider settlement reports and per-payment lines: `payment_intent_id`, `gross`, `fee`, `net`, `currency_code` | `settlement_id`, `payment_intent_id` | UNIQUE `(provider, settlement_ref)`; UNIQUE `(settlement_id, provider_line_ref)`; one line settles one payment intent (partial UNIQUE) | `(payment_intent_id)` | staff · $ · C fn(import) R staff* U none D none · imm/ret · R5 |
| `finance.reconciliation_runs` / `reconciliation_items` | Match provider records to intents and ledger; **exceptions queue** with typed `item_kind` (`unmatched_transfer`, `underpayment`, `overpayment`, `duplicate_transfer`, `late_transfer`, `payment_after_cancellation`, `uncertain_intent`, `uncertain_refund`, `missing_webhook`), `status`, `resolution` (controlled; resolution policy unapproved) | typed FKs (`provider_transaction_id`, `payment_intent_id`, `refund_id`) | UNIQUE `(run_id, item_key)`; open item per `(provider_transaction_id, item_kind)` (partial UNIQUE) | `(run_id, status)` | staff · $ · fn · hist · R5 |

**First-release payment model (both payer arrangements; single set of tables, no parallel relationships):**

- **Payer and timing** are recorded once, at booking, on `delivery_charges` (`payer_kind`, payer identity, `collection_mode`) together with the immutable accepted-price snapshot. Nothing downstream (rider, intent, provider event) can change them.
- **Attempts:** each retry is a new `payment_intents` row (`attempt_no`), never an edit of a failed one. Only one live attempt and at most one succeeded attempt per charge. An `uncertain` attempt blocks a new attempt until reconciled against the provider.
- **Money received** exists only as `provider_transactions` rows derived from signature-verified `provider_events` and confirmed by a provider query where the provider offers one. `captured_amount_minor` is advanced only by the verified-capture function from a matched transaction. Screenshots, user-supplied SMS and rider confirmation have no table or column to land in.
- **Gate definitions (server-enforced, separate):**
  - `collection_mode = sender_prepaid`: the dispatch transition `Requested → Searching` requires a `succeeded` intent whose `captured_amount_minor = charge.amount_minor`. Checked inside the transition function.
  - `collection_mode = recipient_at_destination`: dispatch proceeds without payment. The completion function (2.7 notes) requires a `succeeded` intent with full capture before it may insert the recipient custody transfer. There is no rule blocking recipient-paid deliveries before dispatch.
- **Payment and custody are separate events:** verified capture appends a `payment_captured` delivery event and posts the ledger capture; custody transfer is a later, separate `parcel_custody_transfers` row and event.
- **Recipient-paid request:** rider calls the trusted `request_recipient_payment(delivery_id)` function. It requires the caller to be the active assigned rider, the delivery to be in the approved collection-point state (`AtDropoff`; the geofence rule, if any, is a configured policy), `collection_mode = recipient_at_destination`, and no full capture yet. In one short transaction it creates (or returns the existing, idempotent) `payment_intents` attempt and a `provider_virtual_accounts` row in `requested`, with the request idempotency key derived from `(charge_id, attempt_no)`. The provider call is made **outside** the transaction by the payments worker; its result is applied by a second function (`active` / `failed` / `uncertain`). Rider and recipient clients only read display fields (bank, account number, amount, expiry); they cannot supply payer, amount, account or status.
- **Edge-case handling (all state/vocabulary; no invented policy):**

| Case | Representation |
|---|---|
| Virtual account creation failure | account `failed`, attempt `failed`; a new attempt (`attempt_no + 1`) may be requested; request is idempotent by key |
| Provider timeout on creation | account `uncertain`; no new attempt until the worker queries the provider by idempotency key and resolves |
| Expired account | job sets account `expired` and attempt `expired` when `expires_at` passes without full capture; late funds fall under the next row |
| Late transfer (after expiry) | `provider_transactions.match_status = late`, `reconciliation_items` row; never auto-captured against a closed attempt; handling (refund vs re-open) is unapproved policy |
| Duplicate transfer | second credit with a distinct `provider_txn_ref` → `duplicate`, exception item; same ref replayed → rejected by UNIQUE |
| Unmatched transfer | `payment_intent_id NULL`, `unmatched`, exception item |
| Underpayment | `underpaid`; captured amount accumulates but handover stays blocked until captured ≥ charge; treatment of the partial amount is unapproved policy |
| Overpayment | `overpaid`; charge treated as fully paid; excess goes to an exception item (refund vs credit is unapproved policy) |
| Webhook duplication/replay | UNIQUE `(provider, provider_event_id)` plus UNIQUE `(provider, provider_txn_ref)`; processing is idempotent |
| Provider downtime | events stay `received`/`failed` in the processing queue; a reconciliation job polls the provider; delivery remains blocked at the gate, never marked paid |
| Uncertain payment status | intent `uncertain`; gate treats it as not paid |
| Payment after cancellation or failed delivery | `after_cancellation` match status; money is recorded and posted to `CUSTOMER_FUNDS_HELD`; refund decision follows the refund path |

- **Unmatched events and later association:** a verified event or credit whose reference, amount or currency cannot reliably be tied to a payment intent is stored with `association_status = unmatched` (and, for a credit, `payment_intent_id NULL`, `match_status = unmatched`) and an open `reconciliation_items` row. It never advances `captured_amount_minor` and never posts to the ledger while unmatched. A later association (by staff or the reconciliation function after verification) runs in one transaction that locks the target `payment_intents` row, sets the association once, and then performs the same verified-capture step as a normal credit. Duplicate credit and duplicate posting are prevented because the credit is unique on `(provider, provider_txn_ref)`, the capture ledger transaction is keyed to the provider transaction (`capture:<provider_transaction_id>`, unique ledger source), and the association step is idempotent: re-running it finds the existing posting and does nothing.
- **Three distinct reconciliations (separate runs, items and owners; none substitutes for another):** (1) *payment/webhook reconciliation* matches provider events and credits to intents, virtual accounts and capture postings (`item_kind` values above); (2) *provider bank-settlement reconciliation* matches `provider_settlements`/lines (gross, fee, net) and bank movement to settlement postings; (3) *refund reconciliation* matches refund requests and provider refund outcomes/webhooks to `refunds`, capacity entries and refund postings (`uncertain_refund`). `uncertain` and `unmatched` items stay open and visible in the exceptions queue until resolved by an authorized, audited action.
- **Refund minimum (live-payment scope):** staff or an automated policy-approved command calls `request_refund`. In **one database transaction** it (a) locks the `payment_intents` row (`SELECT … FOR UPDATE`; every refund and chargeback path locks this same row first), (b) checks the cumulative reserved + consumed capacity from classified entries against `captured_amount_minor`, (c) inserts the `refunds` row (`requested`, original payment and payer linked, unique idempotency key) with its initial transition and a `payment_capacity_entries` row. The provider call is made afterwards, outside the transaction, using the refund idempotency key. Each outcome is its own idempotent transaction that again locks the same payment-intent row: `succeeded` writes a refund transition, a consuming capacity entry and the REFUND ledger transaction (typed refund source, deferred balance check) together, so the state, capacity and ledger effect commit or roll back as one; `failed` writes a transition and a releasing capacity entry; `uncertain` keeps capacity reserved and is reconciled by provider query, never blindly re-submitted. Late webhooks and timeouts apply to the same refund by provider refund reference and cannot create a second refund, release or posting (unique idempotency key, unique provider refund reference, unique transition identity). The original `payment_intents`, `provider_transactions` and capture ledger rows are never updated; refund state lives in the refund and capacity tables and the posting is a new linked transaction. Chargeback recovery remains deferred.

### 2.9 Business credit, invoices and payment applications

| Table | Purpose / key columns | FKs | Unique / Check | Indexes | Governance |
|---|---|---|---|---|---|
| `finance.business_credit_accounts` | Credit account: `business_account_id`, `organization_id`, `currency_code`, `limit_minor` (terms unapproved), `status`, `row_version` | composite `(business_account_id, organization_id)` | UNIQUE `(business_account_id, currency_code)` | `(organization_id)` | org · $ · C fn(staff*) R org*+staff* U fn D none · mut/hist/ret · R2 |
| `finance.credit_reservations` | Reservation against **one** charge: `credit_account_id`, `business_account_id`, `organization_id`, `delivery_id`, `delivery_charge_id`, `amount_minor`, `currency_code`, `state` (`held`,`consumed`,`released`,`reversed`), `invoice_line_id` nullable | composite FKs keep business, organization, delivery, charge and currency aligned | **partial UNIQUE `(delivery_charge_id) WHERE state IN ('held','consumed')`**; UNIQUE `(invoice_line_id)` where not null (at most one consumption); state/invoice_line CHECK (`consumed` ⇒ invoice line set) | `(credit_account_id, state)` | org · $ · C fn R org*+staff* U fn(state) D none · mut(state)/hist · R2 |
| `finance.credit_reservation_transitions` | Append-only transitions with linked ledger transaction | `reservation_id`, `actor_id` | UNIQUE `(reservation_id, sequence_no)`; UNIQUE idempotency key | `(reservation_id)` | org/staff · $ · fn · imm · R2 |
| `finance.invoices` | Invoice: `business_account_id`, `invoice_no`, `currency_code`, `total_minor`, `status`, `issued_at` | `business_account_id` | UNIQUE `invoice_no`; UNIQUE `(id, currency_code)`; timing not approved | `(business_account_id, status)` | org · $ · C fn R org*+staff* U fn D none · imm(after issue)/hist/ret · R2 |
| `finance.invoice_lines` | Line referencing exact `delivery_charge_id` | `invoice_id`, `delivery_charge_id` | **UNIQUE `(delivery_charge_id)`** (no duplicate billing unless authorized rebilling path through adjustment) | `(invoice_id)` | org · $ · fn · imm · R2 |
| `finance.invoice_payment_applications` | **Sole authoritative allocation** of payment to an invoice/line: `invoice_id`, `invoice_line_id` nullable, `payment_intent_id`, `applied_minor`, `settlement_line_id` | `invoice_id`, `payment_intent_id` | composite FK: payment intent's `invoice_id` = application's `invoice_id`; sum of applications ≤ captured amount and ≤ invoiced amount (commit trigger); partial payments are an unresolved feature decision | `(invoice_id)`, `(payment_intent_id)` | org · $ · C fn R org*+staff* U none · imm · R2 |
| `finance.account_statements` | Generated statement snapshots | `business_account_id` | UNIQUE `(business_account_id, period)` | | org · $ · fn · imm · R2 |
| `finance.financial_adjustments` | Credit note/correction: `original_source` typed FKs (charge, invoice, line, receivable, payment…) exactly one, `amount_minor`, `currency_code`, `reason`, `authorized_by`, `authority`, links to cancellation/return charge | typed FKs | exactly-one source CHECK; no mutation of originals | `(created_at)` | staff/org · $ · fn · imm/ret · R5 |

### 2.10 Ledger, earnings, commission, payouts, holds and reversals

| Table | Purpose / key columns | FKs | Unique / Check | Indexes | Governance |
|---|---|---|---|---|---|
| `finance.ledger_accounts` | Account: `code`, `category`, exactly one owner (`platform` / `profile_id` / `organization_id`), `currency_code`, `normal_side`, `is_payable_eligible` | owner FKs | exactly-one-owner CHECK (platform ⇒ none); UNIQUE `(owner, purpose, currency_code)`; chart of accounts is a product-owner-approved decision (content to be supplied from the approved record; not invented here) | `(profile_id)`, `(organization_id)` | sys · $ · C fn R owner+staff* U none D none · hist/ret · R5 |
| `finance.ledger_transaction_types` | Types with permitted `source_kind`; **initial types are product-owner-approved** (seed content to be supplied from the approved record; which types are reversible is a configurable accounting policy flag) | | UNIQUE `code`; UNIQUE `(id, source_kind)` | | ref · $ · fn(admin) · imm · R5 |
| `finance.ledger_transactions` | Balanced transaction header: `type_id`, `source_kind`, `currency_code`, `posted_at`, `idempotency_key` | composite FK `(type_id, source_kind)` → types | UNIQUE idempotency key; UNIQUE `(id, currency_code)`; immutable once posted | `(posted_at)` | sys · $ · C fn only R owner+staff* U/D none · imm/ret · R5 |
| `finance.ledger_transaction_sources` | **Exactly-one-source** record: `ledger_transaction_id` UNIQUE, `source_kind` discriminator, one nullable typed FK per kind (earning distribution component, refund, chargeback, payout, credit reservation transition, adjustment, settlement, reversal event, …) | typed FKs | **CHECK `num_nonnulls(<fks>) = 1`** and CHECK FK matching `source_kind`; composite FK `(ledger_transaction_id, source_kind)`; DEFERRABLE INITIALLY DEFERRED FK resolves circular insert; source tables carry `UNIQUE` per intended cardinality (1:1 or 1:many by transition/event) | `(source_kind)`, per typed FK | sys · $ · fn · imm · R5 |
| `finance.ledger_postings` | Lines: `ledger_transaction_id`, `ledger_account_id`, `side` (`debit`,`credit`), `amount_minor > 0`, `currency_code` | composite FKs keep currency equal to transaction and account | CHECK `amount_minor > 0`; **deferred constraint trigger** requires per-transaction Σdebit = Σcredit and one currency | `(ledger_transaction_id)`, `(ledger_account_id, posted_at)` | sys · $ · C fn only R owner+staff* U/D none · imm/ret · R5 |
| `finance.ledger_reversal_events` | Typed reversal source: `original_transaction_id`, `reversal_amount_minor`, `reason`, `authorized_by`, `idempotency_key` | `original_transaction_id` | cumulative reversals ≤ original reversible amount (checked under lock on original); UNIQUE `idempotency_key`; each event gets own unique id | `(original_transaction_id)` | staff · $ · fn · imm · R5 |
| `finance.earning_event_types` | Event catalogue (controlled vocabulary, §9.2) | | UNIQUE `code` | | ref · – · fn · imm · R5 |
| `finance.commission_rule_versions` | Versioned commission rules (rates unapproved) | | UNIQUE `(rule_key, version_no)` | | ref · $ · fn · imm/eff · R5 |
| `finance.delivery_earning_events` | Earning snapshot at completion: `delivery_id`, `executing_rider_id`, `assignment_id`, `operating_arrangement_id`, `legal_ownership_id`, `agreement_version_id`, `event_type_id`, typed source FKs, `occurrence_sequence` | all FKs | exactly-one source CHECK; **UNIQUE `(event_type_id, source FK, occurrence_sequence)`** (no duplicate earnings); provider callbacks have no insert path | `(delivery_id)`, `(executing_rider_id)` | sys · $ · C fn only R beneficiaries+staff* U/D none · imm/ret · R5 |
| `finance.earning_distributions` / `earning_allocations` / `platform_commission_allocations` | Commission applied **before** beneficiary allocation; `corrects_distribution_id` self-link for corrections; `financial_beneficiaries` and `beneficiary_ledger_account_mappings` map beneficiaries to ledger accounts | | allocation Σ + commission = net basis (commit trigger); UNIQUE per beneficiary per distribution | `(earning_event_id)` | sys · $ · fn only · imm/ret · R5 |
| `finance.distribution_component_posting_links` | Typed component → posting link | | typed FKs; basis references are **not** postings | | sys · $ · fn · imm · R5 |
| `finance.earning_basis_references` | Basis reference (charge, fee) – not a ledger posting | | | | sys · $ · fn · imm · R5 |
| `finance.settlement_batches` | Payout settlement batches | | UNIQUE `batch_ref` | | staff · $ · fn · imm/hist · R5 |
| `finance.withdrawal_requests` | Beneficiary withdrawal request: `ledger_account_id`, `amount_minor`, `requested_by`, `destination_id` | | requester must own account | `(ledger_account_id, status)` | self/org · $ · C own(fn) R own+staff* U fn D none · hist/ret · R5 |
| `finance.payout_approvals` / `payout_destination_snapshots` | Explicit approvals: approver ≠ requester; decision, amount, currency, destination snapshot, reason | `withdrawal_request_id`, `approver_id` | UNIQUE one approved decision per request; immutable | | staff · $ · fn · imm/ret · R5 |
| `finance.payout_reservations` / `payout_reservation_transitions` | Reservation of available funds (pending → consumed / released) | `ledger_account_id`, `withdrawal_request_id` | UNIQUE one active reservation per request; idempotent transitions | `(ledger_account_id, state)` | sys · $ · fn · mut/hist · R5 |
| `finance.payouts` | Execution: `approval_id` **UNIQUE**, `amount_minor ≤ approved amount` (CHECK via composite), `idempotency_key` UNIQUE, `provider_reference` UNIQUE where not null, `status` incl. `uncertain` | `approval_id`, `reservation_id` | retry-safe: re-query provider before retry when `uncertain` | `(status)` | staff/sys · $ · fn · mut(status)/hist/ret · R5 |

**Financial boundary.** *Approved principles (product owner; also architecture §6.2):* NGN is the sole initial transaction currency with future multi-currency extensibility; the chart of accounts is controlled and system-defined; ledger transaction types are controlled; and payment receipts, provider settlements, provider fees, platform revenue, earnings and refunds are accounted for distinctly. *Not yet approved in detail:* the account names and the per-event debit/credit entries in the table below are a **proposal** and must be reconciled against the approved record before seeding; they are not a final approved posting matrix.

**First-release posting matrix (proposal only, derived from the approved principles above).** NGN only; no commission rate, fleet split or financing term is assumed.

| Event | Source kind | Debit | Credit | Idempotency key |
|---|---|---|---|---|
| Sender payment capture | payment capture (verified provider transaction) | `PROVIDER_CLEARING` | `CUSTOMER_FUNDS_HELD` | `capture:<provider_transaction_id>` |
| Recipient payment capture | same | `PROVIDER_CLEARING` | `CUSTOMER_FUNDS_HELD` | `capture:<provider_transaction_id>` |
| Provider settlement and fees | settlement line | `PLATFORM_BANK` (net) + `PROVIDER_FEES` (fee) | `PROVIDER_CLEARING` (gross) | `settle:<settlement_line_id>` |
| Refund (success) | refund | `CUSTOMER_FUNDS_HELD` | `PROVIDER_CLEARING` | `refund:<refund_id>:success` |
| Earning distribution (later) | distribution component | `CUSTOMER_FUNDS_HELD` | `PLATFORM_COMMISSION_REVENUE` + rider/org payable | by distribution |
| Payout (later) | payout | payable account | `PAYOUT_IN_TRANSIT`, then `PLATFORM_BANK` | by payout |
| Reversal | reversal event | mirror of original | mirror of original | by reversal event |

Both capture types post to the same liability and are distinguished by the linked charge's `payer_kind`; the posting is keyed to the verified provider transaction so a replay or duplicate transfer cannot post twice. Capture is **not** platform revenue or rider earnings; funds remain in `CUSTOMER_FUNDS_HELD` until the (later) earning distribution. An overpayment or late transfer is posted to `CUSTOMER_FUNDS_HELD` and flagged in `reconciliation_items`; its disposition is an unapproved policy. A per-charge reconciliation query compares Σ captured postings against `delivery_charges.amount_minor` and payer.
| `finance.financial_holds` / `financial_hold_allocations` / `financial_hold_events` | Monetary holds resolve to specific funds through allocations to a payable ledger account or an earning allocation; dispute/delivery scope explains the hold but reserves no funds itself; non-monetary operational holds are not rows here | | Σ active allocations ≤ eligible unheld amount (checked under the payable-account row lock); account-level and allocation-level holds cannot overlap (exclusion on resolved funds); append-only events | `(ledger_account_id)` | staff · $ · fn · imm events/hist · R5 |

**Canonical availability:** `available = posted eligible payable balance − active hold allocations − pending payout reservations`. Posted payouts are already in the posted balance and are not deducted again. Hold placement/release, payout reservation, approval (where applicable) and execution all `SELECT … FOR UPDATE` the same payable `ledger_accounts` row, and availability is re-checked at authorization and execution.

### 2.11 Notifications, support, disputes, sensitive-data access and security audit

| Table | Purpose / key columns | FKs | Unique / Check | Indexes | Governance |
|---|---|---|---|---|---|
| `ops.notification_templates` | Template + version | | UNIQUE `(key, locale, version)` | | ref · – · fn · imm · R5 |
| `ops.notifications` | In-app notifications: `recipient_profile_id`, `template_id`, `payload`, `read_at` | `recipient_profile_id` | | `(recipient_profile_id, created_at desc)` | self · P · C fn R own U own(`read_at` only) D none · mut/ret · R1 |
| `ops.notification_attempts` | Delivery attempts per channel | `notification_id` | UNIQUE `(notification_id, channel, attempt_no)` | | sys · P · fn · imm · R5 |
| `ops.notification_preferences` | Preferences | `profile_id` | UNIQUE `(profile_id, channel, category)` | | self · P · C/U/R own · mut · R1 |
| `ops.support_cases` **[NEW]** | Support case (**proposed, not an approved architecture decision; requires approval**, §9.3): `opened_by`, nullable `delivery_id`, `organization_id`, `category`, `status`, `assigned_staff_id` | typed FKs | | `(status)`, `(opened_by)` | self/org/staff · P · C own R own+staff* U staff* D none · mut/hist/ret · R6 |
| `ops.support_case_messages` **[NEW]** | Append-only messages | `case_id`, `author_id` | | `(case_id, created_at)` | as above · imm/ret · R6 |
| `audit.audit_logs` | Append-only security/admin audit: `actor_id`, `action`, `resource_kind`, `resource_id` (deliberately not FK'd), `before/after` (redacted), `request_id` | none (by design) | | `(created_at)`, `(actor_id, created_at)` | staff · A · C fn/trigger R staff*(audit) U/D none · imm/ret · R4 |
| `audit.sensitive_data_access_records` **[NEW name; maps to approved historical-access and audit design]** | Every read/export of KYC, evidence, location history: `actor_id`, `purpose`, `resource_kind/id`, `grant_id` nullable, `outcome` | `actor_id`, `grant_id` | | `(actor_id, created_at)`, `(resource_kind, resource_id)` | staff · A · C fn only R staff*(audit) U/D none · imm/ret · R4 |
| `audit.legal_holds` | Legal hold on a resource class/record, blocking purge | `placed_by`, `released_by` | released_by ≠ placed_by when policy requires | `(resource_kind, resource_id)` | staff · A · fn · imm events · R4 |
| `audit.audit_export_outbox` | Export of audit events to external storage | | UNIQUE `(audit_log_id)` | | sys · A · fn · mut · R4 |
| `ops.idempotency_records` | Idempotency: `scope`, `key`, `request_hash`, `response_ref`, `expires_at`. **Implemented in M001.** | | UNIQUE `(scope, key)`; non-blank checks; `expires_at > created_at` | `(expires_at)` | sys · – · fn · mut/ret · R8 |
| `ops.outbox_events` | Transactional outbox. **Implemented in M001 (table only):** `event_id`, `event_type`, `aggregate_type`, `aggregate_id`, `payload` (object), `status`, `attempts`, `available_at`, `processed_at`. Lease columns, a dead-letter representation and claim/ack functions are **deferred and proposed, not approved** (proposed M008, see note); `available_at` is the canonical scheduling timestamp, so no separate `next_attempt_at` column is proposed | | UNIQUE `event_id`; status CHECK; `(status = 'delivered') = (processed_at is not null)` | `(status, created_at)`; partial `(available_at) WHERE status = 'pending'` | sys · – · fn · mut/ret · R8 |

Notes:

- **Idempotency `scope` convention.** `scope` is an opaque string, and the table has no actor column. The trusted server-side function that writes it must bind the authenticated actor (taken from the verified session, never from client input) and the operation name into `scope` (for example `<operation>:<actor_id>`), and must compute `request_hash` from a canonical request form. Same key and same hash returns the stored result; same key with a different hash fails explicitly. The exact format is fixed and documented by the first consuming migration (M005). No client role can read or write the table.
- **Outbox status semantics.** M001 allows `pending`, `processing`, `delivered`, `failed` as a CHECK vocabulary only; it enforces no transition rules, and none are approved. `failed` is not `dead_letter`. The architecture (§9.4) requires the future worker design to distinguish retryable failures from permanently dead-lettered events. How that is represented (for example a retryable event returning to `pending` with a later `available_at`, whether `failed` stays as a retryable state, whether a `dead_letter` status is added) and the transition rules are open design decisions for the worker migration, to be reviewed and approved. `available_at` is the canonical scheduling timestamp; the architecture's `next_attempt_at` is the same concept, and no overlapping second column is proposed. Any rename requires an explicit reviewed migration. Worker processing mechanics are not introduced by any earlier migration. M008 is the proposed (not approved) placement, since it grants worker roles `EXECUTE` on specific private functions; confirm that placement against M008's actual responsibilities when it is designed.

## 3. Relationships summary

| Relationship | Cardinality | Mechanism |
|---|---|---|
| `auth.users` → `profiles` | 1:1 | PK = FK |
| `profiles` → `user_role_memberships` (Customer/Rider/Owner) | 1:N effective-dated | EXCLUDE overlap |
| `profiles` → `internal_staff_memberships` (Agent/Ops/Admin) | 1:N effective-dated | disjoint by `roles.kind` |
| `organizations` → `organization_capabilities` | 1:N, ≤1 per capability | UNIQUE |
| `organization_memberships` → `organization_permission_grants` | 1:N | composite same-org FKs, delegation self-FK |
| `motorcycles` → legal ownership / assignment / operating arrangement | 1:N each, three independent tables | EXCLUDE overlap |
| `rider_owner_agreement_versions` → `agreement_acceptances` | 1:2 (one per party) | UNIQUE + deferred check |
| `parcels` → `deliveries` | 1:N, ≤1 non-terminal | partial UNIQUE |
| `deliveries` → `parcels` | N:1 exactly one | NOT NULL, immutable |
| `parcels` → `parcel_custody_state` | 1:1 | PK/UNIQUE |
| `parcel_custody_transfers` → `custody_transfer_confirmations` | 1:N | UNIQUE per party |
| `deliveries` → `delivery_charges` → `payment_intents` (attempts) / `invoice_lines` | 1:N / 0..1 | XOR target, one live and at most one succeeded attempt |
| `payment_intents` → `provider_virtual_accounts` / `provider_transactions` | 0..1 / 0..N | verified credits only; exceptions to `reconciliation_items` |
| `invoices` → `invoice_payment_applications` ← `payment_intents` | N:M | sole allocation record |
| `payment_intents` → `payment_capacity_entries` ← `refunds` / `chargebacks` | 1:N | row lock + sum check |
| `ledger_transactions` → `ledger_transaction_sources` | 1:1 | exactly-one typed FK |
| `ledger_transactions` → `ledger_postings` | 1:N | deferred balance trigger |
| `payout_approvals` → `payouts` | 1:1 | UNIQUE |
| `financial_holds` → `financial_hold_allocations` → payable account / earning allocation | 1:N | lock + sum check |

## 4. ERD (Mermaid)

Not rendered or validated by a Mermaid renderer in this environment; syntax was checked by eye only.

```mermaid
erDiagram
  PROFILES ||--o{ USER_ROLE_MEMBERSHIPS : has
  PROFILES ||--o{ INTERNAL_STAFF_MEMBERSHIPS : has
  ROLES ||--o{ USER_ROLE_MEMBERSHIPS : defines
  ROLES ||--o{ INTERNAL_STAFF_MEMBERSHIPS : defines
  ORGANIZATIONS ||--|{ ORGANIZATION_CAPABILITIES : has
  ORGANIZATIONS ||--o{ ORGANIZATION_BRANCHES : has
  ORGANIZATIONS ||--o{ ORGANIZATION_MEMBERSHIPS : has
  PROFILES ||--o{ ORGANIZATION_MEMBERSHIPS : joins
  ORGANIZATION_MEMBERSHIPS ||--o{ ORGANIZATION_PERMISSION_GRANTS : holds
  PERMISSIONS ||--o{ ORGANIZATION_PERMISSION_GRANTS : grants
  ORGANIZATION_PERMISSION_GRANTS o|--o{ ORGANIZATION_PERMISSION_GRANTS : delegates
  ORGANIZATION_CAPABILITIES ||--o{ PARTNER_CONTRACTS : under
  PROFILES ||--o| AGENT_PROFILES : is
  AGENT_PROFILES ||--o{ AGENT_RIDER_ASSIGNMENTS : assigned
  AGENT_PROFILES ||--o{ AGENT_OWNER_ASSIGNMENTS : assigned
  PROFILES ||--o| RIDER_PROFILES : is
  PROFILES ||--o| OWNER_PROFILES : is
  MOTORCYCLES ||--o{ MOTORCYCLE_LEGAL_OWNERSHIPS : owned
  MOTORCYCLES ||--o{ MOTORCYCLE_ASSIGNMENTS : assigned
  RIDER_PROFILES ||--o{ MOTORCYCLE_ASSIGNMENTS : rides
  MOTORCYCLE_ASSIGNMENTS ||--o{ MOTORCYCLE_OPERATING_ARRANGEMENTS : operates
  RIDER_OWNER_AGREEMENTS ||--|{ RIDER_OWNER_AGREEMENT_VERSIONS : versions
  RIDER_OWNER_AGREEMENT_VERSIONS ||--o{ AGREEMENT_ACCEPTANCES : accepted
  MOTORCYCLE_OPERATING_ARRANGEMENTS }o--o| RIDER_OWNER_AGREEMENT_VERSIONS : uses
  PARCELS ||--o{ DELIVERIES : journeys
  PARCELS ||--|| PARCEL_CUSTODY_STATE : current
  PARCELS ||--o{ PARCEL_CUSTODY_TRANSFERS : changes
  PARCEL_CUSTODY_TRANSFERS ||--|{ CUSTODY_TRANSFER_CONFIRMATIONS : confirmed
  DELIVERIES ||--o{ RETURN_DELIVERY_LINKS : original
  DELIVERIES ||--o| RETURN_DELIVERY_LINKS : return
  DELIVERIES ||--o{ DELIVERY_PARTICIPANTS : has
  DELIVERIES ||--o{ DELIVERY_OFFERS : offered
  DELIVERIES ||--o{ DELIVERY_ASSIGNMENTS : assigned
  DELIVERIES ||--o{ DELIVERY_EVENTS : records
  DELIVERY_EVENT_SUBMISSIONS o|--o| DELIVERY_EVENTS : validated_into
  DELIVERY_EVENTS ||--|{ DELIVERY_EVENT_PARTICIPANTS : actors
  DELIVERY_PARTICIPANTS ||--o{ RECIPIENT_ACCESS_GRANTS : access
  DELIVERY_PARTICIPANTS ||--o{ RECIPIENT_VERIFICATION_CHALLENGES : verifies
  DELIVERIES ||--o{ DELIVERY_EVIDENCE : evidence
  DELIVERIES ||--o{ DELIVERY_CHARGES : charged
  DELIVERY_CHARGES o|--o{ PAYMENT_INTENTS : collected_by
  INVOICES o|--o{ PAYMENT_INTENTS : collection_target
  INVOICES ||--o{ INVOICE_LINES : contains
  DELIVERY_CHARGES ||--o| INVOICE_LINES : billed
  INVOICES ||--o{ INVOICE_PAYMENT_APPLICATIONS : settled_by
  PAYMENT_INTENTS ||--o{ INVOICE_PAYMENT_APPLICATIONS : applied
  PAYMENT_INTENTS ||--o{ PAYMENT_CAPACITY_ENTRIES : reserves
  PAYMENT_INTENTS ||--o| PROVIDER_VIRTUAL_ACCOUNTS : receives_transfer_via
  PAYMENT_INTENTS o|--o{ PROVIDER_TRANSACTIONS : matched_credits
  PROVIDER_VIRTUAL_ACCOUNTS o|--o{ PROVIDER_TRANSACTIONS : credited_to
  PROVIDER_EVENTS ||--o{ PROVIDER_TRANSACTIONS : evidenced_by
  PROVIDER_TRANSACTIONS o|--o{ RECONCILIATION_ITEMS : exceptions
  PAYMENT_INTENTS ||--o{ REFUNDS : refunded
  PAYMENT_INTENTS ||--o{ CHARGEBACKS : disputed
  CHARGEBACKS ||--o{ CHARGEBACK_TRANSITIONS : history
  BUSINESS_CREDIT_ACCOUNTS ||--o{ CREDIT_RESERVATIONS : reserves
  DELIVERY_CHARGES ||--o{ CREDIT_RESERVATIONS : backs
  CREDIT_RESERVATIONS ||--o{ CREDIT_RESERVATION_TRANSITIONS : history
  DELIVERY_EARNING_EVENTS ||--o{ EARNING_DISTRIBUTIONS : distributes
  EARNING_DISTRIBUTIONS ||--o{ EARNING_ALLOCATIONS : allocates
  EARNING_DISTRIBUTIONS ||--o{ PLATFORM_COMMISSION_ALLOCATIONS : commission
  LEDGER_TRANSACTION_TYPES ||--o{ LEDGER_TRANSACTIONS : typed
  LEDGER_TRANSACTIONS ||--|| LEDGER_TRANSACTION_SOURCES : sourced
  LEDGER_TRANSACTIONS ||--|{ LEDGER_POSTINGS : balanced
  LEDGER_ACCOUNTS ||--o{ LEDGER_POSTINGS : posted
  LEDGER_TRANSACTIONS ||--o{ LEDGER_REVERSAL_EVENTS : reversed
  LEDGER_ACCOUNTS ||--o{ WITHDRAWAL_REQUESTS : requests
  WITHDRAWAL_REQUESTS ||--o| PAYOUT_APPROVALS : approved
  PAYOUT_APPROVALS ||--o| PAYOUTS : executed
  WITHDRAWAL_REQUESTS ||--o{ PAYOUT_RESERVATIONS : reserves
  FINANCIAL_HOLDS ||--|{ FINANCIAL_HOLD_ALLOCATIONS : resolves
  LEDGER_ACCOUNTS ||--o{ FINANCIAL_HOLD_ALLOCATIONS : holds
  PROFILES ||--o{ SUPPORT_CASES : opens
  DELIVERIES ||--o{ DELIVERY_DISPUTES : disputed
  PROFILES ||--o{ SENSITIVE_DATA_ACCESS_RECORDS : accessed_by
```

## 5. Critical constraints and transaction boundaries

### 5.1 Database-enforced integrity

| Requirement | Mechanism |
|---|---|
| One non-terminal journey per parcel | Partial unique index on `deliveries(parcel_id) WHERE NOT is_terminal`; `is_terminal` maintained from the status catalogue |
| Exactly one parcel per delivery | `deliveries.parcel_id NOT NULL`, immutable by trigger; no delivery–parcel link table |
| Bulk bookings create separate deliveries | `delivery_groups` only groups; each row in `deliveries` has its own parcel |
| Continuous custody across delivery and return | Return delivery references same parcel; custody state is per parcel, not per delivery; the first return transfer's `from_custody` must equal current state |
| Atomic custody + completion | Single trusted function (5.2.1); compare-and-set on `parcel_custody_state.state_version` |
| Effective-dated ownership/assignments | `EXCLUDE USING gist` with `tstzrange` (needs `btree_gist`) |
| Membership vs role vs authority separation | Separate tables; `roles.kind` composite FK; authority is a computed conjunction, not a column |
| NGN only, extensible | `currencies` table seeded with NGN; `currency_code` FK everywhere; composite currency-consistency FKs |
| Balanced ledger | Deferred constraint trigger on `ledger_postings` (sum debit = sum credit, single currency, at least two postings) |
| Immutable posted records | `private.reject_mutation` triggers; revoke UPDATE/DELETE/TRUNCATE; corrections use reversal events/adjustments |
| No duplicate earnings/refunds/settlements/payouts | Unique keys listed per table (event type + source + occurrence; refund idempotency + provider ref; settlement line; payout approval) |
| Payment intent XOR target | `CHECK (num_nonnulls(delivery_charge_id, invoice_id) = 1)` |
| No over-collection | Partial unique on successful intent per charge; one live attempt per charge; application sum check for invoices |
| Payment gates | Sender-prepaid: dispatch transition function requires full verified capture. Recipient-at-destination: completion function requires full verified capture before recipient custody transfer. No universal pre-dispatch block |
| No payment from unverified input | Only `provider_transactions` (from signature-verified events, UNIQUE provider ref) can advance `captured_amount_minor`; no client-writable payment status |
| Payer immutability | Payer, mode, amount and price snapshot on `delivery_charges` immutable by trigger; rider has no write path |
| Holds vs payout reservations | Lock payable `ledger_accounts` row; canonical availability formula (2.10) |
| Bilateral agreement acceptance | Unique per `(version_id, party_role)` + deferred commit-time trigger requiring both distinct parties and matching `terms_hash` |
| Offline submission authority | Separate `delivery_event_submissions`; only validation command inserts `delivery_events`; no client INSERT on events |
| Sensitive access/retention/legal hold | `sensitive_data_access_records`, `legal_holds`, `retention_class_id`; purge jobs check legal hold |

### 5.2 Transaction boundaries (trusted commands)

1. **Custody transfer / delivery completion (synchronous; `ProofPending` is not an initial-release status):** lock delivery, challenge and parcel custody state → verify assigned rider, challenge expiry/attempts, expected version, outgoing and incoming custodians, required confirmations, OTP/QR evidence and (recipient-paid) full verified capture → insert evidence, event, participants, transfer, confirmations → update custody state and delivery status → audit and outbox. One transaction; wrong code commits only the attempt record and returns a failure result.
1a. **Verified capture:** worker locks the `payment_intents` row → inserts/updates `provider_transactions` match → advances `captured_amount_minor` → sets intent status → appends payment event → posts `PAYMENT_CAPTURE` ledger transaction (deferred balance trigger) → outbox. Idempotent on `(provider, provider_txn_ref)`.
1b. **Recipient payment request:** short transaction (intent attempt + virtual-account `requested` row); provider call outside; second transaction applies the outcome.
2. **Earning distribution finalization:** lock earning event → apply commission → allocate → create one ledger transaction with source and balanced postings. Commit-time checks verify balance and source.
3. **Credit reservation:** lock `business_credit_accounts` row → check limit against held+consumed+unbilled → insert reservation, transition, ledger transaction.
4. **Refund/chargeback:** lock the `payment_intents` row first (the same row for every refund and chargeback path) → compute capacity from classified entries → insert refund/transition, capacity entry and, on success, the linked ledger transaction in that one transaction. Provider calls occur outside it.
5. **Withdrawal/hold/payout:** lock payable ledger account → recompute availability → insert reservation/hold allocation/approval/execution record. Provider call happens outside the transaction; an `uncertain` result is reconciled before any retry.
6. **Offline validation:** validate submission against current state and authority; accept (insert event) or reject (record reason) atomically.

## 6. RLS and authorization matrix

### 6.1 RLS classes

| Class | Boundary |
|---|---|
| R0 | Reference data: SELECT to authenticated (or via exposed view); no client writes |
| R1 | Self: `profile_id = (select auth.uid())`; limited column grants |
| R2 | Organization-scoped: caller has active membership **and** a permission grant for the table's domain in that organization (via `private.has_org_permission(org_id, permission_code)`) |
| R3 | Fleet/rider/owner scope: self, owner-of-asset, or assigned Agent with active scope |
| R4 | Audit: internal staff with audit permission only; append-only |
| R5 | Internal staff/finance: staff membership + named permission; no customer or organization access |
| R6 | Delivery-scoped: participant, organization delivery scope, assigned rider, or staff permission |
| R7 | Secret-adjacent: no client SELECT; access only through trusted functions |
| R8 | System: no client access |

### 6.2 Policy principles

- RLS is **enabled on every table in every schema**, including those not exposed, as defence in depth.
- Policies use `(select auth.uid())` and `private` helper functions declared `STABLE` with a fixed `search_path`.
- Role selection and JWT claims are never authorization inputs. JWT `app_metadata` may carry a hint but policies re-check membership tables.
- INSERT/UPDATE/DELETE: for immutable, financial, custody, verification and permission tables, no client policy exists (deny by default). Writes go through functions.
- DELETE is denied everywhere except explicit retention jobs.
- Client roles (`authenticated`) get column-level grants; `anon` gets nothing except the recipient-token resolution function.

### 6.3 Matrix by domain

| Domain | RLS | SELECT | INSERT | UPDATE | DELETE | Trusted function |
|---|---|---|---|---|---|---|
| Profiles, contact, notifications, preferences (R1) | On | Own | Own via fn (profile on signup) / own preferences | Own display/preference columns | None | Signup trigger (definer) |
| Role/staff memberships | On | Own; staff with permission | None | None | None | Yes — grant/revoke commands with audit |
| Organizations, capabilities, branches, memberships (R2) | On | Members; org admin; staff* | None | None | None | Yes — org admin, staff-appointed first admin |
| Permission grants | On | Own grants; org admin (scope); staff* | None | None | None | Yes — delegation containment and approvals |
| Agents, assignments, verification (R3/R5) | On | Assigned agent; staff*; subject (outcome only) | None | None | None | Yes — conflict checks, no self-approval |
| Motorcycles, ownership, assignments, arrangements (R3) | On | Owner, assigned rider (limited), staff* | None | None | None | Yes |
| Agreements, versions, acceptances | On | Parties; staff* | None | None | None | Yes — acceptance command |
| Rider locations, availability | On | Own; customer (active delivery, limited); staff* | Via batch fn | None | Retention job | Yes |
| Parcels, deliveries, participants, events, custody, checkpoints (R6) | On | Participants; org scope; staff* | None (create via booking fn) | None | None | Yes |
| Event submissions | On | Own; staff* | Own via fn | None | None | Yes |
| Evidence, guest contacts, grants, challenges (R6/R7) | On | Evidence: participants; secrets: none | None | None | None | Yes |
| Pricing, quotes, charges, payments, virtual accounts, provider transactions, refunds, chargebacks (R5/R6) | On | Payer (incl. guest recipient via grant-resolved function, display fields only), org*, assigned rider (virtual-account display fields via function only), staff*; provider events/transactions staff* only | None | None | None | Yes — booking, verified capture, recipient payment request, refund request |
| Credit, invoices, applications (R2) | On | Org members with finance permission; staff* | None | None | None | Yes |
| Ledger, earnings, payouts, holds (R5) | On | Account owner (own accounts/postings); staff* | None | None | None | Yes |
| Support cases | On | Participants; staff* | Own | Staff via fn | None | Yes |
| Audit and sensitive access (R4) | On | Staff with audit permission | None (fn only) | None | None | Yes |
| Idempotency, outbox (R8) | On | None | None | None | None | Yes |

### 6.4 Privileged access and service role

- Preferred pattern: `SECURITY INVOKER` functions executed with the **caller's JWT**. Privileged `SECURITY DEFINER` functions are used only where the caller cannot have table rights by design (ledger posting, custody transfer, token resolution, audit write). Each definer function sets `search_path = ''`, validates caller identity and permission **inside** the function, and is listed in a registry reviewed for each release.
- The `service_role` key bypasses RLS and is **not** used by payment workers. Provider webhooks, the payments worker, reconciliation and outbox workers run as dedicated limited Postgres roles (`payments_worker`, `webhook_ingest`, `reconciliation_worker`, `notification_worker`) with `EXECUTE` on specific private functions only and no table privileges; each function validates its inputs and the caller inside. Retention jobs likewise use a dedicated role. Any Edge Function that still needs `service_role` must re-implement authorization explicitly and must not be assumed to enforce RLS.
- Provider webhooks: signature verification first, then idempotent insert into `provider_events` (`webhook_ingest`), then a processing command (`payments_worker`) that creates `provider_transactions` and applies captures.
- Rider-facing payment function `request_recipient_payment` is a caller-scoped definer function granted to `authenticated`; it validates `auth.uid()` as the active assigned rider and returns display fields only.
- Service-role credentials never reach `apps/entry`, Admin or Partner browser code.
- Storage: private buckets with policies tied to `core.private_storage_objects`; access through short-lived signed URLs issued by a function that logs a `sensitive_data_access_records` row.

## 7. Indexing and query-performance considerations

- GiST: `rider_locations.location`, `customer_addresses.location`, `operational_regions.boundary`, `route_plans.geometry`, `parcel_checkpoints.location`; use `geography` for distance, `geometry` for polygon containment with SRID 4326.
- Time-series `rider_locations`: partition by time (range) and BRIN on `received_at`; retention by dropping partitions once approved.
- EXCLUDE constraints create GiST indexes; ensure `btree_gist`.
- RLS helper lookups: composite indexes on `(profile_id, status)` for memberships and `(membership_id, permission_id)` for grants; keep helper functions `STABLE` and wrap `auth.uid()` in `(select …)` so it is evaluated once.
- Foreign-key columns are indexed unless a unique index already leads with them.
- Partial indexes: non-terminal deliveries, active assignments, open offers, pending outbox, held reservations.
- Ledger: `(ledger_account_id, posted_at)`; consider a maintained balance projection updated in the same transaction, with the ledger as truth and periodic reconciliation.
- `delivery_events`: `(delivery_id, sequence_no)` primary access path; sequence assigned under delivery-row lock.
- Avoid JSONB for queried fields; use GIN only for demonstrated needs.

## 8. Migration sequencing recommendations

Guidance for the sequence below. **M001–M004, including the verified-phone follow-up and M003/M004 concurrency suites, are covered by the PostgreSQL 17.12 workflow run recorded above.** The current M005 migration and its application/API tests are local changes; PostgreSQL 17.12 migration and concurrency verification remain pending. No M005 Actions run exists for this uncommitted work, and no hosted migration state is established. M006–M010 remain future; extensions are introduced only by a migration that needs them. Sections 1–15 below are the full-platform order; **8.1** is the first-release design sequence and remains gated by the required implementation and verification steps.

### 8.1 First-release migration sequence (sender-paid and recipient-paid from the start)

Milestone: registration → booking → server pricing → accepted price → (sender: verified payment | recipient: informed obligation) → dispatch → rider acceptance → pickup → (recipient: virtual-account payment verified) → OTP/QR completion; refunds available once live payments are enabled.

Corrections applied from earlier review: no `quotations.delivery_id` (deliveries reference quotations); legal ownership references `core.profiles`; `is_terminal` via composite FK; narrow `rider_current_locations`; the single storage registry is named `core.private_storage_objects` (the earlier `dispatch.evidence_storage_objects` name is retired).

M001 scope as implemented, deferred and future:

- **Implemented in M001:** schemas; the four worker roles (no grants); `private.reject_mutation` and `private.set_updated_at`; `finance.currencies` (NGN); `ops.idempotency_records`; `ops.outbox_events` (table only); `core.status_catalogs`; `dispatch.delivery_status_catalog` and `dispatch.delivery_status_transitions` (no `ProofPending`); immutability triggers; RLS enabled and forced on all six tables with no policies and no grants; the per-function PUBLIC EXECUTE revocation rule and CI detector (Section 8.3).
- **Deferred out of M001:** extensions `btree_gist` and `postgis` and `core.private_storage_objects` remain deferred until a future migration has an approved first use; the verified M003 dispatch foundation does not install them or create the storage registry. M004 introduces `pgcrypto` in the `extensions` schema for keyed quotation-input fingerprints. R0 read access to reference data, `created_by`/`row_version`/`retention_class_id` columns (Section 1.2 exceptions), the outbox worker mechanics and worker `EXECUTE` grants also come later.
- **Future:** the remaining designs and implementations after the current M005 safe slice, through M006–M010. The verified-phone role-request correction and M003/M004 passed the PostgreSQL 17.12 workflow run recorded above; M005 still requires an actual PG17.12 CI run. On Supabase, extensions install into the `extensions` schema; later migrations must schema-qualify extension types and operators because Routely functions use `search_path = ''`.

| Mig | Tables / objects | Constraints, functions, RLS |
|---|---|---|
| M001 **(implemented, CI-verified locally)** | Schemas, `currencies` (NGN), `private.reject_mutation`, `private.set_updated_at`, idempotency keys, outbox (table only), status catalogues (incl. delivery statuses and transitions without `ProofPending`) | immutability triggers; RLS enabled and forced, no policies (R0/R8 deny-by-default); roles `payments_worker`, `webhook_ingest`, `reconciliation_worker`, `notification_worker` created with no grants |
| M002 | **Implemented; current M002 suite and verified-phone follow-up passed in the PostgreSQL 17.12 workflow run recorded above.** 15 tables: `core.roles`, `core.permissions`, `core.role_permissions`, `core.profiles` (`id` = FK to `auth.users.id`), `core.profile_contact_points`, `core.account_status_events`, `core.user_role_memberships`, `core.role_selection_preferences`, `core.admin_bootstrap_records`, `core.internal_staff_memberships`, `core.membership_authorization_events`, `audit.retention_classes` (empty), `audit.stream_cursors`, `audit.audit_logs` (`before_state`/`after_state`, append-only), `audit.audit_export_outbox` | Auth signup triggers (trusted Customer grant); first-Admin bootstrap by operator function only; guard triggers; no RLS policies and no table grants: clients use narrow `SECURITY DEFINER` commands (including `get_reference_delivery_statuses` and `get_reference_currencies` for R0 reference data, instead of views). Deferred from M002: `onboarding_progress`, `legal_holds`, `sensitive_data_access_records`, organizations, Agent tables, status vocabularies, MFA, JIT/break-glass, second-administrator quorum, retention policy and independent audit sink. Seeded roles/permissions are provisional. |
| M002 verified-phone follow-up (`20261201123000_m002_verified_phone_role_requests.sql`) | **Implemented and PostgreSQL 17.12-verified in the workflow run recorded above.** Replaces `public.request_role_membership(text)` only. Requires server-side Auth-row identity, nonblank `auth.users.phone`, non-null `phone_confirmed_at`, and only Rider/Owner requests. Does not add tables or grants. | Preserves M002 actor derivation, definer owner/security boundary, empty `search_path`, active-profile/role checks, pending-request behavior, event/audit writes, and authenticated-only EXECUTE. Preflight checks `auth.users.id`, `phone`, and `phone_confirmed_at` privileges; no row lock serializes verification against insertion, so concurrent-session safety remains unresolved. See `docs/security/database-migration-ci.md`. |
| M003 | **Implemented and PostgreSQL 17.12-verified in the workflow run recorded above.** `dispatch.parcels`, `dispatch.deliveries`, `dispatch.delivery_assignments`, `dispatch.delivery_events`, `dispatch.parcel_custody_state`, `dispatch.parcel_custody_transfers`, and `dispatch.custody_transfer_confirmations`; authenticated, server-authorized delivery and event read RPCs | Exactly one parcel per delivery; one non-terminal journey per parcel; forced RLS, no client table grants; transactional audit triggers; scoped `get_my_deliveries()` and `get_my_delivery_events(uuid)`. No booking, assignment, custody-transition, payment, address-write, or location-ingestion command is enabled. |
| M004 | **Implemented and PostgreSQL 17.12-verified in the workflow run recorded above.** `finance.pricing_rules`, immutable `finance.quotations`, and a private installation-specific HMAC key; an administrator-only, audited pricing-publish RPC; customer-scoped request/retrieval RPCs | NGN/kobo only; versioned base fee plus trusted route-distance fee, partial kilometres rounded up to the next kobo, quote validity limited to 24 hours; no pricing values are seeded. The public request fails closed until an approved route-distance source exists. Addresses and parcel descriptions are transient RPC inputs, not stored in Routely quote or audit records. Forced RLS, no table grants, owner-only internal issuance, HMAC idempotency via M001, immutable quote snapshots, expiry/supersession checks, and transactional audit/outbox. |
| M005 | **Implemented local slice; application-tested; PostgreSQL 17.12 verification pending.** Adds sensitive, non-delegable `dispatch.manage` without mapping it to a role; authenticated `request_my_delivery_booking` and `cancel_my_delivery` RPCs. No new delivery/custody table is introduced. | Booking checks customer ownership and quotation validity, then returns an explicit unavailable reason without writes while address persistence is gated. Cancellation is limited to caller-owned `Scheduled`/`Searching` deliveries with no assignment history/custody; M001 idempotency plus M003 event/audit triggers make it atomic. An invoker trigger serializes assignment insertion with cancellation and rejects inserts unless delivery status remains `Searching`. Entry displays Rider-scoped history read-only. Dispatch authorization/assignment commands, payment, pickup, custody, completion, return and location transitions remain gated; hosted state is unverified. |
| M006 | Ledger accounts, types, transactions, sources, postings (+ reversal events) | exactly-one source; deferred balance trigger; seed of approved chart/types (blocker 1); R5 |
| M007 | `delivery_charges` (payer, mode, snapshot), `payment_intents`, `provider_events`, `provider_transactions`, `provider_virtual_accounts`, `provider_settlements`/lines, `reconciliation_runs`/`items`, `refunds`, `payment_capacity_entries`, `capacity_state_classifications` | XOR target; one live/one succeeded attempt; booking command; sender dispatch gate in transition function; webhook ingest, verified-capture function, `PAYMENT_CAPTURE`/`REFUND`/settlement posting; payer-scoped R6 policies |
| M008 | Recipient payment: `request_recipient_payment`, virtual-account outcome and expiry functions, reconciliation job functions, `request_refund` and refund-outcome functions; **proposed (not approved)** outbox worker mechanics (lease columns, claim/ack functions, retryable-failure versus dead-letter handling; see Section 2.11 notes) | rider/collection-point guard; idempotency keys; provider calls outside transactions; worker role `EXECUTE` grants |
| M009 | Dispatch operations and completion: offer/accept/pickup commands, `recipient_access_grants`, `recipient_verification_challenges`/`evidence`, `delivery_evidence`, `complete_delivery_with_code` | OTP HMAC with Vault pepper; recipient-paid capture guard inside completion; wrong-code attempt recording; R6/R7 |
| M010 | Exposure and hardening: RLS tests per role, exposed views/RPC wrappers, grants audit, advisor checks | pgTAP-style role-switch tests |

Test matrix required before exposure: sender-paid happy path and dispatch blocked until verified full payment; recipient-paid happy path (dispatch without payment; virtual account requested only at collection point; handover blocked until full verified capture; payment and custody as separate events); virtual-account failure, timeout/uncertain, expiry; late, duplicate, unmatched, under- and over-payment; webhook replay and out-of-order delivery; provider downtime; payment after cancellation; rider cannot alter payer/amount/account/status; refund within and beyond capacity, concurrent refunds, uncertain refund, late refund webhook; wrong OTP leaves custody and status unchanged and increments attempts; expired/exhausted challenge; stale custody version; concurrent completion; ledger balance rejection; one non-terminal journey per parcel; motorcycle single-active-rider rule.

### 8.2 Full-platform order

1. Extensions (`pgcrypto` for M004 fingerprints; `postgis` or `btree_gist` only with the first migration that requires them), schemas, roles/grants baseline, `private.reject_mutation`. M004 passed its pinned PG17.12 workflow; each later migration still requires its own current-chain verification.
2. Reference data: currencies (NGN), status catalogues, permissions, roles, retention classes.
3. Identity: profiles, contact points, role and staff memberships, authorization events.
4. Organizations: capabilities, branches, memberships, grants, delegation triggers.
5. Agents, regions, assignments, verification, conflict checks.
6. Fleet: riders, owners, motorcycles, ownership, assignments, agreements, arrangements.
7. Dispatch: extend the M003 parcel/delivery/assignment/event/custody foundation with approved participants, offers, submissions, evidence and checkpoints.
8. Evidence, guests, grants, challenges, storage registry.
9. Pricing, charges, payment intents, provider events, refunds, capacity entries, chargebacks.
10. Credit, invoices, applications, adjustments.
11. Ledger types, accounts, transactions, sources, postings, balance trigger, reversal events.
12. Earnings, commission, distributions, payouts, reservations, holds.
13. Notifications, support, disputes, audit, sensitive-access, legal holds, idempotency, outbox.
14. RLS policies and helper functions, **tested per table** with pgTAP-style role-switch tests before exposure; then exposed views/RPC wrappers.
15. Seed data and observability.

Each step needs rollback notes and tests before the next begins. Ledger and RLS tests precede any application integration.

### 8.3 Function EXECUTE and default-privilege strategy

PostgreSQL grants `EXECUTE` on new functions to `PUBLIC` by a built-in default that `ALTER DEFAULT PRIVILEGES ... IN SCHEMA` cannot remove. Strategy for M001 and every later migration:

1. **Per-function revocation.** Every `create function` in a Routely schema is followed in the same migration by `revoke all on function <schema>.<name>(<args>) from public`. `EXECUTE` is then granted only to explicitly authorized roles when direct invocation is required. Trigger-only functions (such as M001's `private.reject_mutation` and `private.set_updated_at`) may intentionally have no direct-invocation grant.
2. **No schema exposure.** `PUBLIC`, `anon`, `authenticated`, `service_role` and the worker roles have no `USAGE` on Routely schemas unless a migration grants it deliberately.
3. **CI detection (repository coverage; runtime status varies).** M001's verification suite checks every function, procedure or aggregate in a Routely schema for execution by `PUBLIC`, `anon`, `authenticated` or `service_role`, and proves the detector with a negative test for each grantee. M002 adds checks for the four worker roles and separately verifies that its public account commands are executable by `authenticated` only. M001–M004, the verified-phone follow-up, and M003/M004 concurrency checks passed together in the PostgreSQL 17.12 workflow run recorded above. M005 adds its own RPC and trigger privilege, search-path, ownership, denial, state, audit, idempotency, and concurrent-session assertions; those assertions remain pending PostgreSQL execution. Verification of worker-role grants for future functions remains a requirement of the migration that introduces those grants (proposed M008); any approved grant needs a reviewed test change.
4. **No global default-privilege changes.** `ALTER DEFAULT PRIVILEGES` without `IN SCHEMA` (for example `FOR ROLE postgres REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC`) is not used. It would also change functions the same role later creates in `public` and in Supabase-managed contexts. It may only be adopted after a separate impact review (M010).

### 8.4 M001 rollback and production recovery

- **Failed apply.** Under the pinned Supabase CLI v3.4.0, the migration file and its `supabase_migrations.schema_migrations` row run in one implicit transaction, so a failure leaves nothing behind. Plain `psql` is not atomic without `--single-transaction`. The ownership guard also fails the migration, with no changes, if a Routely schema already exists with another owner.
- **Before production apply.** Take a verified backup or PITR restore point and record its timestamp (architecture §11.3); confirm the migration owner is `postgres`; run the read-only production diagnostics in `docs/security/database-migration-ci.md`; apply only with explicit approval.
- **After a successful apply.** No automatic down migration exists. Manual reversal (dropping the six tables, two functions, four worker roles and seven schemas) is allowed only if every dependency check in `docs/security/database-migration-ci.md` passes (no later Routely objects, no rows of value in `finance.currencies` and the catalogues, no outbox or idempotency data, no grants referencing the roles). Otherwise restore from the recorded restore point or correct forward with a new migration. Never edit an applied migration file.

### 8.5 M002 and verified-phone follow-up recovery

M002 creates identity, membership, event, bootstrap and audit data; its recovery is not equivalent to reversing an empty foundation migration. The verified-phone follow-up replaces an existing function and introduces no table or data backfill, but has no automatic down migration. Do not edit an applied migration or remove the server-side verification requirement as a rollback shortcut. Before any hosted apply, require the documented backup/PITR and approval gates. After apply, recover with a reviewed forward correction or the documented restore procedure; run the full disposable-database verification before treating that correction as validated. The Auth-verification check and membership insertion remain unserialized, so concurrent-session safety is not established by this blueprint.

## 9. Unresolved decisions and contradictions

### 9.1 Genuine schema blockers (resolve before migrations)

Only decisions without which a safe database constraint cannot be defined are blockers. After the product-owner payment decision, these remain:

0. **Resolved by the product owner (and now recorded in architecture §8, §9.3 and §14.1):** both sender-paid and recipient-paid charges are in the first release; sender-paid requires verified full payment before dispatch; recipient-paid dispatches without payment and requires verified full payment before custody transfers to the recipient; refunds ship with the first live payments; completion is synchronous and atomic and `ProofPending` is not an initial-release status. Recipient-paid and virtual accounts are **not** deferred.

1. **Approved ledger content must be recorded.** The chart of accounts, initial ledger transaction types and charge/payment-to-ledger mapping are **approved product-owner decisions** and are no longer open. Their content is not written in either document, so it must be supplied from the approved record (and added to the architecture document) before the ledger seed migration. The table structures do not depend on it, so DDL for the ledger tables is not blocked; only seeding and the posting-rule functions are.
2. **Delivery status catalogue (resolved to match architecture §8; no open question remains on `Failed`).** Terminal: `Completed`, `Returned`, `Cancelled`, `Expired`, `Failed`; all others non-terminal (§2.6). `Failed` is reachable only before any party takes custody and is never entered from `PickedUp`, `InTransit`, `AtDropoff` or `ReturnPending`; in-custody exceptions keep the delivery non-terminal with custody unchanged. The catalogue and transition seed are therefore not blocked. Only the operational policy for resolving a post-custody exception (recovery, loss claims) remains open (§9.5).
3. **Payment provider capability.** A provider supporting delivery-linked dynamic virtual accounts, signed webhooks, transaction query by reference and refunds must be selected and its capabilities verified (architecture already conditions virtual accounts on this). Column shapes for provider references are stable; the worker integration and expiry/fee fields depend on it.
4. **Recipient identification for the payer and notification.** The recipient must be reachable (phone) to be informed of the charge and OTP; whether this is mandatory at booking determines `guest_contacts`/participant nullability.

### 9.2 Decisions representable with controlled, extensible vocabularies (do not block table design)

Modelled as catalogue tables or versioned/effective-dated rows; values are supplied or approved before the relevant feature is enabled:

- Status vocabularies for account, onboarding, verification, organization, capability and membership (`core.status_catalogs`).
- Payment vocabularies: payment-intent, virtual-account, refund and `provider_transactions.match_status` states, and reconciliation `item_kind`/`resolution` codes (proposed in §2.8; extensible).
- Chargeback and refund state vocabularies and `capacity_state_classifications` contents (versioned configuration; recovery outcomes are not assumed).
- Which ledger transaction types are reversible (a configurable flag on `ledger_transaction_types`).
- Earning event types (`earning_event_types`).
- Actual commercial amounts and any approved modifiers remain unconfigured. M004 defines only a base-fee plus trusted route-distance fee, with kobo precision and upward rounding of fractional kobo; parcel description does not affect price. The itemized relational snapshot is versioned, and the customer request remains unavailable until an approved distance source and real admin pricing configuration exist.
- Partial invoice payment: `invoice_payment_applications` already permits many applications per invoice with sum bounds; no uniqueness assumes either answer.
- Agreement parties: the architecture already requires two distinct parties, so the CHECK that Rider and Owner profiles differ follows an approved rule, not a new decision.

### 9.3 Items kept unresolved by decision (not invented)

- **Fleet financial terms** (`fleet_financial_arrangement_versions` term columns) and **financing/acquisition terms** (`financing_arrangements`): no percentages, repayment rules or obligations are modelled. Only versioned headers exist; term columns are added after approval. Core tables are not blocked.
- **Support-case model (NEW, requires approval):** `ops.support_cases` and `ops.support_case_messages`, and their relationship to `delivery_disputes`, are **proposed by this blueprint** and are not an approved architecture decision. They are isolated (no financial or custody FK depends on them) and can be approved or dropped without affecting other tables.
- **Sensitive-data access records** (`audit.sensitive_data_access_records`) are a proposed name mapped onto the approved historical-access and audit design; naming/shape needs confirmation.

### 9.4 Corrections and consistency notes

- **Currency:** resolved. NGN is the sole initial currency with extensibility; recorded in the architecture document (charges bullet, §6.1 ledger-account paragraph, §14.1).
- **Motorcycle assignment:** a rider may be assigned to one or more approved motorcycles; each motorcycle has at most one active operational rider assignment (exclusion on `motorcycle_id` only).
- **Delivery concept:** the architecture's `DELIVERY_REQUESTS` maps to exactly one table, `dispatch.deliveries`. `delivery_id` in every other table references it. `dispatch.delivery_groups` and `recurrence_*` only group or schedule; they are not a second delivery concept. Parcel identity is in `dispatch.parcels` (architecture `PARCELS`), linked one-to-one per delivery (architecture `DELIVERY_PARCELS`, represented by the immutable `deliveries.parcel_id`, with no separate link table).
- **Return ordering:** `ReturnPending` neither creates a return journey nor moves custody. Creating the return delivery, recording the authorized custody transition and closing the original (`Returned`) occur in one custody transaction; the `ReturnPending` check in `return_delivery_links` is evaluated against the state at the start of that transaction.
- **Legacy folders:** `apps/rider` and others exist from earlier work; the approved mobile app is `apps/entry`. Not a schema matter.

### 9.5 Later operational decisions (configurable; do not block schema)

Retention durations; legal-hold procedures; commission rates; credit limits, terms and invoice timing; payout thresholds, approver roles and cadence; chargeback recovery policy; hold durations; cancellation and return fee policies; OTP length/expiry/attempt limits; notification channel rules; geofence/collection-point and offer-expiry values; provider selection; **virtual-account expiry window; treatment of underpayment, overpayment and late or post-cancellation funds (refund vs hold vs credit); whether cancelled/failed deliveries auto-refund; sender pickup confirmation mechanism; refund eligibility and automatic-refund rules; handling of a delivery exception after custody is taken.** Deferred until after the first journey: organizations, credit/invoices, earnings/commission/payouts/holds, fleet and financing, returns, partner features, offline submissions, chargeback recovery.

### 9.6 Approved decisions followed

Single mobile app; separate customer/staff role sources; one organization with multiple capabilities; Routely-appointed first admin; bounded delegation and separate approval for sensitive grants; Agent narrowing only; business activation by assigned Agent vs Rider/Owner final Admin; legal ownership, assignment and arrangement separate; one parcel per delivery; at most one non-terminal journey per parcel; custody only through transfers; offline submissions untrusted; guest access, grant and verification separate; commission before allocation; bilateral exact-version acceptance; exactly-one ledger source; payment XOR target; single availability formula; no COD; both payer arrangements in the first release with separate payment gates; refunds with first live payments; synchronous completion without `ProofPending`.

**Reminder:** this is a design document. No database object, migration, policy or function has been created.

