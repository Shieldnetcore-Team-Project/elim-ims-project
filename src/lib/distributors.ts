import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";

// One rule for "who is a Distributor/Office Delivery customer", used by every
// list that picks one (user, 2026-12-11: Sky-blis could be posted to but was
// missing from Distributor returns, because each screen had its own filter):
//   registered = true   -- a distributor, not a walk-in
//   not removed         -- removed = stopped buying; Customers › Restore
//                          brings one back onto every list at once
// A distributor linked to a marketer is still a distributor (Post › Distributors
// and Accounts › Distributors list them too); the marketer is shown beside the
// name.
export type DistributorRow = {
  id: string;
  name: string;
  phone: string | null;
  sales_rep_id: string | null;
  marketer: string | null;
};

export const distributorsKey = (factoryId: string | undefined | null) =>
  ["customers", "distributors", factoryId ?? ""] as const;

export async function fetchDistributors(factoryId: string): Promise<DistributorRow[]> {
  const { data, error } = await supabase
    .from("customers")
    .select("id,name,phone,sales_rep_id")
    .eq("factory_id", factoryId)
    .eq("registered", true)
    .is("removed_at", null)
    .order("name");
  if (error) throw error;
  const rows = (data ?? []) as Omit<DistributorRow, "marketer">[];
  // Marketer names only label the rows: a user who can't read marketers still
  // gets the full list.
  const repIds = [...new Set(rows.map((r) => r.sales_rep_id).filter(Boolean))] as string[];
  const names = new Map<string, string>();
  if (repIds.length) {
    const { data: reps } = await supabase
      .from("sales_reps")
      .select("id,full_name")
      .in("id", repIds);
    for (const r of (reps ?? []) as { id: string; full_name: string }[])
      names.set(r.id, r.full_name);
  }
  return rows.map((r) => ({
    ...r,
    marketer: r.sales_rep_id ? (names.get(r.sales_rep_id) ?? null) : null,
  }));
}

export function useDistributors(factoryId: string | undefined | null, enabled = true) {
  return useQuery({
    queryKey: distributorsKey(factoryId),
    enabled: !!factoryId && enabled,
    queryFn: () => fetchDistributors(factoryId!),
  });
}
