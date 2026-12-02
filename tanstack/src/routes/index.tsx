import { Link, createFileRoute } from "@tanstack/react-router";
import { FadeIn } from "../components/FadeIn";
import { getContent } from "../content";
import { canonical } from "../site";

export const Route = createFileRoute("/")({
  loader: () => getContent(),
  head: () => ({
    meta: [
      { title: "Services | TanStack spike" },
      { name: "description", content: "Every service, from content fetched at request time." },
    ],
    links: [canonical("/")],
  }),
  component: Home,
});

function Home() {
  const content = Route.useLoaderData();
  return (
    <main className="mx-auto max-w-2xl p-8">
      <FadeIn>
        <h1 className="text-3xl font-bold">Services</h1>
        <p className="mt-2 text-sm text-slate-500" data-source={content.source}>
          Content source: {content.source}
        </p>
      </FadeIn>
      <ul className="mt-6 space-y-3">
        {content.services.map((s) => (
          <li key={`${s.category}/${s.slug}`} className="rounded border border-slate-200 bg-white p-4">
            <Link
              to="/services/$category/$slug"
              params={{ category: s.category, slug: s.slug }}
              className="font-medium text-teal-700 underline"
            >
              {s.title}
            </Link>
            <p className="text-slate-600">{s.summary}</p>
          </li>
        ))}
      </ul>
    </main>
  );
}
