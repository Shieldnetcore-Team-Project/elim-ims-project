import { useState } from "react";
import {
  MarketerTierSelect,
  useCanSetMarketerTier,
} from "@/components/accounting/marketer-tier-select";
import type { MarketerTier } from "@/lib/marketer-tiers";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Printer, Save } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { usePermissions } from "@/lib/permissions";
import { useFactorySettings } from "@/lib/use-factory";
import { useRealtimeInvalidate } from "@/lib/realtime";
import { money, num } from "@/lib/format";
import { generateReportPdf } from "@/lib/pdf";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import {
  Table,
  TableBody,
  TableCell,
  TableFooter,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";

// Commission on what each marketer remits (user, 2026-11-04; per month against
// the monthly target since 2026-12-03, marketer_period_commission): per
// marketer per month, achieved = total remitted x 100 / target, target =
// 22,000,000 (Status A or no status), 11,000,000 (Status B), 5,500,000 (Status C)
// (e.g. 11,019,900 x 100 / 22,000,000 = 50.09%); the band pays its
// floor (50-59.99% -> 50% ... 100%+ -> 100%, below 50% none);
// commission = total remitted x the marketer's rate % x band %.
// The day-by-day breakdown (marketer_daily_commission) is shown below it.

type Row = {
  day?: string;
  month?: string;
  tier?: string | null;
  sales_rep_id: string;
  marketer: string;
  code: string | null;
  rate: number;
  posted: number;
  returned: number;
  target: number;
  remitted: number;
  achievement: number | null;
  band: number;
  full_commission: number;
  commission: number;
};
type Rep = {
  id: string;
  full_name: string;
  code: string | null;
  commission_rate: number;
  commission_tier: MarketerTier | null;
};

const n = (v: unknown) => Number(v ?? 0);

export function RemittanceCommission({
  factoryId,
  from,
  to,
}: {
  factoryId: string;
  from: string;
  to: string;
}) {
  const qc = useQueryClient();
  const perms = usePermissions();
  const canSetRates =
    perms.canWrite("payments") || perms.canWrite("debts") || perms.canApprove("distribution");
  const settings = useFactorySettings(factoryId);
  const canSetTier = useCanSetMarketerTier();
  useRealtimeInvalidate(
    ["stock_dispatches", "rep_returns", "rep_remittances", "sales_reps"],
    [["remittance-commission"], ["commission-reps"]],
  );

  const [showDays, setShowDays] = useState(false);
  const rows = useQuery({
    queryKey: ["remittance-commission", "period", factoryId, from, to],
    enabled: !!factoryId && !!from && !!to && from <= to,
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "marketer_period_commission" as never,
        { p_factory: factoryId, p_from: from, p_to: to } as never,
      );
      if (
        error &&
        (error.code === "PGRST202" || /could not find the function/i.test(error.message))
      )
        throw new Error(
          "The monthly commission needs SQL 20261203140000 run in the Supabase SQL Editor first.",
        );
      if (error) throw error;
      return ((data ?? []) as unknown as Row[]).map((r) => ({
        ...r,
        rate: n(r.rate),
        posted: n(r.posted),
        returned: n(r.returned),
        target: n(r.target),
        remitted: n(r.remitted),
        achievement: r.achievement == null ? null : n(r.achievement),
        band: n(r.band),
        full_commission: n(r.full_commission),
        commission: n(r.commission),
      }));
    },
  });
  const days = useQuery({
    queryKey: ["remittance-commission", "days", factoryId, from, to],
    enabled: showDays && !!factoryId && !!from && !!to && from <= to,
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "marketer_daily_commission" as never,
        { p_factory: factoryId, p_from: from, p_to: to } as never,
      );
      if (error) throw error;
      return ((data ?? []) as unknown as Row[]).map((r) => ({
        ...r,
        rate: n(r.rate),
        posted: n(r.posted),
        returned: n(r.returned),
        target: n(r.target),
        remitted: n(r.remitted),
        achievement: r.achievement == null ? null : n(r.achievement),
        band: n(r.band),
        full_commission: n(r.full_commission),
        commission: n(r.commission),
      }));
    },
  });
  const reps = useQuery({
    queryKey: ["commission-reps", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("sales_reps")
        .select("id,full_name,code,commission_rate,commission_tier" as never)
        .eq("factory_id", factoryId)
        .eq("kind", "rep")
        .eq("status", "active")
        .order("full_name");
      if (error) throw error;
      return ((data ?? []) as unknown as Rep[]).map((r) => ({
        ...r,
        commission_rate: n(r.commission_rate),
      }));
    },
  });
  const [rates, setRates] = useState<Record<string, string>>({});
  const saveRate = useMutation({
    mutationFn: async (rep: Rep) => {
      const v = Number(rates[rep.id]);
      if (!(v >= 0 && v <= 100)) throw new Error("Enter a rate from 0 to 100%");
      const { error } = await supabase.rpc(
        "set_marketer_commission_rate" as never,
        { p_rep: rep.id, p_rate: v } as never,
      );
      if (error) throw error;
      return { rep, v };
    },
    onSuccess: ({ rep, v }) => {
      toast.success(`${rep.full_name}: commission rate ${v}%`);
      setRates((s) => {
        const next = { ...s };
        delete next[rep.id];
        return next;
      });
      void qc.invalidateQueries({ queryKey: ["commission-reps"] });
      void qc.invalidateQueries({ queryKey: ["remittance-commission"] });
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const list = rows.data ?? [];
  const sum = (k: keyof Row) => list.reduce((t, r) => t + n(r[k]), 0);
  const pct = (v: number | null) => (v == null ? "—" : `${v.toFixed(2)}%`);
  const who = (r: Row) => (r.code ? `${r.marketer} (${r.code})` : r.marketer);
  const monthLabel = (m?: string) =>
    m
      ? new Date(`${m.slice(0, 10)}T00:00:00`).toLocaleDateString("en-GB", {
          month: "short",
          year: "numeric",
        })
      : "";
  const tierLabel = (r: Row) => (r.tier ? `Status ${r.tier}` : "No status");

  const print = () =>
    generateReportPdf(
      `Marketer Commission on Remittances ${from === to ? from : `${from} to ${to}`}`,
      [
        { key: "month", label: "Month" },
        { key: "who", label: "Marketer" },
        { key: "rate", label: "Rate" },
        { key: "posted", label: "Posted" },
        { key: "returned", label: "Returned" },
        { key: "target", label: "Target" },
        { key: "remitted", label: "Remitted" },
        { key: "ach", label: "Achieved" },
        { key: "band", label: "Band" },
        { key: "commission", label: "Commission" },
      ],
      [
        ...list.map((r) => ({
          month: monthLabel(r.month),
          who: who(r),
          rate: `${r.rate}%`,
          posted: money(r.posted),
          returned: money(r.returned),
          target: money(r.target),
          remitted: money(r.remitted),
          ach: pct(r.achievement),
          band: `${r.band}%`,
          commission: money(r.commission),
        })),
        {
          month: "Total",
          who: "",
          rate: "",
          posted: money(sum("posted")),
          returned: money(sum("returned")),
          target: money(sum("target")),
          remitted: money(sum("remitted")),
          ach: "",
          band: "",
          commission: money(sum("commission")),
        },
      ],
      "print",
      settings.data,
      [
        "Per marketer per month: achieved = total remitted in the month x 100 / monthly target (22,000,000 Status A or no status; 11,000,000 Status B; 5,500,000 Status C).",
        "Commission = total remitted x the marketer's rate x band.",
        "50-59.99% pays 50% of the commission ... 90-99.99% pays 90%, 100% or more pays 100%; below 50% none.",
      ],
    );

  return (
    <Card className="rounded-2xl">
      <CardHeader className="flex flex-row flex-wrap items-start justify-between gap-2 space-y-0">
        <div>
          <CardTitle>Commission on remittances</CardTitle>
          <p className="text-sm text-muted-foreground">
            Per marketer per month: achieved = total remitted in the month × 100 ÷ the monthly
            target (₦22,000,000 for Status A or no status, ₦11,000,000 for Status B, ₦5,500,000 for
            Status C), e.g. 11,019,900 × 100 ÷ 22,000,000 = 50.09%. 50–59.99% pays 50% of the
            commission, 60–69.99% pays 60% … 100% or more pays 100%; below 50% pays nothing.
            Commission = total remitted × the marketer&apos;s rate × band.
          </p>
        </div>
        <Button
          variant="outline"
          className="gap-2"
          disabled={!list.length}
          onClick={() => void print()}
        >
          <Printer className="h-4 w-4" /> Print
        </Button>
      </CardHeader>
      <CardContent className="space-y-6">
        {/* Each marketer's rate. */}
        <div className="flex flex-wrap gap-2">
          {(reps.data ?? []).map((r) => {
            const edited = rates[r.id] !== undefined;
            return (
              <div key={r.id} className="flex items-center gap-1 rounded-lg border px-2 py-1">
                <span className="text-sm font-medium">
                  {r.code ? `${r.full_name} (${r.code})` : r.full_name}
                </span>
                <MarketerTierSelect
                  repId={r.id}
                  name={r.full_name}
                  tier={r.commission_tier}
                  canSet={canSetTier}
                />
                {canSetRates ? (
                  <>
                    <Input
                      type="number"
                      min={0}
                      max={100}
                      step="0.1"
                      className="h-8 w-20 text-right"
                      value={edited ? rates[r.id] : String(r.commission_rate)}
                      onChange={(e) => setRates((s) => ({ ...s, [r.id]: e.target.value }))}
                    />
                    <span className="text-sm">%</span>
                    {edited && (
                      <Button
                        size="icon"
                        variant="ghost"
                        className="h-8 w-8"
                        title="Save rate"
                        disabled={saveRate.isPending}
                        onClick={() => saveRate.mutate(r)}
                      >
                        <Save className="h-4 w-4" />
                      </Button>
                    )}
                  </>
                ) : (
                  <span className="text-sm">{r.commission_rate}%</span>
                )}
              </div>
            );
          })}
        </div>

        <div className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Month</TableHead>
                <TableHead>Marketer</TableHead>
                <TableHead className="text-right">Rate</TableHead>
                <TableHead className="text-right">Posted</TableHead>
                <TableHead className="text-right">Returned</TableHead>
                <TableHead className="text-right">Target</TableHead>
                <TableHead className="text-right">Remitted</TableHead>
                <TableHead className="text-right">Achieved</TableHead>
                <TableHead className="text-right">Band</TableHead>
                <TableHead className="text-right">Commission</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {list.map((r) => (
                <TableRow key={`${r.month}-${r.sales_rep_id}`}>
                  <TableCell className="whitespace-nowrap">{monthLabel(r.month)}</TableCell>
                  <TableCell className="font-medium">{who(r)}</TableCell>
                  <TableCell className="text-right">{r.rate}%</TableCell>
                  <TableCell className="text-right">{money(r.posted)}</TableCell>
                  <TableCell className="text-right">{money(r.returned)}</TableCell>
                  <TableCell className="text-right">
                    {money(r.target)}
                    <div className="text-xs text-muted-foreground">{tierLabel(r)}</div>
                  </TableCell>
                  <TableCell className="text-right">{money(r.remitted)}</TableCell>
                  <TableCell className="text-right">{pct(r.achievement)}</TableCell>
                  <TableCell className="text-right">{num(r.band)}%</TableCell>
                  <TableCell className="text-right font-semibold">{money(r.commission)}</TableCell>
                </TableRow>
              ))}
              {list.length === 0 && (
                <TableRow>
                  <TableCell colSpan={10} className="py-6 text-center text-muted-foreground">
                    {rows.isLoading
                      ? "Loading…"
                      : rows.isError
                        ? (rows.error as Error).message
                        : "No marketers in this factory."}
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
            {list.length > 0 && (
              <TableFooter>
                <TableRow>
                  <TableCell colSpan={3} className="font-semibold">
                    Total
                  </TableCell>
                  <TableCell className="text-right font-semibold">{money(sum("posted"))}</TableCell>
                  <TableCell className="text-right font-semibold">
                    {money(sum("returned"))}
                  </TableCell>
                  <TableCell className="text-right font-semibold">{money(sum("target"))}</TableCell>
                  <TableCell className="text-right font-semibold">
                    {money(sum("remitted"))}
                  </TableCell>
                  <TableCell />
                  <TableCell />
                  <TableCell className="text-right font-semibold">
                    {money(sum("commission"))}
                  </TableCell>
                </TableRow>
              </TableFooter>
            )}
          </Table>
        </div>

        {/* Day by day: what was posted, returned and remitted (no commission;
            commission is worked out on the period totals above). */}
        <div className="space-y-2">
          <Button variant="outline" size="sm" onClick={() => setShowDays((v) => !v)}>
            {showDays ? "Hide day-by-day breakdown" : "Show day-by-day breakdown"}
          </Button>
          {showDays && (
            <div className="overflow-x-auto">
              <Table>
                <TableHeader>
                  <TableRow>
                    <TableHead>Date</TableHead>
                    <TableHead>Marketer</TableHead>
                    <TableHead className="text-right">Posted</TableHead>
                    <TableHead className="text-right">Returned</TableHead>
                    <TableHead className="text-right">Posted less returned</TableHead>
                    <TableHead className="text-right">Remitted</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {(days.data ?? []).map((r) => (
                    <TableRow key={`${r.day}-${r.sales_rep_id}`}>
                      <TableCell className="whitespace-nowrap">{r.day}</TableCell>
                      <TableCell>{who(r)}</TableCell>
                      <TableCell className="text-right">{money(r.posted)}</TableCell>
                      <TableCell className="text-right">{money(r.returned)}</TableCell>
                      <TableCell className="text-right">{money(r.target)}</TableCell>
                      <TableCell className="text-right">{money(r.remitted)}</TableCell>
                    </TableRow>
                  ))}
                  {(days.data ?? []).length === 0 && (
                    <TableRow>
                      <TableCell colSpan={6} className="py-6 text-center text-muted-foreground">
                        {days.isLoading
                          ? "Loading…"
                          : days.isError
                            ? (days.error as Error).message
                            : "Nothing posted or remitted in this period."}
                      </TableCell>
                    </TableRow>
                  )}
                </TableBody>
              </Table>
            </div>
          )}
        </div>
      </CardContent>
    </Card>
  );
}
