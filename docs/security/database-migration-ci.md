# Database migration security CI

Historical evidence: GitHub Actions run `47014533268` for commit `fac4c03960aeb09f21de48ed10bd61413aad83c2` passed the M001–M004 SQL suites, M003/M004 separate-session concurrency tests, and the complete migration chain on PostgreSQL 17.12. The current M005 migration, SQL suite, and concurrency runner have not yet executed on PostgreSQL. Repository and CI evidence do not establish whether any migration has been applied to a hosted project.

## What it does

`.github/workflows/database-security.yml` runs on pull requests and pushes that change
`supabase/migrations/**`, `supabase/tests/**`, `supabase/config.toml` or the workflow itself.

1. Refuses to run if any hosted-project setting is present (access token, database password,
   project id, service-role key, `DATABASE_URL`, or link state in `supabase/.temp`), or if `LOCAL_DB_URL`
   is anything other than the fixed `postgresql://postgres:postgres@127.0.0.1:54322/postgres`.
2. Installs the pinned Supabase CLI (`supabase@3.4.0` from npm) on the GitHub runner, then fails clearly if
   `psql` is unavailable (`psql --version` is printed).
3. Runs `supabase start`, which creates a disposable local stack in Docker and applies
   `supabase/migrations` in filename order. The CLI bundles the PostgreSQL image
   `supabase/postgres:17.12.0.002` (read from the v3.4.0 source; `[db] major_version = 17` selects it).
4. Checks the server reports PostgreSQL 17.12. The workflow verifies exact applied migration versions at the
   M001, M002, M003, and M004 snapshots, then checks all migration files against the complete chain before M005 tests.
   (No server-address diagnostic is used: the address the server sees behind Docker port forwarding does not prove
   locality; locality comes from the fixed URL above.)
5. Runs `supabase/tests/m001_foundation_verification.sql` with `routely.verify_mode=supabase`
   through `psql` (`ON_ERROR_STOP=1`) against `127.0.0.1:54322`. Any SQL error or failed assertion fails the job.
6. Evaluates the machine-readable results. The test prints `ROUTELY_CHECK|<id>|PASS` for every check. The workflow
   requires exactly one PASS line for each id in its `required` list, fails on any other status (for example `SKIP`),
   on any unexpected id, and on any `SKIPPED` / `FAILED` notice. In `supabase` mode the test raises instead of
   skipping, so a skipped check can only appear as a failure. The `required` list in the workflow and the
   `pg_temp.check_result` calls in the SQL must be changed together.
7. Runs `supabase/tests/m002_security_verification.sql` the same way (its own log, its own `required` list of 21
   `m002_*` ids, including `m002_verified_phone_role_requests`, and the same PASS/SKIP/unexpected-id rules).
   Since `supabase start` applies migration files in filename order, this test runs after M001, M002, and the
   `20261201123000_m002_verified_phone_role_requests.sql` follow-up have all been applied. See "M002 verification"
   below.
8. Resets to the M003-only snapshot (`20261202150000`), checks that exactly M001, M002, the verified-phone
   follow-up, and M003 are applied, then runs the M003 dispatch SQL and separate-session concurrency suites.
9. Resets to the M004 snapshot, confirms its exact migration versions, then runs the M004 quotation SQL and
   separate-session concurrency suites. These cover RLS/grant denial, admin authorization, audit atomicity,
   price/version/expiry checks, duplicate idempotency, and concurrent membership revocation.
10. Resets to the complete M005 migration chain, confirms every migration file is applied in order, and runs
    M005 authorization/booking/cancellation verification plus separate-session cancellation and booking
    concurrency tests. Each runner requires exactly one PASS line per expected check and rejects unexpected results.
11. Always stops and removes the local stack (`supabase stop --no-backup`).

The verification includes a check that every function in `core`, `fleet`, `dispatch`, `finance`, `ops`,
`audit` and `private` is not executable by PUBLIC, `anon`, `authenticated` or `service_role`. There is no
exception list; an approved grant needs a reviewed change to the test. A missing platform role fails.
Four negative tests (`neg_function_exec_public`, `_anon`, `_authenticated`, `_service_role`) create a probe function,
grant EXECUTE explicitly to each grantee and assert that the same detector
(`pg_temp.routely_function_exec_offenders`) reports it. The probe is created inside a sub-transaction that is
rolled back, and the whole file also ends in `rollback`. Negative tests for the public-schema ACL and for schema
ownership also fail (rather than skip) in `supabase` mode if the session lacks the privileges to run them.

## Local-only guarantee

- The workflow uses no `secrets`, no project reference and no remote URL.
- Only `supabase start` and `supabase stop` are run. `supabase link` and `supabase db push` are never used.
- The database URL is fixed to the loopback address of the local container.

## What it does not prove

- It does not inspect the hosted production database. Production may differ: default privileges,
  roles, extensions, platform upgrades and any manual changes. Use the read-only Part 1 and Part 2
  diagnostics for production, outside this workflow.
- It does not test the hosted connection path (CLI against the remote project, poolers, the dashboard).
- It proves the migrations apply to the bundled image, not to the exact production image build.
- Behaviour of the verification's `SET ROLE` section and the negative tests for `anon`, `authenticated` and
  `service_role` was verified for M001 by run `46260748274`; baseline M002 role tests also passed in run
  `46276853625` (the schema-owner negative test uses a temporary `GRANT ... WITH SET TRUE`, reverted and asserted via
  `pg_auth_members`). The later full workflow run `47004077497` also verified the phone follow-up, M003 SQL, and M003
  concurrency tests. Because skips fail in `supabase` mode, an environment difference shows up as a failed job, not a
  silent pass.
- It does not apply migrations to production.
- The M004 checks are present in the current worktree but have no runtime result until this exact
  migration/test revision completes the workflow on PostgreSQL 17.12.

## M002 verification

`supabase/tests/m002_security_verification.sql` runs in `supabase` mode only (M002 depends on Supabase Auth), in one
transaction that is rolled back. It simulates callers with `SET LOCAL ROLE` plus `request.jwt.claims`; every simulated
call carries forged `administrator` role claims to prove claims confer nothing. Required ids:

| Id | What it proves |
| --- | --- |
| `m002_mode_supabase` | supabase mode, platform roles present, owner is `postgres` |
| `m002_objects_rls` | 15 tables: RLS enabled and forced, owner-only ACLs, no column grants, no policies, no views, two Auth triggers, seed catalogue |
| `m002_function_exec_all_grantees` | no function in the seven schemas is executable by PUBLIC, `anon`, `authenticated`, `service_role` or the four workers; the 14 public commands are executable by `authenticated` only |
| `m002_function_definer_inventory` | exactly one SECURITY DEFINER function exists in the non-public Routely schemas (the Auth trigger); the test separately checks empty `search_path` on private functions. The 14 intended public account commands are SECURITY DEFINER and are checked by the separate public-command and ACL assertions. |
| `m002_neg_function_exec_detected`, `m002_neg_search_path_detected` | the detectors flag a PUBLIC/explicit grant, a definer without `search_path`, and an unexpected definer |
| `m002_signup_profile` | profile and approved Customer membership from trusted signup; no Rider/Owner/staff; anonymous users get no profile; duplicate profile and orphan profile rejected |
| `m002_contacts` | normalisation, verified-contact uniqueness, verification sync, replacement history, in-place edits refused, invalid values never mirrored, no contact values in audit |
| `m002_bootstrap` | bootstrap denied to client, service and worker roles, validated inputs, succeeds once, rerun and second record refused, record immutable, operator-attributed audit |
| `m002_cross_account` | callers see and change only their own profile; forged claims confer nothing |
| `m002_role_selection` | a stored or requested preference never grants a role |
| `m002_role_lifecycle` | pending/rejected/suspended/revoked/expired grant nothing; no self-approval (command and trigger); invalid transitions refused; audit and events written |
| `m002_verified_phone_role_requests` | verified phone allows Rider and Motorcycle Owner requests; unverified/missing phone, email-only verification, forged metadata, missing identity, inactive profile, and unsupported roles are rejected; duplicate pending and approved membership do not create new requests; rejected/revoked history remains; authenticated-only EXECUTE, owner/definer/search-path/column-privilege checks, no client Auth access, and transactional/minimal audit-event assertions |
| `m002_account_status` | suspension removes all roles and staff authority; only authorised staff change status; events append-only |
| `m002_staff_authorization` | self-grant, unauthorised grant, Agent membership, second-approver rules, delegation limit, non-platform scope, expired mapping, unverified contact, revocation, last-administrator guard |
| `m002_audit_integrity` | append-only audit, gap-free sequence, one export row per audit row, cursor monotonic, a failed audit write rolls back the domain change |
| `m002_auth_deletion` | an Auth user with a profile cannot be hard-deleted |
| `m002_reference_access` | narrow reference functions work for `authenticated` and are denied to `anon`/`service_role`; reference tables stay closed |
| `m002_default_privileges` | new tables and sequences in `core`/`audit` grant nothing; no default ACLs for these schemas |
| `m002_rls_role_tests` | all seven roles: every operation denied without grants; with every privilege granted, forced RLS shows and changes no row (only BYPASSRLS `service_role` sees rows) |
| `m002_verification_complete` | end marker |

Not covered (and why): worker-role grants (none exist in M002); concurrency of the last-administrator guard (single
session); concurrency between the follow-up's Auth phone-verification read and membership insertion; the Auth trigger
under the real GoTrue service (the test inserts into `auth.users` directly); real signed Auth/PostgREST integration;
the independent audit sink (not implemented). Guard branches that the current catalogue cannot reach through the
public commands (for example suspending a last administrator by a non-administrator) are defence in depth and are
not exercised. The complete 21-check M002 suite, including `m002_verified_phone_role_requests`, passed as part of
historical workflow run `47004077497`. Its SQL run does not resolve the concurrent Auth phone-verification read and
membership-insertion limitation.

## M002 rollback and production recovery

M002 creates data that cannot be dropped safely once real accounts exist: profiles, memberships, bootstrap record and
audit rows. Reversal is therefore permitted only before any hosted use and only when read-only checks show: no rows
in `core.profiles`, `core.internal_staff_memberships`, `core.admin_bootstrap_records` or `audit.audit_logs`; no later
migration references these tables; and the two `auth.users` triggers are the only Routely objects on `auth`.
Otherwise restore from the recorded backup/PITR point or correct forward. Dropping the Auth triggers stops profile
creation for new sign-ups, so recovery must not leave them disabled. After a bootstrap has been performed in
production there is no automated way to repeat it; recovery from a lost administrator is an operator decision
(see `docs/security/first-administrator-bootstrap.md`).

The verified-phone follow-up replaces only `public.request_role_membership(text)` and adds no table or data
backfill. It has no automatic down migration. Do not edit an applied migration or revert to a function that permits
unverified role requests; use a reviewed forward correction or the documented backup/PITR recovery procedure.
Its preflight checks the existing function owner's `auth` schema usage and SELECT access to `auth.users.id`,
`phone`, and `phone_confirmed_at` and does not add Auth-table grants. The verification query and request insertion
are not serialized against a concurrent phone-verification update. A disposable CI pass would not prove real
GoTrue/PostgREST behavior or resolve the concurrency limitation; separate PostgreSQL 17 concurrent-session and
Auth integration tests remain required.

## M004 quotation verification

The M004 tests run at the M004-only snapshot on the pinned local PostgreSQL 17.12 stack. The SQL suite checks owner/RLS/grants, empty-search-path SECURITY DEFINER
boundaries, active administrator authorization, no seeded prices, fail-closed customer responses,
NGN kobo rounding, HMAC idempotency, immutable snapshots, customer ownership, quote expiry and
supersession, and transactional coupling to the M002 audit/export outbox. A test-only failing outbox
trigger verifies rollback of the quotation, audit row, and idempotency record.

The separate-session runner must observe PostgreSQL lock waits before it reports success: identical
concurrent keys return one quotation ID and one quote row; a concurrent customer-membership revocation
blocks the issuance transaction and causes the stale authorization attempt to fail with SQLSTATE
`42501`. These are required tests, not evidence that they have passed. Even a successful local CI run
does not approve a maps vendor, create pricing configuration, test hosted Supabase, or enable booking.

## M005 delivery execution verification

The M005 suite runs only after the complete M001–M005 chain. It checks the authenticated-only,
owner-owned empty-search-path booking/cancellation RPC boundaries; confirms `dispatch.manage` is
unmapped; verifies cross-customer denial, quotation ownership/expiry/supersession, and that booking
creates no delivery while address persistence is gated; and checks customer cancellation, event/audit
atomicity, idempotent replay, and transition-order denial. Its separate-session runner observes actual
lock waits while two callers replay a cancellation key and while concurrent booking checks are blocked
on the quote row; it requires one cancellation event and no delivery creation. Assignment, dispatch,
custody, payment, recipient verification, and revocation races remain gated and are not represented as
passed M005 behavior. This suite is pending execution until the current M005 revision runs in CI.

## M001 transaction behaviour

The M001 file has no explicit `BEGIN`/`COMMIT`. In the pinned Supabase CLI v3.4.0
(`apps/cli/src/command-internal/migration-apply.ts` at that tag, `execMigrationBatch`), a file's statements are
batched in an implicit transaction together with the `supabase_migrations.schema_migrations` insert, so the body
and its history row commit or roll back together. Only statements that cannot run in a transaction
(`CREATE INDEX CONCURRENTLY`, `VACUUM`, `ALTER SYSTEM`, `CLUSTER`, and similar) run standalone; M001 has none.
A file starting `-- pg-delta: transaction=false` runs statement by statement. Re-verify this against the exact
release whenever the pinned CLI version changes. Plain `psql` is not atomic without `--single-transaction`.

## M001 rollback and production recovery

Failed apply: nothing is left behind (see above), and the ownership guard aborts without changes if a Routely
schema is owned by another role.

Before applying to a hosted project (requires explicit approval):

1. Take a verified backup or PITR restore point and record its timestamp (architecture §11.3). Confirm the
   plan's PITR coverage and that a restore into an isolated project has been rehearsed.
2. Confirm the migration runs as `postgres`, and run the read-only diagnostics (Part 1 and Part 2) for default
   privileges, existing schemas and roles with these names, and grants on the Routely schemas.
3. Apply through the reviewed pipeline only; never edit an already applied migration file.

Manual reversal after a successful apply is permitted only when all of these dependency checks pass (read-only
catalog queries):

- No objects other than M001's six tables and two functions exist in the seven Routely schemas
  (`pg_class`, `pg_proc`, `pg_depend`), and no foreign key, view, policy or trigger outside M001 references them.
- `ops.outbox_events` and `ops.idempotency_records` are empty, and the catalogues hold only the M001 seed rows.
- No grants reference the four worker roles (`pg_auth_members`, `pg_default_acl`, table/function/schema ACLs), they
  own no objects, and no login credentials were attached to them.
- No later migration exists in `supabase_migrations.schema_migrations`.

If any check fails, do not drop anything: restore from the recorded restore point or correct forward with a new
migration. After recovery, re-run the verification suite against the restored database.

## Function EXECUTE strategy

New functions receive `EXECUTE` for `PUBLIC` by a built-in PostgreSQL default that `IN SCHEMA` default privileges
cannot remove. Routely therefore requires every Routely function to carry an explicit `REVOKE ... FROM PUBLIC`
in its migration, with `EXECUTE` granted only to explicitly authorized roles when direct invocation is required
(trigger-only functions, such as M001's two helpers, may intentionally have no direct grant), plus
no client or worker `USAGE` on Routely schemas, and this suite's detector as the CI control.

Exact current coverage: the general detector tests `PUBLIC`, `anon`, `authenticated` and `service_role` only, with a
negative test for each (M001), and M002's detector additionally asserts, for every function in the seven schemas and
the 14 public commands, that none of the four worker roles can execute them. Workers still hold no grants anywhere, so
this proves absence only. Verifying exactly which functions each worker role can and cannot execute is a requirement of the
migration that introduces those grants (proposed M008, not approved). No global
`ALTER DEFAULT PRIVILEGES` (without `IN SCHEMA`) is used because it would also affect Supabase-managed and
`public` objects; it needs a separate reviewed impact assessment (M010).

## Known open items

- GitHub Actions are pinned to full commit SHAs (`actions/checkout` v4.3.1, `actions/setup-node` v4.4.0); update
  them deliberately after review.
- The CLI-printed version format and `psql` availability on `ubuntu-24.04` are verified only by the workflow's own
  checks, which fail clearly if wrong.
- Production default-privilege finding D1 (global defaults of `postgres`) is not resolved by this workflow.
  The local stack may reveal the same defaults; a failure there is a real finding, not a CI fault.
