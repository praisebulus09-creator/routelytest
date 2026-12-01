const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const typescript = require("typescript");

function harness(onDashboardPreview = () => {}) {
  const slots = [];
  let index = 0;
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
    useEffect() {},
  };
  const jsx = (type, props) => ({ type, props });
  const dependencies = {
    react,
    "react/jsx-runtime": { jsx, jsxs: jsx, Fragment: "Fragment" },
    "react-native": {
      KeyboardAvoidingView: "KeyboardAvoidingView",
      Platform: { OS: "android" },
      Pressable: "Pressable",
      Text: "Text",
      TextInput: "TextInput",
      View: "View",
    },
    "@routely/auth": require("@routely/auth"),
    "@routely/design-tokens": require("@routely/design-tokens"),
    "@routely/ui-mobile": {
      AuthCornerArtwork: "AuthCornerArtwork",
      AuthHeading: "AuthHeading",
      RoutelyButton: "RoutelyButton",
      RoutelyIcon: "RoutelyIcon",
    },
    "../first-launch/first-launch-frame": { FirstLaunchFrame: "FirstLaunchFrame" },
  };
  const source = readFileSync(
    path.join(__dirname, "..", "src", "features", "auth", "signup-preview-screen.tsx"),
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
    return module.exports.SignupPreviewScreen({ onExit() {}, onLogin() {}, onDashboardPreview });
  };
}

function find(tree, predicate) {
  if (!tree || typeof tree !== "object") return [];
  if (Array.isArray(tree)) return tree.flatMap((child) => find(child, predicate));
  if (typeof tree.type === "function") return find(tree.type(tree.props), predicate);
  return [...(predicate(tree) ? [tree] : []), ...find(tree.props?.children, predicate)];
}

function node(tree, predicate) {
  const results = find(tree, predicate);
  assert.equal(results.length, 1);
  return results[0];
}

const button = (tree, label) =>
  node(tree, (item) => item.type === "RoutelyButton" && item.props.label === label);
const input = (tree, label) =>
  node(tree, (item) => item.type === "TextInput" && item.props.accessibilityLabel === label);
const text = (tree, content) =>
  find(tree, (item) => item.type === "Text" && item.props.children === content).length > 0;

test("signup preview validates details before the explicitly simulated verification", () => {
  const render = harness();
  assert.ok(text(render(), "+234"));
  input(render(), "Phone number").props.onChangeText("+442079460000");
  assert.equal(text(render(), "+234"), false);
  button(render(), "Sign up").props.onPress();
  assert.ok(text(render(), "Enter your username."));

  for (const [label, value] of [
    ["Username", "tester"],
    ["First name", "Test"],
    ["Surname", "User"],
    ["Email address", "test@example.com"],
    ["Phone number", "08012345678"],
  ]) {
    input(render(), label).props.onChangeText(value);
  }
  button(render(), "Sign up").props.onPress();
  assert.ok(text(render(), "Preview only. No SMS was sent and your phone has not been verified."));
  button(render(), "Continue preview").props.onPress();
  assert.ok(
    text(
      render(),
      "Preview only. Use a test password; continuing opens a sample dashboard, not an account.",
    ),
  );
});

test("signup preview checks passwords and clears them after continuing", () => {
  let dashboardOpens = 0;
  const render = harness(() => dashboardOpens++);
  for (const [label, value] of [
    ["Username", "tester"],
    ["First name", "Test"],
    ["Surname", "User"],
    ["Email address", "test@example.com"],
    ["Phone number", "08012345678"],
  ]) {
    input(render(), label).props.onChangeText(value);
  }
  button(render(), "Sign up").props.onPress();
  button(render(), "Continue preview").props.onPress();
  input(render(), "Password").props.onChangeText("test-password");
  input(render(), "Confirm password").props.onChangeText("different");
  button(render(), "Continue").props.onPress();
  assert.ok(text(render(), "Passwords do not match."));
  assert.equal(dashboardOpens, 0);
  input(render(), "Confirm password").props.onChangeText("test-password");
  button(render(), "Continue").props.onPress();
  assert.equal(dashboardOpens, 1);
  button(render(), "Continue").props.onPress();
  assert.ok(text(render(), "Enter and confirm your test password."));
});

test("signup preview reports when no dashboard preview is available", () => {
  const render = harness(null);
  for (const [label, value] of [
    ["Username", "tester"],
    ["First name", "Test"],
    ["Surname", "User"],
    ["Email address", "test@example.com"],
    ["Phone number", "08012345678"],
  ]) {
    input(render(), label).props.onChangeText(value);
  }
  button(render(), "Sign up").props.onPress();
  button(render(), "Continue preview").props.onPress();
  input(render(), "Password").props.onChangeText("test-password");
  input(render(), "Confirm password").props.onChangeText("test-password");
  button(render(), "Continue").props.onPress();
  assert.ok(text(render(), "Dashboard preview is not available in this build."));
});
