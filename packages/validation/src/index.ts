import type {
  RoutelyAccountAccess,
  RoutelyAccountProfile,
  RoutelyContactPoint,
} from "@routely/types";

export type ParseResult<T> = { success: true; value: T } | { success: false; error: string };

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isNullableString(value: unknown): value is string | null {
  return value === null || typeof value === "string";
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
