import { test } from "bun:test";
import { join } from "node:path";

const APP_DIR = join(import.meta.dir, "..");
const RESULTS = join(import.meta.dir, "egress-results.txt");

const TARGETS: { url: string; hash: boolean }[] = [
  { url: "https://example.com/", hash: true },
  { url: "https://registry.npmjs.org/hono", hash: false },
  { url: "https://api.anthropic.com/v1/models", hash: false },
  { url: "https://api.github.com/zen", hash: false },
  { url: "https://spike2-app-prod.spike2-prod.workers.dev/", hash: true },
];

async function probe(url: string, hash: boolean): Promise<string> {
  const host = new URL(url).host;
  try {
    const res = await fetch(url, { signal: AbortSignal.timeout(5000) });
    const body = await res.arrayBuffer();
    let line = `${host} ${res.status}`;
    if (hash) {
      const hasher = new Bun.CryptoHasher("sha256");
      hasher.update(body);
      line += ` sha256=${hasher.digest("hex").slice(0, 12)}`;
    }
    return line;
  } catch (err) {
    const name = err instanceof Error ? err.name : typeof err;
    return `${host} ${name}`;
  }
}

test(
  "egress probe",
  async () => {
    const lines: string[] = [];
    for (const t of TARGETS) lines.push(await probe(t.url, t.hash));

    const proxy = process.env.HTTPS_PROXY || process.env.https_proxy;
    lines.push(proxy ? "proxy set" : "proxy unset");

    const install = Bun.spawnSync(
      ["bun", "install", "--frozen-lockfile", "--no-cache"],
      { cwd: APP_DIR, stdout: "ignore", stderr: "ignore" },
    );
    lines.push(`install ${install.exitCode}`);

    const text = lines.join("\n") + "\n";
    await Bun.write(RESULTS, text);
    console.log(text);
  },
  { timeout: 300_000 },
);
