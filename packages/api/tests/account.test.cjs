const assert = require("node:assert/strict");
const { test } = require("node:test");
const { hasActiveCustomerFacingMembership, loadMyAccount } = require("../dist");

const profile = {
  id: "2f9a31d6-07f2-4c3a-a21d-0f37731cdd22",
  display_name: null,
  given_name: null,
  family_name: null,
  preferred_locale: null,
  account_status: "active",
  onboarding_status: "not_started",
  contact_points: [],
};

function clientWith(profileData = profile, accessData = {
  profile_id: profile.id,
  account_active: true,
  customer_facing_roles: ["customer"],
  pending_roles: [],
  staff_roles: [],
}) {
  return {
    rpc: async (name) => ({
      data: name === "get_my_profile" ? profileData : accessData,
      error: null,
    }),
  };
}

test("loads and validates the existing M002 account contracts", async () => {
  const account = await loadMyAccount(clientWith());

  assert.equal(account.profile.id, profile.id);
  assert.deepEqual(account.access.customer_facing_roles, ["customer"]);
  assert.equal(hasActiveCustomerFacingMembership(account.access, "customer"), true);
  assert.equal(hasActiveCustomerFacingMembership(account.access, "rider"), false);
});

test("fails closed for malformed or mismatched account responses", async () => {
  await assert.rejects(
    loadMyAccount(clientWith(profile, { profile_id: profile.id, account_active: true })),
    /could not be verified/,
  );
  await assert.rejects(
    loadMyAccount(clientWith(profile, {
      profile_id: "8aa49f1f-e7ae-4bf8-ae41-929b21461e8d",
      account_active: true,
      customer_facing_roles: ["customer"],
      pending_roles: [],
      staff_roles: [],
    })),
    /could not be verified/,
  );
  await assert.rejects(
    loadMyAccount(clientWith(), "8aa49f1f-e7ae-4bf8-ae41-929b21461e8d"),
    /could not be verified/,
  );
  await assert.rejects(
    loadMyAccount(clientWith(profile, {
      profile_id: profile.id,
      account_active: false,
      customer_facing_roles: ["customer"],
      pending_roles: [],
      staff_roles: [],
    })),
    /could not be verified/,
  );
});

test("inactive accounts cannot enter a customer-facing workspace", () => {
  assert.equal(
    hasActiveCustomerFacingMembership(
      {
        profile_id: profile.id,
        account_active: false,
        customer_facing_roles: ["customer", "rider"],
        pending_roles: [],
        staff_roles: [],
      },
      "customer",
    ),
    false,
  );
});

test("reports M002 read failures without returning partial account data", async () => {
  const client = {
    rpc: async () => ({ data: null, error: new Error("database detail") }),
  };
  await assert.rejects(loadMyAccount(client), {
    name: "AccountApiError",
    message: "Your account could not be loaded. Check your connection and try again.",
  });
});
