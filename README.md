# Routely Monorepo

Routely is a TypeScript monorepo for a managed motorcycle dispatch and logistics ecosystem.

## Foundation stack

- pnpm workspaces
- Turborepo
- TypeScript
- Expo and React Native for mobile applications
- Expo Web for browser previews of mobile applications
- Next.js for web applications
- Supabase for authentication, PostgreSQL, storage, and realtime infrastructure
- ESLint and Prettier

## Repository layout

- `apps/entry` - central public first-launch experience for Customer, Rider, Owner, and Agent
- `apps/customer` - legacy Expo customer development/source preview
- `apps/rider` - legacy Expo rider development/source preview
- `apps/owner` - legacy Expo motorcycle-owner development/source preview
- `apps/agent` - legacy Expo field-operations development/source preview
- `apps/admin` - Next.js operations and platform administration app
- `apps/partner` - Next.js logistics and fleet partner app
- `packages/*` - shared, platform-neutral, or platform-specific foundations
- `supabase/` - migrations, functions, seed data, and policies
- `docs/` - architecture and product documentation
- `scripts/` - repeatable development utilities
- `tests/` - cross-workspace test assets

## Windows setup

Routely requires Node.js 20.19 or newer and Git for Windows.

### 1. Install Node.js

Install Node.js using one of these approaches:

- Download the Windows installer from https://nodejs.org/
- Use `winget install OpenJS.NodeJS.LTS`
- Use a Windows version manager such as nvm-windows

Restart the terminal after installation.

### 2. Enable pnpm

pnpm is declared in `package.json` through `packageManager`. Install it with Corepack when available:

```powershell
corepack enable
corepack prepare pnpm@10.17.1 --activate
pnpm --version
```

If Corepack is unavailable, install pnpm globally:

```powershell
npm install --global pnpm@10.17.1
pnpm --version
```

### 3. Install dependencies

From the repository root:

```powershell
pnpm install
```

### 4. Configure environment variables

Copy `.env.example` to `.env` and replace placeholders locally:

```powershell
Copy-Item .env.example .env
```

Do not commit `.env`. Never place service-role credentials in browser or Expo client configuration.

### 5. Start a browser preview

Each application can be started independently from the repository root. Run one command in a
PowerShell terminal; the browser apps do not require Android Studio, an emulator, or mobile SDKs.

```powershell
pnpm preview:entry
pnpm preview:customer
pnpm preview:rider
pnpm preview:owner
pnpm preview:agent
pnpm preview:admin
pnpm preview:partner
```

The entry preview uses port `8080`. Customer, Rider, Owner, and Agent previews use ports `8081`
through `8084`, respectively.
The Next.js previews use `http://localhost:3000` (admin) and `http://localhost:3001` (partner).
Stop a running preview with `Ctrl+C`.

`apps/entry` is the central mobile app: login, phone verification, account status, and role-aware
workspace navigation remain in that app. Selecting an experience is a local preference only.
Customer, Rider, Owner, and Agent app workspaces remain available as development/source previews;
Entry does not hand users off to them. Admin, Operations, and Partner access are not public roles.
Profile and role access are loaded from the existing M002 functions. Business features remain
unavailable until their secure backend workflows are implemented.

The Rider app includes a phone-number authentication foundation. Live SMS requires the Rider
Supabase public URL and anon key in `apps/rider/.env.local`, plus phone authentication and an SMS
provider configured in the Supabase project. Without those settings, the app clearly reports that
no code was sent. Account registration, profile lookup, role membership, and operational approval
remain separate server-backed work.

### 6. Run workspace checks

```powershell
pnpm format:check
pnpm lint
pnpm typecheck
pnpm build
```

The root `pnpm build` builds shared packages, exports Expo web apps, and builds Next.js
applications. Native mobile builds are outside this browser-first setup.

## Supabase setup

Supabase CLI configuration and project linking are intentionally not initialized here. No project
credentials or fake secrets are included.

For Entry phone/password authentication and OTP registration:

1. Copy `apps/entry/.env.example` to `apps/entry/.env.local`.
2. Set `EXPO_PUBLIC_SUPABASE_URL` and `EXPO_PUBLIC_SUPABASE_ANON_KEY`. The key must be a Supabase
   publishable key or legacy anon key; both are public client credentials. Never put a secret key,
   service-role key or database password in Expo configuration.
3. Enable the Supabase Auth phone provider and configure SMS delivery for OTP registration. If
   using email/password sign-in, configure the email provider and its confirmation/SMTP requirements.
4. Restart Expo after changing `.env.local`; this file is ignored by Git.

The Entry app remains launchable without these values and shows a recoverable configuration message.
Real profile and access requests also require a compatible M001/M002 database schema. The verified-phone
follow-up migration and its additional SQL test have not been runtime-verified; do not treat them as
validated by the historical CI run or apply them to a hosted project as part of local setup.

After authentication, Entry loads profile and access from the M002 `get_my_profile()` and
`get_my_access()` functions. Phone verification or role selection alone does not authorize Rider,
Owner, Agent, Admin, Operations, or Partner activity. Booking, dispatch, payments, custody, and
approval operations remain unavailable.

The repository includes M001, M002, and a forward migration that requires a currently verified Auth
phone for Rider and Motorcycle Owner membership requests. Historical isolated CI run
`46276853625` at commit `1de1ac6f1bf59bf200c338bf897e330e721db3dd` passed the M001 and baseline M002
SQL suites on PostgreSQL 17.12 with Supabase CLI 3.4.0; the M002 suite had 20 checks. The current
M002 test and workflow define 21 required checks. The phone-specific check and
`20261201123000_m002_verified_phone_role_requests.sql` were not part of that run and remain
unverified by PostgreSQL runtime execution. The phone check and membership insertion are not
serialized against a concurrent Auth phone change. Repository and CI evidence do not establish
whether these migrations have been applied to a hosted project.

Install the Supabase CLI and initialize/link a real project separately when backend work is approved.
