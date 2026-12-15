# Architecture

Screencast.to combines a local-first macOS application with one Cloudflare
service. The hosted service is optional for recording and required only for
temporary sharing, installer downloads, and standalone updates.

## Production topology

- `screencast.to` serves the product site, free Mac downloads, website upload
  tokens, and Sparkle updates.
- `www.screencast.to` redirects permanently to the apex domain.
- `share.screencast.to` serves entitlement verification, temporary-upload
  authorization, viewer pages, privacy information, and support information.
- A lifecycle-managed R2 bucket stores temporary recordings.
- A separate private `screencast-releases` R2 bucket stores versioned DMGs,
  appcasts, and `releases/current.json`. Short-lived connection and recovery
  tickets use its separate `sharing-auth/` prefix.
- The legacy purchase recovery email binding is inactive in free sharing mode.

Cloudflare is authoritative for DNS. Static product-site assets are packaged
with the Worker; release objects are never published as static assets.

## Mac distribution channels

The two Mac targets share the bundle identifier and local data layout but have
separate distribution behavior.

### Mac App Store

The sandboxed App Store target contains no Sparkle framework. Apple handles
purchase, download, and updates. When the user explicitly uploads a recording,
the app sends an Apple-signed StoreKit `AppTransaction` to
`/entitlements/token`. The Worker verifies the certificate chain, bundle ID,
and environment, discards the proof, and returns a stateless 15-minute token
without a stable user identifier.

That token authorizes `/sign`, which returns a short-lived R2 upload URL bound
to the declared size, QuickTime content type, and `Cache-Control: no-store`.
The random share link remains accessible to anyone who has it until the R2
lifecycle removes the recording, normally within 24–48 hours.

### Website edition

The standalone target is Developer ID-signed and notarized. The public
`/api/download` endpoint streams only the DMG named by the current release
manifest, after checking its size and checksum metadata. Downloads require
no payment, cookie, or account.

With `FREE_WEBSITE_SHARING=true`, the Worker issues anonymous upload tokens.
Starting in website version 3.3.0, the Mac sends `{}` as JSON to
`POST /api/sharing/anonymous` only after the user chooses to upload.
The response contains a signed 15-minute bearer token and its expiration.
No browser, Keychain, or purchase verification is involved. The Worker
rate-limits token issuance and `POST /sign` separately. Signing requires
the bearer token and returns the same size-bound R2 upload URL and
temporary viewing link as for App Store clients.

Versions 3.2.0 and 3.2.1 still use a browser connection with random state
and an S256 PKCE challenge. The Worker issues a single-use code valid for
15 minutes. Redemption requires the matching verifier and consumes the code
with an atomic conditional R2 write. These versions keep an encrypted grant
in Keychain for up to a year. Each renewal returns a fresh grant and a
15-minute upload token. Renewing a valid production grant in free mode
removes the purchase reference. Versions 3.1 and earlier require an update
to share.

Official standalone builds use Sparkle 2. The appcast and update archive require
a dedicated bearer token and remain protected by Sparkle's EdDSA signature,
Developer ID signing, and Apple notarization. The embedded bearer token is an
access gate for official binaries, not DRM or a per-device license. It is
separate from website upload authorization and is never accepted as an
upload credential.

## Release publishing

Pushing a valid `vMAJOR.MINOR.PATCH` tag runs the private release workflow:

1. Build and Developer ID-sign the standalone app.
2. Notarize and staple the DMG.
3. Generate an EdDSA-signed Sparkle appcast.
4. Upload the immutable versioned DMG and appcast through `/api/publish`.
5. Validate their metadata and publish `releases/current.json` last.

Once the manifest is published, the same homepage link serves the new installer.

## Public-source boundary

Public builds keep first-party sharing disabled. A developer may use
`self-hosted` mode only with a distinct Worker name, routes, bucket, and static
token they control. The canonical signing endpoint accepts short-lived
tokens issued through the anonymous website route, a legacy website
connection, or StoreKit verification. It rejects the self-hosted secret.

Production secrets belong in Cloudflare Worker secrets, GitHub Actions secrets,
or ignored local environment files. None are required to inspect, build, or
test the public source.
