<p align="center">
  <img src="checkout/assets/screencast-mark.svg" width="112" height="112" alt="Screencast.to logo">
</p>

<h1 align="center">Screencast.to</h1>

<p align="center">
  A local-first Mac screen recorder for demos, walkthroughs, and bug reports.<br>
  Free to download and use on your Mac.
</p>

<p align="center">
  <a href="https://screencast.to/api/download">Download for Mac</a> ·
  <a href="https://screencast.to">Website</a> ·
  <a href="SECURITY.md">Security</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

![Screencast.to website and recorder preview](.github/assets/website.png)

> The free website edition includes local recording, optional temporary
> sharing, and signed Sparkle updates. The Mac App Store edition uses
> Apple's purchase and update flow.

## What it does

- Records a display, one window, or a selected region from the macOS menu bar.
- Mixes optional camera, microphone, and system audio.
- Supports pause/resume, live zoom, camera layouts, and a local teleprompter.
- Automatically saves movies in **Movies/Screencast**, with a menu button to open the folder in Finder.
- Uploads only after an explicit sharing action; core recording is local.
- Uses no Screencast account, advertising SDK, or behavioral analytics.

Requires macOS 15 or later on Apple silicon or Intel.

With multiple displays, use **Display** to choose one screen, or open
**Capture** and drag a region on any screen. Press **Esc** to keep your previous
selection. A region stays on the screen where the drag began. Switching
displays clears the region. **Capture → Window** follows one window as it
moves and excludes the desktop and camera overlay. Minimizing, hiding, or
closing the window stops the recording. System audio includes sound from
across the Mac, even when recording one window.

**Recording settings** includes a countdown (off, 3 or 5 seconds), a quality
limit (Automatic, 720p, 1080p or 4K), click highlights, preview and shortcuts.
Screencast remembers these choices and input settings. A previously selected
microphone must still be connected and authorized. After relaunch, choose a
new source if the previous recording used a window, region or secondary display.

- **⌃⌥R** starts, cancels a countdown or stops. **⌃⌥P** pauses or resumes.
  Both shortcuts can be changed or turned off.
- Open **Recording settings → Teleprompter** to enter a script and preview
  its position. Use **⌘⇧Space** to pause or resume scrolling while recording.
- Select a microphone under **Audio** and use **Test mic** for a 12-second
  level check. No audio is saved during the test. An orange microphone icon
  warns after eight seconds without input during a recording.
- Choose **Restart** or **Discard** from the recording controls’ **…** menu.
  Both ask for confirmation before deleting the current take.
- The optional saved-video preview lets you play the movie, reveal it in
  Finder or upload and copy a temporary link when sharing is enabled.

Recording stops if the selected screen disconnects, moves in the display
arrangement, or changes size or scale. Screencast tries to save the movie
so far. If the display disappears or the region no longer matches its size,
choose a display or draw a new region before recording again.

Choose **Presenter** in the recording Format menu to remove your camera
background and place your cutout at the bottom center of the screen or selected
region. The camera fits within the bottom half without cropping or stretching,
in landscape or portrait (including 9:16 Shorts / Reels). Move naturally within
your camera's view; the overlay stays fixed and clicks pass through it. Background
removal runs on your Mac. Switch formats while recording with **⌘⇧C**.

## Architecture

| Area | Implementation |
|---|---|
| Mac app | Swift and SwiftUI, with ScreenCaptureKit and AVFoundation |
| Product site | Static HTML, CSS, and JavaScript in `checkout/` |
| Hosted service | One Cloudflare Worker in `worker/` |
| Temporary sharing | 15-minute upload tokens, size-bound upload URLs, and lifecycle-managed R2 storage |
| Free download | The Worker streams the current signed Mac installer from private R2 storage |
| Upload authorization | Anonymous tokens for the free website edition and StoreKit verification for the App Store edition |
| Standalone updates | Sparkle 2 with an EdDSA-signed, token-gated private feed |
| App Store updates | Apple-managed; the App Store target contains no Sparkle framework |

Production uses `screencast.to`, `www.screencast.to`, and
`share.screencast.to`. See [the architecture guide](docs/ARCHITECTURE.md) for
the request flows and trust boundaries.

## Repository layout

- `screencast/` — macOS application source and resources.
- `screencast.xcodeproj/` — App Store and standalone build targets.
- `checkout/` — product site, policies, browser code, and private-release
  publishing client.
- `worker/` — Cloudflare APIs, sharing pages, commerce, and R2 access.
- `scripts/` — App Store and Developer ID release scripts.
- `LICENSES/` and `THIRD_PARTY_NOTICES.md` — current and historical license
  records.

## Development

Requirements: macOS 15+, Xcode 26+, and Node.js 24+.

Build the Mac targets without signing:

```sh
xcodebuild -project screencast.xcodeproj -scheme screencast \
  -configuration Debug -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO build

xcodebuild -project screencast.xcodeproj -scheme screencast-standalone \
  -configuration Debug -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO build
```

Check presenter transparency, framing, and format cycling without a camera:

```sh
scripts/check-presenter.sh
```

Check simulated display layouts, region selection, camera placement, zoom,
and output dimensions without screen recording permission:

```sh
scripts/check-displays.sh
```

Run the settings checks to verify saved inputs, countdown values and shortcut conflicts.

```sh
scripts/check-settings.sh
```

Check automatic saving, filename collisions, and recording discovery:

```sh
scripts/check-recording-library.sh
```

Check the website and Worker:

```sh
npm --prefix checkout ci
npm --prefix checkout test
npm --prefix checkout run build

npm --prefix worker ci
npm --prefix worker run check
npm --prefix worker test
npm --prefix worker run smoke
```

Run `npm --prefix checkout start` for a static preview with APIs disabled.
Use `npm --prefix worker run dev` to test the Worker and static assets together.

## Distribution

Screencast.to has two independent release channels:

- The **Mac App Store build** is sandboxed, uses Apple for purchases and
  updates, and may use the first-party temporary-sharing service.
- The **website build** is free to download, Developer ID-signed, and
  notarized. It receives signed Sparkle updates. The homepage always links
  to the latest published installer.

Pushing a valid `vMAJOR.MINOR.PATCH` tag starts the private standalone release
workflow. It builds and notarizes the DMG, generates the signed appcast, and
publishes immutable release objects to private Cloudflare R2 storage. It does
not create a public GitHub Release.

Local release commands and required credentials are documented in
[`scripts/.env.example`](scripts/.env.example),
[`checkout/README.md`](checkout/README.md), and
[`worker/README.md`](worker/README.md).

## Temporary sharing

Click the cloud icon beside a recording to upload it and copy a temporary
link to the clipboard. Website version 3.3.0 or later uploads directly for
free without a browser, account, or Keychain access. The app requests a
15-minute anonymous token only when you choose to upload. The App Store
edition uses an Apple-signed StoreKit proof for upload authorization.

Anyone with the unlisted link can watch the recording. Uploaded videos are
normally deleted within 24–48 hours. The local copy stays on your Mac.

On website versions 3.2.0 and 3.2.1, if the browser opens, choose **Connect
sharing**, then **Open Screencast** to continue the upload. You can
[update for free](https://screencast.to/api/download) to skip the browser
step. Website versions 3.1 and earlier require an update to share.

## Privacy and security

Recordings remain local unless the user chooses to upload one. Public source
builds have first-party hosted sharing disabled by default. Self-hosted builds
must use their own Worker, R2 bucket, routes, and credentials.

Do not commit environment files, signing identities, App Store transaction
proofs, service tokens, Stripe keys, Sparkle private keys, or private recording
links. Report vulnerabilities through the process in [SECURITY.md](SECURITY.md).

## Contributing

Bug reports and focused pull requests are welcome. Contributions require the
additional grant described in [CONTRIBUTING.md](CONTRIBUTING.md) so the project
owner can continue distributing both public-source and paid builds.

## License

Current project-owned source is publicly available under
[PolyForm Noncommercial 1.0.0](LICENSE). This is a source-available license,
not an OSI-approved open-source license: personal and other permitted
noncommercial uses are allowed, while commercial use requires separate
permission.

Earlier snapshots retain the licenses granted at the time; those historical
MIT, Apache-2.0, and PolyForm Shield grants are not revoked. See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and
[TRADEMARKS.md](TRADEMARKS.md).
