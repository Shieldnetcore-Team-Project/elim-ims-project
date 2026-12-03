import { Fragment, useMemo, useState } from "react";
import {
  MarketerTierSelect,
  useCanSetMarketerTier,
} from "@/components/accounting/marketer-tier-select";
import { MARKETER_TIERS, type MarketerTier } from "@/lib/marketer-tiers";
import { useQuery } from "@tanstack/react-query";
import { ChevronDown, ChevronRight, Printer } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { useFactorySettings } from "@/lib/use-factory";
import { useRealtimeInvalidate } from "@/lib/realtime";
import { money, num } from "@/lib/format";
import { generateReportPdf } from "@/lib/pdf";
import { Button } from "@/components/ui/button";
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

// Commission on remittances (user, 2026-12-03; marketer_period_commission,
// 20261203190000), both factories. Per marketer per month:
//   achieved   = total remitted in the month x 100 / the status target
//                (A 22,000,000, B 11,000,000, C 5,500,000; no status 22,000,000)
//   band       = 50-59.99% -> 50% ... 100%+ -> 100%, below 50% nothing
//   commission = the status commission (A 200,000, B 100,000, C 45,000) x band
// Every remittance recorded for the marketer is listed under their row
// (click it) and in "All remittance records" (marketer_remittance_activity).

type Row = {
  day?: string;
  month?: string;
  tier?: MarketerTier | null;
  sales_rep_id: string;
  marketer: string;
  code: string | null;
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
  commission_tier: MarketerTier | null;
};
type Remittance = {
  id: string;
  sales_rep_id: string;
  marketer: string;
  remittance_number: string;
  remittance_date: string;
  created_at: string;
  amount: number;
  payment_method: string | null;
  remarks: string | null;
};

const n = (v: unknown) => Number(v ?? 0);
const missingFn = (e: { code?: string; message?: string }) =>
  e.code === "PGRST202" || /could not find the function/i.test(e.message ?? "");

export function RemittanceCommission({
  factoryId,
  from,
  to,
}: {
  factoryId: string;
  from: string;
  to: string;
}) {
  const settings = useFactorySettings(factoryId);
  const canSetTier = useCanSetMarketerTier();
  useRealtimeInvalidate(
    ["stock_dispatches", "rep_returns", "rep_remittances", "sales_reps"],
    [["remittance-commission"], ["commission-reps"], ["commission-remittances"]],
  );
  const valid = !!factoryId && !!from && !!to && from <= to;

  const [showDays, setShowDays] = useState(false);
  const [open, setOpen] = useState<Record<string, boolean>>({});

  const rows = useQuery({
    queryKey: ["remittance-commission", "period", factoryId, from, to],
    enabled: valid,
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "marketer_period_commission" as never,
        { p_factory: factoryId, p_from: from, p_to: to } as never,
      );
      if (error && missingFn(error))
        throw new Error(
          "The commission needs SQL 20261203140000, 20261203180000 and 20261203190000 run in the Supabase SQL Editor first.",
        );
      if (error) throw error;
      return ((data ?? []) as unknown as Row[]).map((r) => ({
        ...r,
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
  const remits = useQuery({
    queryKey: ["commission-remittances", factoryId, from, to],
    enabled: valid,
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "marketer_remittance_activity" as never,
        { p_factory: factoryId, p_from: from, p_to: to } as never,
      );
      if (error) throw error;
      return ((data ?? []) as unknown as Remittance[]).map((r) => ({ ...r, amount: n(r.amount) }));
    },
  });
  const days = useQuery({
    queryKey: ["remittance-commission", "days", factoryId, from, to],
    enabled: showDays && valid,
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "marketer_daily_commission" as never,
        { p_factory: factoryId, p_from: from, p_to: to } as never,
      );
      if (error) throw error;
      return ((data ?? []) as unknown as Row[]).map((r) => ({
        ...r,
        posted: n(r.posted),
        returned: n(r.returned),
        target: n(r.target),
        remitted: n(r.remitted),
      }));
    },
  });
  const reps = useQuery({
    queryKey: ["commission-reps", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("sales_reps")
        .select("id,full_name,code,commission_tier" as never)
        .eq("factory_id", factoryId)
        .eq("kind", "rep")
        .eq("status", "active")
        .order("full_name");
      if (error) throw error;
      return (data ?? []) as unknown as Rep[];
    },
  });

  const list = rows.data ?? [];
  const allRemits = useMemo(() => remits.data ?? [], [remits.data]);
  // A marketer's remittances in one month.
  const remitsFor = useMemo(() => {
    const m = new Map<string, Remittance[]>();
    for (const r of allRemits) {
      const k = `${r.remittance_date.slice(0, 7)}|${r.sales_rep_id}`;
      m.set(k, [...(m.get(k) ?? []), r]);
    }
    return m;
  }, [allRemits]);
  const keyOf = (r: Row) => `${(r.month ?? "").slice(0, 7)}|${r.sales_rep_id}`;

  const sum = (k: keyof Row) => list.reduce((t, r) => t + n(r[k]), 0);
  const pct = (v: number | null) => (v == null ? "—" : `${v.toFixed(2)}%`);
  const who = (r: { marketer: string; code?: string | null }) =>
    r.code ? `${r.marketer} (${r.code})` : r.marketer;
  const monthLabel = (m?: string) =>
    m
      ? new Date(`${m.slice(0, 10)}T00:00:00`).toLocaleDateString("en-GB", {
          month: "short",
          year: "numeric",
        })
      : "";
  const dateLabel = (d: string) =>
    new Date(`${d.slice(0, 10)}T00:00:00`).toLocaleDateString("en-GB");
  const tierLabel = (t?: MarketerTier | null) => (t ? `Status ${t}` : "No status");
  const range = from === to ? from : `${from} to ${to}`;

  const print = () =>
    generateReportPdf(
      `Marketer Commission on Remittances ${range}`,
      [
        { key: "month", label: "Month" },
        { key: "who", label: "Marketer" },
        { key: "status", label: "Status" },
        { key: "target", label: "Target" },
        { key: "remitted", label: "Remitted" },
        { key: "ach", label: "Achieved" },
        { key: "band", label: "Band" },
        { key: "commission", label: "Commission due" },
      ],
      [
        ...list.map((r) => ({
          month: monthLabel(r.month),
          who: who(r),
          status: tierLabel(r.tier),
          target: money(r.target),
          remitted: money(r.remitted),
          ach: pct(r.achievement),
          band: `${r.band}%`,
          commission: money(r.commission),
        })),
        {
          month: "Total",
          who: "",
          status: "",
          target: "",
          remitted: money(sum("remitted")),
          ach: "",
          band: "",
          commission: money(sum("commission")),
        },
      ],
      "print",
      settings.data,
      [
        "Per marketer per month: achieved = total remitted in the month x 100 / status target.",
        `Status targets and commission: ${MARKETER_TIERS.map((t) => `${t.tier} ${money(t.target)} / ${money(t.commission)}`).join("; ")}.`,
        "Commission due = status commission x band (50-59.99% -> 50% ... 100% or more -> 100%; below 50% none).",
      ],
    );

  const printRemits = () =>
    generateReportPdf(
      `Marketer Remittances ${range}`,
      [
        { key: "date", label: "Date" },
        { key: "number", label: "Remittance #" },
        { key: "who", label: "Marketer" },
        { key: "method", label: "Method" },
        { key: "remarks", label: "Remarks" },
        { key: "amount", label: "Amount" },
      ],
      [
        ...allRemits.map((r) => ({
          date: dateLabel(r.remittance_date),
          number: r.remittance_number,
          who: r.marketer,
          method: r.payment_method ?? "",
          remarks: r.remarks ?? "",
          amount: money(r.amount),
        })),
        {
          date: "Total",
          number: "",
          who: "",
          method: "",
          remarks: "",
          amount: money(allRemits.reduce((t, r) => t + r.amount, 0)),
        },
      ],
      "print",
      settings.data,
    );

  return (
    <Card className="rounded-2xl">
      <CardHeader className="flex flex-row flex-wrap items-start justify-between gap-2 space-y-0">
        <div>
          <CardTitle>Commission on remittances</CardTitle>
          <p className="text-sm text-muted-foreground">
            Per marketer per month: achieved = total remitted in the month × 100 ÷ the status
            target. Commission due = the status commission × band (50–59.99% pays 50%, 60–69.99%
            pays 60% … 100% or more pays 100%; below 50% pays nothing). Status{" "}
            {MARKETER_TIERS.map((t, i) => (
              <span key={t.tier}>
                {i > 0 && " · "}
                {t.tier}: {money(t.target)} target, {money(t.commission)} commission
              </span>
            ))}
            . Click a marketer to see every remittance recorded for them.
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
        {/* Each marketer's status. */}
        <div className="flex flex-wrap gap-2">
          {(reps.data ?? []).map((r) => (
            <div key={r.id} className="flex items-center gap-2 rounded-lg border px-2 py-1">
              <span className="text-sm font-medium">
                {r.code ? `${r.full_name} (${r.code})` : r.full_name}
              </span>
              <MarketerTierSelect
                repId={r.id}
                name={r.full_name}
                tier={r.commission_tier}
                canSet={canSetTier}
              />
            </div>
          ))}
        </div>

        <div className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Month</TableHead>
                <TableHead>Marketer</TableHead>
                <TableHead>Status</TableHead>
                <TableHead className="text-right">Posted</TableHead>
                <TableHead className="text-right">Returned</TableHead>
                <TableHead className="text-right">Target</TableHead>
                <TableHead className="text-right">Remitted</TableHead>
                <TableHead className="text-right">Achieved</TableHead>
                <TableHead className="text-right">Band</TableHead>
                <TableHead className="text-right">Commission due</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {list.map((r) => {
                const k = keyOf(r);
                const mine = remitsFor.get(k) ?? [];
                const isOpen = !!open[k];
                return (
                  <Fragment key={k}>
                    <TableRow
                      className="cursor-pointer"
                      title="Click to see this marketer's remittances"
                      onClick={() => setOpen((s) => ({ ...s, [k]: !s[k] }))}
                    >
                      <TableCell className="whitespace-nowrap">{monthLabel(r.month)}</TableCell>
                      <TableCell className="font-medium">
                        <span className="inline-flex items-center gap-1">
                          {isOpen ? (
                            <ChevronDown className="h-4 w-4" />
                          ) : (
                            <ChevronRight className="h-4 w-4" />
                          )}
                          {who(r)}
                          <span className="text-xs font-normal text-muted-foreground">
                            ({mine.length} remittance{mine.length === 1 ? "" : "s"})
                          </span>
                        </span>
                      </TableCell>
                      <TableCell>{tierLabel(r.tier)}</TableCell>
                      <TableCell className="text-right">{money(r.posted)}</TableCell>
                      <TableCell className="text-right">{money(r.returned)}</TableCell>
                      <TableCell className="text-right">{money(r.target)}</TableCell>
                      <TableCell className="text-right">{money(r.remitted)}</TableCell>
                      <TableCell className="text-right">{pct(r.achievement)}</TableCell>
                      <TableCell className="text-right">{num(r.band)}%</TableCell>
                      <TableCell className="text-right font-semibold">
                        {money(r.commission)}
                        {!r.tier && (
                          <div className="text-xs font-normal text-muted-foreground">
                            choose a status
                          </div>
                        )}
                      </TableCell>
                    </TableRow>
                    {isOpen && (
                      <TableRow className="bg-muted/30 hover:bg-muted/30">
                        <TableCell />
                        <TableCell colSpan={9}>
                          {mine.length === 0 ? (
                            <p className="py-2 text-sm text-muted-foreground">
                              No remittance recorded for {r.marketer} in {monthLabel(r.month)}{" "}
                              between {from} and {to}.
                            </p>
                          ) : (
                            <Table>
                              <TableHeader>
                                <TableRow>
                                  <TableHead>Date</TableHead>
                                  <TableHead>Remittance #</TableHead>
                                  <TableHead>Method</TableHead>
                                  <TableHead>Remarks</TableHead>
                                  <TableHead className="text-right">Amount</TableHead>
                                </TableRow>
                              </TableHeader>
                              <TableBody>
                                {mine.map((x) => (
                                  <TableRow key={x.id}>
                                    <TableCell className="whitespace-nowrap">
                                      {dateLabel(x.remittance_date)}
                                    </TableCell>
                                    <TableCell className="font-mono text-xs">
                                      {x.remittance_number}
                                    </TableCell>
                                    <TableCell className="capitalize">
                                      {x.payment_method ?? "—"}
                                    </TableCell>
                                    <TableCell>{x.remarks ?? "—"}</TableCell>
                                    <TableCell className="text-right">{money(x.amount)}</TableCell>
                                  </TableRow>
                                ))}
                              </TableBody>
                            </Table>
                          )}
                        </TableCell>
                      </TableRow>
                    )}
                  </Fragment>
                );
              })}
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
                  <TableCell />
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

        {/* Every remittance recorded in the period, newest first. */}
        <div className="space-y-2">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <p className="font-medium">
              All remittance records ({allRemits.length}) —{" "}
              {money(allRemits.reduce((t, r) => t + r.amount, 0))}
            </p>
            <Button
              variant="outline"
              size="sm"
              className="gap-2"
              disabled={!allRemits.length}
              onClick={() => void printRemits()}
            >
              <Printer className="h-4 w-4" /> Print remittances
            </Button>
          </div>
          <div className="max-h-96 overflow-auto rounded-lg border">
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Date</TableHead>
                  <TableHead>Remittance #</TableHead>
                  <TableHead>Marketer</TableHead>
                  <TableHead>Method</TableHead>
                  <TableHead>Remarks</TableHead>
                  <TableHead className="text-right">Amount</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {allRemits.map((x) => (
                  <TableRow key={x.id}>
                    <TableCell className="whitespace-nowrap">
                      {dateLabel(x.remittance_date)}
                    </TableCell>
                    <TableCell className="font-mono text-xs">{x.remittance_number}</TableCell>
                    <TableCell className="font-medium">{x.marketer}</TableCell>
                    <TableCell className="capitalize">{x.payment_method ?? "—"}</TableCell>
                    <TableCell>{x.remarks ?? "—"}</TableCell>
                    <TableCell className="text-right">{money(x.amount)}</TableCell>
                  </TableRow>
                ))}
                {allRemits.length === 0 && (
                  <TableRow>
                    <TableCell colSpan={6} className="py-6 text-center text-muted-foreground">
                      {remits.isLoading
                        ? "Loading…"
                        : remits.isError
                          ? (remits.error as Error).message
                          : `No remittance recorded between ${from} and ${to}.`}
                    </TableCell>
                  </TableRow>
                )}
              </TableBody>
            </Table>
          </div>
        </div>

        {/* Day by day: what was posted, returned and remitted. */}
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
