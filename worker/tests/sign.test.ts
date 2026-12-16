import assert from "node:assert/strict";
import test from "node:test";

import { handleSign } from "../src/api/sign";
import { issueServiceToken } from "../src/auth/service-token";
import type { Env } from "../src/env";

const serviceSecret = "test-only-service-token-secret-that-is-long-enough";

function testEnv(): Env {
  return {
    UPLOAD_AUTH_MODE: "app-store",
    R2_ACCOUNT_ID: "0123456789abcdef0123456789abcdef",
    R2_BUCKET: "test-recordings",
    R2_ACCESS_KEY_ID: "test-access-key",
    R2_SECRET_ACCESS_KEY: "test-secret-key",
    R2_PUB_HOST: "media.example.test",
    APP_APPLE_ID: "1234567890",
    SERVICE_TOKEN_SECRET: serviceSecret,
    MAX_UPLOAD_BYTES: "1048576",
    SIGN_LIMITER: { limit: async () => ({ success: true }) },
  };
}

test("sign rejects callers without an entitlement token", async () => {
  const response = await handleSign(
    new Request("https://share.example.test/sign", {
      method: "POST",
      body: JSON.stringify({ ext: "mov", sizeBytes: 20 }),
    }),
    testEnv()
  );
  assert.equal(response.status, 401);
});

test("official mode never accepts a configured self-hosted bypass token", async () => {
  const env = testEnv();
  env.SELF_HOSTED_UPLOAD_TOKEN = "private-static-token-that-is-long-enough";
  const response = await handleSign(
    new Request("https://share.example.test/sign", {
      method: "POST",
      headers: { Authorization: `Bearer ${env.SELF_HOSTED_UPLOAD_TOKEN}` },
      body: JSON.stringify({ ext: "mov", sizeBytes: 20 }),
    }),
    env
  );
  assert.equal(response.status, 401);
});

test("self-hosted mode accepts its explicitly configured static token", async () => {
  const env = testEnv();
  env.UPLOAD_AUTH_MODE = "self-hosted";
  env.SELF_HOSTED_UPLOAD_TOKEN = "private-static-token-that-is-long-enough";
  const response = await handleSign(
    new Request("https://private.example.test/sign", {
      method: "POST",
      headers: {
        Authorization: `Bearer ${env.SELF_HOSTED_UPLOAD_TOKEN}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ ext: "mov", sizeBytes: 20 }),
    }),
    env
  );
  assert.equal(response.status, 200);
});

test("self-hosted mode rejects a weak static token", async () => {
  const env = testEnv();
  env.UPLOAD_AUTH_MODE = "self-hosted";
  env.SELF_HOSTED_UPLOAD_TOKEN = "too-short";
  const response = await handleSign(
    new Request("https://private.example.test/sign", {
      method: "POST",
      headers: { Authorization: "Bearer too-short" },
      body: JSON.stringify({ ext: "mov", sizeBytes: 20 }),
    }),
    env
  );
  assert.equal(response.status, 401);
});

async function signed(body: unknown, env = testEnv()): Promise<Response> {
  const { token } = await issueServiceToken(serviceSecret);
  return handleSign(
    new Request("https://share.example.test/sign", {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(body),
    }),
    env
  );
}

for (const [ext, format, contentType] of [
  [undefined, "mov", "video/quicktime"],
  ["mov", "mov", "video/quicktime"],
  ["MOV", "mov", "video/quicktime"],
  ["mp4", "mp4", "video/mp4"],
  ["MP4", "mp4", "video/mp4"],
]) {
  test(`sign binds size, cache policy, and media type for ${ext ?? "legacy Mac clients"}`, async () => {
    const response = await signed({ ext, sizeBytes: 20 });
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("Cache-Control"), "no-store");
    const body = await response.json() as {
      uploadUrl: string;
      publicUrl: string;
      requiredHeaders: Record<string, string>;
    };
    assert.deepEqual(body.requiredHeaders, {
      "Content-Length": "20",
      "Content-Type": contentType,
      "Cache-Control": "no-store",
    });
    const url = new URL(body.uploadUrl);
    assert.equal(url.searchParams.get("X-Amz-Expires"), "900");
    assert.equal(url.searchParams.get("X-Amz-SignedHeaders"), "cache-control;content-length;content-type;host");
    assert.match(url.searchParams.get("X-Amz-Signature") ?? "", /^[a-f0-9]{64}$/);
    const filename = url.pathname.split("/").at(-1)!;
    assert.match(filename, /^[a-zA-Z0-9]{10}\.(mov|mp4)$/);
    assert.ok(filename.endsWith(`.${format}`));
    assert.equal(url.pathname, `/test-recordings/recordings/${filename}`);
    assert.equal(body.publicUrl, `https://share.example.test/v/${filename}`);
  });
}

test("MP4 requests require authorization and respect the signing rate limit", async () => {
  const request = new Request("https://share.example.test/sign", {
    method: "POST",
    body: JSON.stringify({ ext: "mp4", sizeBytes: 20 }),
  });
  assert.equal((await handleSign(request, testEnv())).status, 401);
  const limited = { ...testEnv(), SIGN_LIMITER: { limit: async () => ({ success: false }) } };
  assert.equal((await signed({ ext: "mp4", sizeBytes: 20 }, limited)).status, 429);
});

test("sign requires a positive integer size within the configured limit", async () => {
  for (const ext of ["mov", "mp4"]) {
    for (const sizeBytes of [undefined, 0, -1, 2.5, "20", Number.MAX_SAFE_INTEGER + 1]) {
      assert.equal((await signed({ ext, sizeBytes })).status, 400);
    }
    assert.equal((await signed({ ext, sizeBytes: 1_048_576 })).status, 200);
    assert.equal((await signed({ ext, sizeBytes: 1_048_577 })).status, 413);
  }
});

test("sign rejects unsupported types and malformed extensions", async () => {
  for (const ext of ["html", "", ".mp4", "mov ", "mp4\n", "mp4.js", "video/mp4", "webm", 42, null, ["mov"]]) {
    assert.equal((await signed({ ext, sizeBytes: 20 })).status, 400, JSON.stringify(ext));
  }
  assert.equal((await signed(null)).status, 400);
});

test("sign rejects an oversized JSON body", async () => {
  const { token } = await issueServiceToken(serviceSecret);
  const response = await handleSign(
    new Request("https://share.example.test/sign", {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ ext: "mov", sizeBytes: 20, padding: "x".repeat(1_024) }),
    }),
    testEnv()
  );
  assert.equal(response.status, 413);
});
