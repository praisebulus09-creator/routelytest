import type {
  RoutelyAccountAccess,
  RoutelyAccountProfile,
  RoutelyContactPoint,
  RoutelyDeliveryEvent,
  RoutelyDeliveryEventType,
  RoutelyDeliveryBookingResult,
  RoutelyDeliveryCancellationResult,
  RoutelyDeliverySummary,
  RoutelyQuotation,
  RoutelyQuotationResult,
} from "@routely/types";

export type ParseResult<T> = { success: true; value: T } | { success: false; error: string };

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isNullableString(value: unknown): value is string | null {
  return value === null || typeof value === "string";
}

function isUuid(value: unknown): value is string {
  return (
    typeof value === "string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value)
  );
}

function isTimestamp(value: unknown): value is string {
  return typeof value === "string" && value.length > 0 && Number.isFinite(Date.parse(value));
}

function isDeliveryEventType(value: unknown): value is RoutelyDeliveryEventType {
  return (
    value === "delivery_created" || value === "status_changed" || value === "custody_transferred"
  );
}

function parseContactPoint(value: unknown): RoutelyContactPoint | null {
  if (
    !isRecord(value) ||
    typeof value.kind !== "string" ||
    typeof value.value !== "string" ||
    typeof value.verified !== "boolean" ||
    !isNullableString(value.verified_at)
  ) {
    return null;
  }
  return {
    kind: value.kind,
    value: value.value,
    verified: value.verified,
    verified_at: value.verified_at,
  };
}

export function parseAccountProfile(value: unknown): ParseResult<RoutelyAccountProfile> {
  if (
    !isRecord(value) ||
    typeof value.id !== "string" ||
    typeof value.account_status !== "string" ||
    typeof value.onboarding_status !== "string" ||
    !isNullableString(value.display_name) ||
    !isNullableString(value.given_name) ||
    !isNullableString(value.family_name) ||
    !isNullableString(value.preferred_locale) ||
    !Array.isArray(value.contact_points)
  ) {
    return { success: false, error: "Account profile response has an invalid shape." };
  }

  const contactPoints: RoutelyContactPoint[] = [];
  for (const rawPoint of value.contact_points) {
    const point = parseContactPoint(rawPoint);
    if (!point) {
      return { success: false, error: "Account contact response has an invalid shape." };
    }
    contactPoints.push(point);
  }

  return {
    success: true,
    value: {
      id: value.id,
      display_name: value.display_name,
      given_name: value.given_name,
      family_name: value.family_name,
      preferred_locale: value.preferred_locale,
      account_status: value.account_status,
      onboarding_status: value.onboarding_status,
      contact_points: contactPoints,
    },
  };
}

export function parseAccountAccess(value: unknown): ParseResult<RoutelyAccountAccess> {
  if (
    !isRecord(value) ||
    typeof value.profile_id !== "string" ||
    typeof value.account_active !== "boolean" ||
    !Array.isArray(value.customer_facing_roles) ||
    !value.customer_facing_roles.every((role) => typeof role === "string") ||
    !Array.isArray(value.pending_roles) ||
    !value.pending_roles.every((role) => typeof role === "string") ||
    !Array.isArray(value.staff_roles) ||
    !value.staff_roles.every((role) => typeof role === "string")
  ) {
    return { success: false, error: "Account access response has an invalid shape." };
  }

  return {
    success: true,
    value: {
      profile_id: value.profile_id,
      account_active: value.account_active,
      customer_facing_roles: value.customer_facing_roles,
      pending_roles: value.pending_roles,
      staff_roles: value.staff_roles,
    },
  };
}

export function parseMyDeliveries(value: unknown): ParseResult<RoutelyDeliverySummary[]> {
  if (!Array.isArray(value)) {
    return { success: false, error: "Delivery list response has an invalid shape." };
  }

  const deliveries: RoutelyDeliverySummary[] = [];
  for (const rawDelivery of value) {
    if (
      !isRecord(rawDelivery) ||
      !isUuid(rawDelivery.delivery_id) ||
      typeof rawDelivery.status !== "string" ||
      rawDelivery.status.length === 0 ||
      typeof rawDelivery.is_terminal !== "boolean" ||
      !isTimestamp(rawDelivery.created_at)
    ) {
      return { success: false, error: "Delivery list response has an invalid shape." };
    }

    deliveries.push({
      delivery_id: rawDelivery.delivery_id,
      status: rawDelivery.status,
      is_terminal: rawDelivery.is_terminal,
      created_at: rawDelivery.created_at,
    });
  }

  return { success: true, value: deliveries };
}

export function parseMyDeliveryEvents(value: unknown): ParseResult<RoutelyDeliveryEvent[]> {
  if (!Array.isArray(value)) {
    return { success: false, error: "Delivery event response has an invalid shape." };
  }

  const events: RoutelyDeliveryEvent[] = [];
  for (const rawEvent of value) {
    if (
      !isRecord(rawEvent) ||
      !isUuid(rawEvent.event_id) ||
      typeof rawEvent.sequence_no !== "number" ||
      !Number.isSafeInteger(rawEvent.sequence_no) ||
      rawEvent.sequence_no < 1 ||
      !isDeliveryEventType(rawEvent.event_type) ||
      !isNullableString(rawEvent.from_status) ||
      !isNullableString(rawEvent.to_status) ||
      !isTimestamp(rawEvent.server_recorded_at)
    ) {
      return { success: false, error: "Delivery event response has an invalid shape." };
    }

    events.push({
      event_id: rawEvent.event_id,
      sequence_no: rawEvent.sequence_no,
      event_type: rawEvent.event_type,
      from_status: rawEvent.from_status,
      to_status: rawEvent.to_status,
      server_recorded_at: rawEvent.server_recorded_at,
    });
  }

  return { success: true, value: events };
}

export function parseQuotationResult(value: unknown): ParseResult<RoutelyQuotationResult> {
  if (!isRecord(value)) {
    return { success: false, error: "Quotation response has an invalid shape." };
  }

  if (value.status === "unavailable") {
    if (
      value.reason !== "pricing_not_configured" &&
      value.reason !== "distance_source_unavailable"
    ) {
      return { success: false, error: "Quotation response has an invalid reason." };
    }
    return {
      success: true,
      value: { status: "unavailable", reason: value.reason },
    };
  }

  if (
    value.status !== "quoted" ||
    !isUuid(value.quotation_id) ||
    typeof value.pricing_rule_version !== "number" ||
    !Number.isSafeInteger(value.pricing_rule_version) ||
    value.pricing_rule_version < 1 ||
    value.currency_code !== "NGN" ||
    !isMinorUnitAmount(value.base_fee_minor) ||
    !isMinorUnitAmount(value.per_kilometer_fee_minor) ||
    !isMinorUnitAmount(value.distance_fee_minor) ||
    !isMinorUnitAmount(value.total_fee_minor) ||
    !isPositiveIntegerString(value.distance_meters) ||
    !isTimestamp(value.issued_at) ||
    !isTimestamp(value.expires_at) ||
    Date.parse(value.expires_at) <= Date.parse(value.issued_at) ||
    (value.validity !== "valid" && value.validity !== "expired" && value.validity !== "superseded")
  ) {
    return { success: false, error: "Quotation response has an invalid shape." };
  }

  const expectedDistanceFee =
    (BigInt(value.per_kilometer_fee_minor) * BigInt(value.distance_meters) + 999n) / 1000n;
  const expectedTotal = BigInt(value.base_fee_minor) + BigInt(value.distance_fee_minor);
  if (
    expectedDistanceFee !== BigInt(value.distance_fee_minor) ||
    expectedTotal !== BigInt(value.total_fee_minor)
  ) {
    return { success: false, error: "Quotation response totals do not reconcile." };
  }

  const quotation: RoutelyQuotation = {
    status: "quoted",
    quotation_id: value.quotation_id,
    pricing_rule_version: value.pricing_rule_version,
    currency_code: "NGN",
    base_fee_minor: value.base_fee_minor,
    per_kilometer_fee_minor: value.per_kilometer_fee_minor,
    distance_meters: value.distance_meters,
    distance_fee_minor: value.distance_fee_minor,
    total_fee_minor: value.total_fee_minor,
    issued_at: value.issued_at,
    expires_at: value.expires_at,
    validity: value.validity,
  };
  return { success: true, value: quotation };
}

export function parseDeliveryBookingResult(value: unknown): ParseResult<RoutelyDeliveryBookingResult> {
  if (
    !isRecord(value) ||
    value.status !== "unavailable" ||
    (value.reason !== "address_persistence_unavailable" &&
      value.reason !== "quotation_expired" &&
      value.reason !== "quotation_superseded")
  ) {
    return { success: false, error: "Delivery booking response has an invalid shape." };
  }
  return {
    success: true,
    value: {
      status: "unavailable",
      reason: value.reason,
    },
  };
}

export function parseDeliveryCancellationResult(
  value: unknown,
): ParseResult<RoutelyDeliveryCancellationResult> {
  if (!isRecord(value) || value.status !== "cancelled" || !isUuid(value.delivery_id)) {
    return { success: false, error: "Delivery cancellation response has an invalid shape." };
  }
  return {
    success: true,
    value: {
      status: "cancelled",
      delivery_id: value.delivery_id,
    },
  };
}

function isMinorUnitAmount(value: unknown): value is string {
  return isPostgresBigintString(value, true);
}

function isPositiveIntegerString(value: unknown): value is string {
  return isPostgresBigintString(value, false);
}

function isPostgresBigintString(value: unknown, allowZero: boolean): value is string {
  if (
    typeof value !== "string" ||
    value.length > 19 ||
    !(allowZero ? /^(0|[1-9][0-9]*)$/ : /^[1-9][0-9]*$/).test(value)
  ) {
    return false;
  }
  return BigInt(value) <= 9223372036854775807n;
}
