import type { SupabaseClient } from "@supabase/supabase-js";
import {
  M002_ACCOUNT_RPC,
  M003_DISPATCH_RPC,
  M004_QUOTATION_RPC,
  M005_DELIVERY_RPC,
} from "@routely/database";
import type {
  RoutelyAccountAccess,
  RoutelyAccountSnapshot,
  RoutelyDeliveryBookingResult,
  RoutelyDeliveryCancellationResult,
  RoutelyDeliveryEvent,
  RoutelyDeliverySummary,
  RoutelyQuotation,
  RoutelyQuotationResult,
} from "@routely/types";
import {
  parseAccountAccess,
  parseAccountProfile,
  parseDeliveryBookingResult,
  parseDeliveryCancellationResult,
  parseMyDeliveries,
  parseMyDeliveryEvents,
  parseQuotationResult,
} from "@routely/validation";

export type {
  RoutelyAccountAccess,
  RoutelyAccountProfile,
  RoutelyAccountSnapshot,
  RoutelyDeliveryBookingResult,
  RoutelyDeliveryCancellationResult,
  RoutelyDeliveryEvent,
  RoutelyDeliverySummary,
  RoutelyQuotation,
  RoutelyQuotationResult,
} from "@routely/types";

export class DeliveryApiError extends Error {
  constructor(
    readonly kind: "session_changed" | "invalid_input" | "unavailable" | "invalid_response",
    message: string,
  ) {
    super(message);
    this.name = "DeliveryApiError";
  }
}

export class QuotationApiError extends Error {
  constructor(
    readonly kind: "session_changed" | "invalid_input" | "unavailable" | "invalid_response",
    message: string,
  ) {
    super(message);
    this.name = "QuotationApiError";
  }
}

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
const DELIVERY_SESSION_ERROR =
  "Your account changed while delivery data was loading. Refresh and try again.";
const DELIVERY_UNAVAILABLE_ERROR =
  "Delivery data could not be loaded. Check your connection and try again.";
const DELIVERY_INVALID_RESPONSE_ERROR = "Delivery data could not be verified and is unavailable.";
const DELIVERY_BOOKING_UNAVAILABLE_ERROR =
  "Delivery booking could not be checked. No delivery was created; try again.";
const DELIVERY_BOOKING_INVALID_RESPONSE_ERROR =
  "Delivery booking availability could not be verified and is unavailable.";
const DELIVERY_CANCELLATION_UNAVAILABLE_ERROR =
  "Cancellation could not be confirmed. Refresh delivery history and try again.";
const DELIVERY_CANCELLATION_INVALID_RESPONSE_ERROR =
  "Cancellation could not be verified and is unavailable.";
const QUOTATION_SESSION_ERROR =
  "Your account changed while the quotation was being requested. Refresh and try again.";
const QUOTATION_UNAVAILABLE_ERROR =
  "A quotation could not be requested. Check your connection and try again.";
const QUOTATION_INVALID_RESPONSE_ERROR = "The quotation could not be verified and is unavailable.";
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export interface QuotationRequestInput {
  pickupAddress: string;
  destinationAddress: string;
  parcelDescription: string;
}

export function createQuotationIdempotencyKey(): string {
  return `quote-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 14)}`;
}

export async function requestMyQuotation(
  client: SupabaseClient,
  expectedProfileId: string,
  idempotencyKey: string,
  input: QuotationRequestInput,
): Promise<RoutelyQuotationResult> {
  if (
    typeof expectedProfileId !== "string" ||
    !UUID_PATTERN.test(expectedProfileId) ||
    typeof idempotencyKey !== "string" ||
    idempotencyKey.trim().length === 0 ||
    idempotencyKey.length > 128 ||
    !isValidQuotationInput(input)
  ) {
    throw new QuotationApiError(
      "invalid_input",
      "Enter a pickup, destination, and parcel description before requesting a quotation.",
    );
  }

  const session = await requireQuotationSession(client, expectedProfileId);
  const data = await callQuotationRpc(client, M004_QUOTATION_RPC.requestMyQuotation, {
    p_idempotency_key: idempotencyKey,
    p_pickup_address: input.pickupAddress,
    p_destination_address: input.destinationAddress,
    p_parcel_description: input.parcelDescription,
  });
  await assertQuotationSessionUnchanged(client, expectedProfileId, session.access_token);

  const parsed = parseQuotationResult(data);
  if (!parsed.success) {
    throw new QuotationApiError("invalid_response", QUOTATION_INVALID_RESPONSE_ERROR);
  }
  return parsed.value;
}

export async function loadMyQuotation(
  client: SupabaseClient,
  expectedProfileId: string,
  quotationId: string,
): Promise<RoutelyQuotation> {
  if (!UUID_PATTERN.test(expectedProfileId) || !UUID_PATTERN.test(quotationId)) {
    throw new QuotationApiError("invalid_input", QUOTATION_INVALID_RESPONSE_ERROR);
  }

  const session = await requireQuotationSession(client, expectedProfileId);
  const data = await callQuotationRpc(client, M004_QUOTATION_RPC.myQuotation, {
    p_quotation_id: quotationId,
  });
  await assertQuotationSessionUnchanged(client, expectedProfileId, session.access_token);

  const parsed = parseQuotationResult(data);
  if (!parsed.success || parsed.value.status !== "quoted") {
    throw new QuotationApiError("invalid_response", QUOTATION_INVALID_RESPONSE_ERROR);
  }
  return parsed.value;
}

function isValidQuotationInput(input: QuotationRequestInput): boolean {
  if (typeof input !== "object" || input === null) return false;
  return (
    typeof input.pickupAddress === "string" &&
    input.pickupAddress.trim().length > 0 &&
    input.pickupAddress.trim().length <= 1000 &&
    typeof input.destinationAddress === "string" &&
    input.destinationAddress.trim().length > 0 &&
    input.destinationAddress.trim().length <= 1000 &&
    typeof input.parcelDescription === "string" &&
    input.parcelDescription.trim().length > 0 &&
    input.parcelDescription.trim().length <= 500
  );
}

async function callQuotationRpc(
  client: SupabaseClient,
  functionName: string,
  args: Record<string, unknown>,
): Promise<unknown> {
  try {
    const response = await client.rpc(functionName, args);
    if (response.error) {
      throw new QuotationApiError("unavailable", QUOTATION_UNAVAILABLE_ERROR);
    }
    return response.data;
  } catch (error) {
    if (error instanceof QuotationApiError) throw error;
    throw new QuotationApiError("unavailable", QUOTATION_UNAVAILABLE_ERROR);
  }
}

async function requireQuotationSession(
  client: SupabaseClient,
  expectedProfileId: string,
): Promise<{ access_token: string }> {
  let result;
  try {
    result = await client.auth.getSession();
  } catch {
    throw new QuotationApiError("unavailable", QUOTATION_UNAVAILABLE_ERROR);
  }

  const session = result.data.session;
  if (result.error) {
    throw new QuotationApiError("unavailable", QUOTATION_UNAVAILABLE_ERROR);
  }
  if (!session || session.user.id !== expectedProfileId) {
    throw new QuotationApiError("session_changed", QUOTATION_SESSION_ERROR);
  }
  return { access_token: session.access_token };
}

async function assertQuotationSessionUnchanged(
  client: SupabaseClient,
  expectedProfileId: string,
  accessToken: string,
): Promise<void> {
  const session = await requireQuotationSession(client, expectedProfileId);
  if (session.access_token !== accessToken) {
    throw new QuotationApiError("session_changed", QUOTATION_SESSION_ERROR);
  }
}

export async function loadMyDeliveries(
  client: SupabaseClient,
  expectedProfileId: string,
): Promise<RoutelyDeliverySummary[]> {
  const session = await requireDeliverySession(client, expectedProfileId);
  const data = await callDeliveryRpc(client, M003_DISPATCH_RPC.myDeliveries);
  await assertDeliverySessionUnchanged(client, expectedProfileId, session.access_token);

  const parsed = parseMyDeliveries(data);
  if (!parsed.success) {
    throw new DeliveryApiError("invalid_response", DELIVERY_INVALID_RESPONSE_ERROR);
  }
  return parsed.value;
}

export async function loadMyDeliveryEvents(
  client: SupabaseClient,
  expectedProfileId: string,
  deliveryId: string,
): Promise<RoutelyDeliveryEvent[]> {
  if (!UUID_PATTERN.test(deliveryId)) {
    throw new DeliveryApiError("invalid_response", DELIVERY_INVALID_RESPONSE_ERROR);
  }

  const session = await requireDeliverySession(client, expectedProfileId);
  const data = await callDeliveryRpc(client, M003_DISPATCH_RPC.myDeliveryEvents, {
    p_delivery_id: deliveryId,
  });
  await assertDeliverySessionUnchanged(client, expectedProfileId, session.access_token);

  const parsed = parseMyDeliveryEvents(data);
  if (!parsed.success) {
    throw new DeliveryApiError("invalid_response", DELIVERY_INVALID_RESPONSE_ERROR);
  }
  return parsed.value;
}

export function createDeliveryIdempotencyKey(): string {
  return `delivery-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 14)}`;
}

export async function requestMyDeliveryBooking(
  client: SupabaseClient,
  expectedProfileId: string,
  quotationId: string,
  idempotencyKey: string,
): Promise<RoutelyDeliveryBookingResult> {
  if (
    !UUID_PATTERN.test(expectedProfileId) ||
    !UUID_PATTERN.test(quotationId) ||
    typeof idempotencyKey !== "string" ||
    idempotencyKey.trim().length === 0 ||
    idempotencyKey.length > 128
  ) {
    throw new DeliveryApiError(
      "invalid_input",
      "A valid quotation and retry key are required before requesting a delivery.",
    );
  }

  const session = await requireDeliverySession(client, expectedProfileId);
  const data = await callDeliveryRpc(
    client,
    M005_DELIVERY_RPC.requestMyBooking,
    {
      p_quotation_id: quotationId,
      p_idempotency_key: idempotencyKey,
    },
    DELIVERY_BOOKING_UNAVAILABLE_ERROR,
  );
  await assertDeliverySessionUnchanged(client, expectedProfileId, session.access_token);

  const parsed = parseDeliveryBookingResult(data);
  if (!parsed.success) {
    throw new DeliveryApiError("invalid_response", DELIVERY_BOOKING_INVALID_RESPONSE_ERROR);
  }
  return parsed.value;
}

export async function cancelMyDelivery(
  client: SupabaseClient,
  expectedProfileId: string,
  deliveryId: string,
  idempotencyKey: string,
): Promise<RoutelyDeliveryCancellationResult> {
  if (
    !UUID_PATTERN.test(expectedProfileId) ||
    !UUID_PATTERN.test(deliveryId) ||
    typeof idempotencyKey !== "string" ||
    idempotencyKey.trim().length === 0 ||
    idempotencyKey.length > 128
  ) {
    throw new DeliveryApiError(
      "invalid_input",
      "A valid delivery and retry key are required before cancellation.",
    );
  }

  const canonicalDeliveryId = deliveryId.toLowerCase();
  const session = await requireDeliverySession(client, expectedProfileId);
  const data = await callDeliveryRpc(
    client,
    M005_DELIVERY_RPC.cancelMyDelivery,
    {
      p_delivery_id: canonicalDeliveryId,
      p_idempotency_key: idempotencyKey,
    },
    DELIVERY_CANCELLATION_UNAVAILABLE_ERROR,
  );
  await assertDeliverySessionUnchanged(client, expectedProfileId, session.access_token);

  const parsed = parseDeliveryCancellationResult(data);
  if (!parsed.success || parsed.value.delivery_id.toLowerCase() !== canonicalDeliveryId) {
    throw new DeliveryApiError("invalid_response", DELIVERY_CANCELLATION_INVALID_RESPONSE_ERROR);
  }
  return parsed.value;
}

async function callDeliveryRpc(
  client: SupabaseClient,
  functionName: string,
  args?: Record<string, unknown>,
  unavailableMessage = DELIVERY_UNAVAILABLE_ERROR,
): Promise<unknown> {
  try {
    const response = await client.rpc(functionName, args);
    if (response.error) {
      throw new DeliveryApiError("unavailable", unavailableMessage);
    }
    return response.data;
  } catch (error) {
    if (error instanceof DeliveryApiError) {
      throw error;
    }
    throw new DeliveryApiError("unavailable", unavailableMessage);
  }
}

async function requireDeliverySession(
  client: SupabaseClient,
  expectedProfileId: string,
): Promise<{ access_token: string }> {
  let result;
  try {
    result = await client.auth.getSession();
  } catch {
    throw new DeliveryApiError("unavailable", DELIVERY_UNAVAILABLE_ERROR);
  }

  const session = result.data.session;
  if (result.error) {
    throw new DeliveryApiError("unavailable", DELIVERY_UNAVAILABLE_ERROR);
  }
  if (!session || session.user.id !== expectedProfileId) {
    throw new DeliveryApiError("session_changed", DELIVERY_SESSION_ERROR);
  }
  return { access_token: session.access_token };
}

async function assertDeliverySessionUnchanged(
  client: SupabaseClient,
  expectedProfileId: string,
  accessToken: string,
): Promise<void> {
  const session = await requireDeliverySession(client, expectedProfileId);
  if (session.access_token !== accessToken) {
    throw new DeliveryApiError("session_changed", DELIVERY_SESSION_ERROR);
  }
}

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
