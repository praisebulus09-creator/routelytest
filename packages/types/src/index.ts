export interface RoutelyContactPoint {
  kind: string;
  value: string;
  verified: boolean;
  verified_at: string | null;
}

export interface RoutelyAccountProfile {
  id: string;
  display_name: string | null;
  given_name: string | null;
  family_name: string | null;
  preferred_locale: string | null;
  account_status: string;
  onboarding_status: string;
  contact_points: RoutelyContactPoint[];
}

export interface RoutelyAccountAccess {
  profile_id: string;
  account_active: boolean;
  customer_facing_roles: string[];
  pending_roles: string[];
  staff_roles: string[];
}

export interface RoutelyAccountSnapshot {
  profile: RoutelyAccountProfile;
  access: RoutelyAccountAccess;
}

export interface RoutelyDeliverySummary {
  delivery_id: string;
  status: string;
  is_terminal: boolean;
  created_at: string;
}

export type RoutelyDeliveryEventType =
  "delivery_created" | "status_changed" | "custody_transferred";

export interface RoutelyDeliveryEvent {
  event_id: string;
  sequence_no: number;
  event_type: RoutelyDeliveryEventType;
  from_status: string | null;
  to_status: string | null;
  server_recorded_at: string;
}

export type RoutelyQuotationUnavailableReason =
  "pricing_not_configured" | "distance_source_unavailable";

export interface RoutelyQuotation {
  status: "quoted";
  quotation_id: string;
  pricing_rule_version: number;
  currency_code: "NGN";
  base_fee_minor: string;
  per_kilometer_fee_minor: string;
  distance_meters: string;
  distance_fee_minor: string;
  total_fee_minor: string;
  issued_at: string;
  expires_at: string;
  validity: "valid" | "expired" | "superseded";
}

export type RoutelyQuotationResult =
  RoutelyQuotation | { status: "unavailable"; reason: RoutelyQuotationUnavailableReason };

export type RoutelyDeliveryBookingUnavailableReason =
  | "address_persistence_unavailable"
  | "quotation_expired"
  | "quotation_superseded";

export type RoutelyDeliveryBookingResult = {
  status: "unavailable";
  reason: RoutelyDeliveryBookingUnavailableReason;
};

export interface RoutelyDeliveryCancellationResult {
  status: "cancelled";
  delivery_id: string;
}
