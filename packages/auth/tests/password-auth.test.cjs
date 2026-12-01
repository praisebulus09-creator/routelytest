const assert = require("node:assert/strict");
const { test } = require("node:test");
const {
  PasswordAuthError,
  getRoutelyAuthConfigurationStatus,
  normalizePhoneNumber,
  signInWithPassword,
  validateSignupDetails,
} = require("../dist/index.js");

test("Supabase client configuration accepts public URLs and rejects missing or malformed values", () => {
  assert.equal(getRoutelyAuthConfigurationStatus(undefined, "public-key"), "missing");
  assert.equal(getRoutelyAuthConfigurationStatus("https://project.supabase.co", ""), "missing");
  assert.equal(
    getRoutelyAuthConfigurationStatus("https://project.supabase.co", "public-key"),
    "configured",
  );
  assert.equal(
    getRoutelyAuthConfigurationStatus("http://localhost:54321", "public-key"),
    "configured",
  );
  assert.equal(
    getRoutelyAuthConfigurationStatus("http://127.0.0.1:54321", "public-key"),
    "configured",
  );
  assert.equal(
    getRoutelyAuthConfigurationStatus("not-a-url", "public-key"),
    "invalid_url",
  );
  assert.equal(
    getRoutelyAuthConfigurationStatus("ftp://project.supabase.co", "public-key"),
    "invalid_url",
  );
  assert.equal(
    getRoutelyAuthConfigurationStatus("http://project.supabase.co", "public-key"),
    "invalid_url",
  );
});

test("signup validates and normalizes shared identity details", () => {
  assert.deepEqual(
    validateSignupDetails({
      username: " rider ",
      firstName: " Ada ",
      surname: " Obi ",
      email: " ada@example.com ",
      phone: "08012345678",
    }),
    {
      valid: true,
      details: {
        username: "rider",
        firstName: "Ada",
        surname: "Obi",
        email: "ada@example.com",
        phone: "+2348012345678",
      },
    },
  );
  const international = validateSignupDetails({
    username: "rider",
    firstName: "Ada",
    surname: "Obi",
    email: "ada@example.com",
    phone: "+442079460000",
  });
  assert.equal(international.valid && international.details.phone, "+442079460000");
});

test("signup reports invalid fields without returning identity details", () => {
  const result = validateSignupDetails({
    username: " ",
    firstName: "",
    surname: " ",
    email: "not-an-email",
    phone: "invalid",
  });
  assert.equal(result.valid, false);
  assert.deepEqual(Object.keys(result.errors).sort(), [
    "email",
    "firstName",
    "phone",
    "surname",
    "username",
  ]);
  assert.equal("details" in result, false);
});

test("login normalizes Nigerian local and international numbers", () => {
  assert.equal(normalizePhoneNumber("08012345678", "NG"), "+2348012345678");
  assert.equal(normalizePhoneNumber("+442079460000", "NG"), "+442079460000");
  assert.equal(normalizePhoneNumber("not-a-phone", "NG"), null);
});

function client(response) {
  return { auth: { signInWithPassword: async () => response } };
}

test("password login requires a real provider session", async () => {
  await signInWithPassword(
    client({ data: { session: {} }, error: null }),
    { email: "rider@example.com" },
    "password",
  );
  await assert.rejects(
    signInWithPassword(
      client({ data: { session: null }, error: null }),
      { email: "rider@example.com" },
      "password",
    ),
    (error) => error instanceof PasswordAuthError && error.kind === "unknown",
  );
});

test("invalid inputs do not call the provider", async () => {
  const unused = {
    auth: {
      signInWithPassword: () => {
        throw new Error("unexpected call");
      },
    },
  };
  await assert.rejects(
    signInWithPassword(unused, { phone: "123" }, "password"),
    (error) => error instanceof PasswordAuthError && error.kind === "invalid_input",
  );
  await assert.rejects(
    signInWithPassword(unused, { email: "bad-email" }, "password"),
    (error) => error instanceof PasswordAuthError && error.kind === "invalid_input",
  );
});

test("provider credential errors do not reveal account existence", async () => {
  const messages = await Promise.all(
    ["User not found", "Wrong password"].map(async (message) => {
      try {
        await signInWithPassword(
          client({ data: {}, error: { status: 400, message } }),
          { email: "rider@example.com" },
          "password",
        );
      } catch (error) {
        assert.equal(error.kind, "credentials");
        return error.message;
      }
      assert.fail("Expected sign-in to fail");
    }),
  );
  assert.equal(messages[0], messages[1]);
});

test("network and rate-limit failures are surfaced separately", async () => {
  await assert.rejects(
    signInWithPassword(
      client({ data: {}, error: { status: 429 } }),
      { email: "rider@example.com" },
      "password",
    ),
    (error) => error instanceof PasswordAuthError && error.kind === "rate_limit",
  );
  await assert.rejects(
    signInWithPassword(
      {
        auth: {
          signInWithPassword: async () => {
            throw new TypeError("fetch failed");
          },
        },
      },
      { email: "rider@example.com" },
      "password",
    ),
    (error) => error instanceof PasswordAuthError && error.kind === "network",
  );
});
