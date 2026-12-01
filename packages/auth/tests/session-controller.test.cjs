const assert = require("node:assert/strict");
const { test } = require("node:test");
const { AuthSessionController } = require("../dist/session-controller.js");

function makeSession(id) {
  return { user: { id }, access_token: `token-${id}` };
}

function createHarness({
  initialSession = null,
  getSession,
  loadAccount = async (session) => ({ profileId: session.user.id }),
} = {}) {
  let session = initialSession;
  let sessionListener;
  let unsubscribeCount = 0;
  let getSessionCalls = 0;
  const gateway = {
    getSession: async () => {
      getSessionCalls += 1;
      return getSession ? getSession(getSessionCalls) : { session, error: null };
    },
    subscribe: (listener) => {
      sessionListener = listener;
      return () => {
        unsubscribeCount += 1;
      };
    },
    loadAccount,
  };
  const controller = new AuthSessionController(gateway);
  return {
    controller,
    emit(nextSession) {
      session = nextSession;
      sessionListener?.(nextSession);
    },
    get unsubscribeCount() {
      return unsubscribeCount;
    },
    getSessionCalls() {
      return getSessionCalls;
    },
  };
}

function waitForState(controller, predicate) {
  if (predicate(controller.state)) return Promise.resolve(controller.state);
  return new Promise((resolve, reject) => {
    let unsubscribe = () => {};
    const timer = setTimeout(() => {
      unsubscribe();
      reject(new Error("Timed out waiting for auth state."));
    }, 1000);
    unsubscribe = controller.subscribe((state) => {
      if (!predicate(state)) return;
      clearTimeout(timer);
      unsubscribe();
      resolve(state);
    });
    if (predicate(controller.state)) {
      clearTimeout(timer);
      unsubscribe();
      resolve(controller.state);
    }
  });
}

async function waitFor(predicate) {
  for (let attempt = 0; attempt < 100; attempt += 1) {
    if (predicate()) return;
    await new Promise((resolve) => setImmediate(resolve));
  }
  throw new Error("Timed out waiting for auth operation.");
}

test("restores the initial authenticated session and account", async () => {
  const harness = createHarness({ initialSession: makeSession("user-a") });
  const state = await harness.controller.start();

  assert.equal(state.status, "authenticated");
  assert.equal(state.account.profileId, "user-a");
});

test("starts signed out when there is no saved session", async () => {
  const harness = createHarness();
  const state = await harness.controller.start();

  assert.equal(state.status, "signed-out");
});

test("refreshes after sign-in and clears access after sign-out", async () => {
  const harness = createHarness();
  await harness.controller.start();
  const signedIn = await harness.controller.runAfterSignIn(async () => {
    harness.emit(makeSession("user-a"));
  });
  assert.equal(signedIn.status, "authenticated");

  await harness.controller.runAfterSignOut(async () => {
    harness.emit(null);
  });
  assert.equal(harness.controller.state.status, "signed-out");
});

test("auth-state changes replace the current account", async () => {
  const harness = createHarness();
  await harness.controller.start();
  harness.emit(makeSession("user-b"));

  const state = await waitForState(
    harness.controller,
    (current) => current.status === "authenticated",
  );
  assert.equal(state.status, "authenticated");
  assert.equal(state.account.profileId, "user-b");
});

test("ignores stale account requests completed after a newer session", async () => {
  const requests = new Map();
  const harness = createHarness({
    initialSession: makeSession("user-old"),
    loadAccount: (session) => new Promise((resolve) => requests.set(session.user.id, resolve)),
  });
  const initialLoad = harness.controller.start();
  await waitFor(() => requests.has("user-old"));
  harness.emit(makeSession("user-new"));
  await waitFor(() => requests.has("user-new"));

  requests.get("user-new")({ profileId: "user-new" });
  await waitForState(harness.controller, (state) => state.status === "authenticated");
  requests.get("user-old")({ profileId: "user-old" });
  await initialLoad;

  assert.equal(harness.controller.state.status, "authenticated");
  assert.equal(harness.controller.state.account.profileId, "user-new");
});

test("account failures fail closed and can be retried", async () => {
  let loads = 0;
  const harness = createHarness({
    initialSession: makeSession("user-a"),
    loadAccount: async (session) => {
      loads += 1;
      if (loads === 1) throw new Error("private provider details");
      return { profileId: session.user.id };
    },
  });
  const failed = await harness.controller.start();

  assert.equal(failed.status, "account-error");
  assert.match(failed.message, /Access remains unavailable/);
  assert.doesNotMatch(failed.message, /private provider details/);

  const retried = await harness.controller.refreshAccount();
  assert.equal(retried.status, "authenticated");
  assert.equal(retried.account.profileId, "user-a");
});

test("invalid or expired sessions fail closed and retry to signed out", async () => {
  const harness = createHarness({
    getSession: (call) =>
      call === 1
        ? { session: null, error: new Error("expired provider token") }
        : { session: null, error: null },
  });
  const failed = await harness.controller.start();

  assert.equal(failed.status, "session-error");
  assert.match(failed.message, /retry/);
  assert.doesNotMatch(failed.message, /expired provider token/);
  assert.equal((await harness.controller.refresh()).status, "signed-out");
});

test("cleans up auth subscriptions and ignores events after unmount", async () => {
  const harness = createHarness();
  await harness.controller.start();
  harness.controller.stop();
  harness.emit(makeSession("late-user"));

  assert.equal(harness.unsubscribeCount, 1);
  assert.equal(harness.controller.state.status, "signed-out");
});
