# Routely Maps Provider Evaluation

**Status:** Google Maps is a **conditional candidate, not an approved production
provider**. This document evaluates suitability; it does not authorize provider
selection, implementation, billing, API-key creation, or production use.

**Source review date:** 2026-12-01. Google terms, coverage, SKU definitions, and
prices can change. Recheck the applicable agreement, current documentation, and
actual Cloud Billing reports before any implementation or approval.
The non-EEA Service Specific Terms showed a last-modified date of 2026-11-24;
the EEA Service Specific Terms showed 2026-10-28.

## 1. Decision context

Routely needs maps and routing for customer address entry and rider delivery
journeys in Nigeria. Google is a preferred candidate for evaluation because
Nigeria appears in its two-wheeled Routes API coverage list. Country-level
coverage does not establish route quality, motorcycle suitability, safety, or
ETA accuracy in Lagos or Abuja. No local field-test results are available.

The provider decision remains unresolved. Google must not be described as
approved, production-ready, or selected. The existing provider-independent
adapter direction remains appropriate, but interface interchangeability does
not make provider content, cached results, map displays, or licenses portable.
Changing map SDKs does not make Google Routes or Places content usable with a
non-Google map. A provider change requires obtaining fresh results from the new
provider and applying that provider's own terms.

## 2. Routely authority and architecture boundary

- PostgreSQL/PostGIS and Routely-authorized records remain authoritative for
  delivery, address ownership, dispatch, rider eligibility, assignment,
  payment, custody, and delivery state.
- Provider route results, distances, ETAs, and navigation directions are
  advisory inputs only. They do not authorize dispatch, establish eligibility,
  change payment or custody, or transition delivery state.
- Do not add route-deviation penalties, automatic enforcement, or automatic
  delivery-state transitions based on provider output.
- Provider adapters may expose common geocoding, routing, rendering,
  navigation, and ETA interfaces. Keep provider-specific requests, attribution,
  and response handling inside the appropriate trusted boundary. Do not retain
  or redisplay an old provider's result as if it were the replacement
  provider's content.
- Preserve explicit unavailable, stale, and provider-error states. Do not
  fabricate a route or ETA when a provider is unavailable.

## 3. Coverage, beta status, and field evaluation

Google's Routes API country list includes Nigeria for two-wheeled vehicle
routes. Google describes two-wheel routing as beta. Its documentation requires
the applicable warning to be displayed for every two-wheel route shown to a
user; any future rider-facing route display must implement and review that
warning before release.

Coverage is not evidence that an individual route is safe or that traffic
estimates are accurate. A Nigerian field test is mandatory in both Lagos and
Abuja before production approval. The test plan must be agreed before
measurement and cover representative delivery corridors, road and weather
conditions, peak and off-peak traffic, route restrictions, connectivity loss,
reroutes, and rider feedback. Measure route feasibility/safety and ETA error
against independently recorded ground truth. Set numeric acceptance thresholds
and sample sizes before the test; this document does not invent or approve
those thresholds.

Field review must involve qualified local motorcycle riders and operations
staff. Investigate unsafe or infeasible recommendations (including restricted
roads, access, turning, road surface, and map-matching errors) before
considering aggregate ETA performance. Route output remains advisory during
testing.

## 4. Terms, display restrictions, and provider lock-in

Google's documentation says Routes API and Places API use is governed by the
customer's Google agreement and directs customers to the applicable Maps
Platform Terms and Service Specific Terms. The applicable terms depend on the
billing-account address and potentially the project integration and agreement.
Routely has not verified the applicable Google billing jurisdiction or
agreement.

- **Billing address outside the EEA:** review the [Google Maps Platform Terms
  of Service](https://cloud.google.com/maps-platform/terms) and
  [non-EEA Service Specific
  Terms](https://cloud.google.com/maps-platform/terms/maps-service-terms).
  The service-specific terms prohibit using applicable Google Maps Content from
  Routes API and Places API with a non-Google map.
- **Billing address in the EEA:** review the [EEA Terms of
  Service](https://cloud.google.com/terms/maps-platform/eea) and [EEA Service
  Specific Terms](https://cloud.google.com/terms/maps-platform/eea/maps-service-terms).
  The EEA terms define use "With any Map" and set service-specific restrictions
  that differ from the non-EEA terms. The current EEA terms prohibit using
  Places API content other than latitude, longitude, and place ID "With any
  Map"; they also prohibit using Routes API descriptions or steps "With any
  Map." The defined phrase includes displaying content on, next to, or
  visually associated with any map, including a Google map. These exceptions
  and restrictions are service- and field-specific; review the exact
  integration against the current EEA terms. Under §15.2 of the [EEA Service
  Specific Terms](https://cloud.google.com/terms/maps-platform/eea/maps-service-terms),
  Places API content other than latitude, longitude, and Place ID may only be
  used for the purposes listed in Google's [EEA Places API Permitted
  Uses](https://cloud.google.com/terms/maps-platform/eea-places-api-permitted-uses).
- The [Routes API
  policies](https://developers.google.com/maps/documentation/routes/policies)
  and [Places API
  policies](https://developers.google.com/maps/documentation/places/web-service/policies)
  separately require compliance with the applicable agreement and caching,
  attribution, and content-use rules. Terms for other Maps services must not
  be inferred from Routes or Places rules.

Until the agreement and jurisdiction are confirmed and legal review is complete,
do not combine Google-derived Routes or Places content with a non-Google map,
or assume that provider-neutral interfaces create an exception. Provider
independence means Routely can implement a compatible adapter and fetch
provider-specific results afresh; it does not mean Google's route geometry,
distance, ETA, instructions, Places content, or other response data can be
transferred to another provider or map.

## 5. Data provenance, storage, and privacy

Every coordinate or location-related value must have recorded provenance,
collection purpose, access controls, and an approved retention requirement.
Routely-generated device GPS, independently user-submitted coordinates, and
coordinates or addresses returned by Google are distinct sources. That
classification alone does not resolve privacy, consent, data-protection, or
contractual obligations. A user-selected map result or pin must be classified
according to the actual source and processing path; Google-derived values must
not silently become durable Routely location records.

| Data | Evaluation rule |
|---|---|
| Google Place IDs | Google documents Place IDs as exempt from caching restrictions, subject to the applicable terms and documentation. Do not treat the ID as permission to retain accompanying place content. |
| Google-derived latitude/longitude | Some listed services permit temporary coordinate caching for up to 30 consecutive calendar days. This is a coordinate-specific exception, not permission to retain other route or place fields. Confirm service and jurisdiction applicability. |
| Geocoding address/coordinate exception | Geocoding terms additionally describe indefinite caching of specified coordinates and address fields only for direct end-user-facing functionality of the initiating Customer Application, where the cache is not a substitute for another service call and is logically isolated to that End User, not shared across End Users. This is not a general Routely shared-record or all-Google-data exception. Its applicability to Routely is unresolved and requires legal review. |
| Route geometry and polylines | No general 30-day route-plan caching permission is established by the coordinate exception. Do not persist or reuse Google-derived route geometry unless current service-specific terms and legal review expressly permit the exact use. |
| Distance | Treat as Google Maps Content. The coordinate exception does not authorize retaining distance values. |
| ETA and duration | Treat as Google Maps Content. The coordinate exception does not authorize retaining ETA or duration values. |
| Navigation instructions and other provider content | Treat as provider-restricted content. Do not cache, export, combine, or display across providers/maps without verified permission for the exact service and use. |
| Device GPS and user-submitted coordinates | These are not automatically Google-derived merely because they are coordinates. Apply independent privacy, purpose, consent, access, security, and retention controls. Record provenance; if submitted to a Google service, also assess the resulting Google response and contractual rules. |

The [Geocoding API
policies](https://developers.google.com/maps/documentation/geocoding/policies)
and service-specific terms describe limited exceptions; they do not establish a
general retention schedule for Routely. Exact retention, legal basis, consent,
data-subject rights, deletion, residency, and legal-hold requirements remain
unresolved pending privacy and legal review. Do not infer permission to retain
route-plan fields from the coordinate exception or from proposed database
columns.

## 6. Published global pricing snapshot

The following are published global pay-as-you-go estimates in USD, retrieved
from Google's [global pricing
list](https://developers.google.com/maps/billing-and-pricing/pricing) on
2026-12-01. They show the free cap and first paid tier where listed; later
monthly tiers are progressive. They are estimates, not quotes or a prediction
of Routely's bill. Actual charges depend on billing configuration, SKU-triggering
request features, billing-account aggregation, applicable discounts, taxes,
and agreement. Reconcile estimates against Google Cloud Billing reports before
and during any test.

| Service / SKU | Published free usage cap | First paid tier | Billable event / notes |
|---|---:|---:|---|
| Routes Compute Routes Enterprise `6EBD-08E5-319A` | 1,000 | $15 / 1,000 | Successful Compute Routes requests using Enterprise features. Two-wheel routing is an Enterprise feature; only the highest applicable Routes SKU is charged per request. |
| Routes Compute Route Matrix Enterprise `CEB3-E352-A99B` | 1,000 | $15 / 1,000 | Per returned origin-destination element, not per API call. An origin count multiplied by destination count determines the number of elements. |
| Routes Compute Routes Pro `02F7-1B55-DC90` | 5,000 | $10 / 1,000 | Successful requests using Pro features, such as traffic-aware routing. A request is charged at one applicable SKU. |
| Navigation SDK Navigation Request `AF6D-A7B0-31CF` | 1,000 | $25 / 1,000 | A route request successfully processed by Google is charged by destination/waypoint count, including `NO_ROUTE_FOUND`; client-side errors, connectivity failures, and backend timeouts are not charged. Starting guidance and route changes after a destination was fetched are not additionally charged under the published SDK rules. |
| Places Autocomplete Requests `4EF4-B17C-B31A` | 10,000 | $2.83 / 1,000 | Requests without a valid completed session, abandoned sessions, invalid/expired tokens, and some termination flows. See session rules below. |
| Places Autocomplete Session Usage `EEA3-417B-DBA1` | Unlimited | No charge | Session usage SKU; session completion and terminating request determine which Autocomplete requests are billable. |
| Places Place Details Essentials `6E05-E1C3-8D85` | 10,000 | $5 / 1,000 | SKU depends on requested fields; higher-tier fields can select a higher SKU. |
| Places Place Details Essentials (IDs Only) `5C36-E272-E88F` | Unlimited | No charge | IDs-only request; its use can cause the associated Autocomplete requests to be billed per request. |
| Geocoding `BAC8-4E68-E261` | 10,000 | $5 / 1,000 | Successful billable Geocoding requests. |
| Maps SDK `6DE1-4D9C-5B67` | Unlimited | No charge | Native Maps SDK SKU as listed in the global pricing snapshot. |
| Dynamic Maps `FAF4-3B2D-51B2` | 10,000 | $7 / 1,000 | Dynamic Maps loads. |

These are not a complete Routely forecast. Add every selected API, field,
client platform, retry, matrix element, and navigation call to the forecast.
Prices and quotas can change; confirm the relevant SKU, trigger, and current
account configuration in Google's documentation and Cloud Billing reports.

### Places Autocomplete session accounting

For Places API (New), create a unique session token when the first Autocomplete
request begins; send it with subsequent Autocomplete requests and terminate
the session with Place Details or Address Validation using that token. Start a
new session after selection. Do not reuse tokens or omit them unintentionally.

An abandoned session that never terminates through Place Details or Address
Validation bills its Autocomplete requests per request. Missing, invalid,
expired, reused, or improperly terminated tokens can also result in per-request
billing. For a session ending in Place Details Essentials, the first 12
Autocomplete requests are billed as Autocomplete Requests; later requests use
the no-charge Autocomplete Session Usage SKU, and the terminating Place Details
request is billed separately. Other Place Details or Address Validation
termination paths have different SKU rules; IDs-only termination can cause
Autocomplete requests to revert to per-request billing. Use the current
[session pricing
rules](https://developers.google.com/maps/documentation/places/web-service/session-pricing)
for the exact flow.

Cost monitoring must count started, completed, abandoned, and expired
Autocomplete sessions, requests per session, selected fields, terminating
calls, and the resulting SKUs. Reconcile event estimates with billing reports;
do not assume that a session token makes all Autocomplete usage free.

## 7. Cost controls and operational safeguards

Before any paid field evaluation, approve a monthly spend ceiling and a
separate test budget. Configure per-API quotas, alerts, usage dashboards, and
an explicit exhaustion behavior that fails closed to a clear unavailable
state rather than silently switching providers or fabricating a result.
Protect server-side credentials, restrict API keys by API and application,
and keep privileged keys out of public client bundles.

Record request counts by SKU and feature, including retries, route recalculation,
returned matrix elements, navigation calls, and incomplete Autocomplete
sessions. Review billed usage and the Cloud Billing reports regularly; quotas,
price estimates, and client-side estimates alone are not proof of actual spend.
The cost ceiling, alert thresholds, quota values, and test budget remain
unapproved until explicitly set.

## 8. Required approval gates

All gates below are mandatory before a production-provider commitment:

1. Confirm the applicable Google agreement, billing-account jurisdiction,
   account/project relationship, and service-specific terms.
2. Complete legal and privacy review of content display, provider mixing,
   provenance, processing, retention, consent, residency, and user-facing
   disclosures.
3. Complete and pass safe motorcycle-routing field tests in both Lagos and
   Abuja, using pre-approved routes, protocols, sample sizes, and numeric
   safety and ETA-accuracy thresholds.
4. Approve monthly cost ceilings, API quotas, monitoring, billing
   reconciliation, alert ownership, and quota/spend exhaustion behavior.
5. Confirm that Google's Routes and Places content restrictions, attribution,
   caching, and retention rules are compatible with the intended rider and
   customer experience.
6. Obtain explicit production-provider approval from the authorized Routely
   decision-makers. Until then Google remains a conditional candidate only.

## 9. Official sources reviewed

The following official sources were reviewed on 2026-12-01. Recheck them at
decision time; this evaluation is not legal advice or a substitute for
Routely's executed agreement.

- [Two-wheeled Routes API country coverage](https://developers.google.com/maps/documentation/routes/coverage-two-wheeled)
- [Routes API route options and two-wheel beta warning](https://developers.google.com/maps/documentation/routes/route-opt)
- [Routes API policies](https://developers.google.com/maps/documentation/routes/policies)
- [Places API policies](https://developers.google.com/maps/documentation/places/web-service/policies)
- [Geocoding API policies](https://developers.google.com/maps/documentation/geocoding/policies)
- [Non-EEA Google Maps Platform Terms](https://cloud.google.com/maps-platform/terms) and [Service Specific Terms](https://cloud.google.com/maps-platform/terms/maps-service-terms)
- [EEA Google Maps Platform Terms](https://cloud.google.com/terms/maps-platform/eea) and [EEA Service Specific Terms](https://cloud.google.com/terms/maps-platform/eea/maps-service-terms)
- [Global pricing list](https://developers.google.com/maps/billing-and-pricing/pricing)
- [Routes API usage and billing](https://developers.google.com/maps/documentation/routes/usage-and-billing)
- [Routes SKU triggers and billable events](https://developers.google.com/maps/billing-and-pricing/sku-details/routes)
- [Navigation SDK pricing and billable events for Android](https://developers.google.com/maps/documentation/navigation/android-sdk/pricing) and [iOS](https://developers.google.com/maps/documentation/navigation/ios-sdk/pricing)
- [Places SKU triggers and billable events](https://developers.google.com/maps/billing-and-pricing/sku-details/places)
- [Autocomplete session and billing rules](https://developers.google.com/maps/documentation/places/web-service/session-pricing)
