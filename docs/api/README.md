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

These are read-only contracts from M003. M005 adds the customer cancellation and booking-availability
commands described below; neither grants direct table writes.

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

## M005 delivery execution boundary

`public.request_my_delivery_booking(uuid,text)` accepts a quotation ID and retry key, derives the
actor from `auth.uid()`, verifies active Customer access and quotation ownership, then checks expiry
and supersession. A valid quotation returns the typed `address_persistence_unavailable` result:
M005 does not create an idempotency row, parcel, delivery, or address. Expired and superseded quotes
return their own unavailable reason; another customer's quotation is denied without exposing it.

`public.cancel_my_delivery(uuid,text)` permits only the caller's `Scheduled` or `Searching` delivery
with no assignment history or custody state. It uses a caller-scoped M001 idempotency record and
locks the record and delivery under `READ COMMITTED`. The M003 status/event/audit triggers write the
status transition and audit evidence in the same transaction. Replaying a matching key returns the
original cancellation result; using that key for another delivery is rejected. M005 also serializes
assignment insertion on the delivery row and rejects assignment to a delivery that is no longer
`Searching`. Initial custody-state insertion locks the parcel's nonterminal delivery (or latest
historical delivery if none is active) and rejects initialization if it has been cancelled,
serializing the insert against cancellation without exposing a custody write API. Customer API calls
remain bound to the current session and validate the response including the delivery ID before
presenting success.

Entry shows assigned delivery history to Riders using the existing M003 scoped read RPCs, but exposes
no offer acceptance or delivery-state controls. `dispatch.manage` is registered as sensitive and
non-delegable but is not mapped to any role. Operations authorization, dispatch/assignment commands,
and Rider eligibility remain gated; adding an Admin or Operations UI does not create permission.
Payment, pickup, handover, recipient completion, return, and location operations are not enabled.

## Shared client API

`@routely/api` exports `loadMyDeliveries`, `loadMyDeliveryEvents`, `requestMyQuotation`,
`loadMyQuotation`, `requestMyDeliveryBooking`, and `cancelMyDelivery`, along with validated delivery,
quotation, booking-availability, and cancellation types. RPC names are centralized in
`@routely/database`; response parsers live in `@routely/validation`. Booking remains fail-closed
until address persistence and its privacy/security requirements are approved.
