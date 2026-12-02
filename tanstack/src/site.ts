// Placeholders until a real domain exists. Only these hosts, on the prod stage, are indexable.
export const CANONICAL_ORIGIN = "https://example.com";
export const CANONICAL_HOSTS = ["example.com", "www.example.com"];

export const CATEGORIES = ["general", "cosmetic", "orthodontics", "implants"] as const;
export type Category = (typeof CATEGORIES)[number];

export function isCategory(value: string): value is Category {
  return (CATEGORIES as readonly string[]).includes(value);
}

export function canonical(path: string) {
  return { rel: "canonical", href: `${CANONICAL_ORIGIN}${path}` };
}

// True when a response may be indexed: the prod stage, served on a canonical host
export function isIndexable(stage: string | undefined, host: string) {
  return stage === "prod" && CANONICAL_HOSTS.includes(host.toLowerCase());
}
