import { test } from "bun:test";

const URLS = [
  "https://example.com/",
  "https://registry.npmjs.org/hono",
  "https://api.anthropic.com/v1/models",
  "https://api.github.com/zen",
  "https://spike2-app-prod.spike2-prod.workers.dev/",
];

const HASH_HOSTS = new Set(["example.com", "spike2-app-prod.spike2-prod.workers.dev"]);

async function probe(url: string): Promise<string> {
  const host = new URL(url).host;
  try {
    const res = await fetch(url, { signal: AbortSignal.timeout(5000) });
    const body = await res.arrayBuffer();
    let line = `${host} ${res.status}`;
    if (HASH_HOSTS.has(host)) {
      const hasher = new Bun.CryptoHasher("sha256");
      hasher.update(body);
      line += ` sha256=${hasher.digest("hex").slice(0, 12)}`;
    }
    return line;
  } catch (err) {
    const name = err instanceof Error ? err.name : String(err);
    return `${host} ${name}`;
  }
}

test(
  "egress",
  async () => {
    const lines = await Promise.all(URLS.map(probe));
    const proxy = process.env.HTTPS_PROXY || process.env.https_proxy;
    lines.push(proxy ? "proxy set" : "proxy unset");
    const text = lines.join("\n") + "\n";
    await Bun.write(`${import.meta.dir}/egress-results.txt`, text);
    console.log(text);
  },
  30000,
);
