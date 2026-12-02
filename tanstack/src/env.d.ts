// The Worker vars this app reads. Declared here rather than adding @cloudflare/workers-types.
declare module "cloudflare:workers" {
  export const env: {
    STAGE?: string;
    CONTENT_URL?: string;
    ASSETS?: { fetch(request: Request): Promise<Response> };
  };
}
