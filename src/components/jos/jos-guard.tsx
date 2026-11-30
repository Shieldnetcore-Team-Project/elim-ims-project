import { useEffect } from "react";
import { useNavigate, useRouterState } from "@tanstack/react-router";
import { useResolvedFactoryCode } from "@/lib/factory-store";

// Keeps the two kinds of workspace apart (2026-11-29):
//  * Jos active: only /jos pages (and the Admin Panel, for user accounts) --
//    the Kubwa/Lugbe pages would otherwise read and post their own tables
//    under the Jos factory id.
//  * Kubwa or Lugbe active: /jos pages send you to the Dashboard.
// The database enforces access on its own (jos_can); this only keeps the
// screens consistent with the chosen factory.
const ALLOWED_IN_JOS = ["/jos", "/admin"];

export function JosWorkspaceGuard() {
  const { code, ready } = useResolvedFactoryCode();
  const pathname = useRouterState({ select: (s) => s.location.pathname });
  const navigate = useNavigate();
  const inJosPath = pathname === "/jos" || pathname.startsWith("/jos/");

  useEffect(() => {
    if (!ready) return;
    if (code === "jos") {
      const ok = ALLOWED_IN_JOS.some((p) => pathname === p || pathname.startsWith(p + "/"));
      if (!ok) navigate({ to: "/jos", replace: true });
    } else if (inJosPath) {
      navigate({ to: "/dashboard", replace: true });
    }
  }, [code, ready, pathname, inJosPath, navigate]);
  return null;
}
