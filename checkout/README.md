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

The homepage offers the notarized 4.0 Mac preview at
`/downloads/4.0.0/Screencast.dmg` and the unsigned Windows 11 x64 preview at
`/downloads/4.0.0/Screencast.exe`. The Windows preview records locally only. Keep
the unsigned installer warning visible beside each Windows download link.
The Worker reads each pinned installer from
`releases/desktop/4.0.0/<sha256>/<filename>` in the existing release bucket.
Before publishing another preview, verify the installer, upload it
under a new version and hash, and update the exact path, size and digest in
`worker/src/commerce.ts` and its tests. Compare the public download with the
original after deployment. Preview builds require manual updates.

The stable 3.x download remains at `/api/download`. The Worker reads
`releases/current.json` from the private release bucket and streams the
current stable Mac installer for free. The link works without JavaScript, cookies,
or a Stripe session. Older checkout forms redirect to the download section.

Starting in website version 3.3.0, the Mac app requests an anonymous
15-minute token from `POST /api/sharing/anonymous` when the user chooses
to upload a recording. This requires no browser or Keychain access.
Versions 3.2.0 and 3.2.1 still use `/connect-sharing.html` to return a
single-use code to the requesting Mac. The confirmation page still offers
the stable installer to visitors following past orders.

Stable 3.x website builds use `/api/appcast` and `/api/update/<file>` for
token-gated Sparkle updates. Apple handles Mac App Store updates.

## Private release publishing

`scripts/publish-release.mjs` uploads a versioned DMG and appcast through the
Worker's authenticated `/api/publish` route, then writes
`releases/current.json` last. Versioned objects are immutable, and neither the
installer nor the appcast is stored in the website or a public GitHub Release.

The tag-triggered workflow supplies `RELEASE_PUBLISH_TOKEN`; do not place that
token or any Stripe, R2, Apple, or Sparkle credential in this directory.
