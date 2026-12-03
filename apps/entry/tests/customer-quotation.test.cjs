const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const typescript = require("typescript");

const quotation = {
  status: "quoted",
  quotation_id: "7e794db3-e230-4ac7-bad7-89eeaa6d2a3a",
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

function harness({ responses = [], error } = {}) {
  const slots = [];
  let index = 0;
  let responseIndex = 0;
  let idempotencyKeyIndex = 0;
  const calls = [];
  const bookingCalls = [];
  const react = {
    useState(initial) {
      const slot = index++;
      if (!(slot in slots)) slots[slot] = initial;
      return [
        slots[slot],
        (value) => {
          slots[slot] = typeof value === "function" ? value(slots[slot]) : value;
        },
      ];
    },
    useRef(initial) {
      const slot = index++;
      if (!(slot in slots)) slots[slot] = { current: initial };
      return slots[slot];
    },
  };
  const jsx = (type, props) => ({ type, props });
  const dependencies = {
    react,
    "react/jsx-runtime": { jsx, jsxs: jsx, Fragment: "Fragment" },
    "react-native": {
      ActivityIndicator: "ActivityIndicator",
      Text: "Text",
      View: "View",
    },
    "@routely/api": {
      createDeliveryIdempotencyKey: () => `delivery-ui-test-key-${++idempotencyKeyIndex}`,
      createQuotationIdempotencyKey: () => `quote-ui-test-key-${++idempotencyKeyIndex}`,
      QuotationApiError: class QuotationApiError extends Error {},
      requestMyDeliveryBooking: async (...args) => {
        bookingCalls.push(args);
        return { status: "unavailable", reason: "address_persistence_unavailable" };
      },
      requestMyQuotation: async (...args) => {
        calls.push(args);
        if (error) throw error;
        const response = responses[Math.min(responseIndex, responses.length - 1)];
        responseIndex += 1;
        return response;
      },
    },
    "@routely/design-tokens": require("@routely/design-tokens"),
    "@routely/ui-mobile": {
      RoutelyButton: "RoutelyButton",
      RoutelySurface: "RoutelySurface",
      RoutelyTextField: "RoutelyTextField",
    },
    "../auth/client": { supabase: {} },
  };
  const source = readFileSync(
    path.join(__dirname, "..", "src", "features", "deliveries", "delivery-request-draft.tsx"),
    "utf8",
  );
  const compiled = typescript.transpileModule(source, {
    compilerOptions: {
      module: typescript.ModuleKind.CommonJS,
      jsx: typescript.JsxEmit.ReactJSX,
    },
  }).outputText;
  const module = { exports: {} };
  new Function("require", "module", "exports", compiled)(
    (name) => {
      if (!(name in dependencies)) throw new Error(`Unexpected dependency: ${name}`);
      return dependencies[name];
    },
    module,
    module.exports,
  );

  return {
    calls,
    bookingCalls,
    render() {
      index = 0;
      return module.exports.DeliveryRequestDraft({
        profileId: "2f9a31d6-07f2-4c3a-a21d-0f37731cdd22",
      });
    },
  };
}

function find(tree, predicate) {
  if (!tree || typeof tree !== "object") return [];
  if (Array.isArray(tree)) return tree.flatMap((child) => find(child, predicate));
  return [...(predicate(tree) ? [tree] : []), ...find(tree.props?.children, predicate)];
}

function button(tree, label) {
  const matches = find(tree, (item) => item.props?.label === label);
  assert.equal(matches.length, 1, label);
  return matches[0];
}

function textContent(value) {
  if (typeof value === "string" || typeof value === "number") return String(value);
  if (Array.isArray(value)) return value.map(textContent).join("");
  if (value && typeof value === "object") return textContent(value.props?.children);
  return "";
}

function fillDraft(tree) {
  const fields = find(tree, (item) => item.type === "RoutelyTextField");
  assert.equal(fields.length, 3);
  fields[0].props.onChangeText("Pickup address");
  fields[1].props.onChangeText("Destination address");
  fields[2].props.onChangeText("Books");
}

async function clickQuotation(render) {
  button(render(), "Request quotation").props.onPress();
  await new Promise((resolve) => setImmediate(resolve));
  return render();
}

test("keeps quotation unavailable until the required customer draft fields are entered", async () => {
  const app = harness({
    responses: [{ status: "unavailable", reason: "distance_source_unavailable" }],
  });
  let tree = app.render();
  assert.equal(button(tree, "Request quotation").props.disabled, true);

  fillDraft(tree);
  tree = await clickQuotation(app.render);

  assert.equal(button(tree, "Request quotation").props.disabled, false);
  assert.equal(app.calls.length, 1);
  assert.equal(app.calls[0][1], "2f9a31d6-07f2-4c3a-a21d-0f37731cdd22");
  assert.equal(app.calls[0][3].pickupAddress, "Pickup address");
  assert.match(textContent(tree), /verified route-distance source is not available/);
  assert.doesNotMatch(textContent(tree), /NGN [0-9]/);
  assert.equal(button(tree, "Request delivery").props.disabled, true);
});

test("retries reuse the idempotency key and keep delivery submission unavailable", async () => {
  const app = harness({
    responses: [
      { status: "unavailable", reason: "pricing_not_configured" },
      { status: "unavailable", reason: "pricing_not_configured" },
    ],
  });
  fillDraft(app.render());

  let tree = await clickQuotation(app.render);
  assert.match(textContent(tree), /approved delivery price list/);
  tree = await clickQuotation(app.render);

  assert.equal(app.calls.length, 2);
  assert.equal(app.calls[0][2], app.calls[1][2]);
  assert.match(textContent(tree), /No price was generated/);
  assert.equal(button(tree, "Request delivery").props.disabled, true);
});

test("shows only a validated server quotation with an itemized NGN breakdown and expiry", async () => {
  const app = harness({ responses: [quotation] });
  fillDraft(app.render());

  const tree = await clickQuotation(app.render);
  const text = textContent(tree);
  assert.match(text, /Server-calculated quotation/);
  assert.match(text, /Base fee: NGN 100\.00/);
  assert.match(text, /1\.501 km/);
  assert.match(text, /NGN 15\.03/);
  assert.match(text, /Total: NGN 115\.03/);
  assert.match(text, /Pricing version 2/);
  assert.match(text, /Expires/);
  assert.equal(button(tree, "Request delivery").props.disabled, false);
});

test("checks booking through the customer RPC and clearly keeps it unavailable", async () => {
  const app = harness({ responses: [quotation] });
  fillDraft(app.render());
  let tree = await clickQuotation(app.render);

  button(tree, "Request delivery").props.onPress();
  await new Promise((resolve) => setImmediate(resolve));
  tree = app.render();

  assert.equal(app.bookingCalls.length, 1);
  assert.equal(app.bookingCalls[0][1], "2f9a31d6-07f2-4c3a-a21d-0f37731cdd22");
  assert.equal(app.bookingCalls[0][2], quotation.quotation_id);
  assert.match(textContent(tree), /Address persistence is not approved yet/);
  assert.match(textContent(tree), /No delivery was created/);
});

test("uses a fresh idempotency key after the server marks a quote expired or superseded", async () => {
  const app = harness({
    responses: [{ ...quotation, validity: "expired" }, quotation],
  });
  fillDraft(app.render());

  await clickQuotation(app.render);
  const tree = await clickQuotation(app.render);

  assert.notEqual(app.calls[0][2], app.calls[1][2]);
  assert.match(textContent(tree), /Total: NGN 115\.03/);
});
