import { createFileRoute } from "@tanstack/react-router";
import { JosSettings } from "@/components/jos/pages";

export const Route = createFileRoute("/_app/jos/settings")({
  head: () => ({
    meta: [{ title: "Jos Settings — Elim Table Water" }, { name: "robots", content: "noindex" }],
  }),
  component: JosSettings,
});
