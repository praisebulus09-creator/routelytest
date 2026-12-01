const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const typescript = require("typescript");

function harness() {
  let state = null;
  const react = {
    createContext: () => ({ Provider: "Provider" }),
    useState: () => [
      state,
      (value) => {
        state = typeof value === "function" ? value(state) : value;
      },
    ],
    useCallback: (callback) => callback,
    useMemo: (callback) => callback(),
  };
  const stages = [{ id: "to-pickup" }, { id: "pickup" }, { id: "drop-off" }, { id: "complete" }];
  const source = readFileSync(
    path.join(
      __dirname,
      "..",
      "..",
      "rider",
      "src",
      "features",
      "active-delivery",
      "rider-delivery-demo.tsx",
    ),
    "utf8",
  );
  const compiled = typescript.transpileModule(source, {
    compilerOptions: { module: typescript.ModuleKind.CommonJS, jsx: typescript.JsxEmit.ReactJSX },
  }).outputText;
  const dependencies = {
    react,
    "react/jsx-runtime": { jsx: (type, props) => ({ type, props }) },
    "./journey-preview": { journeyStages: stages },
  };
  const module = { exports: {} };
  new Function("require", "module", "exports", compiled)(
    (name) => {
      if (!(name in dependencies)) throw new Error(`Unexpected dependency: ${name}`);
      return dependencies[name];
    },
    module,
    module.exports,
  );
  return () => module.exports.RiderDeliveryDemoProvider({ children: null }).props.value;
}

test("demo keeps the selected request and advances through each stage", () => {
  const render = harness();
  const request = { id: "one", pickup: "Pickup", drop: "Drop-off" };
  render().accept(request);
  assert.deepEqual(render().delivery, { request, stage: "to-pickup" });
  render().accept({ id: "two" });
  assert.equal(render().delivery.request.id, "one");
  for (const stage of ["pickup", "drop-off", "complete", "complete"]) {
    render().advance();
    assert.equal(render().delivery.stage, stage);
  }
  render().accept({ id: "two" });
  assert.equal(render().delivery.request.id, "two");
  assert.equal(render().delivery.stage, "to-pickup");
  render().clear();
  assert.equal(render().delivery, null);
});
