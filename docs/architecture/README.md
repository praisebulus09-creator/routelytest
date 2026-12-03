# Architecture

Architecture decisions and system boundaries will be documented here.

## Backend architecture proposal

The proposed Routely backend architecture and product requirements—including the threat model,
tenant and authorization model, data model, financial integrity, reliability, disaster recovery,
implementation roadmap, and open decisions—are documented in
[backend-security-architecture.md](./backend-security-architecture.md). It distinguishes approved
business requirements from proposed, unimplemented controls and unresolved decisions.

## Maps provider evaluation

[maps-provider-evaluation.md](./maps-provider-evaluation.md) records Google Maps as a conditional
candidate only. It is not an approved production provider; the applicable agreement, legal and
privacy review, Nigeria field tests, cost controls, content restrictions, and explicit production
approval remain open gates.

## Public application entry

`apps/entry` owns the shared first-launch experience for Customer, Rider, Motorcycle Owner, and
Agent and is the single Expo mobile application. Its authentication, account, and role-aware
workspace routes remain inside Entry; role selection never opens a separate app or grants access.
Admin, Operations, and Logistics Partner are excluded from public role selection.

The entry app persists only a selected experience and introductory-onboarding completion. These
preferences are not account membership, authentication, verification, approval, or permission data.
Entry restores its Supabase session and loads the M002 profile and access commands before rendering
protected workspaces. The complete M001/M002/M003 database-security workflow, including the
verified-phone follow-up and M003 concurrency tests, passed on PostgreSQL 17.12 in
[run 47004077497](https://github.com/praisebulus09-creator/routelytest/actions/runs/47004077497)
for commit `291a8190a52cec1dd996c19fcc3dceace1ada21c`. This is isolated CI evidence only; hosted
migration state is unknown. Workspace routes require server-returned active membership. The
customer workspace reads M003-scoped delivery history and events and can request an M004 quotation.
M004 currently returns a clear unavailable reason because no admin pricing values or approved
route-distance source are configured; it does not persist entered addresses or parcel descriptions.
Booking, address writes, dispatch assignment, payments, custody mutations, and administrative UI
actions remain unavailable until their secure backend workflows exist.

The Customer, Rider, Owner, and Agent workspaces remain in the repository as legacy development
previews and source material; Entry no longer hands users off to those applications.
