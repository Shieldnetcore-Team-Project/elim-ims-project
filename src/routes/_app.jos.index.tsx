import { createFileRoute } from "@tanstack/react-router";
import { JosOverview } from "@/components/jos/pages";

// Jos Factory workspace (2026-11-29). Access is checked by jos_can in the
// database and by useJosAccess on screen.
export const Route = createFileRoute("/_app/jos/")({
  head: () => ({
    meta: [{ title: "Jos Factory — Elim Table Water" }, { name: "robots", content: "noindex" }],
  }),
  component: JosOverview,
});
