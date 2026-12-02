// The Worker's entry: TanStack Start's handler, plus the robots header. Every response gets
// exactly one X-Robots-Tag: noindex unless STAGE is prod and the host is canonical (site.ts).
// With run_worker_first the Worker sees every request, so built assets are passed to ASSETS.
// Everything Vite puts in /assets/ has a content hash in its name, so it can be cached for good.
import handler, { createServerEntry } from "@tanstack/react-start/server-entry";
import { env } from "cloudflare:workers";
import { isIndexable } from "./site";

export default createServerEntry({
  async fetch(request) {
    const url = new URL(request.url);
    const isAsset = env.ASSETS !== undefined && url.pathname.startsWith("/assets/");
    const upstream = isAsset && env.ASSETS ? await env.ASSETS.fetch(request) : await handler.fetch(request);
    const response = new Response(upstream.body, upstream);
    if (isAsset && response.status === 200) {
      response.headers.set("Cache-Control", "public, max-age=31536000, immutable");
    }
    if (isIndexable(env.STAGE, url.hostname)) {
      response.headers.delete("X-Robots-Tag");
    } else {
      response.headers.set("X-Robots-Tag", "noindex");
    }
    return response;
  },
});
