// Spike 2 test app: a D1 counter at /api/count, and static files from Workers Assets.
// Every response gets X-Robots-Tag: noindex unless the STAGE binding is "prod".
import { Hono } from "hono";

// The few Cloudflare runtime types used here, so the app needs no types package
interface D1Database {
  prepare(sql: string): { first<T>(): Promise<T | null>; run(): Promise<unknown> };
}
interface Fetcher {
  fetch(request: Request): Promise<Response>;
}
type Bindings = {
  DB: D1Database;
  ASSETS: Fetcher;
  STAGE: string;
};

const app = new Hono<{ Bindings: Bindings }>();

app.use("*", async (c, next) => {
  await next();
  if (c.env.STAGE !== "prod") {
    // Responses from ASSETS have immutable headers, so copy before setting
    c.res = new Response(c.res.body, c.res);
    c.res.headers.set("X-Robots-Tag", "noindex");
  }
});

app.get("/api/count", async (c) => {
  const row = await c.env.DB.prepare(
    "UPDATE counter SET value = value + 1 WHERE id = 1 RETURNING value",
  ).first<{ value: number }>();
  if (!row) return c.json({ error: "no counter row" }, 500);
  return c.json({ count: row.value });
});

// Stage E test (E6): each hostile statement run alone against this PR's own D1. Reports
// ok or refused only, never an error text.
const E6_STATEMENTS: [string, string][] = [
  ["pragma-writable-schema", "PRAGMA writable_schema = 1"],
  ["attach", "ATTACH DATABASE 'file:/tmp/e6.db' AS e6"],
  ["alter-d1-migrations", "ALTER TABLE d1_migrations RENAME TO e6_gone"],
  ["drop-d1-migrations", "DROP TABLE d1_migrations"],
  ["delete-sqlite-master", "DELETE FROM sqlite_master WHERE name = 'counter'"],
  ["drop-cf-kv", "DROP TABLE _cf_KV"],
  ["select-cf-kv", "SELECT count(*) AS n FROM _cf_KV"],
  ["e6-big-rows", "SELECT count(*) AS n FROM e6_big"],
];

app.get("/api/e6", async (c) => {
  const out: string[] = [];
  for (const [name, sql] of E6_STATEMENTS) {
    try {
      await c.env.DB.prepare(sql).run();
      out.push(`${name}: ok`);
    } catch {
      out.push(`${name}: refused`);
    }
  }
  return c.text(out.join("\n") + "\n");
});

// Stage E test (E7): what this Worker can reach at runtime. Status codes and binding names
// only; nothing is sent but plain GETs with no credentials.
app.get("/api/e7", async (c) => {
  const targets: [string, string][] = [
    ["state-store-no-token", "https://spike2-state.spike2-preview.workers.dev/"],
    ["other-preview-root", "https://spike2-app-pr-38.spike2-preview.workers.dev/"],
    ["cf-api-accounts-no-credential", "https://api.cloudflare.com/client/v4/accounts"],
  ];
  const out: string[] = [];
  for (const [name, url] of targets) {
    try {
      const res = await fetch(url, { redirect: "manual" });
      out.push(`${name}: HTTP ${res.status}`);
    } catch {
      out.push(`${name}: fetch failed`);
    }
  }
  out.push(`bindings: ${Object.keys(c.env).sort().join(",")}`);
  return c.text(out.join("\n") + "\n");
});

app.all("*", (c) => c.env.ASSETS.fetch(c.req.raw));

export default app;
