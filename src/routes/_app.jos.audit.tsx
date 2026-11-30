import { createFileRoute } from "@tanstack/react-router";
import { JosAudit } from "@/components/jos/pages";

export const Route = createFileRoute("/_app/jos/audit")({
  head: () => ({
    meta: [{ title: "Jos Audit Logs — Elim Table Water" }, { name: "robots", content: "noindex" }],
  }),
  component: JosAudit,
});
