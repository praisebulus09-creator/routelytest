const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const typescript = require("typescript");

function loadSource(file, dependencies = {}) {
  const source = readFileSync(file, "utf8");
  const compiled = typescript.transpileModule(source, {
    compilerOptions: {
      module: typescript.ModuleKind.CommonJS,
      jsx: typescript.JsxEmit.ReactJSX,
    },
  }).outputText;
  const module = { exports: {} };
  const localRequire = (name) => {
    if (name in dependencies) return dependencies[name];
    throw new Error(`Unexpected dependency: ${name}`);
  };
  new Function("require", "module", "exports", compiled)(localRequire, module, module.exports);
  return module.exports;
}

const tokens = loadSource(path.join(__dirname, "..", "..", "design-tokens", "src", "index.ts"));
const jsx = (type, props) => ({ type, props });
let mode = "lime";
let focused = false;
const dependencies = {
  "react/jsx-runtime": { jsx, jsxs: jsx },
  react: {
    useState: () => [focused, (value) => (focused = value)],
    useRef: (value) => ({ current: value }),
    useEffect: () => {},
  },
  "react-native": {
    ActivityIndicator: "ActivityIndicator",
    Animated: { Value: class {}, View: "Animated.View" },
    Platform: { OS: "android" },
    Pressable: "Pressable",
    Text: "Text",
    TextInput: "TextInput",
    View: "View",
  },
  "@routely/design-tokens": tokens,
  "./icons": { RoutelyIcon: "RoutelyIcon" },
  "./appearance": { useAppearance: () => ({ mode }) },
};
const { RoleSelectionItem, SelectionIndicator } = loadSource(
  path.join(__dirname, "..", "src", "selection.tsx"),
  dependencies,
);
const { RoutelyButton, RoutelyTextField } = loadSource(
  path.join(__dirname, "..", "src", "primitives.tsx"),
  dependencies,
);
const { LoginArtwork } = loadSource(path.join(__dirname, "..", "src", "auth-visual.tsx"), {
  ...dependencies,
  "react-native-svg": { Circle: "Circle", Path: "Path", Rect: "Rect", Svg: "Svg" },
});

function contrast(foreground, background) {
  function luminance(hex) {
    const channels = hex.match(/[0-9a-f]{2}/gi).map((part) => {
      const value = parseInt(part, 16) / 255;
      return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
    });
    return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2];
  }
  const values = [luminance(foreground), luminance(background)].sort((a, b) => b - a);
  return (values[0] + 0.05) / (values[1] + 0.05);
}

test("secondary text has at least 4.5:1 contrast on its supported surfaces", () => {
  const { colors, textRoles } = tokens.designTokens;
  for (const surface of [colors.white, colors.background, colors.container, colors.lime]) {
    assert.ok(contrast(textRoles.secondary, surface) >= 4.5, `contrast on ${surface}`);
  }
});

test("login artwork follows the selected appearance with contrasting shapes", () => {
  for (const appearance of ["lime", "emerald"]) {
    mode = appearance;
    const artwork = LoginArtwork();
    const shapes = artwork.props.children.props.children;
    const accent = tokens.designTokens.appearance[mode].primary;
    const foreground =
      mode === "lime" ? tokens.designTokens.colors.forest : tokens.designTokens.colors.lime;
    assert.equal(shapes[0].type, "Circle");
    assert.ok(Number(shapes[0].props.cx) < 0);
    assert.equal(shapes[0].props.fill, accent);
    assert.equal(shapes[3].props.fill, accent);
    assert.equal(shapes[7].props.fill, accent);
    assert.equal(shapes[1].props.fill, foreground);
    assert.equal(shapes[8].props.fill, foreground);
    assert.ok(contrast(accent, foreground) >= 3);
  }
});

test("accent and white role cards show selection in both modes", () => {
  focused = false;
  for (const appearance of ["lime", "emerald"]) {
    mode = appearance;
    for (const surfaceTone of ["lime", "white"]) {
      for (const selected of [false, true]) {
        let selections = 0;
        const card = RoleSelectionItem({
          label: "Customer",
          description: "Send a package",
          icon: "user",
          selected,
          surfaceTone,
          onSelect: () => selections++,
        }).props.children;
        const style = card.props.style({ pressed: false });
        const expectedBackground =
          surfaceTone === "lime"
            ? tokens.designTokens.appearance[mode].primary
            : tokens.designTokens.colors.white;
        assert.equal(style.backgroundColor, expectedBackground);
        if (selected) assert.ok(contrast(style.borderColor, style.backgroundColor) >= 3);
        assert.equal(style.height, undefined);
        assert.equal(style.minHeight, 80);
        assert.equal(card.props.accessibilityState.checked, selected);
        card.props.onPress();
        assert.equal(selections, 1);
        const indicatorElement = card.props.children[2].props.children;
        const indicator = SelectionIndicator(indicatorElement.props);
        assert.equal(Boolean(indicator.props.children), selected);
        assert.ok(contrast(indicator.props.style.borderColor, style.backgroundColor) >= 3);
        const [title, description] = card.props.children[1].props.children;
        assert.equal(title.props.children, "Customer");
        assert.equal(description.props.children, "Send a package");
        assert.ok(contrast(title.props.style.color, style.backgroundColor) >= 4.5);
        assert.ok(contrast(description.props.style.color, style.backgroundColor) >= 4.5);
      }
    }
  }
});

test("role card focus and press feedback remain distinct from selection", () => {
  for (const appearance of ["lime", "emerald"]) {
    mode = appearance;
    for (const surfaceTone of ["lime", "white"]) {
      focused = false;
      const props = {
        label: "Rider",
        description: "Deliver and earn",
        icon: "motorcycle",
        selected: false,
        surfaceTone,
        onSelect: () => {},
      };
      const card = RoleSelectionItem(props).props.children;
      assert.equal(card.props.style({ pressed: false }).borderStyle, "solid");
      assert.ok(card.props.style({ pressed: true }).opacity < 1);
      card.props.onFocus();
      const focusedCard = RoleSelectionItem(props).props.children;
      const focusStyle = focusedCard.props.style({ pressed: false });
      assert.equal(focusStyle.borderStyle, "dashed");
      assert.ok(contrast(focusStyle.borderColor, focusStyle.backgroundColor) >= 3);
      assert.equal(focusedCard.props.accessibilityState.checked, false);
      focusedCard.props.onBlur();
    }
  }
});

test("role selection animates only new selections when reduced motion is off", () => {
  for (const platform of ["web", "android"]) {
    const hooks = [];
    let index = 0;
    let effects = [];
    let preferenceListener;
    let removed = false;
    const animations = [];
    class AnimatedValue {
      constructor(value) {
        this.value = value;
      }
      setValue(value) {
        this.value = value;
      }
    }
    const react = {
      useState(initial) {
        const slot = index++;
        if (!(slot in hooks)) hooks[slot] = initial;
        return [hooks[slot], (value) => (hooks[slot] = value)];
      },
      useRef(initial) {
        const slot = index++;
        if (!(slot in hooks)) hooks[slot] = { current: initial };
        return hooks[slot];
      },
      useEffect(effect, deps) {
        const slot = index++;
        const previous = hooks[slot];
        if (!previous || deps.some((dep, i) => !Object.is(dep, previous.deps[i]))) {
          effects.push(() => {
            previous?.cleanup?.();
            hooks[slot] = { deps, cleanup: effect() };
          });
        }
      },
    };
    const { RoleSelectionItem: AnimatedCard } = loadSource(
      path.join(__dirname, "..", "src", "selection.tsx"),
      {
        ...dependencies,
        react,
        "react-native": {
          ...dependencies["react-native"],
          Platform: { OS: platform },
          AccessibilityInfo: {
            addEventListener: (_, listener) => {
              preferenceListener = listener;
              return { remove: () => (removed = true) };
            },
            isReduceMotionEnabled: () => new Promise(() => {}),
          },
          Animated: {
            Value: AnimatedValue,
            View: "Animated.View",
            timing: (value, config) => ({ value, config }),
            sequence: (steps) => {
              const animation = {
                steps,
                started: false,
                stopped: false,
                start() {
                  this.started = true;
                },
                stop() {
                  this.stopped = true;
                },
              };
              animations.push(animation);
              return animation;
            },
          },
        },
      },
    );
    const render = (selected) => {
      index = 0;
      effects = [];
      const card = AnimatedCard({
        label: "Rider",
        description: "Deliver and earn",
        icon: "motorcycle",
        selected,
        surfaceTone: "white",
        onSelect: () => {},
      });
      for (const effect of effects) effect();
      return card;
    };

    render(false);
    preferenceListener(false);
    render(false);
    const card = render(true);
    assert.equal(animations.length, 1);
    assert.equal(animations[0].started, true);
    assert.equal(animations[0].steps[0].config.toValue, 1.012);
    assert.equal(animations[0].steps[1].config.toValue, 1);
    assert.equal(animations[0].steps[0].config.useNativeDriver, platform !== "web");
    render(true);
    assert.equal(animations.length, 1);
    preferenceListener(true);
    render(true);
    assert.equal(animations[0].stopped, true);
    assert.equal(card.props.style.transform[0].scale.value, 1);
    render(false);
    render(true);
    assert.equal(animations.length, 1);
    for (const hook of hooks) hook?.cleanup?.();
    assert.equal(removed, true);
  }
});

test("disabled buttons retain readable labels and do not show pressed feedback", () => {
  for (const appearance of ["lime", "emerald"]) {
    mode = appearance;
    for (const variant of ["primary", "secondary", "forest"]) {
      const button = RoutelyButton({ label: "Unavailable", variant, disabled: true });
      const style = button.props.style({ pressed: true })[0];
      const label = button.props.children.props.children[1];
      assert.equal(button.props.disabled, true);
      assert.equal(button.props.accessibilityState.disabled, true);
      assert.equal(style.minHeight, tokens.designTokens.componentSizes.buttonHeight);
      assert.equal(style.borderStyle, "dashed");
      assert.equal(style.opacity, 1);
      assert.ok(contrast(label.props.style.color, style.backgroundColor) >= 4.5);
      assert.equal(style.transform[0].scale, 1);
    }
    const loading = RoutelyButton({ label: "Loading", loading: true });
    assert.equal(loading.props.disabled, true);
    assert.equal(loading.props.accessibilityState.busy, true);
    assert.equal(loading.props.children.props.children[0].type, "ActivityIndicator");
  }
});

test("forest buttons retain their colors in both appearances and remain disabled when requested", () => {
  for (const appearance of ["lime", "emerald"]) {
    mode = appearance;
    for (const disabled of [false, true]) {
      const button = RoutelyButton({
        label: "Log in",
        variant: "forest",
        disabled,
        disabledAppearance: "accent",
      });
      const style = button.props.style({ pressed: true })[0];
      const label = button.props.children.props.children[1];
      assert.equal(style.backgroundColor, tokens.designTokens.colors.forest);
      assert.equal(label.props.style.color, tokens.designTokens.colors.white);
      assert.equal(button.props.disabled, disabled);
      assert.equal(style.transform[0].scale, disabled ? 1 : 0.99);
      assert.ok(contrast(label.props.style.color, style.backgroundColor) >= 4.5);
    }
  }
});

test("accent-disabled buttons remain disabled and follow the selected appearance", () => {
  for (const appearance of ["lime", "emerald"]) {
    mode = appearance;
    const button = RoutelyButton({
      label: "Unavailable",
      disabled: true,
      disabledAppearance: "accent",
    });
    const style = button.props.style({ pressed: true })[0];
    const label = button.props.children.props.children[1];
    assert.equal(button.props.disabled, true);
    assert.equal(button.props.accessibilityState.disabled, true);
    assert.equal(style.backgroundColor, tokens.designTokens.appearance[mode].primary);
    assert.equal(style.borderStyle, "dashed");
    assert.equal(style.transform[0].scale, 1);
    assert.ok(contrast(label.props.style.color, style.backgroundColor) >= 4.5);
  }
});

test("disabled secondary buttons are distinct from enabled ones without losing contrast", () => {
  const enabled = RoutelyButton({ label: "Action", variant: "secondary" });
  const disabled = RoutelyButton({ label: "Unavailable", variant: "secondary", disabled: true });
  const enabledStyle = enabled.props.style({ pressed: false })[0];
  const disabledStyle = disabled.props.style({ pressed: false })[0];
  assert.notEqual(disabledStyle.backgroundColor, enabledStyle.backgroundColor);
  assert.equal(disabledStyle.borderStyle, "dashed");
  assert.ok(contrast(disabledStyle.borderColor, disabledStyle.backgroundColor) >= 3);
  assert.equal(disabled.props.disabled, true);
});

test("button focus is visible and preserves focus and blur callbacks", () => {
  for (const appearance of ["lime", "emerald"]) {
    mode = appearance;
    for (const variant of ["primary", "secondary", "forest"]) {
      focused = false;
      const events = [];
      const props = {
        label: "Continue",
        variant,
        onFocus: (event) => events.push(["focus", event]),
        onBlur: (event) => events.push(["blur", event]),
      };
      const button = RoutelyButton(props);
      const event = {};
      button.props.onFocus(event);
      const focusedButton = RoutelyButton(props);
      const style = focusedButton.props.style({ pressed: false });
      assert.equal(style[2].borderWidth, 2);
      assert.ok(contrast(style[2].borderColor, style[0].backgroundColor) >= 3);
      focusedButton.props.onBlur(event);
      assert.equal(RoutelyButton(props).props.style({ pressed: false })[2], null);
      assert.deepEqual(events, [
        ["focus", event],
        ["blur", event],
      ]);
    }
  }
});

test("full-width button icons use the standard size while compact buttons stay compact", () => {
  for (const [fullWidth, expected] of [
    [true, tokens.designTokens.componentSizes.icon],
    [false, tokens.designTokens.componentSizes.iconSmall],
  ]) {
    const button = RoutelyButton({ label: "Continue", trailingIcon: "arrowRight", fullWidth });
    assert.equal(button.props.children.props.children[2].props.size, expected);
  }
});

test("field labels and errors use consistent spacing and preserve input behaviour", () => {
  const onChangeText = () => {};
  const field = RoutelyTextField({ label: "Address", error: "Required", onChangeText });
  assert.equal(field.props.style.gap, tokens.designTokens.spacing.sm);
  const [label, input, error] = field.props.children;
  assert.equal(label.props.children, "Address");
  assert.equal(input.props.accessibilityLabel, "Address");
  assert.equal(input.props.accessibilityHint, "Required");
  assert.equal(input.props.onChangeText, onChangeText);
  assert.equal(error.props.accessibilityLiveRegion, "polite");
});

function loginHarness(overrides = {}, platform = "android") {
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
  };
  const { LoginScreen } = loadSource(path.join(__dirname, "..", "src", "login.tsx"), {
    ...dependencies,
    react,
    "react-native": {
      ...dependencies["react-native"],
      Platform: { OS: platform },
      KeyboardAvoidingView: "KeyboardAvoidingView",
      Modal: "Modal",
      ScrollView: "ScrollView",
    },
    "react-native-safe-area-context": { SafeAreaView: "SafeAreaView" },
    "./auth-visual": { AuthHeading: "AuthHeading", LoginArtwork: "LoginArtwork" },
    "./primitives": {
      PageContainer: "PageContainer",
      RoutelyButton: "RoutelyButton",
      RoutelyTextField: "RoutelyTextField",
    },
  });
  const props = {
    countries: [{ country: "NG", name: "Nigeria", callingCode: "+234" }],
    onBack: () => {},
    onLogin: async () => {},
    onRecovery: async () => "",
    ...overrides,
  };
  return () => {
    index = 0;
    return LoginScreen(props);
  };
}

function findLoginNodes(tree, predicate) {
  if (!tree || typeof tree !== "object") return [];
  if (Array.isArray(tree)) return tree.flatMap((child) => findLoginNodes(child, predicate));
  return [...(predicate(tree) ? [tree] : []), ...findLoginNodes(tree.props?.children, predicate)];
}

function loginNode(tree, predicate) {
  const nodes = findLoginNodes(tree, predicate);
  assert.equal(nodes.length, 1);
  return nodes[0];
}

function loginText(tree, text) {
  return (
    findLoginNodes(tree, (node) => node.type === "Text" && node.props.children === text).length > 0
  );
}

test("login discloses unavailable sign-in and recovery", () => {
  const previousDev = global.__DEV__;
  global.__DEV__ = false;
  try {
    const render = loginHarness({
      passwordSignInAvailable: false,
      recoveryAvailable: false,
    });
    let tree = render();
    assert.ok(loginText(tree, "Sign-in is not configured."));
    assert.equal(
      loginNode(tree, (node) => node.type === "RoutelyButton" && node.props.label === "Log in")
        .props.disabled,
      true,
    );
    assert.equal(
      loginNode(tree, (node) => node.type === "RoutelyButton" && node.props.label === "Log in")
        .props.disabledAppearance,
      "accent",
    );
    assert.equal(
      loginNode(tree, (node) => node.type === "RoutelyButton" && node.props.label === "Log in")
        .props.style.borderWidth,
      0,
    );
    assert.equal(
      loginNode(tree, (node) => node.type === "RoutelyButton" && node.props.label === "Log in")
        .props.variant,
      "primary",
    );
    assert.equal(
      loginNode(
        tree,
        (node) =>
          node.type === "TextInput" && node.props.accessibilityLabel === "Phone number or email",
      ).props.placeholder,
      "Phone or email (+ country code)",
    );
    const identityField = loginNode(
      tree,
      (node) =>
        node.type === "TextInput" && node.props.accessibilityLabel === "Phone number or email",
    );
    const rgba = identityField.props.placeholderTextColor;
    const foreground = rgba.slice(1, 7);
    const alpha = parseInt(rgba.slice(7, 9), 16) / 255;
    const background = tokens.designTokens.colors.background.slice(1);
    const blended = Array.from({ length: 3 }, (_, i) => {
      const start = i * 2;
      return Math.round(
        parseInt(foreground.slice(start, start + 2), 16) * alpha +
          parseInt(background.slice(start, start + 2), 16) * (1 - alpha),
      )
        .toString(16)
        .padStart(2, "0");
    }).join("");
    assert.ok(contrast(`#${blended}`, tokens.designTokens.colors.background) >= 4.5);
    assert.equal(
      loginNode(
        tree,
        (node) => node.type === "TextInput" && node.props.accessibilityLabel === "Password",
      ).props.placeholder,
      "••••••••••••",
    );
    assert.equal(
      loginNode(
        tree,
        (node) => node.type === "TextInput" && node.props.accessibilityLabel === "Password",
      ).props.style.fontSize,
      tokens.designTokens.typography.sizes.sectionHeading,
    );
    assert.equal(
      findLoginNodes(tree, (node) => node.props?.label === "More login options").length,
      0,
    );
    loginNode(
      tree,
      (node) => node.type === "Pressable" && loginText(node, "Forgot password?"),
    ).props.onPress();
    tree = render();
    assert.ok(loginText(tree, "Password recovery is not configured yet. Contact support."));
    assert.equal(
      findLoginNodes(
        tree,
        (node) => node.type === "RoutelyButton" && node.props.label === "Continue",
      ).length,
      0,
    );
  } finally {
    global.__DEV__ = previousDev;
  }
});

test("combined login field passes phone and email to the existing callback", async () => {
  const previousDev = global.__DEV__;
  global.__DEV__ = false;
  try {
    const submissions = [];
    const render = loginHarness({
      onLogin: async (identity, password) => submissions.push({ identity, password }),
    });
    let tree = render();
    loginNode(
      tree,
      (node) =>
        node.type === "TextInput" && node.props.accessibilityLabel === "Phone number or email",
    ).props.onChangeText("8012345678");
    loginNode(
      tree,
      (node) => node.type === "TextInput" && node.props.accessibilityLabel === "Password",
    ).props.onChangeText("phone-password");
    loginNode(
      tree,
      (node) => node.type === "Pressable" && node.props.accessibilityLabel === "Show password",
    ).props.onPress();
    tree = render();
    assert.equal(
      loginNode(
        tree,
        (node) => node.type === "TextInput" && node.props.accessibilityLabel === "Password",
      ).props.style.fontSize,
      tokens.designTokens.typography.sizes.label,
    );
    assert.equal(
      loginNode(
        tree,
        (node) => node.type === "TextInput" && node.props.accessibilityLabel === "Password",
      ).props.secureTextEntry,
      false,
    );
    loginNode(
      tree,
      (node) => node.type === "RoutelyButton" && node.props.label === "Log in",
    ).props.onPress();
    await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual(submissions[0], {
      identity: { phone: "8012345678", country: "NG" },
      password: "phone-password",
    });
    tree = render();
    loginNode(
      tree,
      (node) =>
        node.type === "TextInput" && node.props.accessibilityLabel === "Phone number or email",
    ).props.onChangeText(" user@example.com ");
    loginNode(
      tree,
      (node) => node.type === "TextInput" && node.props.accessibilityLabel === "Password",
    ).props.onChangeText("email-password");
    loginNode(
      tree,
      (node) => node.type === "RoutelyButton" && node.props.label === "Log in",
    ).props.onPress();
    await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual(submissions[1], {
      identity: { email: "user@example.com" },
      password: "email-password",
    });
    tree = render();
    loginNode(
      tree,
      (node) =>
        node.type === "TextInput" && node.props.accessibilityLabel === "Phone number or email",
    ).props.onChangeText("+442079460000");
    loginNode(
      tree,
      (node) => node.type === "TextInput" && node.props.accessibilityLabel === "Password",
    ).props.onChangeText("international-password");
    loginNode(
      tree,
      (node) => node.type === "RoutelyButton" && node.props.label === "Log in",
    ).props.onPress();
    await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual(submissions[2], {
      identity: { phone: "+442079460000", country: "NG" },
      password: "international-password",
    });
  } finally {
    global.__DEV__ = previousDev;
  }
});

test("demo login remains available without a configured provider", async () => {
  const previousDev = global.__DEV__;
  global.__DEV__ = false;
  try {
    let previews = 0;
    let signIns = 0;
    const render = loginHarness({
      previewOnly: true,
      passwordSignInAvailable: false,
      onPreviewLogin: async () => previews++,
      onLogin: async () => signIns++,
    });
    const tree = render();
    const button = loginNode(
      tree,
      (node) => node.type === "RoutelyButton" && node.props.label === "Test log in",
    );
    assert.equal(button.props.disabled, false);
    button.props.onPress();
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(previews, 1);
    assert.equal(signIns, 0);
  } finally {
    global.__DEV__ = previousDev;
  }
});

test("regular web login does not expose a test-mode bypass", () => {
  const previousDev = global.__DEV__;
  global.__DEV__ = true;
  try {
    let previews = 0;
    const render = loginHarness(
      { passwordSignInAvailable: false, onPreviewLogin: async () => previews++ },
      "web",
    );
    const tree = render();
    assert.equal(
      loginNode(tree, (node) => node.type === "RoutelyButton" && node.props.label === "Log in")
        .props.disabled,
      true,
    );
    assert.equal(
      findLoginNodes(
        tree,
        (node) => node.type === "Pressable" && node.props.accessibilityRole === "switch",
      ).length,
      0,
    );
    assert.equal(previews, 0);
  } finally {
    global.__DEV__ = previousDev;
  }
});

test("configured recovery keeps both phone and email paths", async () => {
  const previousDev = global.__DEV__;
  global.__DEV__ = false;
  try {
    const requests = [];
    const render = loginHarness({
      countries: [
        { country: "NG", name: "Nigeria", callingCode: "+234" },
        { country: "GB", name: "United Kingdom", callingCode: "+44" },
      ],
      onRecovery: async (...args) => {
        requests.push(args);
        return "Recovery requested.";
      },
    });
    let tree = render();
    loginNode(
      tree,
      (node) => node.type === "Pressable" && loginText(node, "Forgot password?"),
    ).props.onPress();
    tree = render();
    loginNode(
      tree,
      (node) =>
        node.type === "Pressable" && node.props.accessibilityLabel === "Country code Nigeria +234",
    ).props.onPress();
    tree = render();
    loginNode(
      tree,
      (node) => node.type === "Pressable" && loginText(node, "United Kingdom"),
    ).props.onPress();
    tree = render();
    loginNode(
      tree,
      (node) => node.type === "RoutelyTextField" && node.props.label === "Phone number (+44)",
    ).props.onChangeText("8012345678");
    loginNode(
      tree,
      (node) => node.type === "RoutelyButton" && node.props.label === "Continue",
    ).props.onPress();
    await new Promise((resolve) => setImmediate(resolve));
    tree = render();
    loginNode(
      tree,
      (node) => node.type === "RoutelyButton" && node.props.label === "Email",
    ).props.onPress();
    tree = render();
    loginNode(
      tree,
      (node) => node.type === "RoutelyTextField" && node.props.label === "Email address",
    ).props.onChangeText("user@example.com");
    loginNode(
      tree,
      (node) => node.type === "RoutelyButton" && node.props.label === "Continue",
    ).props.onPress();
    await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual(requests, [
      ["phone", "8012345678", "GB"],
      ["email", "user@example.com", "GB"],
    ]);
  } finally {
    global.__DEV__ = previousDev;
  }
});

test("Entry uses light status-bar content only for the emerald Rider demo", () => {
  let pathname = "/demo/rider";
  const demo = { isDemoApk: true };
  let stateIndex = 0;
  const { default: RootLayout } = loadSource(
    path.join(__dirname, "..", "..", "..", "apps", "entry", "app", "_layout.tsx"),
    {
      "react/jsx-runtime": { jsx, jsxs: jsx },
      "expo-constants": { default: { expoConfig: {} } },
      "expo-router": { Stack: "Stack", usePathname: () => pathname },
      react: {
        useCallback: (callback) => callback,
        useEffect: () => {},
        useState: () => [
          stateIndex++ % 2 === 0 ? { status: "ready", preferences: {} } : true,
          () => {},
        ],
      },
      "react-native-safe-area-context": { SafeAreaProvider: "SafeAreaProvider" },
      "expo-status-bar": { StatusBar: "StatusBar" },
      "@routely/ui-mobile": {
        AppearanceFrame: "AppearanceFrame",
        AppearanceProvider: "AppearanceProvider",
        useAppearance: () => ({ mode }),
        useRoutelyFonts: () => [true, null],
        WebBaseStyles: "WebBaseStyles",
      },
      "../src/features/first-launch/entry-context": {
        EntryPreferencesProvider: "EntryPreferencesProvider",
      },
      "../src/features/first-launch/storage": {},
      "../src/features/first-launch/splash-screen": { SplashScreen: "SplashScreen" },
      "../src/features/first-launch/demo": demo,
      "../src/features/auth/auth-context": {
        EntryAuthProvider: "EntryAuthProvider",
        useEntryAuth: () => ({ state: { status: "ready" } }),
      },
      "../../customer/src/features/delivery-journey/delivery-preview": {
        DeliveryPreviewProvider: "DeliveryPreviewProvider",
      },
      "../../rider/src/features/active-delivery/rider-delivery-demo": {
        RiderDeliveryDemoProvider: "RiderDeliveryDemoProvider",
      },
    },
  );
  const findEntryStatusBar = (node) => {
    if (node === null || typeof node !== "object") return undefined;
    if (node.type?.name === "EntryStatusBar") return node;
    const children = node.props?.children;
    const childNodes = Array.isArray(children) ? children : [children];
    for (const child of childNodes) {
      const match = findEntryStatusBar(child);
      if (match) return match;
    }
    return undefined;
  };
  for (const [demoEnabled, route, appearance, expected] of [
    [true, "/demo/rider", "emerald", "light"],
    [true, "/demo/rider", "lime", "dark"],
    [true, "/demo/customer", "emerald", "dark"],
    [false, "/demo/rider", "emerald", "dark"],
  ]) {
    demo.isDemoApk = demoEnabled;
    pathname = route;
    mode = appearance;
    stateIndex = 0;
    const root = RootLayout();
    const statusBar = findEntryStatusBar(root);
    assert.ok(statusBar, "EntryStatusBar is rendered in the root layout");
    assert.equal(statusBar.type(statusBar.props).props.style, expected);
  }
});
