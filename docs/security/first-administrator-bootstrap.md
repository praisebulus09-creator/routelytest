# First administrator bootstrap (operator procedure)

Status: implemented in migration M002. The `m002_bootstrap` SQL test exercised the bootstrap function in historical isolated CI run `46276853625`; this verifies the test scenario, not that a real operator bootstrap was performed. Repository and CI evidence do not establish whether a hosted bootstrap has occurred. Do not treat the CI test as approval to bootstrap a hosted project; follow the required explicit production approval and operator procedure.

## Principles

- There is no client-accessible endpoint, API route, RPC or UI for bootstrap. `private.bootstrap_first_administrator` has no grants to `anon`, `authenticated`, `service_role` or any worker role, and `private` is not exposed.
- It runs only when `current_user` owns schema `core` (the migration owner, `postgres`), over a direct operator database connection.
- It succeeds **exactly once, ever**. `core.admin_bootstrap_records` has a unique `((true))` index and is immutable; a second call fails whether or not the first administrator is still valid.
- The target must already be an active Routely profile (a person who signed up through Supabase Auth) with a verified phone or email contact point.
- The operator identifier, an authorization reference and a reason are **caller-asserted text, not verified identity**. Only `session_user` and `current_user` are established by the database, and they name a database role (normally the shared `postgres` owner), not a person. Genuine operator identity and approval therefore rest on the external controlled procedure below (named operator, written approval retained outside the database, an individually attributable session in the hosting provider's access log). The audit event has actor kind `operator` and labels these fields as unverified.
- Organization administration (customer organizations) is unrelated and cannot create or confirm Routely internal staff.

## Preconditions (operator checklist)

1. M002 is applied through the reviewed pipeline, with a verified backup/PITR point recorded.
2. The future administrator has signed up and verified a contact point through normal Auth flows; obtain their `auth.users.id` out of band and confirm it against `core.profiles` (read-only).
3. A written approval exists (reference id) naming the person and the operator.
4. The connection is a direct, audited operator session (not a pooler shared with application traffic) using the owner role; credentials come from the operator's secret store and are never committed.

## Procedure

Check the signature in the migration before running; it takes the target profile id, an operator identifier, an authorization reference and a reason:

```sql
select private.bootstrap_first_administrator(
  '<profile uuid>'::uuid,
  '<operator identifier>',
  '<approval reference>',
  '<reason>'
);
```

Afterwards, read-only: confirm one row in `core.admin_bootstrap_records`, one `active` `administrator` row in `core.internal_staff_memberships` linked to it, and the matching `audit.audit_logs` entry. Revoke operator access to the owner credentials as per normal practice.

## Limitations and recovery

- A second administrator needs an approver distinct from the grantor and the grantee (`administrator` requires a second approver). A lone bootstrapped administrator therefore cannot create another administrator: the system fails closed. A quorum policy must be approved and added by a new migration before more administrators can be created.
- The last valid administrator cannot be revoked through the commands (advisory-locked guard).
- If the only administrator is lost, there is **no break-glass path**. Recovery is a reviewed operator decision (restore from backup or a new reviewed migration); do not edit `admin_bootstrap_records` or disable triggers ad hoc.
- Audit rows live in the same database as the owner role; protection against a compromised owner needs an independent write-once export sink (not yet implemented).
