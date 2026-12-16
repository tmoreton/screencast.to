import Stripe from "stripe";
import type { Env } from "./env";

const PRODUCT = "screencast-mac";
const DEFAULT_MANIFEST = "releases/current.json";
const VERSION = /^[1-9][0-9]{0,3}\.(?:0|[1-9][0-9]?)\.(?:0|[1-9][0-9]?)$/;
const SHA256 = /^[a-f0-9]{64}$/;
const SESSION = /^cs_(?:test|live)_[A-Za-z0-9]{10,}$/;
const COOKIE = "__Host-screencast-purchase";
const COOKIE_AGE = 30 * 24 * 60 * 60;
const WINDOWS_INSTALLERS = [
  { version: "4.0.1", sha256: "7985a78b324280c67fd6c5ba32bbfc141e8783fe51e356e3dc65313805c5fdf9", size: 3_218_255 },
  { version: "4.0.0", sha256: "f7788971d4d6e73accfbf665c825891a42552245a70134d326500cbc0179e1c2", size: 3_218_697 },
];

interface ReleaseManifest {
  product: "screencast-mac";
  version: string;
  pathname: string;
  appcastPath: string;
  size: number;
  sha256: string;
  publishedAt?: string;
}

interface CommerceDependencies {
  stripeFactory?: (env: Env) => Stripe;
  logger?: Pick<Console, "error">;
  windowsInstaller?: { sha256: string; size: number };
}

function privateResponse(body: BodyInit | null, init: ResponseInit = {}): Response {
  const headers = new Headers(init.headers);
  headers.set("Cache-Control", "private, no-store, max-age=0");
  headers.set("Referrer-Policy", "no-referrer");
  headers.set("X-Content-Type-Options", "nosniff");
  return new Response(body, { ...init, headers });
}

function json(body: unknown, status = 200): Response {
  return privateResponse(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8" },
  });
}

function stripeMode(env: Env): "test" | "live" | null {
  return /^(?:sk|rk)_(test|live)_[A-Za-z0-9]+$/.exec(env.STRIPE_SECRET_KEY || "")?.[1] as
    "test" | "live" | undefined ?? null;
}

function stripeClient(env: Env): Stripe {
  if (!stripeMode(env)) throw new Error("Stripe is not configured");
  return new Stripe(env.STRIPE_SECRET_KEY, { maxNetworkRetries: 2 });
}

function baseUrl(env: Env): URL | null {
  try {
    const value = new URL(env.CHECKOUT_BASE_URL);
    if (value.protocol === "https:" && value.pathname === "/" && !value.search && !value.hash &&
        !value.username && !value.password) return value;
  } catch { /* Invalid configuration disables website sharing. */ }
  return null;
}

function manifestPath(env: Env): string | null {
  const value = env.RELEASE_MANIFEST_PATH || DEFAULT_MANIFEST;
  return /^releases\/[A-Za-z0-9._-]+\.json$/.test(value) ? value : null;
}

function priceIds(env: Env): Set<string> {
  return new Set([env.STRIPE_PRICE_ID || "", env.STRIPE_ALLOWED_PRICE_IDS || ""]
    .join(",").split(",").map((value) => value.trim())
    .filter((value) => /^price_[A-Za-z0-9]+$/.test(value)));
}

function validManifest(value: unknown): value is ReleaseManifest {
  if (!value || typeof value !== "object") return false;
  const release = value as Record<string, unknown>;
  return release.product === PRODUCT && VERSION.test(String(release.version || "")) &&
    release.pathname === `releases/screencast-${release.version}.dmg` &&
    release.appcastPath === `releases/appcast-${release.version}.xml` &&
    SHA256.test(String(release.sha256 || "")) && Number.isSafeInteger(release.size) &&
    Number(release.size) > 0;
}

async function currentRelease(env: Env): Promise<ReleaseManifest | null> {
  const path = manifestPath(env);
  if (!path) return null;
  const object = await env.RELEASES.get(path);
  if (!object) return null;
  try {
    const value: unknown = await object.json();
    return validManifest(value) ? value : null;
  } catch { return null; }
}

function requestedSession(request: Request, mode: "test" | "live"): string | null {
  const url = new URL(request.url);
  if (url.searchParams.has("session_id")) {
    const values = url.searchParams.getAll("session_id");
    const value = values.length === 1 ? values[0] : null;
    return value && SESSION.test(value) && value.startsWith(`cs_${mode}_`) ? value : null;
  }
  const matches = (request.headers.get("Cookie") || "").split(";")
    .map((part) => part.trim()).filter((part) => part.startsWith(`${COOKIE}=`));
  if (matches.length !== 1) return null;
  try {
    const value = decodeURIComponent(matches[0].slice(COOKIE.length + 1));
    return SESSION.test(value) && value.startsWith(`cs_${mode}_`) ? value : null;
  } catch { return null; }
}

function isProductSession(session: Stripe.Checkout.Session | null, allowed: Set<string>): boolean {
  if (!session || session.mode !== "payment" || session.metadata?.product !== PRODUCT ||
      allowed.size === 0) return false;
  const items = session.line_items?.data;
  return Array.isArray(items) && !session.line_items?.has_more && items.length === 1 &&
    items[0].quantity === 1 && allowed.has(typeof items[0].price === "string" ? items[0].price :
      items[0].price?.id || "");
}

async function loadSession(stripe: Stripe, id: string | null, allowed: Set<string>,
  mode: "test" | "live"): Promise<Stripe.Checkout.Session | null> {
  if (!id || !SESSION.test(id) || !id.startsWith(`cs_${mode}_`)) return null;
  try {
    const session = await stripe.checkout.sessions.retrieve(id, { expand: ["line_items"] });
    if (session.livemode !== (mode === "live") || !isProductSession(session, allowed)) return null;
    return session;
  } catch (error) {
    if ((error as { code?: string }).code === "resource_missing") return null;
    throw error;
  }
}

/** A zero-cost order is eligible only with the exact configured coupon.
 * Call after loadSession has verified the product, price, quantity, and mode.
 */
export function isComplimentarySession(session: Stripe.Checkout.Session | null, env: Env): boolean {
  const configured = env.STRIPE_COMPLIMENTARY_COUPON_ID;
  if (!configured || !/^[A-Za-z0-9_-]{1,128}$/.test(configured) ||
      session?.status !== "complete" || !["paid", "no_payment_required"].includes(session.payment_status) ||
      session.payment_intent !== null || session.amount_total !== 0) return false;
  const subtotal = session.amount_subtotal;
  if (typeof subtotal !== "number" || !Number.isSafeInteger(subtotal) || subtotal <= 0 ||
      session.total_details?.amount_discount !== subtotal ||
      !Array.isArray(session.discounts) || session.discounts.length !== 1) return false;
  const coupon = session.discounts[0]?.coupon;
  return (typeof coupon === "string" ? coupon : coupon?.id) === configured;
}

function isCompletedPurchase(session: Stripe.Checkout.Session | null, env: Env): boolean {
  return session?.status === "complete" &&
    ((session.payment_status === "paid" && session.amount_total !== 0) || isComplimentarySession(session, env));
}

function tokenMatches(request: Request, expected: string | undefined): boolean {
  if (!expected || expected.length < 32) return false;
  const authorization = request.headers.get("Authorization") || "";
  const supplied = authorization.startsWith("Bearer ") ? authorization.slice(7) : "";
  if (supplied.length !== expected.length) return false;
  let difference = 0;
  for (let index = 0; index < expected.length; index += 1) {
    difference |= supplied.charCodeAt(index) ^ expected.charCodeAt(index);
  }
  return difference === 0;
}

function objectResponse(object: R2Object | R2ObjectBody, contentType: string, filename?: string,
  body: BodyInit | null = "body" in object ? object.body : null): Response {
  const headers = new Headers({
    "Content-Type": contentType,
    "Content-Length": String(object.size),
    ETag: object.httpEtag,
  });
  if (filename) headers.set("Content-Disposition", `attachment; filename="${filename}"`);
  return privateResponse(body, { status: 200, headers });
}

const uploadPolicies = [
  { pattern: new RegExp(`^releases/screencast-${VERSION.source.slice(1, -1)}\\.dmg$`),
    contentType: "application/x-apple-diskimage", max: 100 * 1024 * 1024, overwrite: false },
  { pattern: new RegExp(`^releases/appcast-${VERSION.source.slice(1, -1)}\\.xml$`),
    contentType: "application/xml", max: 2 * 1024 * 1024, overwrite: false },
  { pattern: /^releases\/current\.json$/,
    contentType: "application/json", max: 16 * 1024, overwrite: true },
];

async function publishRelease(request: Request, env: Env): Promise<Response> {
  if (!tokenMatches(request, env.RELEASE_PUBLISH_TOKEN)) {
    return json({ error: "Release authorization required." }, 401);
  }
  const url = new URL(request.url);
  const pathname = url.searchParams.get("path") || "";
  const policy = uploadPolicies.find(({ pattern }) => pattern.test(pathname));
  const length = Number(request.headers.get("Content-Length"));
  if (!policy || request.headers.get("Content-Type")?.split(";", 1)[0] !== policy.contentType ||
      !Number.isSafeInteger(length) || length <= 0 || length > policy.max || !request.body) {
    return json({ error: "Release upload is not allowed." }, 400);
  }
  if (!policy.overwrite && await env.RELEASES.head(pathname)) {
    return json({ error: "The immutable release object already exists." }, 409);
  }

  let body: ReadableStream | ArrayBuffer = request.body;
  let manifest: ReleaseManifest | null = null;
  if (pathname.endsWith(".json") || pathname.endsWith(".xml")) {
    const buffer = await request.arrayBuffer();
    if (buffer.byteLength !== length) return json({ error: "Release upload length mismatch." }, 400);
    body = buffer;
    if (pathname.endsWith(".json")) {
      try {
        const value: unknown = JSON.parse(new TextDecoder().decode(buffer));
        if (!validManifest(value)) throw new Error("invalid manifest");
        manifest = value;
      } catch { return json({ error: "Release manifest is invalid." }, 400); }
      const [dmg, appcast] = await Promise.all([
        env.RELEASES.head(manifest.pathname), env.RELEASES.head(manifest.appcastPath),
      ]);
      if (!dmg || !appcast || dmg.size !== manifest.size ||
          dmg.customMetadata?.sha256 !== manifest.sha256) {
        return json({ error: "Release artifacts are incomplete or do not match the manifest." }, 409);
      }
    }
  }

  const sha256 = request.headers.get("X-Release-SHA256") || "";
  if (pathname.endsWith(".dmg") && !SHA256.test(sha256)) {
    return json({ error: "Release checksum is required." }, 400);
  }
  const result = await env.RELEASES.put(pathname, body, {
    httpMetadata: { contentType: policy.contentType, cacheControl: "private, no-store" },
    customMetadata: pathname.endsWith(".dmg") ? { sha256 } : undefined,
  });
  if (!result || result.size !== length) return json({ error: "Release upload failed." }, 502);
  return json({ ok: true, pathname, size: result.size });
}

export async function handleCommerce(request: Request, env: Env,
  dependencies: CommerceDependencies = {}): Promise<Response | null> {
  const url = new URL(request.url);
  const logger = dependencies.logger || console;
  const report = (message: string, error: unknown) =>
    logger.error(message, (error as { type?: string; name?: string })?.type ||
      (error as { name?: string })?.name || "unknown");

  // Pin the signed, stapled Tauri image separately from the legacy Sparkle manifest.
  // Publish the exact DMG under its SHA-256 key before deploying a new link.
  if (url.pathname === "/downloads/4.0.0/Screencast.dmg") {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return privateResponse(null, { status: 405, headers: { Allow: "GET, HEAD" } });
    }
    const sha256 = "58d485239c6be00ef9a5f4a97d962dab769e815d1e7716455ad10e26362da280";
    const key = `releases/desktop/4.0.0/${sha256}/Screencast.dmg`;
    try {
      const object = request.method === "HEAD" ? await env.RELEASES.head(key) : await env.RELEASES.get(key);
      if (!object || object.size !== 10_006_087 ||
          (object.customMetadata?.sha256 !== undefined && object.customMetadata.sha256 !== sha256)) {
        return privateResponse(null, { status: 503 });
      }
      return objectResponse(object, "application/x-apple-diskimage", "Screencast.dmg");
    } catch (error) {
      report("Desktop download failed:", error);
      return privateResponse(null, { status: 502 });
    }
  }
  const windows = WINDOWS_INSTALLERS.find(item => url.pathname === `/downloads/${item.version}/Screencast.exe`);
  if (windows) {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return privateResponse(null, { status: 405, headers: { Allow: "GET, HEAD" } });
    }
    const { sha256, size } = dependencies.windowsInstaller ?? windows;
    const key = `releases/desktop/${windows.version}/${sha256}/Screencast.exe`;
    try {
      // Wrangler uploads may lack SHA-256 metadata. Verify the exact bytes
      // before serving this small installer or reporting availability via HEAD.
      const object = await env.RELEASES.get(key);
      const metadata = object?.customMetadata?.sha256;
      const checksum = object?.checksums?.toJSON().sha256;
      if (!object || object.key !== key || object.size !== size ||
          (metadata !== undefined && metadata !== sha256) || (checksum !== undefined && checksum !== sha256)) {
        return privateResponse(null, { status: 503 });
      }
      const bytes = await object.arrayBuffer();
      const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
      if (bytes.byteLength !== size || Array.from(digest, b => b.toString(16).padStart(2, "0")).join("") !== sha256) {
        return privateResponse(null, { status: 503 });
      }
      return objectResponse(object, "application/octet-stream", "Screencast.exe", request.method === "HEAD" ? null : bytes);
    } catch (error) {
      report("Windows download failed:", error);
      return privateResponse(null, { status: 502 });
    }
  }
  if (!url.pathname.startsWith("/api/")) return null;

  if (url.pathname === "/api/publish" && request.method === "PUT") {
    try { return await publishRelease(request, env); }
    catch (error) { report("Release upload failed:", error); return json({ error: "Release upload failed." }, 502); }
  }
  // Older copies of the site may still check availability or submit a checkout form.
  if (url.pathname === "/api/config" && request.method === "GET") {
    const disabled = { enabled: false, mode: null, price: null, downloadReady: false };
    try { return json({ ...disabled, downloadReady: Boolean(await currentRelease(env)) }); }
    catch (error) { report("Release check failed:", error); return json(disabled, 503); }
  }
  if (url.pathname === "/api/checkout" && request.method === "POST") {
    return privateResponse(null, { status: 303, headers: { Location: "/#download" } });
  }
  if (url.pathname === "/api/download" && (request.method === "GET" || request.method === "HEAD")) {
    try {
      const release = await currentRelease(env);
      if (!release) return privateResponse("The download is not ready.", { status: 503 });
      const object = request.method === "HEAD"
        ? await env.RELEASES.head(release.pathname)
        : await env.RELEASES.get(release.pathname);
      if (!object || object.size !== release.size || object.customMetadata?.sha256 !== release.sha256) {
        return privateResponse("The download is not ready.", { status: 503 });
      }
      return objectResponse(object, "application/x-apple-diskimage", release.pathname.slice("releases/".length));
    } catch (error) { report("Download failed:", error); return privateResponse("The download is temporarily unavailable.", { status: 502 }); }
  }

  // Keep existing purchase links and sharing sign-in working independently of downloads.
  const mode = stripeMode(env);
  const stripeFactory = dependencies.stripeFactory || stripeClient;
  if (url.pathname === "/api/complete" && request.method === "GET") {
    if (!mode || !url.searchParams.has("session_id")) return privateResponse("Purchase link could not be verified.", { status: 403 });
    const session = requestedSession(request, mode);
    if (!session) return privateResponse("Purchase link could not be verified.", { status: 403 });
    const cookie = `${COOKIE}=${encodeURIComponent(session)}; Path=/; Max-Age=${COOKIE_AGE}; HttpOnly; SameSite=Lax; Secure`;
    return privateResponse(null, { status: 303, headers: { Location: "/confirmation.html", "Set-Cookie": cookie } });
  }
  if (url.pathname === "/api/status" && request.method === "GET") {
    const denied = { paid: false, pending: false, mode };
    if (!mode || priceIds(env).size === 0) return json(denied, 503);
    try {
      const allowed = priceIds(env);
      const session = await loadSession(stripeFactory(env), requestedSession(request, mode), allowed, mode);
      if (isCompletedPurchase(session, env)) {
        return json({ paid: true, pending: false, mode });
      }
      if (session && (session.status === "open" || (session.status === "complete" && session.payment_status === "unpaid"))) {
        return json({ paid: false, pending: true, mode }, 202);
      }
      return json(denied, 403);
    } catch (error) { report("Purchase status check failed:", error); return json(denied, 502); }
  }
  if (url.pathname === "/api/appcast" && request.method === "GET") {
    if (!tokenMatches(request, env.SPARKLE_UPDATE_TOKEN)) return privateResponse("Update authorization required.", { status: 401 });
    const release = await currentRelease(env);
    const object = release ? await env.RELEASES.get(release.appcastPath) : null;
    return object ? objectResponse(object, "application/xml; charset=utf-8") : privateResponse("No update feed is available.", { status: 404 });
  }
  if ((url.pathname === "/api/update" || url.pathname.startsWith("/api/update/")) && request.method === "GET") {
    if (!tokenMatches(request, env.SPARKLE_UPDATE_TOKEN)) return privateResponse("Update authorization required.", { status: 401 });
    const release = await currentRelease(env);
    const requestedFile = url.pathname.startsWith("/api/update/")
      ? url.pathname.slice("/api/update/".length)
      : url.searchParams.get("file");
    if (!release || requestedFile !== release.pathname.slice("releases/".length)) return privateResponse("Update not found.", { status: 404 });
    const object = await env.RELEASES.get(release.pathname);
    return object ? objectResponse(object, "application/x-apple-diskimage", release.pathname.slice("releases/".length)) :
      privateResponse("Update not found.", { status: 404 });
  }
  return privateResponse("Not found", { status: 404 });
}

export const commerceInternals = { validManifest, tokenMatches, priceIds };

// Shared server-side purchase validation; never expose Stripe credentials to clients.
export const websitePurchase = { stripeMode, stripeClient, baseUrl, priceIds, requestedSession, loadSession };
