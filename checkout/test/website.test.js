import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

import { purchasePresentation } from '../confirmation.js';

test('the homepage offers the current free installer directly without checkout or scripts', async () => {
  const index = await readFile(new URL('../index.html', import.meta.url), 'utf8');
  const download = /<a [^>]*href="\/api\/download"/;
  assert.match(index.match(/<nav\b.*?<\/nav>/s)?.[0] ?? '', download);
  assert.match(index.match(/<section class="hero .*?<\/section>/s)?.[0] ?? '', download);
  assert.match(index.match(/<section [^>]*id="download".*?<\/section>/s)?.[0] ?? '', download);
  assert.match(index, /free screen recorder for mac/i);
  assert.doesNotMatch(index, /checkout|data-price|#buy|\$29|stripe|one payment|href="[^"]+\.dmg|github\.com\/[^" ]+\/releases/i);
  assert.doesNotMatch(index, /\bbundle\b|yaprflow/i);
});

test('the tour and support page show where to find the teleprompter and share a recording', async () => {
  for (const name of ['index.html', 'support.html']) {
    const html = await readFile(new URL(`../${name}`, import.meta.url), 'utf8');
    assert.match(html, /Recording settings.{0,140}teleprompter/i, name);
    assert.match(html, /Upload &amp; Copy Link/i, name);
    assert.match(html, /Link copied to clipboard/i, name);
  }
});

test('supporting pages use the same free download with no payment step', async () => {
  for (const name of ['support.html', 'policies/index.html', 'connect-sharing.html', 'confirmation.html']) {
    const html = await readFile(new URL(`../${name}`, import.meta.url), 'utf8');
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
