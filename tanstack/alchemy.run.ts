// Deploys the prebuilt TanStack Start app in DIST_DIR (from scripts/build.sh, checked by
// scripts/validate-dist-tanstack.sh) to the Cloudflare account in CLOUDFLARE_ACCOUNT_ID.
// Nothing here builds or runs the app's code: the server files are uploaded as-is with
// noBundle, and client/ goes to Workers Assets.
//
// Env: STAGE (pr-<n> or prod), DIST_DIR (absolute), ALCHEMY_TELEMETRY_DISABLED,
//      CLOUDFLARE_API_TOKEN, CLOUDFLARE_ACCOUNT_ID, ALCHEMY_STATE_TOKEN, ALCHEMY_PASSWORD
// Run: bun ./alchemy.run.ts             deploy or update the stage
//      bun ./alchemy.run.ts --destroy   remove the stage
import { existsSync, lstatSync } from "node:fs";
import { isAbsolute, join } from "node:path";

// The CMS stand-in: the fixture at the commit that added it, so it never changes under a deploy
const CONTENT_URL =
  "https://raw.githubusercontent.com/gurtaj1/spike-temp/6f766f3145ce343a37a0bc986189713b51437c5f/tanstack/fixtures/services.json";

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
  [join(DIST_DIR, "server"), "dir"],
  [join(DIST_DIR, "server", "index.js"), "file"],
  [join(DIST_DIR, "server", "assets"), "dir"],
  [join(DIST_DIR, "client"), "dir"],
] as const) {
  if (!existsSync(path)) fail(`missing ${kind} in DIST_DIR`);
  const st = lstatSync(path);
  if (kind === "dir" ? !st.isDirectory() : !st.isFile()) fail(`not a plain ${kind} in DIST_DIR`);
}

if (process.env.ALCHEMY_TELEMETRY_DISABLED !== "1") fail("ALCHEMY_TELEMETRY_DISABLED must be 1");
for (const name of ["CLOUDFLARE_API_TOKEN", "CLOUDFLARE_ACCOUNT_ID", "ALCHEMY_STATE_TOKEN", "ALCHEMY_PASSWORD"]) {
  if (!process.env[name]) fail(`${name} is not set`);
}

const { default: alchemy } = await import("alchemy");
const { Assets, Worker } = await import("alchemy/cloudflare");
const { CloudflareStateStore } = await import("alchemy/state");

// Its own state store, so app/'s spike2-state is never touched
const app = await alchemy("tanstack-app", {
  stage: STAGE,
  password: process.env.ALCHEMY_PASSWORD,
  stateStore: (scope) => new CloudflareStateStore(scope, { scriptName: "tanstack-state" }),
});

const assets = await Assets({ path: join(DIST_DIR, "client") });

const worker = await Worker("worker", {
  name: `tanstack-app-${STAGE}`,
  entrypoint: join(DIST_DIR, "server", "index.js"),
  noBundle: true,
  // Relative to server/. Without rules, noBundle uploads every .js, .mjs, .wasm and .js.map
  // under it (item 129); validate-dist-tanstack.sh allows only these
  rules: [{ globs: ["index.js", "assets/*.js"] }],
  sourceMap: false,
  compatibilityDate: "2026-10-01",
  compatibilityFlags: ["nodejs_compat"],
  url: true,
  // The Worker sees every request; src/server.ts passes /assets/* to ASSETS
  assets: { run_worker_first: true },
  bindings: {
    ASSETS: assets,
    STAGE,
    CONTENT_URL,
  },
});

console.log(`worker: ${worker.name}`);
console.log(`url: ${worker.url ?? "none"}`);

await app.finalize();
