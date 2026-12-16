# Screencast.to Cloudflare service

This Cloudflare Worker is the single hosted service for the product website,
free standalone downloads, Sparkle updates, and optional
temporary recording links. Recording, audio capture, saving, playback, and
local file access through Finder still happen in the Mac app.

The production hostnames are:

- `https://screencast.to` — product site, free Mac downloads, website upload
  tokens, and Sparkle updates.
- `https://share.screencast.to` — entitlement, upload-signing, and viewer routes.
- An R2 bucket custom domain — short-lived recording media. Do not use an
  `r2.dev` Public Development URL in production.

## Authorization boundary

Official App Store builds do not contain a service credential:

1. StoreKit verifies `AppTransaction.shared` on the Mac and, if its cached
   proof is unavailable or unverified, refreshes it after the user's explicit
   upload action.
2. The app sends only its signed JWS representation to
   `POST /entitlements/token`.
3. Apple's official server library verifies the certificate chain, bundle ID
   `to.screencast.app`, and the expected environment. Production is checked
   first with the numeric App Store app ID; an Apple-signed Sandbox proof is
   accepted only as the App Review/TestFlight fallback Apple requires.
4. The Worker discards the decoded proof and returns a stateless 15-minute
   bearer token containing no Apple or user identifier.
5. `POST /sign` accepts that token and returns a 15-minute R2 PUT URL for a
   `.mov` recording. Its signed `Content-Length`, `Content-Type`, and
   `Cache-Control: no-store` headers enforce the declared size/type and keep
   temporary recordings out of browser/CDN caches.

The Worker does not log or persist the raw JWS or decoded transaction. No
Screencast account, email address, purchase database, or App Store private key
is used by this App Store verification path.

### Website uploads

The public `/api/download` endpoint serves the stable 3.x installer. The
4.0 preview has a [separate versioned route](../checkout/README.md#production-flow)
to keep its download independent of Sparkle. The
canonical service enables `FREE_WEBSITE_SHARING=true`. Starting in website
version 3.3.0, uploads require no account, purchase, browser, or Keychain
access.

1. When the user chooses Upload, the Mac sends `POST /api/sharing/anonymous`
   with `Content-Type: application/json` and the empty object `{}`. This
   public endpoint is enabled only in free mode. It returns `serviceToken`
   and `expiresAt` for an anonymous 15-minute bearer token.
2. The Mac sends the bearer token, recording size, and file extension to
   `POST /sign`. Both endpoints have per-IP rate limits. The Worker verifies
   the token and returns a size-bound R2 PUT URL for the `.mov` and a
   temporary viewing link.

Website versions 3.2.0 and 3.2.1 retain the browser flow below. A free
update skips it. Versions 3.1 and earlier require an update to share.

1. The app opens `/connect-sharing.html` with random state and an S256
   PKCE challenge. The user approves the connection. The same-origin
   `POST /api/sharing/authorize` issues a single-use code bound to both
   values. The ticket expires after 15 minutes.
2. `POST /api/sharing/exchange` checks the state and verifier, consumes
   the ticket with an atomic conditional write in R2, and returns an
   encrypted grant plus a 15-minute upload token.
3. `POST /api/sharing/token` renews the Keychain grant and upload token.
   Valid grants issued for past live purchases migrate to free grants
   without retaining a purchase reference. The grant expires after a year
   without renewal. Expired grants require a new browser connection.
4. The Mac sends the short-lived upload token to `POST /sign` as above.

The configuration name `UPLOAD_AUTH_MODE=app-store` covers both StoreKit
and website service tokens. Free mode disables email recovery. With the
free flag off, the legacy website connection checks a verified Stripe order
and can send a recovery email. Free grants cannot be used in that mode.
Neither setting enables new purchases.

Complete license texts for application dependencies and the runtime shim
observed in Wrangler's production bundle are imported as a deployed text module
and served at `GET /third-party-licenses.txt`. Re-run a dry-run bundle audit
after every Wrangler upgrade because build-tool shims can change independently
of the application's production dependency closure.

Public source builds have sharing disabled. For a private deployment, first use
a distinct Worker name and routes, change `UPLOAD_AUTH_MODE` to `self-hosted`,
and configure a private `SELF_HOSTED_UPLOAD_TOKEN`; then build a local app with
matching `SELF_HOSTED_WORKER_BASE_URL` and `SELF_HOSTED_UPLOAD_TOKEN` values.
That static token protects only the developer's infrastructure. The canonical
configuration requires server-issued tokens at `/sign`, and `deploy.sh`
refuses to install the self-hosted bypass token.

## Setup

1. Install dependencies:

   ```sh
   npm ci
   ```

2. Log in and create R2 credentials for temporary recording uploads:

   ```sh
   npx wrangler login
   ```

   Create an R2 bucket and an Object Read & Write API token scoped to it. Attach
   a production custom domain to the bucket and keep its Public Development URL
   disabled. Do not configure an Edge Cache TTL rule that overrides the
   objects' `Cache-Control: no-store` metadata.

3. For the canonical service, copy `.env.example` to `.env` and
   supply:

   - R2 account, bucket, access-key, secret-key, and custom media host values.
   - `APP_APPLE_ID`, the numeric ID assigned by App Store Connect.
   - A server-only `SERVICE_TOKEN_SECRET` generated with
     `openssl rand -hex 32`.
   - Leave `SELF_HOSTED_UPLOAD_TOKEN` blank. It is deliberately rejected by
     the canonical deployment script.

4. Add the restricted Stripe key plus the Sparkle and release-publishing tokens
   to the same `.env`, then deploy:

   ```sh
   ./deploy.sh
   ```

The script creates or reuses the recording and private-release buckets, applies
and verifies the `recordings/` lifecycle rule, builds the product site, pushes
secrets, and deploys the Worker. A
lifecycle configuration failure stops deployment so the retention claim cannot
silently drift.

### Website purchase recovery email

This section applies only to legacy purchase verification with free sharing disabled.
Recovery uses Cloudflare Email Service's outbound **Email Sending** feature
through a native Worker binding. It sends only the transactional message
requested by the buyer and creates no newsletter or marketing subscription.
Email Routing alone sends only to verified destination addresses and is not
sufficient for arbitrary customer recipients.

Outbound sending to arbitrary recipients requires Workers Paid and an
onboarded sending domain. The current allowance is 3,000 emails per account
per month, then $0.35 per 1,000 emails; see
[Cloudflare's pricing](https://developers.cloudflare.com/email-service/platform/pricing/).
New accounts also have reputation-based daily limits. Review account
entitlement and limits before enabling customer recovery.

Configure the native binding with a sender restriction and no customer-address
allowlist:

```toml
[[send_email]]
name = "PURCHASE_EMAIL"
allowed_sender_addresses = ["purchases@screencast.to"]
```

The application reads these settings:

| Binding | Purpose |
| --- | --- |
| `PURCHASE_EMAIL` | Native `send_email` binding; no API key is stored in the app or Worker secrets. |
| `PURCHASE_EMAIL_ENABLED` | Exact value `true` enables recovery. Keep `false` until sending is onboarded and verified. |
| `PURCHASE_EMAIL_FROM` | Plain verified sender address: `purchases@screencast.to`. The transport supplies the display name `Screencast.to`. |
| `PURCHASE_EMAIL_REPLY_TO` | Support reply address; defaults to `support@screencast.to`. |

Onboard `screencast.to` under **Email Service → Email Sending**, rather than
Email Routing. Review the outbound authentication records Cloudflare proposes:
`cf-bounce` subdomain MX/SPF records plus the sending DKIM and DMARC records.
Preserve existing apex MX records and incoming-mail forwarding. See
[domain configuration](https://developers.cloudflare.com/email-service/configuration/domains/).
Only after the account and sending domain are ready should
`PURCHASE_EMAIL_ENABLED` be set to `true`. A binding's presence alone does not
make recovery available. Keep local development mocked; enabling a remote email
binding can send real messages.

Account administration requires the Email Sending permission in addition to
ordinary Worker deployment permissions. An existing Wrangler login may lack
that scope. Use an explicitly authorized scoped credential/profile for setup;
the deployed binding itself needs no embedded API token.

The Stripe credential must also permit the website connection flow to read
Customers, Checkout Sessions, Payment Intents, and Charges. The last two are
needed to reject refunded or disputed purchases rather than relying on the
Checkout session's historical paid flag alone. The Worker no longer creates
new Stripe Checkout sessions.

An operator can separately issue a complimentary Checkout order using a 100%
discount on the normal Screencast price. The optional Worker secret
`STRIPE_COMPLIMENTARY_COUPON_ID` recognizes one exact Stripe coupon; leave it
unset to disable complimentary orders. Limit redemptions and apply the private
coupon server-side only to the intended product and buyer. The completed
order must have no
PaymentIntent, no amount due, and exactly that coupon discounting the entire
positive subtotal. Stripe can report a completed $0 order as `paid`. Charged
orders still require a settled, unrefunded charge for
sharing. Removing the configured coupon prevents renewal for complimentary
orders after any already issued upload token expires.

Restore responses and email failures exclude addresses, provider responses, and
private links from logs. The email transport validates the canonical recovery
URL, escapes its HTML form, uses the structured native email builder, and
requires a message-ID acknowledgement. Automated email tests replace the native
binding with a mock and never send a message. Email Service's quota,
suppression, sender-verification, and delivery errors become a redacted
application error rather than exposing private addresses or links.

### Private self-hosted deployment

Do not use the canonical `deploy.sh` for a private service. Copy
`wrangler.toml` to an untracked configuration, give the Worker a distinct name,
replace both official routes with domains you control, and set:

```toml
[vars]
UPLOAD_AUTH_MODE = "self-hosted"
```

Then create the private bucket, apply the same deletion rule, and enter each
binding interactively so credentials do not appear in shell history:

```sh
npx wrangler r2 bucket create YOUR_PRIVATE_BUCKET --config wrangler.self-hosted.toml
npx wrangler r2 bucket lifecycle set YOUR_PRIVATE_BUCKET --file lifecycle.json --config wrangler.self-hosted.toml
npx wrangler secret put R2_ACCOUNT_ID --config wrangler.self-hosted.toml
npx wrangler secret put R2_BUCKET --config wrangler.self-hosted.toml
npx wrangler secret put R2_ACCESS_KEY_ID --config wrangler.self-hosted.toml
npx wrangler secret put R2_SECRET_ACCESS_KEY --config wrangler.self-hosted.toml
npx wrangler secret put R2_PUB_HOST --config wrangler.self-hosted.toml
npx wrangler secret put SELF_HOSTED_UPLOAD_TOKEN --config wrangler.self-hosted.toml
npx wrangler deploy --config wrangler.self-hosted.toml
```

Use a random token of at least 32 characters and the same value in the app's
gitignored sharing configuration. Keep the private Wrangler file untracked.

After deployment, upload a disposable recording and confirm the media response
contains `Cache-Control: no-store` and `CF-Cache-Status: BYPASS` (or `DYNAMIC`)
before treating the 24–48 hour deletion statement as production-ready.

The Apple Inc. Root, Apple Root CA G2, and Apple Root CA G3 certificates are
pinned from [Apple PKI](https://www.apple.com/certificateauthority/) in
`src/apple-root-certificates.ts`. Review them when Apple changes its App Store
certificate chain.

## Local development

```sh
npm run check
npm test
npm run dev
```

An arbitrary or Xcode-local JWS will be rejected. Production AppTransaction
verification also requires a real App Store Connect app record and numeric app
ID. Apple-signed Sandbox proofs support TestFlight and App Review. Focused tests
cover token lifetime, anonymous token contents, authorization, maximum-size
rejection, and signed `Content-Length` behavior.
Website sharing tests cover anonymous token issuance, rate limits, browser
connections, PKCE and ticket redemption, existing grant migration, credential
renewal, and legacy purchase checks. `tests/email.test.ts` verifies the native
binding request, enable gate, URL validation, and redaction with mocked delivery.

## Static site

`npm run build:checkout` exports the canonical product site from `checkout/`
and packages it with the Worker as Cloudflare static assets. The sharing
hostname's home, privacy, support, and viewer pages are rendered directly by
the Worker.

## Retention and operational dependency

`lifecycle.json` expires objects under `recordings/` after one day. Cloudflare
may physically delete expired objects during the following day, so public copy
states that deletion typically occurs within 24–48 hours. Rate limiting is 10
requests per minute per IP for each entitlement/signing route, and the default
upload maximum is 1 GiB.

The service depends on Cloudflare Workers, R2, and DNS/custom-domain service.
App Store verification additionally uses Apple's certificate/StoreKit
infrastructure. Free website sharing requires neither Stripe nor recovery
email. See `docs/ARCHITECTURE.md` for the complete production
topology and distribution boundaries.
