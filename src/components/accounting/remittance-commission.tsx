import { Fragment, useMemo, useState } from "react";
import { COMMISSION_RULE, MARKETER_TIERS, type MarketerTier } from "@/lib/marketer-tiers";
import { useQuery } from "@tanstack/react-query";
import { ChevronDown, ChevronRight, Printer } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { useFactorySettings } from "@/lib/use-factory";
import { useRealtimeInvalidate } from "@/lib/realtime";
import { money, num } from "@/lib/format";
import { generateMarketerSheetPdf, generateReportPdf } from "@/lib/pdf";
import { todayLagos } from "@/lib/dates";
import {
  buildCommissionRows,
  notRemitted,
  sheetDayLabel,
  sheetTotals,
  type CommissionDayInput,
  type SheetRow,
} from "@/lib/marketer-sales-sheet";
import { useCurrentUserName } from "@/lib/use-current-user";
import { EditPaymentButton } from "@/components/accounting/edit-payment-button";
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
//   achieved   = total cash remitted in the month (remittances + recovery,
//                20261207100000) x 100 / the target of the status reached
//   status     = nobody is assigned one (user, 2026-12-07): the highest of
//                C 5,500,000, B 11,000,000, A 22,000,000 at least 50% reached
//   band       = 50-59.99% -> 50% ... 100%+ -> 100%, below 50% nothing
//   commission = the status commission (A 200,000, B 100,000, C 45,000) x band
// Opening a marketer shows their month on the office's commission sheet
// (user, 2026-12-07): Date, Total sales (product loaded less returned), Credit
// sales, Cash sales, Recovery, Total cash remitted -- see buildCommissionRows.
// Every remittance recorded for the marketer is listed under their row
// (click it) and in "All remittance records" (marketer_remittance_activity).

type Row = {
  month?: string;
  tier?: MarketerTier | null;
  sales_rep_id: string;
  marketer: string;
  code: string | null;
  posted: number;
  returned: number;
  target: number;
  // Remittances + recovery; recovery is absent until 20261207100000 is run.
  remitted: number;
  recovery?: number;
  achievement: number | null;
  band: number;
  full_commission: number;
  commission: number;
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

// The office's sheet: one line per working day and a TOTAL. "Not yet remitted"
// is on screen only; the print keeps the sheet's six columns.
function CommissionSheet({
  title,
  sheet,
  onPrint,
}: {
  title: string;
  sheet: { rows: SheetRow[]; totals: Omit<SheetRow, "day"> };
  onPrint: () => void;
}) {
  const fig = (v: number) =>
    v === 0 ? "-" : new Intl.NumberFormat("en-US", { maximumFractionDigits: 2 }).format(v);
  const cells = (r: Omit<SheetRow, "day">) => (
    <>
      {[r.total, r.credit, r.cash, r.recovery, r.remitted].map((v, i) => (
        <TableCell key={i} className={`text-right ${v < 0 ? "text-destructive" : ""}`}>
          {fig(v)}
        </TableCell>
      ))}
      <TableCell className="text-right text-muted-foreground">{fig(notRemitted(r))}</TableCell>
    </>
  );
  return (
    <div className="space-y-2 rounded-lg border bg-background p-3">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <p className="font-semibold uppercase">{title}</p>
        <Button variant="outline" size="sm" className="gap-2" onClick={onPrint}>
          <Printer className="h-4 w-4" /> Print sheet
        </Button>
      </div>
      <p className="text-xs text-muted-foreground">
        Total sales = product loaded less returned · Credit sales = what customers owed on the
        day&apos;s sales · Cash sales = remittances recorded · Recovery = old credit paid by
        customers · Total cash remitted = cash sales + recovery.
      </p>
      <Table>
        <TableHeader>
          <TableRow>
            <TableHead>Date</TableHead>
            <TableHead className="text-right">Total sales</TableHead>
            <TableHead className="text-right">Credit sales</TableHead>
            <TableHead className="text-right">Cash sales</TableHead>
            <TableHead className="text-right">Recovery</TableHead>
            <TableHead className="text-right">Total cash remitted</TableHead>
            <TableHead className="text-right">Not yet remitted</TableHead>
          </TableRow>
        </TableHeader>
        <TableBody>
          {sheet.rows.map((r) => (
            <TableRow key={r.day}>
              <TableCell className="whitespace-nowrap">{sheetDayLabel(r.day)}</TableCell>
              {cells(r)}
            </TableRow>
          ))}
        </TableBody>
        <TableFooter>
          <TableRow className="font-semibold">
            <TableCell>TOTAL</TableCell>
            {cells(sheet.totals)}
          </TableRow>
        </TableFooter>
      </Table>
    </div>
  );
}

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
  useRealtimeInvalidate(
    [
      "stock_dispatches",
      "rep_returns",
      "rep_remittances",
      "sales_reps",
      "sales",
      "payments_received",
    ],
    [["remittance-commission"], ["commission-remittances"]],
  );
  const valid = !!factoryId && !!from && !!to && from <= to;

  const me = useCurrentUserName();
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
        recovery: r.recovery == null ? undefined : n(r.recovery),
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
  // Day by day for every marketer: loaded / returned / remitted from
  // marketer_daily_commission, credit sales and recovery from
  // monthly_party_sheet (the Finance sheet's own figures).
  const days = useQuery({
    queryKey: ["remittance-commission", "sheet", factoryId, from, to],
    enabled: valid,
    queryFn: async () => {
      const args = { p_factory: factoryId, p_from: from, p_to: to } as never;
      const [goods, credit] = await Promise.all([
        supabase.rpc("marketer_daily_commission" as never, args),
        supabase.rpc("monthly_party_sheet" as never, args),
      ]);
      if (goods.error) throw goods.error;
      if (credit.error) throw credit.error;
      const byRep = new Map<string, Map<string, CommissionDayInput>>();
      const at = (rep: string, day: string) => {
        const m = byRep.get(rep) ?? new Map<string, CommissionDayInput>();
        byRep.set(rep, m);
        const d = day.slice(0, 10);
        const x = m.get(d) ?? { posted: 0, returned: 0, credit: 0, recovery: 0, remitted: 0 };
        m.set(d, x);
        return x;
      };
      for (const r of (goods.data ?? []) as unknown as (Row & { day: string })[]) {
        const x = at(r.sales_rep_id, r.day);
        x.posted += n(r.posted);
        x.returned += n(r.returned);
        x.remitted += n(r.remitted);
      }
      for (const r of (credit.data ?? []) as unknown as {
        party_kind: string;
        party_id: string | null;
        day: string;
        credit: number;
        recovery: number;
      }[]) {
        if (r.party_kind !== "marketer" || !r.party_id || (!n(r.credit) && !n(r.recovery)))
          continue;
        const x = at(r.party_id, r.day);
        x.credit += n(r.credit);
        x.recovery += n(r.recovery);
      }
      return byRep;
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
  const withRecovery = list.some((r) => r.recovery != null);
  const totalWord = withRecovery ? "total cash remitted (cash + recovery)" : "total remitted";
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
  const tierLabel = (t?: MarketerTier | null) => (t ? `Status ${t}` : "Below Status C");
  // A marketer's commission sheet for one month, within the dates picked.
  const sheetOf = (r: Row) => {
    const first = (r.month ?? from).slice(0, 10);
    const [y, m] = first.split("-").map(Number);
    const last = `${first.slice(0, 8)}${String(new Date(y, m, 0).getDate()).padStart(2, "0")}`;
    const today = todayLagos();
    const byDay = days.data?.get(r.sales_rep_id) ?? new Map<string, CommissionDayInput>();
    // To the month end, or today -- later only if something is dated later.
    const latest = [...byDay.keys()]
      .filter((d) => d <= last)
      .reduce((a, b) => (b > a ? b : a), today);
    const ends = [last, to, latest].sort();
    const rows = buildCommissionRows(first > from ? first : from, ends[0], byDay);
    return { rows, totals: sheetTotals(rows) };
  };
  const printSheets = (which: Row[]) => {
    const sheets = which.map((r) => ({
      repId: keyOf(r),
      code: r.code,
      name: r.marketer,
      kind: "marketer" as const,
      periodLabel: monthLabel(r.month).toUpperCase().replace(" ", ", "),
      notes: [
        `${tierLabel(r.tier)}   Target: ${money(r.target)}   Achieved: ${pct(r.achievement)}   Commission due: ${money(r.commission)}`,
      ],
      ...sheetOf(r),
    }));
    return generateMarketerSheetPdf(
      {
        company: settings.data,
        sheets,
        periodLabel: range,
        printedBy: me.data,
        fileName: "commission-sheet",
      },
      "print",
    );
  };
  // Marketers with something in the month, for "Print all sheets".
  const traded = list.filter((r) => r.posted || r.returned || r.remitted);

  const range = from === to ? from : `${from} to ${to}`;

  const print = () =>
    generateReportPdf(
      `Marketer Commission on Remittances ${range}`,
      [
        { key: "month", label: "Month" },
        { key: "who", label: "Marketer" },
        { key: "status", label: "Status" },
        { key: "target", label: "Target" },
        ...(withRecovery
          ? [
              { key: "cash", label: "Cash" },
              { key: "recovery", label: "Recovery" },
            ]
          : []),
        { key: "remitted", label: withRecovery ? "Total cash remitted" : "Remitted" },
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
          cash: money(r.remitted - n(r.recovery)),
          recovery: money(n(r.recovery)),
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
          cash: money(sum("remitted") - sum("recovery")),
          recovery: money(sum("recovery")),
          remitted: money(sum("remitted")),
          ach: "",
          band: "",
          commission: money(sum("commission")),
        },
      ],
      "print",
      settings.data,
      [
        `Per marketer per month: achieved = ${totalWord} in the month x 100 / target of the status reached.`,
        COMMISSION_RULE,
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
            Per marketer per month: achieved = {totalWord} in the month × 100 ÷ the target of the
            status reached. {COMMISSION_RULE}
            Commission due = the status commission × band (50–59.99% pays 50%, 60–69.99% pays 60% …
            100% or more pays 100%; below 50% pays nothing). Status{" "}
            {MARKETER_TIERS.map((t, i) => (
              <span key={t.tier}>
                {i > 0 && " · "}
                {t.tier}: {money(t.target)} target, {money(t.commission)} commission
              </span>
            ))}
            . Click a marketer for their commission sheet, day by day, and every remittance recorded
            for them.
          </p>
        </div>
        <div className="flex flex-wrap gap-2">
          <Button
            variant="outline"
            className="gap-2"
            disabled={!traded.length || !days.data}
            onClick={() => void printSheets(traded)}
          >
            <Printer className="h-4 w-4" /> Print all sheets
          </Button>
          <Button
            variant="outline"
            className="gap-2"
            disabled={!list.length}
            onClick={() => void print()}
          >
            <Printer className="h-4 w-4" /> Print summary
          </Button>
        </div>
      </CardHeader>
      <CardContent className="space-y-6">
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
                <TableHead className="text-right">
                  {withRecovery ? "Total cash remitted" : "Remitted"}
                </TableHead>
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
                      title="Click to see this marketer's commission sheet and remittances"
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
                      <TableCell className="text-right">
                        {money(r.remitted)}
                        {n(r.recovery) > 0 && (
                          <div className="text-xs text-muted-foreground">
                            incl. recovery {money(n(r.recovery))}
                          </div>
                        )}
                      </TableCell>
                      <TableCell className="text-right">{pct(r.achievement)}</TableCell>
                      <TableCell className="text-right">{num(r.band)}%</TableCell>
                      <TableCell className="text-right font-semibold">
                        {money(r.commission)}
                      </TableCell>
                    </TableRow>
                    {isOpen && (
                      <TableRow className="bg-muted/30 hover:bg-muted/30">
                        <TableCell />
                        <TableCell colSpan={9} className="space-y-4">
                          {days.data ? (
                            <CommissionSheet
                              title={`${r.marketer} (${monthLabel(r.month).replace(" ", ", ")})`}
                              sheet={sheetOf(r)}
                              onPrint={() => void printSheets([r])}
                            />
                          ) : (
                            <p
                              className={`py-2 text-sm ${days.isError ? "text-destructive" : "text-muted-foreground"}`}
                            >
                              {days.isError ? (days.error as Error).message : "Loading…"}
                            </p>
                          )}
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
                                    <TableCell className="whitespace-nowrap text-right">
                                      {money(x.amount)}
                                      <EditPaymentButton
                                        kind="remittance"
                                        party={r.marketer}
                                        payment={{
                                          id: x.id,
                                          number: x.remittance_number,
                                          amount: x.amount,
                                          method: x.payment_method,
                                          date: x.remittance_date,
                                        }}
                                      />
                                    </TableCell>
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
                    <TableCell className="whitespace-nowrap text-right">
                      {money(x.amount)}
                      <EditPaymentButton
                        kind="remittance"
                        party={x.marketer}
                        payment={{
                          id: x.id,
                          number: x.remittance_number,
                          amount: x.amount,
                          method: x.payment_method,
                          date: x.remittance_date,
                        }}
                      />
                    </TableCell>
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
      </CardContent>
    </Card>
  );
}
