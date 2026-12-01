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
protected workspaces. The baseline M002 SQL suite passed in historical isolated CI run
`46276853625` (20 M002 checks). The current 21-check suite adds
`m002_verified_phone_role_requests`; that check and its forward migration were not part of the
historical run and remain PostgreSQL-runtime-unverified. Workspace routes require server-returned
active membership. The current workspaces are non-operational foundations; booking, dispatch,
payments, custody, and administrative actions remain unavailable until their secure backend
workflows exist.

The Customer, Rider, Owner, and Agent workspaces remain in the repository as legacy development
previews and source material; Entry no longer hands users off to those applications.
