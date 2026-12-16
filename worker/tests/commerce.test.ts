import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";
import { commerceInternals, handleCommerce } from "../src/commerce";
import { renderHome } from "../src/views/home";
import type { Env } from "../src/env";

const publishToken = "release-publish-token-that-is-at-least-thirty-two-characters";
const updateToken = "sparkle-update-token-that-is-at-least-thirty-two-characters";
const sha256 = "a".repeat(64);

function fakeEnv() {
  const objects = new Map<string, {
    bytes: Uint8Array; customMetadata?: Record<string, string>; checksum?: string;
  }>();
  const bucket = {
    async head(key: string) {
      const value = objects.get(key);
      return value ? { key, size: value.bytes.byteLength, httpEtag: '"etag"', customMetadata: value.customMetadata } : null;
    },
    async get(key: string) {
      const value = objects.get(key);
      if (!value) return null;
      return {
        key, size: value.bytes.byteLength, httpEtag: '"etag"', customMetadata: value.customMetadata,
        checksums: { toJSON: () => ({ sha256: value.checksum }) },
        body: new Response(value.bytes).body,
        async arrayBuffer() { return value.bytes.slice().buffer; },
        async json() { return JSON.parse(new TextDecoder().decode(value.bytes)); },
      };
    },
    async put(key: string, body: ReadableStream | ArrayBuffer, options?: R2PutOptions) {
      const bytes = body instanceof ArrayBuffer
        ? new Uint8Array(body)
        : new Uint8Array(await new Response(body).arrayBuffer());
      objects.set(key, { bytes, customMetadata: options?.customMetadata });
      return { key, size: bytes.byteLength };
    },
  };
  const env = {
    RELEASES: bucket,
    RELEASE_PUBLISH_TOKEN: publishToken,
    SPARKLE_UPDATE_TOKEN: updateToken,
    STRIPE_SECRET_KEY: "sk_test_1234567890",
    STRIPE_PRICE_ID: "price_current",
    STRIPE_ALLOWED_PRICE_IDS: "price_old",
    CHECKOUT_BASE_URL: "https://screencast.to",
  } as unknown as Env;
  return { env, objects };
}

function upload(path: string, body: BodyInit, contentType: string, extra: Record<string, string> = {}) {
  const length = body instanceof Uint8Array ? body.byteLength : Buffer.byteLength(String(body));
  return new Request(`https://screencast.to/api/publish?path=${encodeURIComponent(path)}`, {
    method: "PUT",
    headers: {
      Authorization: `Bearer ${publishToken}`,
      "Content-Length": String(length),
      "Content-Type": contentType,
      ...extra,
    },
    body,
  });
}

test("commerce validates release manifests, allowlisted prices, and bearer tokens", () => {
  const manifest = {
    product: "screencast-mac", version: "3.0.0", pathname: "releases/screencast-3.0.0.dmg",
    appcastPath: "releases/appcast-3.0.0.xml", size: 3, sha256,
  };
  assert.equal(commerceInternals.validManifest(manifest), true);
  assert.equal(commerceInternals.validManifest({ ...manifest, pathname: "releases/other.dmg" }), false);
  assert.deepEqual([...commerceInternals.priceIds(fakeEnv().env)], ["price_current", "price_old"]);
  assert.equal(commerceInternals.tokenMatches(new Request("https://example.com", {
    headers: { Authorization: `Bearer ${updateToken}` },
  }), updateToken), true);
});

test("release publication keeps versioned objects immutable and publishes the manifest last", async () => {
  const { env, objects } = fakeEnv();
  const dmg = new Uint8Array([1, 2, 3]);
  let response = await handleCommerce(upload("releases/screencast-3.0.0.dmg", dmg,
    "application/x-apple-diskimage", { "X-Release-SHA256": sha256 }), env);
  assert.equal(response?.status, 200);
  assert.equal((await handleCommerce(upload("releases/screencast-3.0.0.dmg", dmg,
    "application/x-apple-diskimage", { "X-Release-SHA256": sha256 }), env))?.status, 409);

  const appcast = "<rss/>";
  response = await handleCommerce(upload("releases/appcast-3.0.0.xml", appcast, "application/xml"), env);
  assert.equal(response?.status, 200);

  const manifest = JSON.stringify({
    product: "screencast-mac", version: "3.0.0", pathname: "releases/screencast-3.0.0.dmg",
    appcastPath: "releases/appcast-3.0.0.xml", size: 3, sha256,
  });
  response = await handleCommerce(upload("releases/current.json", manifest, "application/json"), env);
  assert.equal(response?.status, 200);
  assert.equal(objects.has("releases/current.json"), true);
});

test("release publication rejects bad authorization, unrelated paths, and incomplete manifests", async () => {
  const { env } = fakeEnv();
  const unauthorized = upload("releases/appcast-3.0.0.xml", "<rss/>", "application/xml");
  unauthorized.headers.set("Authorization", "Bearer wrong");
  assert.equal((await handleCommerce(unauthorized, env))?.status, 401);
  assert.equal((await handleCommerce(upload("private/data.json", "{}", "application/json"), env))?.status, 400);
  const manifest = JSON.stringify({
    product: "screencast-mac", version: "3.0.0", pathname: "releases/screencast-3.0.0.dmg",
    appcastPath: "releases/appcast-3.0.0.xml", size: 3, sha256,
  });
  assert.equal((await handleCommerce(upload("releases/current.json", manifest, "application/json"), env))?.status, 409);
});

test("the sharing homepage links directly to the free installer on the product host", () => {
  const home = renderHome();
  assert.match(home, /href="https:\/\/screencast\.to\/api\/download"/);
  assert.doesNotMatch(home, /\$29|one purchase|checkout|productivity bundle|\/bundle\//i);
});

test("old checkout pages cannot start a new payment", async () => {
  const { env } = fakeEnv();
  const dependencies = { stripeFactory: () => assert.fail("Unexpected Stripe request") };
  const config = await handleCommerce(new Request("https://screencast.to/api/config"), env, dependencies);
  assert.deepEqual(await config?.json(), { enabled: false, mode: null, price: null, downloadReady: false });
  const checkout = await handleCommerce(new Request("https://screencast.to/api/checkout", {
    method: "POST",
  }), env, dependencies);
  assert.equal(checkout?.status, 303);
  assert.equal(checkout?.headers.get("Location"), "/#download");
});

const desktopPath = "https://screencast.to/downloads/4.0.0/Screencast.dmg";
const desktopHash = "58d485239c6be00ef9a5f4a97d962dab769e815d1e7716455ad10e26362da280";
const desktopKey = `releases/desktop/4.0.0/${desktopHash}/Screencast.dmg`;
const desktopSize = 10_006_087;

test("the 4.0 Mac installer streams only the pinned image without reading the Sparkle manifest", async () => {
  const { env, objects } = fakeEnv();
  objects.set(desktopKey, { bytes: new Uint8Array(desktopSize) });
  const read = env.RELEASES.get.bind(env.RELEASES);
  const head = env.RELEASES.head.bind(env.RELEASES);
  const calls: string[] = [];
  const traced = { ...env, RELEASES: {
    get(key: string) { calls.push("get " + key); return read(key); },
    head(key: string) { calls.push("head " + key); return head(key); },
  } } as Env;
  for (const method of ["GET", "HEAD"]) {
    const request = new Request(desktopPath + "?file=sharing-auth/private", { method });
    const response = (await handleCommerce(request, traced))!;
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("Content-Disposition"), 'attachment; filename="Screencast.dmg"');
    assert.equal(response.headers.get("Content-Type"), "application/x-apple-diskimage");
    assert.equal(response.headers.get("Content-Length"), String(desktopSize));
    assert.equal(response.headers.get("X-Content-Type-Options"), "nosniff");
    assert.equal((await response.arrayBuffer()).byteLength, method === "HEAD" ? 0 : desktopSize);
  }
  assert.deepEqual(calls, ["get " + desktopKey, "head " + desktopKey]);
});

test("the 4.0 Mac installer rejects missing and mismatched objects, other names and writes", async () => {
  const { env, objects } = fakeEnv();
  const unavailable = async () => {
    for (const method of ["GET", "HEAD"]) {
      const response = (await handleCommerce(new Request(desktopPath, { method }), env))!;
      assert.equal(response.status, 503);
      assert.equal(response.headers.has("Content-Disposition"), false);
      assert.equal(response.body, null);
    }
  };
  await unavailable();
  objects.set(desktopKey, { bytes: new Uint8Array([1]) });
  await unavailable();
  objects.set(desktopKey, { bytes: new Uint8Array(desktopSize), customMetadata: { sha256 } });
  await unavailable();
  for (const name of ["Screencast.zip", "other.dmg", "Screencast.dmg/subpath", "sharing-auth%2Fprivate"]) {
    assert.equal(await handleCommerce(new Request(new URL(name, desktopPath)), env), null);
  }
  const write = await handleCommerce(new Request(desktopPath, { method: "PUT" }), env);
  assert.equal(write?.status, 405);
  assert.equal(write?.headers.get("Allow"), "GET, HEAD");
});

const windowsPath = "https://screencast.to/downloads/4.0.1/Screencast.exe";
const windowsHash = "7985a78b324280c67fd6c5ba32bbfc141e8783fe51e356e3dc65313805c5fdf9";
const windowsKey = `releases/desktop/4.0.1/${windowsHash}/Screencast.exe`;

test("Windows GET and HEAD verify the installer bytes even without upload metadata", async () => {
  const { env, objects } = fakeEnv();
  const bytes = new Uint8Array([0x4d, 0x5a, 1, 2, 3]);
  const hash = createHash("sha256").update(bytes).digest("hex");
  const dependencies = { windowsInstaller: { size: bytes.byteLength, sha256: hash } };
  const key = `releases/desktop/4.0.1/${hash}/Screencast.exe`;
  for (const method of ["GET", "HEAD"]) {
    const download = () => handleCommerce(new Request(windowsPath + "?file=sharing-auth/private", { method }),
      env, dependencies);
    objects.set(key, { bytes });
    const response = (await download())!;
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("Content-Disposition"), 'attachment; filename="Screencast.exe"');
    assert.equal(response.headers.get("Content-Type"), "application/octet-stream");
    assert.equal(response.headers.get("Content-Length"), String(bytes.byteLength));
    assert.equal(response.headers.get("X-Content-Type-Options"), "nosniff");
    assert.match(response.headers.get("Cache-Control")!, /no-store/);
    if (method === "HEAD") assert.equal(response.body, null);
    else assert.deepEqual(new Uint8Array(await response.arrayBuffer()), bytes);

    objects.set(key, { bytes, customMetadata: { sha256 } });
    assert.equal((await download())?.status, 503);
    objects.set(key, { bytes, checksum: sha256 });
    assert.equal((await download())?.status, 503);
    objects.set(key, { bytes: bytes.slice(1) });
    assert.equal((await download())?.status, 503);
    objects.set(key, { bytes: bytes.slice().reverse(), customMetadata: { sha256: hash }, checksum: hash });
    assert.equal((await download())?.status, 503);
  }
});

test("Windows rejects unavailable or corrupt releases even with matching production metadata", async () => {
  const { env, objects } = fakeEnv();
  const read = env.RELEASES.get.bind(env.RELEASES);
  const calls: string[] = [];
  const traced = { ...env, RELEASES: {
    get(key: string) { calls.push(key); return read(key); },
  } } as Env;
  for (const method of ["GET", "HEAD"]) {
    const download = () => handleCommerce(new Request(windowsPath, { method }), traced);
    objects.clear();
    assert.equal((await download())?.status, 503);
    objects.set(windowsKey, {
      bytes: new Uint8Array(3_218_255), customMetadata: { sha256: windowsHash }, checksum: windowsHash,
    });
    const response = (await download())!;
    assert.equal(response.status, 503);
    assert.equal(response.headers.has("Content-Disposition"), false);
    assert.equal(response.body, null);
  }
  assert.deepEqual(calls, Array(4).fill(windowsKey));
});

test("the original Windows preview link stays pinned to the 4.0.0 installer", async () => {
  const { env } = fakeEnv();
  const legacy = "releases/desktop/4.0.0/f7788971d4d6e73accfbf665c825891a42552245a70134d326500cbc0179e1c2/Screencast.exe";
  const requested: string[] = [];
  const traced = { ...env, RELEASES: {
    async get(key: string) { requested.push(key); return null; },
  } } as Env;
  const response = await handleCommerce(new Request(windowsPath.replace("4.0.1", "4.0.0")), traced);
  assert.equal(response?.status, 503);
  assert.deepEqual(requested, [legacy]);
});

test("Windows rejects other paths and methods without accessing the release bucket", async () => {
  const { env } = fakeEnv();
  const unavailable = { ...env, RELEASES: {
    get() { assert.fail("Unexpected bucket read"); },
  } } as Env;
  for (const path of ["Other.exe", "Screencast.EXE", "Screencast.exe/subpath", "../4.0.2/Screencast.exe",
    "Screencast%2Eexe", "sharing-auth%2Fprivate"]) {
    assert.equal(await handleCommerce(new Request(new URL(path, windowsPath)), unavailable), null);
  }
  for (const method of ["PUT", "POST", "DELETE"]) {
    const response = (await handleCommerce(new Request(windowsPath, { method }), unavailable))!;
    assert.equal(response.status, 405);
    assert.equal(response.headers.get("Allow"), "GET, HEAD");
  }
});

test("free downloads follow the current release without a cookie, Stripe, or a version in the URL", async () => {
  const { env, objects } = fakeEnv();
  env.STRIPE_SECRET_KEY = "";
  env.STRIPE_PRICE_ID = "";
  const download = (method = "GET") => handleCommerce(new Request("https://screencast.to/api/download", { method }),
    env, { stripeFactory: () => assert.fail("Unexpected Stripe request") });

  for (const version of ["3.0.0", "3.1.0"]) {
    const bytes = new TextEncoder().encode(version);
    const manifest = {
      product: "screencast-mac", version, pathname: `releases/screencast-${version}.dmg`,
      appcastPath: `releases/appcast-${version}.xml`, size: bytes.length, sha256,
    };
    objects.set("releases/current.json", { bytes: new TextEncoder().encode(JSON.stringify(manifest)) });
    objects.set(manifest.pathname, { bytes, customMetadata: { sha256 } });
    for (const method of ["GET", "HEAD"]) {
      const response = (await download(method))!;
      assert.equal(response.status, 200);
      assert.equal(response.headers.get("Content-Disposition"), `attachment; filename="screencast-${version}.dmg"`);
      assert.equal(response.headers.get("Content-Type"), "application/x-apple-diskimage");
      assert.equal(response.headers.get("Content-Length"), String(bytes.length));
      assert.equal(response.headers.get("Set-Cookie"), null);
      assert.equal(await response.text(), method === "HEAD" ? "" : version);
    }
  }
});

test("free downloads reject missing releases, invalid paths, and mismatched files", async () => {
  const { env, objects } = fakeEnv();
  const request = new Request("https://screencast.to/api/download?file=sharing-auth/private");
  const unavailable = async () => assert.equal((await handleCommerce(request, env))?.status, 503);
  await unavailable();
  const manifest = {
    product: "screencast-mac", version: "3.0.0", pathname: "releases/screencast-3.0.0.dmg",
    appcastPath: "releases/appcast-3.0.0.xml", size: 3, sha256,
  };
  const bytes = new Uint8Array([1, 2, 3]);
  objects.set("sharing-auth/private", { bytes, customMetadata: { sha256 } });
  objects.set("releases/current.json", {
    bytes: new TextEncoder().encode(JSON.stringify({ ...manifest, pathname: "sharing-auth/private" })),
  });
  await unavailable();
  objects.set("releases/current.json", { bytes: new TextEncoder().encode(JSON.stringify(manifest)) });
  await unavailable();
  objects.set(manifest.pathname, { bytes, customMetadata: { sha256: "b".repeat(64) } });
  await unavailable();
  objects.set(manifest.pathname, { bytes: bytes.slice(0, 2), customMetadata: { sha256 } });
  await unavailable();
});

test("only the approved full-discount order can verify a complimentary purchase", async () => {
  const { env } = fakeEnv();
  const coupon = "PrivateComplimentaryCoupon", id = "cs_test_1234567890123456";
  const session = { id, mode: "payment", livemode: false, status: "complete", payment_status: "no_payment_required",
    payment_intent: null, amount_total: 0, amount_subtotal: 2900, total_details: { amount_discount: 2900 },
    discounts: [{ coupon: { id: coupon }, promotion_code: null }], metadata: { product: "screencast-mac" },
    line_items: { has_more: false, data: [{ quantity: 1, price: { id: "price_current" } }] } };
  const stripe = { checkout: { sessions: { async retrieve() { return session; } } } };
  const call = (path: string) => handleCommerce(new Request(`https://screencast.to/api/${path}`, {
    headers: { Cookie: `__Host-screencast-purchase=${id}` },
  }), env, { stripeFactory: () => stripe as unknown as import("stripe").default });

  for (const paymentStatus of ["paid", "no_payment_required"]) {
    session.payment_status = paymentStatus;
    for (const configured of [undefined, "OtherCoupon", coupon]) {
      env.STRIPE_COMPLIMENTARY_COUPON_ID = configured;
      const eligible = configured === coupon;
      const status = (await call("status"))!;
      assert.equal(status.status, eligible ? 200 : 403);
      assert.deepEqual(await status.json(), { paid: eligible, pending: false, mode: "test" });
    }
  }
});

test("Sparkle serves only the current named update through its clean release URL", async () => {
  const { env, objects } = fakeEnv();
  const dmg = new Uint8Array([1, 2, 3]);
  const manifest = {
    product: "screencast-mac", version: "3.0.0", pathname: "releases/screencast-3.0.0.dmg",
    appcastPath: "releases/appcast-3.0.0.xml", size: dmg.byteLength, sha256,
  };
  objects.set("releases/current.json", {
    bytes: new TextEncoder().encode(JSON.stringify(manifest)),
  });
  objects.set(manifest.pathname, { bytes: dmg, customMetadata: { sha256 } });

  const authorized = { Authorization: `Bearer ${updateToken}` };
  let response = await handleCommerce(new Request(
    "https://screencast.to/api/update/screencast-3.0.0.dmg", { headers: authorized }), env);
  assert.equal(response?.status, 200);
  assert.equal(response?.headers.get("Content-Type"), "application/x-apple-diskimage");

  response = await handleCommerce(new Request(
    "https://screencast.to/api/update/screencast-2.0.0.dmg", { headers: authorized }), env);
  assert.equal(response?.status, 404);
  assert.equal((await handleCommerce(new Request(
    "https://screencast.to/api/update/screencast-3.0.0.dmg"), env))?.status, 401);
});
