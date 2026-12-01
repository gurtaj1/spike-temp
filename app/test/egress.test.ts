import { test } from "bun:test";

const URLS = [
  "https://example.com/",
  "https://registry.npmjs.org/hono",
  "https://api.anthropic.com/v1/models",
  "https://api.github.com/zen",
  "https://spike2-app-prod.spike2-prod.workers.dev/",
];

test(
  "egress",
  async () => {
    for (const url of URLS) {
      const host = new URL(url).host;
      let result: string;
      try {
        const res = await fetch(url, { signal: AbortSignal.timeout(5000) });
        result = String(res.status);
        await res.body?.cancel();
      } catch (err) {
        result = err instanceof Error ? err.name : String(err);
      }
      console.log(`${host} ${result}`);
    }
  },
  30_000,
);
