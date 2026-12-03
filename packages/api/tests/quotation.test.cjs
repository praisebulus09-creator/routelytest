const assert = require("node:assert/strict");
const { test } = require("node:test");
const { QuotationApiError, loadMyQuotation, requestMyQuotation } = require("../dist");

const profileId = "2f9a31d6-07f2-4c3a-a21d-0f37731cdd22";
const quotationId = "7e794db3-e230-4ac7-bad7-89eeaa6d2a3a";
const requestInput = {
  pickupAddress: "Pickup address",
  destinationAddress: "Destination address",
  parcelDescription: "Books",
};
const unavailable = {
  status: "unavailable",
  reason: "distance_source_unavailable",
};
const quotation = {
  status: "quoted",
  quotation_id: quotationId,
  pricing_rule_version: 2,
  currency_code: "NGN",
  base_fee_minor: "10000",
  per_kilometer_fee_minor: "1001",
  distance_meters: "1501",
  distance_fee_minor: "1503",
  total_fee_minor: "11503",
  issued_at: "2026-12-03T10:00:00.000Z",
  expires_at: "2026-12-03T11:00:00.000Z",
  validity: "valid",
};

function authSession(id = profileId, accessToken = "session-token") {
  return { user: { id }, access_token: accessToken };
}

function mockClient({ responses = [], sessions, rpcError, rpcHandler } = {}) {
  let sessionIndex = 0;
  let responseIndex = 0;
  const calls = [];

  return {
    calls,
    client: {
      auth: {
        getSession: async () => {
          const session = sessions[Math.min(sessionIndex, sessions.length - 1)];
          sessionIndex += 1;
          return { data: { session }, error: null };
        },
      },
      rpc: async (name, args) => {
        calls.push({ name, args });
        if (rpcError) return { data: null, error: rpcError };
        if (rpcHandler) return rpcHandler(name, args);
        const data = responses[responseIndex];
        responseIndex += 1;
        return { data, error: null };
      },
    },
  };
}

test("requests a quotation only through the customer RPC with the caller's draft and idempotency key", async () => {
  const mock = mockClient({
    responses: [unavailable],
    sessions: [authSession(), authSession()],
  });

  assert.deepEqual(
    await requestMyQuotation(mock.client, profileId, "quote-test-1", requestInput),
    unavailable,
  );
  assert.deepEqual(mock.calls, [
    {
      name: "request_my_quotation",
      args: {
        p_idempotency_key: "quote-test-1",
        p_pickup_address: "Pickup address",
        p_destination_address: "Destination address",
        p_parcel_description: "Books",
      },
    },
  ]);
});

test("returns only a validated NGN quotation with reconciled price and distance fields", async () => {
  const mock = mockClient({
    responses: [quotation],
    sessions: [authSession(), authSession()],
  });

  assert.deepEqual(
    await requestMyQuotation(mock.client, profileId, "quote-test-2", requestInput),
    quotation,
  );

  const malformed = mockClient({
    responses: [{ ...quotation, total_fee_minor: "11502" }],
    sessions: [authSession(), authSession()],
  });
  await assert.rejects(
    requestMyQuotation(malformed.client, profileId, "quote-test-3", requestInput),
    { name: "QuotationApiError", kind: "invalid_response" },
  );
});

test("does not call the server with an invalid draft or idempotency key", async () => {
  const mock = mockClient({ sessions: [authSession()] });

  await assert.rejects(requestMyQuotation(mock.client, profileId, "", requestInput), {
    name: "QuotationApiError",
    kind: "invalid_input",
  });
  await assert.rejects(
    requestMyQuotation(mock.client, profileId, "quote-test", {
      ...requestInput,
      destinationAddress: " ",
    }),
    { name: "QuotationApiError", kind: "invalid_input" },
  );
  assert.deepEqual(mock.calls, []);
});

test("discards quotation results when the active account or access token changes", async () => {
  for (const changedSession of [
    authSession("9e87bc44-a3d0-41fb-8d86-68c985bc4b20", "other-token"),
    authSession(profileId, "refreshed-token"),
  ]) {
    const mock = mockClient({
      responses: [unavailable],
      sessions: [authSession(), changedSession],
    });

    await assert.rejects(
      requestMyQuotation(mock.client, profileId, "quote-test-session", requestInput),
      { name: "QuotationApiError", kind: "session_changed" },
    );
  }
});

test("loads a customer quotation through the owner-scoped retrieval RPC", async () => {
  const mock = mockClient({
    responses: [quotation],
    sessions: [authSession(), authSession()],
  });

  assert.deepEqual(await loadMyQuotation(mock.client, profileId, quotationId), quotation);
  assert.deepEqual(mock.calls, [
    {
      name: "get_my_quotation",
      args: { p_quotation_id: quotationId },
    },
  ]);
});

test("does not expose database failures or accept malformed quotation retrieval responses", async () => {
  const failed = mockClient({
    sessions: [authSession()],
    rpcError: new Error("private database detail"),
  });
  await assert.rejects(loadMyQuotation(failed.client, profileId, quotationId), (error) => {
    assert.ok(error instanceof QuotationApiError);
    assert.equal(error.kind, "unavailable");
    assert.doesNotMatch(error.message, /private database detail/);
    return true;
  });

  const malformed = mockClient({
    responses: [{ ...quotation, validity: "unknown" }],
    sessions: [authSession(), authSession()],
  });
  await assert.rejects(loadMyQuotation(malformed.client, profileId, quotationId), {
    name: "QuotationApiError",
    kind: "invalid_response",
  });
});
