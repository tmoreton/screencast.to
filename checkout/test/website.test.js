import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

import { purchasePresentation } from '../confirmation.js';

test('the homepage offers both preview installers directly without checkout or scripts', async () => {
  const index = await readFile(new URL('../index.html', import.meta.url), 'utf8');
  assert.match(index, /Screencast 4\.0 preview/i);
  assert.match(index, /href="\/api\/download">Download stable version 3\.5/);
  assert.match(index, /preview requires manual updates/);
  assert.doesNotMatch(index, /signed updates|automatic updates/i);
  for (const view of ['recorder', 'setup', 'controls', 'review']) {
    const src = 'assets/v4/' + view + '.png';
    assert.ok(index.includes('src="/' + src + '"'));
    const png = await readFile(new URL('../' + src, import.meta.url));
    assert.equal(png.readUInt32BE(16), 880);
  }
  assert.match(index.match(/<nav\b.*?<\/nav>/s)?.[0] ?? '', /href="#download">Get 4\.0 preview/);
  for (const section of [/<section class="hero .*?<\/section>/s, /<section [^>]*id="download".*?<\/section>/s]) {
    const content = index.match(section)?.[0] ?? '';
    assert.match(content, /href="\/downloads\/4\.0\.0\/Screencast\.dmg"/);
    assert.match(content, /href="\/downloads\/4\.0\.1\/Screencast\.exe"/);
    assert.match(content, /Windows 11 x64/);
    assert.doesNotMatch(content, /unsigned|notarized|block installation|local recording only/i);
  }
  assert.match(index, /free screen recorder for mac and windows/i);
  assert.doesNotMatch(index, /checkout|data-price|#buy|\$29|stripe|one payment|github\.com\/[^" ]+\/releases/i);
  assert.doesNotMatch(index, /\bbundle\b|yaprflow/i);
});

test('the Windows installer supports sharing and the hero lists only system requirements', async () => {
  const index = await readFile(new URL('../index.html', import.meta.url), 'utf8');
  assert.match(index, /id="hero-mac">macOS 15\+ · Apple silicon and Intel<\/p>/);
  assert.match(index, /id="hero-windows">Windows 11 x64<\/p>/);
  for (const name of ['index.html', 'support.html', 'policies/index.html']) {
    const html = await readFile(new URL('../' + name, import.meta.url), 'utf8');
    assert.equal(html.split('href="/downloads/4.0.1/Screencast.exe"').length - 1, name === 'index.html' ? 2 : 1, name);
    assert.doesNotMatch(html, /local recording only|locally only|only records locally|only saves local|doesn’t include cloud sharing/i, name);
    assert.match(html, /MP4 files in (?:<strong>)?Videos → Screencast/, name);
    assert.match(html, /Upload &amp; copy link/i, name);
  }
});

test('the tour and support page show where to find the teleprompter and share a recording', async () => {
  for (const name of ['index.html', 'support.html']) {
    const html = await readFile(new URL(`../${name}`, import.meta.url), 'utf8');
    assert.match(html, /Recording settings.{0,140}teleprompter/i, name);
    assert.match(html, /Upload &amp; Copy Link/i, name);
    assert.match(html, /Link copied to clipboard/i, name);
  }
});

test('support and policies offer both versions and preserve legacy download links', async () => {
  for (const name of ['support.html', 'policies/index.html', 'connect-sharing.html', 'confirmation.html']) {
    const html = await readFile(new URL(`../${name}`, import.meta.url), 'utf8');
    if (name === 'support.html' || name === 'policies/index.html') {
      assert.match(html, /href="\/downloads\/4\.0\.0\/Screencast\.dmg"/, name);
    }
    assert.match(html, /href="\/api\/download"/, name);
    assert.doesNotMatch(html, /#buy|\$29|\/api\/checkout|private download/i, name);
  }
});

test('confirmation offers a download before checking any existing purchase for sharing', async () => {
  const html = await readFile(new URL('../confirmation.html', import.meta.url), 'utf8');
  assert.match(html.split('<div id="ready" hidden>')[0], /href="\/api\/download"/);
  assert.equal(purchasePresentation({ paid: true, mode: 'live' }, 200).state, 'ready');
  assert.equal(purchasePresentation({ pending: true, mode: 'live' }, 202).state, 'pending');
  assert.equal(purchasePresentation({ paid: false, mode: 'live' }, 403).state, 'invalid');
  assert.equal(purchasePresentation({}, 502).state, 'error');
});

test('retired bundle pages stay out of site navigation, policies, and search results', async () => {
  for (const name of ['index.html', 'support.html', 'policies/index.html', 'connect-sharing.html', 'confirmation.html', 'sitemap.xml']) {
    const html = await readFile(new URL(`../${name}`, import.meta.url), 'utf8');
    assert.doesNotMatch(html, /\/bundle\b|productivity bundle|yaprflow/i, name);
  }
  await assert.rejects(readFile(new URL('../bundle/index.html', import.meta.url)), { code: 'ENOENT' });
});
