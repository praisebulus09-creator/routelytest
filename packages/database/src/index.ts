export const M002_ACCOUNT_RPC = {
  myProfile: "get_my_profile",
  myAccess: "get_my_access",
  requestRoleMembership: "request_role_membership",
} as const;

export const M003_DISPATCH_RPC = {
  myDeliveries: "get_my_deliveries",
  myDeliveryEvents: "get_my_delivery_events",
} as const;

export const M004_QUOTATION_RPC = {
  requestMyQuotation: "request_my_quotation",
  myQuotation: "get_my_quotation",
} as const;

export const M005_DELIVERY_RPC = {
  requestMyBooking: "request_my_delivery_booking",
  cancelMyDelivery: "cancel_my_delivery",
} as const;
