const assert = require("node:assert/strict");
const { test } = require("node:test");
const { DeliveryApiError, cancelMyDelivery, requestMyDeliveryBooking } = require("../dist");

const profileId = "2f9a31d6-07f2-4c3a-a21d-0f37731cdd22";
const quotationId = "7e794db3-e230-4ac7-bad7-89eeaa6d2a3a";
const deliveryId = "8d88eb84-80b8-4a80-9ba9-4cd44a32af59";

function authSession(id = profileId, accessToken = "session-token") {
  return { user: { id }, access_token: accessToken };
}

function mockClient({ responses = [], sessions, rpcError } = {}) {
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
        return { data: responses[responseIndex++], error: null };
      },
    },
  };
}

test("booking calls the customer RPC and accepts only explicit unavailable reasons", async () => {
  const response = {
    status: "unavailable",
    reason: "address_persistence_unavailable",
  };
  const mock = mockClient({
    responses: [response],
    sessions: [authSession(), authSession()],
  });

  assert.deepEqual(
    await requestMyDeliveryBooking(mock.client, profileId, quotationId, "booking-retry-1"),
    response,
  );
  assert.deepEqual(mock.calls, [
    {
      name: "request_my_delivery_booking",
      args: {
        p_quotation_id: quotationId,
        p_idempotency_key: "booking-retry-1",
      },
    },
  ]);
});

test("cancellation calls the customer RPC and validates the server-confirmed result", async () => {
  const response = { status: "cancelled", delivery_id: deliveryId };
  const mock = mockClient({
    responses: [response],
    sessions: [authSession(), authSession()],
  });

  assert.deepEqual(
    await cancelMyDelivery(mock.client, profileId, deliveryId, "cancel-retry-1"),
    response,
  );
  assert.deepEqual(mock.calls, [
    {
      name: "cancel_my_delivery",
      args: {
        p_delivery_id: deliveryId,
        p_idempotency_key: "cancel-retry-1",
      },
    },
  ]);
});

test("cancellation accepts uppercase UUID input and sends its canonical form", async () => {
  const mock = mockClient({
    responses: [{ status: "cancelled", delivery_id: deliveryId }],
    sessions: [authSession(), authSession()],
  });

  assert.deepEqual(
    await cancelMyDelivery(
      mock.client,
      profileId,
      deliveryId.toUpperCase(),
      "cancel-retry-uppercase",
    ),
    { status: "cancelled", delivery_id: deliveryId },
  );
  assert.equal(mock.calls[0].args.p_delivery_id, deliveryId);
});

test("rejects malformed inputs and server responses without claiming success", async () => {
  const mock = mockClient({
    responses: [{ status: "booked", delivery_id: deliveryId }],
    sessions: [],
  });

  await assert.rejects(
    requestMyDeliveryBooking(mock.client, profileId, "not-a-uuid", "booking-retry-2"),
    { name: "DeliveryApiError", kind: "invalid_input" },
  );
  assert.deepEqual(mock.calls, []);

  const malformedResponse = mockClient({
    responses: [{ status: "booked", delivery_id: deliveryId }],
    sessions: [authSession(), authSession()],
  });
  await assert.rejects(
    requestMyDeliveryBooking(malformedResponse.client, profileId, quotationId, "booking-retry-3"),
    (error) => {
      assert.ok(error instanceof DeliveryApiError);
      assert.equal(error.kind, "invalid_response");
      return true;
    },
  );

  const mismatchedCancellation = mockClient({
    responses: [{ status: "cancelled", delivery_id: quotationId }],
    sessions: [authSession(), authSession()],
  });
  await assert.rejects(
    cancelMyDelivery(
      mismatchedCancellation.client,
      profileId,
      deliveryId,
      "cancel-retry-mismatched-delivery",
    ),
    (error) => {
      assert.ok(error instanceof DeliveryApiError);
      assert.equal(error.kind, "invalid_response");
      return true;
    },
  );
});

test("discards delivery command results if the authenticated session changes", async () => {
  const mock = mockClient({
    responses: [{ status: "cancelled", delivery_id: deliveryId }],
    sessions: [authSession(), authSession("9e87bc44-a3d0-41fb-8d86-68c985bc4b20")],
  });

  await assert.rejects(cancelMyDelivery(mock.client, profileId, deliveryId, "cancel-retry-2"), {
    name: "DeliveryApiError",
    kind: "session_changed",
  });
});

test("does not expose RPC error details", async () => {
  const mock = mockClient({
    rpcError: new Error("private database detail"),
    sessions: [authSession()],
  });

  await assert.rejects(
    requestMyDeliveryBooking(mock.client, profileId, quotationId, "booking-retry-4"),
    (error) => {
      assert.ok(error instanceof DeliveryApiError);
      assert.equal(error.kind, "unavailable");
      assert.doesNotMatch(error.message, /private database detail/);
      return true;
    },
  );
});
