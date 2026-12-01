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
