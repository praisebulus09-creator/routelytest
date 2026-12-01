const assert = require("node:assert/strict");
const { test } = require("node:test");
const {
  getWorkspaceRouteDecision,
  loadMyAccount,
  requestMyRoleMembership,
  AccountApiError,
  RoleMembershipRequestError,
} = require("../dist");

const profileId = "2f9a31d6-07f2-4c3a-a21d-0f37731cdd22";
const requestId = "3a8bcd8e-0102-4d12-8d15-59d1e4f04e82";

function createAccountClient({
  accountStatus = "active",
  accountActive = accountStatus === "active",
  roles = ["customer"],
  pendingRoles = [],
  staffRoles = [],
  phoneVerified = true,
  request,
} = {}) {
  let currentAccess = {
    profile_id: profileId,
    account_active: accountActive,
    customer_facing_roles: [...roles],
    pending_roles: [...pendingRoles],
    staff_roles: [...staffRoles],
  };
  let requests = 0;
  const profile = {
    id: profileId,
    display_name: null,
    given_name: null,
    family_name: null,
    preferred_locale: null,
    account_status: accountStatus,
    onboarding_status: "not_started",
    contact_points: phoneVerified
      ? [
          {
            kind: "phone",
            value: "+2348012345678",
            verified: true,
            verified_at: "2026-12-01T00:00:00Z",
          },
        ]
      : [],
  };

  const client = {
    rpc: async (name, args) => {
      if (name === "get_my_profile") return { data: profile, error: null };
      if (name === "get_my_access") return { data: currentAccess, error: null };
      if (name === "request_role_membership") {
        requests += 1;
        return request
          ? request({
              args,
              setAccess(next) {
                currentAccess = next;
              },
              requestNumber: requests,
            })
          : { data: requestId, error: null };
      }
      throw new Error(`Unexpected RPC: ${name}`);
    },
  };

  return {
    client,
    get requestCount() {
      return requests;
    },
    setAccess(next) {
      currentAccess = next;
    },
  };
}

test("requests only the exact existing Rider or Owner role codes", async () => {
  for (const [experience, roleCode] of [
    ["rider", "rider"],
    ["owner", "motorcycle_owner"],
  ]) {
    const harness = createAccountClient({
      request: async ({ args, setAccess }) => {
        assert.deepEqual(args, { p_role_code: roleCode });
        setAccess({
          profile_id: profileId,
          account_active: true,
          customer_facing_roles: ["customer"],
          pending_roles: [roleCode],
          staff_roles: [],
        });
        return { data: requestId, error: null };
      },
    });

    const result = await requestMyRoleMembership(harness.client, profileId, experience);
    assert.equal(result.status, "pending");
    assert.equal(harness.requestCount, 1);
  }
});

test("sanitizes rejected account RPC requests and fails closed", async () => {
  const client = {
    rpc: async () => {
      throw new Error("private backend detail");
    },
  };

  await assert.rejects(loadMyAccount(client, profileId), (error) => {
    assert.ok(error instanceof AccountApiError);
    assert.equal(error.kind, "unavailable");
    assert.ok(!error.message.includes("private backend detail"));
    return true;
  });
});

test("returns existing approved or pending membership without another RPC", async () => {
  const approved = createAccountClient({ roles: ["customer", "rider"] });
  assert.equal(
    (await requestMyRoleMembership(approved.client, profileId, "rider")).status,
    "approved",
  );
  assert.equal(approved.requestCount, 0);

  const pending = createAccountClient({ pendingRoles: ["motorcycle_owner"] });
  assert.equal(
    (await requestMyRoleMembership(pending.client, profileId, "owner")).status,
    "pending",
  );
  assert.equal(pending.requestCount, 0);
});

test("coalesces repeated concurrent callbacks into one membership RPC", async () => {
  let releaseRequest;
  const harness = createAccountClient({
    request: ({ setAccess }) =>
      new Promise((resolve) => {
        releaseRequest = () => {
          setAccess({
            profile_id: profileId,
            account_active: true,
            customer_facing_roles: ["customer"],
            pending_roles: ["rider"],
            staff_roles: [],
          });
          resolve({ data: requestId, error: null });
        };
      }),
  });

  const first = requestMyRoleMembership(harness.client, profileId, "rider");
  const second = requestMyRoleMembership(harness.client, profileId, "rider");
  for (let attempt = 0; attempt < 100 && !releaseRequest; attempt += 1) {
    await new Promise((resolve) => setImmediate(resolve));
  }
  assert.equal(harness.requestCount, 1);
  releaseRequest();

  assert.deepEqual(
    (await Promise.all([first, second])).map((item) => item.status),
    ["pending", "pending"],
  );
  assert.equal(harness.requestCount, 1);
});

test("re-reads access after an uncertain RPC response before retrying", async () => {
  const harness = createAccountClient({
    request: async ({ setAccess }) => {
      setAccess({
        profile_id: profileId,
        account_active: true,
        customer_facing_roles: ["customer"],
        pending_roles: ["rider"],
        staff_roles: [],
      });
      return { data: null, error: new Error("private database detail") };
    },
  });

  const result = await requestMyRoleMembership(harness.client, profileId, "rider");
  assert.equal(result.status, "pending");
  assert.equal(harness.requestCount, 1);
});

test("reports an unconfirmed request without exposing backend details", async () => {
  const harness = createAccountClient({
    request: async () => ({
      data: null,
      error: new Error("database constraint detail"),
    }),
  });

  await assert.rejects(
    requestMyRoleMembership(harness.client, profileId, "rider"),
    (error) =>
      error instanceof RoleMembershipRequestError &&
      error.kind === "unavailable" &&
      !error.message.includes("database constraint detail"),
  );
  assert.equal(harness.requestCount, 1);
});

test("shows a recoverable verified-phone message for the server rejection", async () => {
  const harness = createAccountClient({
    request: async () => ({
      data: null,
      error: {
        code: "PZ001",
        message: "private Auth details must not reach the user",
      },
    }),
  });

  await assert.rejects(
    requestMyRoleMembership(harness.client, profileId, "rider"),
    (error) =>
      error instanceof RoleMembershipRequestError &&
      error.kind === "phone_unverified" &&
      /new SMS code/.test(error.message) &&
      !/submitted|created/i.test(error.message) &&
      !error.message.includes("private Auth details"),
  );
  assert.equal(harness.requestCount, 1);
});

test("inactive or phone-unverified accounts cannot request membership", async () => {
  const suspended = createAccountClient({
    accountStatus: "suspended",
    accountActive: false,
  });
  await assert.rejects(
    requestMyRoleMembership(suspended.client, profileId, "rider"),
    (error) => error instanceof RoleMembershipRequestError && error.kind === "inactive_account",
  );
  assert.equal(suspended.requestCount, 0);

  const unverified = createAccountClient({ phoneVerified: false });
  await assert.rejects(
    requestMyRoleMembership(unverified.client, profileId, "owner"),
    (error) => error instanceof RoleMembershipRequestError && error.kind === "phone_unverified",
  );
  assert.equal(unverified.requestCount, 0);
});

test("does not allow public requests for Customer, staff, or unknown roles", async () => {
  const harness = createAccountClient();
  for (const role of ["customer", "agent", "operations", "administrator", "partner"]) {
    await assert.rejects(
      requestMyRoleMembership(harness.client, profileId, role),
      RoleMembershipRequestError,
    );
  }
  assert.equal(harness.requestCount, 0);
});

function account({
  accountStatus = "active",
  accountActive = accountStatus === "active",
  roles = [],
  pendingRoles = [],
  staffRoles = [],
} = {}) {
  return {
    profile: { id: profileId, account_status: accountStatus },
    access: {
      profile_id: profileId,
      account_active: accountActive,
      customer_facing_roles: roles,
      pending_roles: pendingRoles,
      staff_roles: staffRoles,
    },
  };
}

test("workspace route decisions fail closed for absent, pending, restricted, and unknown access", () => {
  assert.equal(getWorkspaceRouteDecision("signed-out", "rider"), "login");
  assert.equal(getWorkspaceRouteDecision("unconfigured", "rider"), "login");
  assert.equal(getWorkspaceRouteDecision("account-loading", "rider"), "loading");
  assert.equal(getWorkspaceRouteDecision("session-error", "rider"), "session-error");
  assert.equal(getWorkspaceRouteDecision("account-error", "rider"), "account-error");

  assert.equal(getWorkspaceRouteDecision("authenticated", "rider"), "denied");
  assert.equal(
    getWorkspaceRouteDecision("authenticated", "rider", account({ pendingRoles: ["rider"] })),
    "denied",
  );
  for (const accountStatus of ["pending", "suspended", "rejected", "unknown"]) {
    assert.equal(
      getWorkspaceRouteDecision(
        "authenticated",
        "rider",
        account({ accountStatus, accountActive: false, roles: ["rider"] }),
      ),
      "denied",
    );
  }
  assert.equal(
    getWorkspaceRouteDecision("authenticated", "unknown-role", account({ roles: ["rider"] })),
    "denied",
  );
  assert.equal(
    getWorkspaceRouteDecision("authenticated", "partner", account({ roles: ["partner"] })),
    "denied",
  );
});

test("workspace access requires active memberships and exact active Agent staff role", () => {
  assert.equal(
    getWorkspaceRouteDecision("authenticated", "rider", account({ roles: ["rider"] })),
    "allow",
  );
  assert.equal(
    getWorkspaceRouteDecision("authenticated", "agent", account({ staffRoles: ["agent"] })),
    "allow",
  );
  assert.equal(
    getWorkspaceRouteDecision("authenticated", "agent", account({ roles: ["agent"] })),
    "denied",
  );
  assert.equal(getWorkspaceRouteDecision("authenticated", "agent", account()), "denied");
  assert.equal(
    getWorkspaceRouteDecision(
      "authenticated",
      "agent",
      account({ accountActive: false, accountStatus: "suspended", staffRoles: ["agent"] }),
    ),
    "denied",
  );
});
