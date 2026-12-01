import type { SupabaseClient } from "@supabase/supabase-js";
import { M002_ACCOUNT_RPC } from "@routely/database";
import type { RoutelyAccountAccess, RoutelyAccountSnapshot } from "@routely/types";
import { parseAccountAccess, parseAccountProfile } from "@routely/validation";

export type {
  RoutelyAccountAccess,
  RoutelyAccountProfile,
  RoutelyAccountSnapshot,
} from "@routely/types";

export class AccountApiError extends Error {
  constructor(
    readonly kind: "unavailable" | "invalid_response",
    message: string,
  ) {
    super(message);
    this.name = "AccountApiError";
  }
}

export class RoleMembershipRequestError extends Error {
  constructor(
    readonly kind: "inactive_account" | "phone_unverified" | "unavailable",
    message: string,
  ) {
    super(message);
    this.name = "RoleMembershipRequestError";
  }
}

export type RequestableExperience = "rider" | "owner";
export type RoleMembershipRequestStatus = "approved" | "pending";

const UNVERIFIED_PHONE_SQLSTATE = "PZ001";

export type WorkspaceRouteStatus =
  | "loading"
  | "unconfigured"
  | "signed-out"
  | "session-error"
  | "account-loading"
  | "authenticated"
  | "account-error";

export type WorkspaceRouteDecision =
  "loading" | "login" | "session-error" | "account-error" | "denied" | "allow";

const roleMembershipRequestsInFlight = new Map<
  string,
  Promise<{ status: RoleMembershipRequestStatus; account: RoutelyAccountSnapshot }>
>();

export async function loadMyAccount(
  client: SupabaseClient,
  expectedProfileId?: string,
): Promise<RoutelyAccountSnapshot> {
  try {
    const [profileResult, accessResult] = await Promise.all([
      client.rpc(M002_ACCOUNT_RPC.myProfile),
      client.rpc(M002_ACCOUNT_RPC.myAccess),
    ]);

    if (profileResult.error || accessResult.error) {
      throw new AccountApiError(
        "unavailable",
        "Your account could not be loaded. Check your connection and try again.",
      );
    }

    const profile = parseAccountProfile(profileResult.data);
    const access = parseAccountAccess(accessResult.data);
    if (
      !profile.success ||
      !access.success ||
      profile.value.id !== access.value.profile_id ||
      (expectedProfileId !== undefined && profile.value.id !== expectedProfileId) ||
      access.value.account_active !== (profile.value.account_status === "active")
    ) {
      throw new AccountApiError(
        "invalid_response",
        "Your account details could not be verified. Access remains unavailable.",
      );
    }

    return { profile: profile.value, access: access.value };
  } catch (error) {
    if (error instanceof AccountApiError) throw error;
    throw new AccountApiError(
      "unavailable",
      "Your account could not be loaded. Check your connection and try again.",
    );
  }
}

export async function requestMyRoleMembership(
  client: SupabaseClient,
  expectedProfileId: string,
  experience: RequestableExperience,
): Promise<{ status: RoleMembershipRequestStatus; account: RoutelyAccountSnapshot }> {
  if (experience !== "rider" && experience !== "owner") {
    throw new RoleMembershipRequestError(
      "unavailable",
      "This experience cannot request customer-facing access.",
    );
  }

  const roleCode = experience === "owner" ? "motorcycle_owner" : "rider";
  const key = `${expectedProfileId}:${roleCode}`;
  const existingRequest = roleMembershipRequestsInFlight.get(key);
  if (existingRequest) return existingRequest;

  const request = performRoleMembershipRequest(client, expectedProfileId, experience, roleCode);
  const sharedRequest = request.finally(() => roleMembershipRequestsInFlight.delete(key));
  roleMembershipRequestsInFlight.set(key, sharedRequest);
  return sharedRequest;
}

async function performRoleMembershipRequest(
  client: SupabaseClient,
  expectedProfileId: string,
  experience: RequestableExperience,
  roleCode: string,
): Promise<{ status: RoleMembershipRequestStatus; account: RoutelyAccountSnapshot }> {
  const existing = await loadMyAccount(client, expectedProfileId);
  assertActiveAccount(existing);
  const existingStatus = getMembershipStatus(existing, roleCode);
  if (existingStatus) return { status: existingStatus, account: existing };
  assertVerifiedPhone(existing);

  let requestError = false;
  try {
    const result = await client.rpc(M002_ACCOUNT_RPC.requestRoleMembership, {
      p_role_code: roleCode,
    });
    if (result.error?.code === UNVERIFIED_PHONE_SQLSTATE) {
      throw new RoleMembershipRequestError(
        "phone_unverified",
        "Phone verification could not be confirmed by the server. Request a new SMS code and verify again; if signed in, sign out first.",
      );
    }
    requestError =
      result.error !== null ||
      typeof result.data !== "string" ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(
        result.data,
      );
  } catch (error) {
    if (error instanceof RoleMembershipRequestError) throw error;
    requestError = true;
  }

  let refreshed: RoutelyAccountSnapshot;
  try {
    refreshed = await loadMyAccount(client, expectedProfileId);
  } catch {
    throw new RoleMembershipRequestError(
      "unavailable",
      "Your request could not be confirmed. Refresh account access and try again.",
    );
  }

  const confirmedStatus = getMembershipStatus(refreshed, roleCode);
  assertActiveAccount(refreshed);
  if (confirmedStatus) return { status: confirmedStatus, account: refreshed };
  assertVerifiedPhone(refreshed);
  throw new RoleMembershipRequestError(
    "unavailable",
    requestError
      ? "Your request could not be confirmed. Refresh account access and try again."
      : "The server did not confirm your access request. Try again later.",
  );
}

export function hasActiveCustomerFacingMembership(
  access: RoutelyAccountAccess,
  experience: "customer" | "rider" | "owner",
): boolean {
  const roleCode = experience === "owner" ? "motorcycle_owner" : experience;
  return access.account_active && access.customer_facing_roles.includes(roleCode);
}

export function getWorkspaceRouteDecision(
  status: WorkspaceRouteStatus,
  role: string,
  account?: RoutelyAccountSnapshot,
): WorkspaceRouteDecision {
  if (!isWorkspaceRole(role)) return "denied";
  if (status === "loading" || status === "account-loading") return "loading";
  if (status === "unconfigured" || status === "signed-out") return "login";
  if (status === "session-error") return "session-error";
  if (status === "account-error") return "account-error";
  if (
    status !== "authenticated" ||
    !account ||
    account.profile.account_status !== "active" ||
    !account.access.account_active
  ) {
    return "denied";
  }

  if (role === "agent") {
    return account.access.staff_roles.includes("agent") ? "allow" : "denied";
  }
  return hasActiveCustomerFacingMembership(account.access, role) ? "allow" : "denied";
}

function isWorkspaceRole(value: string): value is "customer" | "rider" | "owner" | "agent" {
  return value === "customer" || value === "rider" || value === "owner" || value === "agent";
}

function getMembershipStatus(
  account: RoutelyAccountSnapshot,
  roleCode: string,
): RoleMembershipRequestStatus | null {
  if (account.access.account_active && account.access.customer_facing_roles.includes(roleCode)) {
    return "approved";
  }
  if (account.access.pending_roles.includes(roleCode)) return "pending";
  return null;
}

function assertActiveAccount(account: RoutelyAccountSnapshot): void {
  if (!account.access.account_active || account.profile.account_status !== "active") {
    throw new RoleMembershipRequestError(
      "inactive_account",
      "Your account is not active, so a role request cannot be submitted.",
    );
  }
}

function assertVerifiedPhone(account: RoutelyAccountSnapshot): void {
  if (!account.profile.contact_points.some((point) => point.kind === "phone" && point.verified)) {
    throw new RoleMembershipRequestError(
      "phone_unverified",
      "Verify a phone number before requesting Rider or Owner access.",
    );
  }
}
