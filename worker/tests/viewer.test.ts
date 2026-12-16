import assert from "node:assert/strict";
import test from "node:test";

import { handleViewer } from "../src/api/viewer";
import type { Env } from "../src/env";

test("viewer suppresses referrers for capability URLs", async () => {
  const response = handleViewer(
    new URL("https://share.example.test/v/Abc123.mov"),
    { R2_PUB_HOST: "media.example.test" } as Env
  );

  assert.equal(response.status, 200);
  assert.equal(response.headers.get("Referrer-Policy"), "no-referrer");
  const body = await response.text();
  assert.match(body, /<meta name="referrer" content="no-referrer">/);
  assert.match(body, /id="reportLink"/);
  assert.doesNotMatch(body, /referrerpolicy="unsafe-url"/);

  const scripts = [...body.matchAll(/<script>([\s\S]*?)<\/script>/g)];
  assert.ok(scripts.length > 0);
  for (const script of scripts) {
    assert.doesNotThrow(() => new Function(script[1]));
  }
});

test("the viewer embeds only supported recording formats on the configured media host", async () => {
  const env = { R2_PUB_HOST: "https://media.example.test/" } as Env;
  for (const ext of ["mov", "mp4"]) {
    const filename = `Abc1234567.${ext}`;
    const response = handleViewer(new URL(`https://share.example.test/v/${filename}?src=other.mp4`), env);
    assert.equal(response.status, 200);
    const mediaUrl = `https://media.example.test/recordings/${filename}`;
    const html = await response.text();
    assert.ok(html.includes(`<video id="player" src="${mediaUrl}" controls`));
    assert.ok(html.includes(`href="${mediaUrl}" download`));
    assert.equal(response.headers.get("Referrer-Policy"), "no-referrer");
  }
  for (const filename of ["Abc123.html", "Abc123.mp4.js", "Abc123.webm", "Abc123.", "Abc12.mp4",
    "12345678901234567.mp4", "Abc123%2Fother.mp4", "Abc123.mp4/subpath", "Abc123%2Emp4"]) {
    const response = handleViewer(new URL(`https://share.example.test/v/${filename}`), env);
    assert.equal(response.status, 404, filename);
  }
});
