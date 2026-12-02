import { createFileRoute, notFound } from "@tanstack/react-router";
import { FadeIn } from "../components/FadeIn";
import { getContent } from "../content";
import { canonical, isCategory } from "../site";

export const Route = createFileRoute("/services/$category/$slug")({
  // An unknown category is a 404 before anything is fetched
  beforeLoad: ({ params }) => {
    if (!isCategory(params.category)) throw notFound();
  },
  loader: async ({ params }) => {
    const content = await getContent();
    const service = content.services.find((s) => s.category === params.category && s.slug === params.slug);
    if (!service) throw notFound();
    return { source: content.source, service };
  },
  head: ({ loaderData, params }) => ({
    meta: loaderData
      ? [{ title: `${loaderData.service.title} | TanStack spike` }, { name: "description", content: loaderData.service.summary }]
      : [{ title: "Page not found | TanStack spike" }],
    links: loaderData ? [canonical(`/services/${params.category}/${params.slug}`)] : [],
  }),
  component: ServicePage,
});

function ServicePage() {
  const { source, service } = Route.useLoaderData();
  return (
    <main className="mx-auto max-w-2xl p-8">
      <FadeIn>
        <p className="text-sm uppercase tracking-wide text-slate-500">{service.category}</p>
        <h1 className="text-3xl font-bold">{service.title}</h1>
        <p className="mt-4 text-slate-700">{service.summary}</p>
        <p className="mt-6 text-sm text-slate-500" data-source={source}>
          Content source: {source}
        </p>
      </FadeIn>
    </main>
  );
}
