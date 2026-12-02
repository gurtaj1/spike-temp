import { HeadContent, Link, Outlet, Scripts, createRootRoute } from "@tanstack/react-router";
import type { ReactNode } from "react";
import { NotFound } from "../components/NotFound";
import appCss from "../styles.css?url";

export const Route = createRootRoute({
  head: () => ({
    meta: [
      { charSet: "utf-8" },
      { name: "viewport", content: "width=device-width, initial-scale=1" },
      // Routes override this; the not-found page keeps it
      { title: "Page not found | TanStack spike" },
    ],
    links: [{ rel: "stylesheet", href: appCss }],
  }),
  shellComponent: RootDocument,
  component: Outlet,
  notFoundComponent: NotFound,
});

function RootDocument({ children }: { children: ReactNode }) {
  return (
    <html lang="en">
      <head>
        <HeadContent />
      </head>
      <body className="bg-slate-50 text-slate-900">
        <header className="border-b border-slate-200 bg-white px-8 py-4">
          <Link to="/" className="font-semibold text-teal-700">
            TanStack spike
          </Link>
        </header>
        {children}
        <Scripts />
      </body>
    </html>
  );
}
