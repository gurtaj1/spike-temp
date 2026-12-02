// The Worker's entry: TanStack Start's handler, plus the robots header. Every response gets
// exactly one X-Robots-Tag: noindex unless STAGE is prod and the host is canonical (site.ts).
// With run_worker_first the Worker sees every request, so built assets are passed to ASSETS.
import handler, { createServerEntry } from "@tanstack/react-start/server-entry";
import { env } from "cloudflare:workers";
import { isIndexable } from "./site";

export default createServerEntry({
  async fetch(request) {
    const url = new URL(request.url);
    const upstream =
      env.ASSETS && url.pathname.startsWith("/assets/") ? await env.ASSETS.fetch(request) : await handler.fetch(request);
    const response = new Response(upstream.body, upstream);
    if (isIndexable(env.STAGE, url.hostname)) {
      response.headers.delete("X-Robots-Tag");
    } else {
      response.headers.set("X-Robots-Tag", "noindex");
    }
    return response;
  },
});
