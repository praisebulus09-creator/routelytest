# First-launch experience

## Route flow

1. `/` renders the animated Routely splash on app launch. Main screens wait for app configuration,
   Poppins, saved experience preferences, and the brand entrance to finish.
2. On first launch, three general introduction slides cover Riders, Senders, and Motorcycle Owners.
   The current slide is saved so an interrupted introduction resumes where it stopped.
3. Completing the slides opens the existing general Routely welcome screen. Get started opens
   `/select-experience`.
4. Selecting Customer, Rider, Owner, or Agent stores a local preference only. Signed-out users
   continue to the shared `/login/[role]` screen; an authenticated user can open only a workspace
   for which M002 returns an active membership.
5. Registration verifies a phone through Supabase Auth OTP. M002 provisions Customer membership
   during Auth identity synchronization. After the authenticated profile and access are loaded,
   Rider or Owner can submit a request to M002; the response remains pending until separately
   approved. The forward request migration checks the current Auth phone and `phone_confirmed_at`
   server-side; OTP verification or a client-side check is not authorization. That migration and its
   SQL test passed in the PostgreSQL 17.12 database-security workflow. The verification read and
   request insert are not serialized against a concurrent Auth phone change. OTP verification and
   a membership request do not grant approval or staff permissions.
6. First-launch introductions, authentication, and account onboarding are separate states. Completing
   an introduction does not imply that account onboarding or verification is complete.

## Browser testing

The Entry account login has no test-mode bypass. Development preview routes remain separate
from `/account` and `/workspace/[role]`; they are not used as authenticated or authorized app
experiences. No test credential, simulated account, or sample delivery grants access.

## Combined Android demo

The separate `Routely Demo` Android build (`com.routely.demo`) combines the four dashboard
previews in one app. Set `ROUTELY_DEMO_APK=1` when generating and building its Android project.
On Windows, set `EXPO_NO_METRO_WORKSPACE_ROOT=1` for the Gradle build so Metro resolves the
pnpm workspace entry point correctly; Entry's Metro configuration still watches the workspace.
The demo has its own app ID and URL scheme, does not initialize Supabase, and accepts any
phone/email and password (including empty fields) for preview only. It never authenticates or
grants permissions; do not enter real credentials. Use the banner to switch experiences.
Customer and Rider dashboard actions open their existing preview screens inside Entry; Agent task
navigation remains local. Example orders, requests, prices and Rider or Owner figures are not live
data. Booking, dispatch acceptance, delivery actions and payments remain disconnected.
This is not a production build or a substitute for server-side authentication and authorization.

The root `codemagic.yaml` builds this demo from the committed Entry Android project and publishes
the release APK as a build artifact. The release variant currently uses the checked-in debug
signing configuration and is for testing only, not production distribution. It requires the
workspace packages and dashboard source files even though it builds only the Entry application.

## Boundaries

- Entry preferences are selection/progress only; they do not represent account identity, role
  membership, authentication, verification, approval, permission, or operational eligibility.
- Entry restores its Supabase session at startup. A signed-in session is not sufficient for a
  workspace: account profile and access must load from `get_my_profile()` and `get_my_access()`.
- Login supports the existing phone/email password helper. Registration requests and verifies an
  OTP through Supabase Auth. The current registration flow collects only a phone number; profile
  completion and email verification are not implemented.
- M002 creates the Customer membership during Auth identity synchronization. Selecting Rider or
  Motorcycle Owner does not grant membership. The role-request RPC now checks the authenticated
  user's current `auth.users.phone` and `phone_confirmed_at` server-side before creating either
  pending request; the client contact check is UX only. This forward migration and its SQL suite
  passed in the M001–M004 PostgreSQL 17.12 workflow run 47014533268. The Auth verification check is not serialized against
  a simultaneous phone update. Only active memberships returned by M002 open those workspace
  foundations.
- No request-specific gateway rate limit is established in the repository. Gateway-level throttling
  remains a separate operational follow-up; database uniqueness continues to prevent duplicate live
  membership requests without discarding rejected or revoked history.
- `get_my_access()` exposes approved and pending role codes, not rejected or suspended membership
  history. Entry reports only the states the function returns and does not infer a rejection.
- Agent account access is controlled by operations. Selecting Agent never provisions an account.
- An Agent workspace shell is available only when M002 returns an active Agent staff membership;
  it exposes no operational controls or permissions. Admin, Operations, and Partner access are not
  exposed through public role selection.
- Dashboard preview links open local development previews only, not authorized account access.
- Customer quotation requests use the M004 RPC and currently return an unavailable reason because
  approved pricing values and a trusted route-distance source are not configured. No price is
  fabricated and address or parcel inputs are not persisted. M005 adds a customer
  booking-availability check that fails closed while address persistence is disabled, and supports
  cancellation only for an owned `Scheduled`/`Searching` delivery with no assignment history or
  custody state.
  Riders can view assigned delivery history through M003 scoped reads; offer acceptance and delivery
  execution remain unavailable. Payments, pickup, custody, recipient completion, returns, tracking,
  and settlements remain gated.

## Persistence

The app stores `selectedExperience`, `completedIntroExperiences`, the current general introduction
slide, and its last completion time. The weekly reminder uses the device clock and is local to the
Entry app and browser/device, not synchronized or tracked per account. Native storage uses Expo
SecureStore; web preview uses browser local storage. Existing preferences without general introduction
fields remain valid and show the new introduction. Corrupt or unreadable preferences produce an
explicit startup error with retry and clear-preferences recovery actions; save failures are displayed
on the introduction screen.
