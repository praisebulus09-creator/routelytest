const assert = require("node:assert/strict");
const { test } = require("node:test");
const { DeliveryApiError, loadMyDeliveries, loadMyDeliveryEvents } = require("../dist");

const profileId = "2f9a31d6-07f2-4c3a-a21d-0f37731cdd22";
const deliveryId = "7e794db3-e230-4ac7-bad7-89eeaa6d2a3a";
const eventId = "8d88eb84-80b8-4a80-9ba9-4cd44a32af59";
const summary = {
  delivery_id: deliveryId,
  status: "Requested",
  is_terminal: false,
  created_at: "2026-12-02T10:00:00.000Z",
};
const event = {
  event_id: eventId,
  sequence_no: 1,
  event_type: "delivery_created",
  from_status: null,
  to_status: "Requested",
  server_recorded_at: "2026-12-02T10:00:00.000Z",
};

function mockClient({ responses, sessions, rpcError } = {}) {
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
        const data = responses[responseIndex];
        responseIndex += 1;
        return { data, error: null };
      },
    },
  };
}

function authSession(id = profileId, accessToken = "session-token") {
  return { user: { id }, access_token: accessToken };
}

test("loads customer-scoped delivery summaries through the M003 RPC only", async () => {
  const mock = mockClient({
    responses: [[summary]],
    sessions: [authSession(), authSession()],
  });

  assert.deepEqual(await loadMyDeliveries(mock.client, profileId), [summary]);
  assert.deepEqual(mock.calls, [{ name: "get_my_deliveries", args: undefined }]);
});

test("loads event history with the selected delivery id through the M003 RPC", async () => {
  const mock = mockClient({
    responses: [[event]],
    sessions: [authSession(), authSession()],
  });

  assert.deepEqual(await loadMyDeliveryEvents(mock.client, profileId, deliveryId), [event]);
  assert.deepEqual(mock.calls, [
    { name: "get_my_delivery_events", args: { p_delivery_id: deliveryId } },
  ]);
});

test("rejects account mismatches before making a delivery request", async () => {
  const mock = mockClient({
    responses: [[]],
    sessions: [authSession("9e87bc44-a3d0-41fb-8d86-68c985bc4b20")],
  });

  await assert.rejects(loadMyDeliveries(mock.client, profileId), (error) => {
    assert.ok(error instanceof DeliveryApiError);
    assert.equal(error.kind, "session_changed");
    return true;
  });
  assert.deepEqual(mock.calls, []);
});

test("discards results when the active account or token changes during the read", async () => {
  for (const changedSession of [
    authSession("9e87bc44-a3d0-41fb-8d86-68c985bc4b20", "other-token"),
    authSession(profileId, "refreshed-token"),
  ]) {
    const mock = mockClient({
      responses: [[summary]],
      sessions: [authSession(), changedSession],
    });

    await assert.rejects(loadMyDeliveries(mock.client, profileId), (error) => {
      assert.ok(error instanceof DeliveryApiError);
      assert.equal(error.kind, "session_changed");
      return true;
    });
  }
});

test("rejects malformed delivery and event responses", async () => {
  const malformedDelivery = mockClient({
    responses: [[{ ...summary, is_terminal: "false" }]],
    sessions: [authSession(), authSession()],
  });
  const malformedEvent = mockClient({
    responses: [[{ ...event, event_type: "location_updated" }]],
    sessions: [authSession(), authSession()],
  });

  await assert.rejects(loadMyDeliveries(malformedDelivery.client, profileId), {
    name: "DeliveryApiError",
    message: "Delivery data could not be verified and is unavailable.",
  });
  await assert.rejects(loadMyDeliveryEvents(malformedEvent.client, profileId, deliveryId), {
    name: "DeliveryApiError",
    message: "Delivery data could not be verified and is unavailable.",
  });
});

test("reports RPC failures without exposing database error details", async () => {
  const mock = mockClient({
    sessions: [authSession()],
    rpcError: new Error("private database detail"),
  });

  await assert.rejects(loadMyDeliveries(mock.client, profileId), {
    name: "DeliveryApiError",
    message: "Delivery data could not be loaded. Check your connection and try again.",
  });
  assert.doesNotMatch(mock.calls[0].name, /insert|create|update|delete/i);
});

test("rejects invalid delivery ids before requesting event history", async () => {
  const mock = mockClient({ responses: [], sessions: [] });

  await assert.rejects(loadMyDeliveryEvents(mock.client, profileId, "not-a-uuid"), {
    name: "DeliveryApiError",
    kind: "invalid_response",
  });
  assert.deepEqual(mock.calls, []);
});
