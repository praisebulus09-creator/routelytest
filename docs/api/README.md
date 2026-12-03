# API contracts

## M003 delivery reads

Entry's customer workspace uses the authenticated Supabase client and these M003 RPCs:

- `public.get_my_deliveries()` returns the caller's authorized deliveries with `delivery_id`,
  current `status`, `is_terminal`, and server-created `created_at`.
- `public.get_my_delivery_events(p_delivery_id)` returns authorized event milestones with their
  sequence, event type, status change, and server-recorded timestamp.

The database derives the actor from the verified Supabase session and enforces active membership
and delivery ownership. The client does not supply an actor ID. The API validates both RPC response
shapes and confirms that the authenticated user and access token remain unchanged across each read;
results from a changed session are discarded. Database errors are replaced with user-safe messages.
See the [M003 migration](../../supabase/migrations/20261202150000_m003_dispatch_foundation.sql)
and [M003 SQL verification](../../supabase/tests/m003_dispatch_verification.sql) for the enforced
authorization boundary.

These are read-only contracts. M003 does not provide a customer booking command, address storage,
or dispatch mutation.

## M004 customer quotations

Entry requests a quotation through `public.request_my_quotation(text,text,text,text)` and retrieves
an issued snapshot through `public.get_my_quotation(uuid)`. The caller identity is derived from the
verified Supabase Auth subject; the client supplies no actor ID, price, currency, fee, or distance.
The API validates both responses and rejects them if the authenticated profile or access token
changes during the request.

The request RPC currently returns `pricing_not_configured` or `distance_source_unavailable`. No
pricing values are seeded and no route-distance provider is approved or configured, so the customer
flow deliberately displays no price. The RPC accepts pickup, destination, parcel description, and
an idempotency key only to check capability and input validity; it does not persist them in Routely
tables or audit records. The internal quotation issuer accepts distance only on its ungranted
server-side function boundary and uses a versioned NGN rule, HMAC idempotency fingerprint, immutable
snapshot, expiry/supersession validation, and the M002 audit/outbox writer.

`public.admin_publish_delivery_pricing_rule(...)` is authenticated-only and independently requires
the current active administrator permission `pricing.manage`, verified contact, and active account.
Publication and version closure are audited atomically. No Admin UI is included yet, and no quote is
usable for booking. Address persistence, delivery creation, dispatch, rider assignment, payments,
custody, and location tracking remain unavailable.

## Shared client API

`@routely/api` exports `loadMyDeliveries`, `loadMyDeliveryEvents`, `requestMyQuotation`, and
`loadMyQuotation`, along with validated delivery and quotation types. RPC names are centralized in
`@routely/database`; response parsers live in `@routely/validation`. Do not add a booking command
until its server-side authorization, address-persistence, and idempotency design is reviewed.
