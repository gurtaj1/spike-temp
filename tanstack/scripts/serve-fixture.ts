// Serves fixtures/services.json on 127.0.0.1:4599 for `vite dev` and `vite preview`, as the
// stand-in for the CMS. Deployed Workers fetch the copy on GitHub instead (alchemy.run.ts).
// Run: bun scripts/serve-fixture.ts
const file = Bun.file(new URL("../fixtures/services.json", import.meta.url));

Bun.serve({
  hostname: "127.0.0.1",
  port: 4599,
  routes: {
    "/services.json": () => new Response(file, { headers: { "Content-Type": "application/json" } }),
  },
  fetch: () => new Response("Not found", { status: 404 }),
});
console.log("serve-fixture: http://127.0.0.1:4599/services.json");
