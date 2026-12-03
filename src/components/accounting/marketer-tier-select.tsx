import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { usePermissions } from "@/lib/permissions";
import { MARKETER_TIERS, tierText, type MarketerTier } from "@/lib/marketer-tiers";
import { Badge } from "@/components/ui/badge";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";

// A marketer's commission status A / B / C, picked straight from a list
// (user, 2026-12-03; set_marketer_commission_tier, 20261203180000). Shown on
// Marketer & Retail Accounts and Performance & commission.

/** Who may change a status -- the same rights the database checks. */
export function useCanSetMarketerTier() {
  const p = usePermissions();
  return (
    p.canEdit("distribution") ||
    p.canApprove("distribution") ||
    p.canWrite("payments") ||
    p.canWrite("debts") ||
    p.canPost("finance")
  );
}

/** Each marketer's status in the factory, by id. */
export function useMarketerTiers(factoryId: string | null | undefined) {
  return useQuery({
    queryKey: ["marketer-tiers", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("sales_reps")
        .select("id,commission_tier" as never)
        .eq("factory_id", factoryId!)
        .eq("kind", "rep");
      if (error) throw error;
      const m = new Map<string, MarketerTier | null>();
      for (const r of (data ?? []) as unknown as {
        id: string;
        commission_tier: MarketerTier | null;
      }[])
        m.set(r.id, r.commission_tier);
      return m;
    },
  });
}

export function MarketerTierSelect({
  repId,
  name,
  tier,
  canSet,
}: {
  repId: string;
  name: string;
  tier: MarketerTier | null | undefined;
  canSet: boolean;
}) {
  const qc = useQueryClient();
  const save = useMutation({
    mutationFn: async (t: MarketerTier) => {
      const { error } = await supabase.rpc(
        "set_marketer_commission_tier" as never,
        { p_rep: repId, p_tier: t } as never,
      );
      if (error) throw error;
      return t;
    },
    onSuccess: (t) => {
      toast.success(`${name}: Status ${t}`);
      void qc.invalidateQueries({ queryKey: ["marketer-tiers"] });
      void qc.invalidateQueries({ queryKey: ["commission-reps"] });
      void qc.invalidateQueries({ queryKey: ["dist-reps"] });
      void qc.invalidateQueries({ queryKey: ["marketer-tier-commission"] });
      void qc.invalidateQueries({ queryKey: ["remittance-commission"] });
    },
    onError: (e: Error) => toast.error(e.message),
  });

  if (!canSet) {
    return tier ? (
      <Badge variant="outline">Status {tier}</Badge>
    ) : (
      <span className="text-sm text-muted-foreground">No status</span>
    );
  }
  return (
    <Select
      value={tier ?? ""}
      onValueChange={(v) => save.mutate(v as MarketerTier)}
      disabled={save.isPending}
    >
      <SelectTrigger className="h-8 w-32" title="Commission status">
        <SelectValue placeholder="No status" />
      </SelectTrigger>
      <SelectContent>
        {MARKETER_TIERS.map((t) => (
          <SelectItem key={t.tier} value={t.tier}>
            {tierText(t)}
          </SelectItem>
        ))}
      </SelectContent>
    </Select>
  );
}
