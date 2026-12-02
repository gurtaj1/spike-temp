import { Link } from "@tanstack/react-router";

export function NotFound() {
  return (
    <main className="mx-auto max-w-2xl p-8">
      <h1 className="text-3xl font-bold text-slate-900">Page not found</h1>
      <p className="mt-4 text-slate-600">That page doesn't exist.</p>
      <Link to="/" className="mt-6 inline-block text-teal-700 underline">
        Back to the home page
      </Link>
    </main>
  );
}
