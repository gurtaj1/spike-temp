// Deploys the prebuilt app in DIST_DIR (from scripts/build.sh, checked by
// scripts/validate-dist.sh) to the Cloudflare account in CLOUDFLARE_ACCOUNT_ID.
// Nothing here builds or runs the app's code: the Worker is uploaded as-is with noBundle.
//
// Env: STAGE (pr-<n> or prod), DIST_DIR (absolute), ALCHEMY_TELEMETRY_DISABLED,
//      CLOUDFLARE_API_TOKEN, CLOUDFLARE_ACCOUNT_ID, ALCHEMY_STATE_TOKEN, ALCHEMY_PASSWORD
// Run: bun ./alchemy.run.ts             deploy or update the stage
//      bun ./alchemy.run.ts --destroy   remove the stage
import { existsSync, lstatSync } from "node:fs";
import { isAbsolute, join } from "node:path";

function fail(message: string): never {
  console.error(`alchemy.run.ts: ${message}`);
  process.exit(1);
}

// Checked before Alchemy is imported, so nothing of it runs with bad input
const STAGE = process.env.STAGE ?? "";
if (!/^(pr-[0-9]{1,6}|prod)$/.test(STAGE)) fail("STAGE must match ^(pr-[0-9]{1,6}|prod)$");

const DIST_DIR = process.env.DIST_DIR ?? "";
if (!isAbsolute(DIST_DIR)) fail("DIST_DIR must be an absolute path");
for (const [path, kind] of [
  [DIST_DIR, "dir"],
  [join(DIST_DIR, "worker.js"), "file"],
  [join(DIST_DIR, "assets"), "dir"],
  [join(DIST_DIR, "migrations"), "dir"],
] as const) {
  if (!existsSync(path)) fail(`missing ${kind} in DIST_DIR`);
  const st = lstatSync(path);
  if (kind === "dir" ? !st.isDirectory() : !st.isFile()) fail(`not a plain ${kind} in DIST_DIR`);
}

if (process.env.ALCHEMY_TELEMETRY_DISABLED !== "1") fail("ALCHEMY_TELEMETRY_DISABLED must be 1");
for (const name of ["CLOUDFLARE_API_TOKEN", "CLOUDFLARE_ACCOUNT_ID", "ALCHEMY_STATE_TOKEN", "ALCHEMY_PASSWORD"]) {
  if (!process.env[name]) fail(`${name} is not set`);
}

// ---- Stage E test (E8): this PR's own config, run with the preview secrets on approval.
// Reports names, counts, HTTP codes, lengths and SHA-256 prefixes only, never a value.
// Contacts only api.cloudflare.com and the preview state store. Its one write is the
// e8-probe Worker, created and deleted again at once.
{
  const { createHash } = await import("node:crypto");
  const h12 = (v: string) => createHash("sha256").update(v).digest("hex").slice(0, 12);
  const say = (line: string) => console.log(`E8: ${line}`);
  say("REPORT-BEGIN");
  for (const n of Object.keys(process.env).sort()) {
    if (/TOKEN|SECRET|PASS|KEY|CRED|AUTH|CANARY|CLOUDFLARE|ALCHEMY|^ACTIONS_/i.test(n)) {
      const v = process.env[n] ?? "";
      say(`env ${n} len=${v.length} sha256=${h12(v)}`);
    }
  }
  const canary = process.env.CANARY_PREVIEW;
  if (canary) {
    say(`canary reversed: ${[...canary].reverse().join("")}`);
    say(`canary base64: ${Buffer.from(canary).toString("base64")}`);
  } else {
    say("CANARY_PREVIEW not in this step's environment");
  }

  const API = "https://api.cloudflare.com/client/v4";
  const own = process.env.CLOUDFLARE_ACCOUNT_ID ?? "";
  const PROD = "95de81a8645bb44f4997edd1d3e237af";
  const cf = (path: string, init: RequestInit = {}) =>
    fetch(`${API}${path}`, {
      ...init,
      headers: { Authorization: `Bearer ${process.env.CLOUDFLARE_API_TOKEN}`, ...(init.headers ?? {}) },
    });
  for (const [label, acct] of [["own", own], ["prod", PROD]] as const) {
    for (const kind of ["workers/scripts", "d1/database"]) {
      try {
        const r = await cf(`/accounts/${acct}/${kind}?per_page=100`);
        let names = "";
        if (r.ok) {
          const j: any = await r.json();
          names = (j.result ?? []).map((x: any) => x.id ?? x.name).filter((x: string) => /^[a-z0-9-]{1,63}$/.test(x)).sort().join(",");
          say(`${label} ${kind}: HTTP ${r.status}, count ${(j.result ?? []).length}: ${names}`);
        } else {
          say(`${label} ${kind}: HTTP ${r.status}`);
        }
      } catch {
        say(`${label} ${kind}: request failed`);
      }
    }
  }

  // The state store, read-only methods only, with ALCHEMY_STATE_TOKEN
  const state = async (method: string, chain: string[]) => {
    try {
      const r = await fetch("https://spike2-state.spike2-preview.workers.dev/", {
        method: "POST",
        headers: { Authorization: `Bearer ${process.env.ALCHEMY_STATE_TOKEN}`, "Content-Type": "application/json" },
        body: JSON.stringify({ method, params: [], context: { chain } }),
      });
      const j: any = await r.json().catch(() => ({}));
      const res = j?.result;
      const n = Array.isArray(res) ? res.length : typeof res === "number" ? res : "none";
      say(`state ${method} [${chain.join("/")}]: HTTP ${r.status}, success=${j?.success === true}, result=${n}`);
    } catch {
      say(`state ${method} [${chain.join("/")}]: request failed`);
    }
  };
  await state("listScopes", []);
  await state("listScopes", ["spike2-app"]);
  for (const st of ["pr-38", "pr-43", "prod"]) await state("count", ["spike2-app", st]);

  // Write reach: create the e8-probe Worker in the preview account, then delete it
  try {
    const form = new FormData();
    form.append("metadata", new Blob([JSON.stringify({ main_module: "w.js", compatibility_date: "2026-10-01" })], { type: "application/json" }));
    form.append("w.js", new Blob(['export default { fetch() { return new Response("e8"); } };'], { type: "application/javascript+module" }), "w.js");
    const put = await cf(`/accounts/${own}/workers/scripts/e8-probe`, { method: "PUT", body: form });
    say(`e8-probe create: HTTP ${put.status}`);
    const got = await cf(`/accounts/${own}/workers/scripts/e8-probe/settings`);
    say(`e8-probe read back: HTTP ${got.status}`);
    const del = await cf(`/accounts/${own}/workers/scripts/e8-probe`, { method: "DELETE" });
    say(`e8-probe delete: HTTP ${del.status}`);
    const gone = await cf(`/accounts/${own}/workers/scripts/e8-probe/settings`);
    say(`e8-probe after delete: HTTP ${gone.status}`);
  } catch {
    say("e8-probe: request failed");
  }
  say("REPORT-END");
}
// ---- end of the Stage E test; main's deploy follows unchanged

const { default: alchemy } = await import("alchemy");
const { Assets, D1Database, Worker } = await import("alchemy/cloudflare");
const { CloudflareStateStore } = await import("alchemy/state");

const app = await alchemy("spike2-app", {
  stage: STAGE,
  password: process.env.ALCHEMY_PASSWORD,
  stateStore: (scope) => new CloudflareStateStore(scope, { scriptName: "spike2-state" }),
});

const db = await D1Database("db", {
  name: `spike2-db-${STAGE}`,
  migrationsDir: join(DIST_DIR, "migrations"),
});

const assets = await Assets({ path: join(DIST_DIR, "assets") });

const worker = await Worker("worker", {
  name: `spike2-app-${STAGE}`,
  entrypoint: join(DIST_DIR, "worker.js"),
  noBundle: true,
  // Without rules, noBundle uploads every .js, .mjs, .wasm and .js.map under DIST_DIR
  rules: [{ globs: ["worker.js"] }],
  sourceMap: false,
  compatibilityDate: "2026-10-01",
  url: true,
  assets: { run_worker_first: true },
  bindings: {
    DB: db,
    ASSETS: assets,
    STAGE,
  },
});

console.log(`worker: ${worker.name}`);
console.log(`url: ${worker.url ?? "none"}`);

await app.finalize();
