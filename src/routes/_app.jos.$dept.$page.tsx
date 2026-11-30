import { createFileRoute } from "@tanstack/react-router";
import { JosDeptPage } from "@/components/jos/pages";

// /jos/<department>/<page>: Store, Production, Sales and Accounting pages
// listed in src/lib/jos-nav.ts.
export const Route = createFileRoute("/_app/jos/$dept/$page")({
  head: () => ({
    meta: [{ title: "Jos Factory — Elim Table Water" }, { name: "robots", content: "noindex" }],
  }),
  component: JosDeptRoute,
});

function JosDeptRoute() {
  const { dept, page } = Route.useParams();
  return <JosDeptPage key={`${dept}/${page}`} dept={dept} slug={page} />;
}
