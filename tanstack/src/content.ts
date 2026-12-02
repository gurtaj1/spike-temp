// The stand-in for the CMS: a JSON document fetched from CONTENT_URL inside the Worker, at
// request time. Loaders call getContent, so on a client-side navigation the browser asks the
// Worker for it rather than fetching CONTENT_URL itself.
import { createServerFn } from "@tanstack/react-start";
import { env } from "cloudflare:workers";
import { isCategory, type Category } from "./site";

export type Service = { category: Category; slug: string; title: string; summary: string };
export type Content = { source: string; services: Service[] };

function str(value: unknown, field: string): string {
  if (typeof value !== "string" || value.length === 0 || value.length > 500) {
    throw new Error(`content: bad ${field}`);
  }
  return value;
}

function parseContent(data: unknown): Content {
  if (typeof data !== "object" || data === null) throw new Error("content: not an object");
  const { source, services } = data as { source?: unknown; services?: unknown };
  if (!Array.isArray(services)) throw new Error("content: services is not a list");
  return {
    source: str(source, "source"),
    services: services.map((item: unknown) => {
      const s = (item ?? {}) as Record<string, unknown>;
      const category = str(s.category, "category");
      if (!isCategory(category)) throw new Error("content: unknown category");
      return { category, slug: str(s.slug, "slug"), title: str(s.title, "title"), summary: str(s.summary, "summary") };
    }),
  };
}

export const getContent = createServerFn({ method: "GET" }).handler(async (): Promise<Content> => {
  const url = env.CONTENT_URL;
  if (!url) throw new Error("CONTENT_URL is not set");
  const response = await fetch(url, { headers: { Accept: "application/json" } });
  if (!response.ok) throw new Error(`content: fetch failed with HTTP ${response.status}`);
  return parseContent(await response.json());
});
