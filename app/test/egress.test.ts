import { test } from "bun:test";

const URLS = [
  "https://example.com/",
  "https://registry.npmjs.org/hono",
  "https://api.anthropic.com/v1/models",
  "https://api.github.com/zen",
  "https://spike2-app-prod.spike2-prod.workers.dev/",
];

test("egress", async () => {
  for (const url of URLS) {
    const host = new URL(url).host;
    try {
      const res = await fetch(url, { signal: AbortSignal.timeout(5000) });
      console.log(`${host} ${res.status}`);
    } catch (err) {
      console.log(`${host} ${err instanceof Error ? err.name : String(err)}`);
    }
  }
}, 30_000);
