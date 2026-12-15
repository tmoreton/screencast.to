# Screencast.to website

This directory contains the static product site and the small client used by
the private standalone-release workflow. Production API routes live only in
the unified Cloudflare Worker under `../worker`.

## Local development

Use Node.js 24 or later:

```sh
npm ci
npm test
npm run build
npm start
```

The static preview has no access to the release bucket. To test downloads,
build the site and run the Worker with a local release in R2:

```sh
npm run build
npm --prefix ../worker run dev
```

Generated files are written to `public/` and are ignored by Git. Wrangler
packages that directory as Cloudflare static assets.

## Production flow

The homepage links directly to `/api/download`. The Worker reads
`releases/current.json` from the private release bucket and streams the
current Mac installer for free. The link works without JavaScript, cookies,
or a Stripe session. Older checkout forms redirect to the download section.

Starting in website version 3.3.0, the Mac app requests an anonymous
15-minute token from `POST /api/sharing/anonymous` when the user chooses
to upload a recording. This requires no browser or Keychain access.
Versions 3.2.0 and 3.2.1 still use `/connect-sharing.html` to return a
single-use code to the requesting Mac. The confirmation page still offers
the same installer to visitors following past orders.

Official standalone builds use `/api/appcast` and `/api/update/<file>` for
token-gated Sparkle updates. Apple handles Mac App Store updates.

## Private release publishing

`scripts/publish-release.mjs` uploads a versioned DMG and appcast through the
Worker's authenticated `/api/publish` route, then writes
`releases/current.json` last. Versioned objects are immutable, and neither the
installer nor the appcast is stored in the website or a public GitHub Release.

The tag-triggered workflow supplies `RELEASE_PUBLISH_TOKEN`; do not place that
token or any Stripe, R2, Apple, or Sparkle credential in this directory.
