const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const typescript = require("typescript");

function harness() {
  const slots = [];
  let index = 0;
  let cleared = false;
  const preview = {
    pickup: "Sample pickup",
    dropoff: "Sample destination",
    description: "Sample parcel",
    examplePrice: 2000,
    riderName: "Tunde A.",
  };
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
    useCallback(callback) {
      return callback;
    },
    useEffect() {},
  };
  const jsx = (type, props) => ({ type, props });
  const dependencies = {
    react,
    "react/jsx-runtime": { jsx, jsxs: jsx, Fragment: "Fragment" },
    "react-native": {
      BackHandler: {},
      Image: "Image",
      Platform: { OS: "web" },
      Pressable: "Pressable",
      ScrollView: "ScrollView",
      StyleSheet: { create: (styles) => styles },
      Text: "Text",
      View: "View",
    },
    "expo-router": {
      useFocusEffect() {},
      useNavigation: () => ({}),
      useRouter: () => ({}),
    },
    "@routely/design-tokens": require("@routely/design-tokens"),
    "@routely/ui-mobile": {
      AppearanceSwitch: "AppearanceSwitch",
      PageContainer: "PageContainer",
      RoutelyButton: "RoutelyButton",
      RoutelyIcon: "RoutelyIcon",
      useAppearance: () => ({ mode: "lime" }),
    },
    "react-native-safe-area-context": { useSafeAreaInsets: () => ({ bottom: 0 }) },
    "../../../assets/illustrations/sender-map.png": {},
    "../../../assets/illustrations/quick-send.png": {},
    "../send-package/example-pricing": { formatExamplePrice: (price) => String(price) },
    "./delivery-preview": {
      useDeliveryPreview: () => ({
        preview: cleared ? null : preview,
        clearPreview: () => {
          cleared = true;
        },
      }),
    },
  };
  const source = readFileSync(
    path.join(
      __dirname,
      "..",
      "..",
      "customer",
      "src",
      "features",
      "delivery-journey",
      "delivery-journey-screen.tsx",
    ),
    "utf8",
  );
  const compiled = typescript.transpileModule(source, {
    compilerOptions: { module: typescript.ModuleKind.CommonJS, jsx: typescript.JsxEmit.ReactJSX },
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
  return () => {
    index = 0;
    return module.exports.DeliveryJourneyScreen({ onExit() {} });
  };
}

function find(tree, predicate) {
  if (!tree || typeof tree !== "object") return [];
  if (Array.isArray(tree)) return tree.flatMap((child) => find(child, predicate));
  return [
    ...(predicate(tree) ? [tree] : []),
    ...find(tree.props?.children, predicate),
    ...find(tree.props?.leading, predicate),
  ];
}

function button(tree, label) {
  const matches = find(
    tree,
    (item) => item.props?.label === label || item.props?.accessibilityLabel === label,
  );
  assert.equal(matches.length, 1, label);
  return matches[0];
}

test("manual simulation advances to completion and stops autoplay", () => {
  const render = harness();
  assert.ok(button(render(), "Pause updates"));
  button(render(), "Next update").props.onPress();
  assert.ok(button(render(), "Play updates"));
  assert.equal(
    find(render(), (item) => item.type === "Text" && item.props.children === "A rider is matched")
      .length,
    1,
  );
  button(render(), "Next update").props.onPress();
  assert.equal(
    find(
      render(),
      (item) => item.type === "Text" && item.props.children === "Your parcel is on the way",
    ).length,
    1,
  );
  button(render(), "Next update").props.onPress();
  assert.equal(
    find(
      render(),
      (item) => item.type === "Text" && item.props.children === "Your parcel has been delivered",
    ).length,
    1,
  );
  assert.equal(button(render(), "Next update").props.disabled, true);
  assert.equal(button(render(), "Play updates").props.disabled, true);
});

test("exiting clears the preview and restores standalone scenarios", () => {
  const render = harness();
  button(render(), "Go back").props.onPress();
  assert.equal(
    find(render(), (item) => item.type === "Text" && item.props.children === "Delivery details")
      .length,
    0,
  );
  button(render(), "Example state: No riders").props.onPress();
  assert.equal(
    button(render(), "Example state: No riders").props.accessibilityState.selected,
    true,
  );
});
