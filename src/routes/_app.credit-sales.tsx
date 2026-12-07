import { createFileRoute, Link } from "@tanstack/react-router";
import { RequireAccess } from "@/components/layout/require-access";
import { SectionTabs } from "@/components/layout/section-tabs";
import { useMemo, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { useFactoryId, useFactorySettings } from "@/lib/use-factory";
import { useMyFactories } from "@/lib/factory-store";
import { fetchAll } from "@/lib/metrics";
import { companyOf, generateCreditOutstandingPdf } from "@/lib/marketer-pdf";
import { Button } from "@/components/ui/button";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import {
  Table,
  TableBody,
  TableCell,
  TableFooter,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Badge } from "@/components/ui/badge";
import { money } from "@/lib/format";
import { useRealtimeInvalidate } from "@/lib/realtime";
import {
  AlarmClock,
  CircleDollarSign,
  Clock,
  FileDown,
  Printer,
  Search,
  Wallet,
} from "lucide-react";
import { ReportActions } from "@/components/shared/report-actions";
import { todayLagos } from "@/lib/dates";

// Credit sales: every approved sale that wasn't fully paid becomes a debt
// (approve_sale). This lists them with their terms -- due date from the
// customer's payment terms, the customer's credit limit, and the recovery
// date once cleared (20260928120000_customer_credit_terms.sql). Payments are
// still recorded from Payments -> Debts; this page is the credit view of them.
export const Route = createFileRoute("/_app/credit-sales")({
  head: () => ({
    meta: [
      { title: "Credits / Outstandings — Elim Table Water" },
      { name: "robots", content: "noindex" },
    ],
  }),
  component: () => (
    <>
      <SectionTabs section="Marketer & Retail Accounts" />
      <RequireAccess module="debts">
        <CreditsPage />
      </RequireAccess>
    </>
  ),
});

type CreditRow = {
  id: string;
  factory_id: string;
  total_amount: number;
  amount_paid: number;
  outstanding: number;
  status: "paid" | "partial" | "unpaid";
  created_at: string;
  due_date: string | null;
  paid_at: string | null;
  writeoff_status: string | null;
  customers: { name: string; credit_limit: number | null; outstanding_balance: number } | null;
  sales: { invoice_number: string; sale_date: string; customer_name: string | null } | null;
  sales_reps: { full_name: string } | null;
};

type Status = "paid" | "partial" | "unpaid" | "overdue" | "written_off";

const todayIso = () => todayLagos();

function statusOf(r: CreditRow): Status {
  if (r.writeoff_status === "posted") return "written_off";
  if (r.status === "paid") return "paid";
  if (r.due_date && r.due_date < todayIso()) return "overdue";
  return r.status;
}

const STATUS: Record<Status, { label: string; variant: "secondary" | "outline" | "destructive" }> =
  {
    unpaid: { label: "Credit", variant: "outline" },
    partial: { label: "Partially paid", variant: "outline" },
    overdue: { label: "Overdue", variant: "destructive" },
    paid: { label: "Recovered", variant: "secondary" },
    written_off: { label: "Written off", variant: "secondary" },
  };

const fmtDate = (d: string | null) => (d ? new Date(d).toLocaleDateString() : "—");

const customerOf = (r: CreditRow) => r.customers?.name ?? r.sales?.customer_name ?? "Walk-in";
// A debt with no sale is a balance brought forward or an account adjustment.
const invoiceOf = (r: CreditRow) => r.sales?.invoice_number ?? "B/F or adjustment";

function daysOverdue(due: string | null) {
  if (!due) return 0;
  const ms = new Date(todayIso()).getTime() - new Date(due).getTime();
  return Math.max(Math.floor(ms / 86400000), 0);
}

// Credits / Outstandings (user request 2026-10-30): who owes, by marketer
// and by distributor (credit_outstanding, 20261030240000) -- printable per
// marketer or for all, as the factory's "TOTAL CREDIT OUTSTANDING" sheets --
// and every credit sale with its terms.
function CreditsPage() {
  const { data: factoryId } = useFactoryId();
  const [tab, setTab] = useState("marketers");
  if (!factoryId) return null;
  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-semibold tracking-tight">Credits / Outstandings</h1>
        <p className="text-sm text-muted-foreground">
          Every customer who owes, under their marketer or as a distributor, and every credit sale.
        </p>
      </div>
      <Tabs value={tab} onValueChange={setTab}>
        <TabsList>
          <TabsTrigger value="marketers">Marketers credit outstanding</TabsTrigger>
          <TabsTrigger value="distributors">
            Distributor/Office Delivery credit outstanding
          </TabsTrigger>
          <TabsTrigger value="sales">Credit sales</TabsTrigger>
        </TabsList>
        <TabsContent value="marketers" className="mt-4">
          <OutstandingTab factoryId={factoryId} kind="marketer" />
        </TabsContent>
        <TabsContent value="distributors" className="mt-4">
          <OutstandingTab factoryId={factoryId} kind="distributor" />
        </TabsContent>
        <TabsContent value="sales" className="mt-4">
          <CreditSalesPage />
        </TabsContent>
      </Tabs>
    </div>
  );
}

type OutstandingRow = {
  customer_id: string;
  customer: string;
  phone: string | null;
  kind: "marketer" | "distributor";
  marketer_id: string | null;
  marketer_name: string | null;
  marketer_phone: string | null;
  outstanding: number;
  credit_limit: number | null;
};

// Debtors grouped under their marketer (or all the distributors), each with
// a total; pick one marketer or all, and print as the factory's sheets.
function OutstandingTab({
  factoryId,
  kind,
}: {
  factoryId: string;
  kind: "marketer" | "distributor";
}) {
  const settings = useFactorySettings(factoryId);
  const [who, setWho] = useState("all");
  const [q, setQ] = useState("");
  useRealtimeInvalidate(["customers", "debts", "payments_received"], [["credit-outstanding"]]);
  const data = useQuery({
    queryKey: ["credit-outstanding", factoryId],
    queryFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { data, error } = await (supabase as any).rpc("credit_outstanding", {
        p_factory: factoryId,
      });
      if (error) throw error;
      return ((data ?? []) as OutstandingRow[]).map((r) => ({
        ...r,
        outstanding: Number(r.outstanding),
      }));
    },
  });

  const mine = useMemo(() => (data.data ?? []).filter((r) => r.kind === kind), [data.data, kind]);
  const marketers = useMemo(() => {
    const m = new Map<string, string>();
    for (const r of mine) if (r.marketer_id) m.set(r.marketer_id, r.marketer_name ?? "—");
    return [...m.entries()].sort((a, b) => a[1].localeCompare(b[1]));
  }, [mine]);

  const groups = useMemo(() => {
    const term = q.trim().toLowerCase();
    const rows = mine.filter(
      (r) =>
        (kind === "distributor" || who === "all" || r.marketer_id === who) &&
        (!term ||
          r.customer.toLowerCase().includes(term) ||
          (r.phone ?? "").toLowerCase().includes(term) ||
          (r.marketer_name ?? "").toLowerCase().includes(term)),
    );
    const byKey = new Map<string, { title: string; rows: OutstandingRow[] }>();
    for (const r of rows) {
      const key = kind === "marketer" ? (r.marketer_id ?? "-") : "distributors";
      const title =
        kind === "marketer"
          ? `${(r.marketer_name ?? "—").toUpperCase()} TOTAL CREDIT OUTSTANDING${r.marketer_phone ? ` (${r.marketer_phone})` : ""}`
          : "DISTRIBUTORS TOTAL CREDIT OUTSTANDING";
      const g = byKey.get(key) ?? { title, rows: [] };
      g.rows.push(r);
      byKey.set(key, g);
    }
    return [...byKey.values()];
  }, [mine, who, q, kind]);
  const grand = groups.reduce((t, g) => t + g.rows.reduce((s, r) => s + r.outstanding, 0), 0);
  const debtors = groups.reduce((t, g) => t + g.rows.length, 0);

  const print = (action: "print" | "download") =>
    generateCreditOutstandingPdf(
      {
        company: companyOf(settings.data),
        heading:
          kind === "marketer"
            ? who === "all"
              ? "MARKETERS CREDIT OUTSTANDING"
              : `${(marketers.find(([id]) => id === who)?.[1] ?? "").toUpperCase()} CREDIT OUTSTANDING`
            : "DISTRIBUTORS CREDIT OUTSTANDING",
        asAt: new Date().toLocaleDateString("en-GB"),
        groups: groups.map((g) => ({
          title: g.title,
          rows: g.rows.map((r) => ({
            customer: r.customer,
            outstanding: r.outstanding,
            phone: r.phone,
          })),
        })),
        currency: settings.data?.currency ?? "NGN",
      },
      action,
    );

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="text-sm text-muted-foreground">
          {data.isLoading ? "Loading…" : `${debtors} debtor(s) · total outstanding ${money(grand)}`}
        </div>
        <div className="flex flex-wrap items-center gap-2">
          {kind === "marketer" && (
            <Select value={who} onValueChange={setWho}>
              <SelectTrigger className="w-56">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="all">All marketers</SelectItem>
                {marketers.map(([id, name]) => (
                  <SelectItem key={id} value={id}>
                    {name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          )}
          <div className="relative">
            <Search className="absolute left-2.5 top-2.5 h-4 w-4 text-muted-foreground" />
            <Input
              className="w-56 pl-8"
              placeholder="Customer, phone, marketer"
              value={q}
              onChange={(e) => setQ(e.target.value)}
            />
          </div>
          <Button
            variant="outline"
            className="gap-2"
            disabled={!groups.length}
            onClick={() => print("print")}
          >
            <Printer className="h-4 w-4" /> Print
          </Button>
          <Button
            variant="outline"
            className="gap-2"
            disabled={!groups.length}
            onClick={() => print("download")}
          >
            <FileDown className="h-4 w-4" /> PDF
          </Button>
        </div>
      </div>

      {data.isError && (
        <Card className="rounded-2xl border-destructive/40">
          <CardContent className="py-4 text-sm text-destructive">
            {(data.error as Error).message}
          </CardContent>
        </Card>
      )}
      {!data.isLoading && !data.isError && groups.length === 0 && (
        <Card className="rounded-2xl border-dashed">
          <CardContent className="py-8 text-center text-sm text-muted-foreground">
            {kind === "marketer"
              ? "No marketer's customer owes anything."
              : "No distributor owes anything."}
          </CardContent>
        </Card>
      )}

      <div className="grid gap-4 lg:grid-cols-2">
        {groups.map((g) => {
          const total = g.rows.reduce((s, r) => s + r.outstanding, 0);
          return (
            <Card key={g.title} className="rounded-2xl">
              <CardHeader className="pb-2">
                <CardTitle className="text-center text-sm font-bold tracking-wide">
                  {g.title}
                </CardTitle>
              </CardHeader>
              <CardContent className="overflow-x-auto">
                <Table>
                  <TableHeader>
                    <TableRow>
                      <TableHead>Customer's name</TableHead>
                      <TableHead className="text-right">Total outstanding</TableHead>
                      <TableHead>Phone number</TableHead>
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {g.rows.map((r) => (
                      <TableRow key={r.customer_id}>
                        <TableCell className="font-medium uppercase">{r.customer}</TableCell>
                        <TableCell className="text-right">{money(r.outstanding)}</TableCell>
                        <TableCell className="text-xs">{r.phone ?? "—"}</TableCell>
                      </TableRow>
                    ))}
                  </TableBody>
                  <TableFooter>
                    <TableRow>
                      <TableCell>TOTAL</TableCell>
                      <TableCell className="text-right">
                        <span className="rounded bg-warning/15 px-2 py-0.5">{money(total)}</span>
                      </TableCell>
                      <TableCell />
                    </TableRow>
                  </TableFooter>
                </Table>
              </CardContent>
            </Card>
          );
        })}
      </div>
    </div>
  );
}

function CreditSalesPage() {
  const { data: factoryId } = useFactoryId();
  const [statusFilter, setStatusFilter] = useState<"all" | "open" | Status>("all");
  const [q, setQ] = useState("");
  // Whoever may open both Kubwa and Lugbe can list them together (Jos keeps
  // its own records).
  const [scope, setScope] = useState<"this" | "all">("this");
  const mine = useMyFactories();
  const factories = useMemo(() => (mine.data ?? []).filter((f) => f.code !== "jos"), [mine.data]);
  const all = scope === "all" && factories.length > 1;
  const factoryIds = all ? factories.map((f) => f.id) : factoryId ? [factoryId] : [];
  const factoryName = (id: string) => factories.find((f) => f.id === id)?.name ?? "";

  useRealtimeInvalidate(["debts", "payments_received"], [["credit-sales"]]);

  // Every credit record: marketers' customers, distributors, the shop's and
  // walk-ins, with the balances brought forward. debts has two links to
  // sales_reps, so the marketer's must be named or the request is refused.
  const list = useQuery({
    queryKey: ["credit-sales", factoryIds],
    enabled: factoryIds.length > 0,
    queryFn: () =>
      fetchAll<CreditRow>(
        (from, to) =>
          supabase
            .from("debts")
            .select(
              "id,factory_id,total_amount,amount_paid,outstanding,status,created_at,due_date,paid_at,writeoff_status,customers(name,credit_limit,outstanding_balance),sales(invoice_number,sale_date,customer_name),sales_reps!debts_account_rep_id_fkey(full_name)",
            )
            .in("factory_id", factoryIds)
            .order("created_at", { ascending: false })
            .order("id")
            // eslint-disable-next-line @typescript-eslint/no-explicit-any -- account_rep_id is newer than the generated types
            .range(from, to) as any,
      ),
  });

  const rows = useMemo(() => list.data ?? [], [list.data]);
  const open = rows.filter((r) => r.status !== "paid");
  const kpi = {
    credit: open.length,
    partial: open.filter((r) => r.status === "partial").length,
    overdue: open.filter((r) => statusOf(r) === "overdue").length,
    outstanding: open.reduce((s, r) => s + Number(r.outstanding), 0),
    overdueValue: open
      .filter((r) => statusOf(r) === "overdue")
      .reduce((s, r) => s + Number(r.outstanding), 0),
  };

  const filtered = useMemo(() => {
    const term = q.trim().toLowerCase();
    return rows.filter((r) => {
      const s = statusOf(r);
      if (statusFilter === "open" && (s === "paid" || s === "written_off")) return false;
      if (statusFilter !== "all" && statusFilter !== "open" && s !== statusFilter) return false;
      if (!term) return true;
      return (
        (r.sales?.invoice_number ?? "").toLowerCase().includes(term) ||
        customerOf(r).toLowerCase().includes(term) ||
        (r.sales_reps?.full_name ?? "").toLowerCase().includes(term)
      );
    });
  }, [rows, statusFilter, q]);
  const shown = {
    amount: filtered.reduce((t, r) => t + Number(r.total_amount), 0),
    paid: filtered.reduce((t, r) => t + Number(r.amount_paid), 0),
    outstanding: filtered.reduce((t, r) => t + Number(r.outstanding), 0),
  };

  return (
    <div className="space-y-6">
      <div>
        <p className="text-sm text-muted-foreground">
          Every customer&apos;s credit: marketers&apos; customers, distributors, office delivery,
          the shop and walk-ins, with balances brought forward, due dates, credit limits and
          recovery. Record collections from{" "}
          <Link to="/cash-ledger/debts" className="text-primary hover:underline">
            Payments → Debts
          </Link>
          ; set limits and payment terms on{" "}
          <Link
            to="/customers"
            state={{ section: "Warehouse" }}
            className="text-primary hover:underline"
          >
            Customers
          </Link>
          .
        </p>
      </div>

      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <Kpi icon={Wallet} label="Open credits" value={String(kpi.credit)} />
        <Kpi icon={Clock} label="Partially paid" value={String(kpi.partial)} />
        <Kpi
          icon={AlarmClock}
          label="Overdue"
          value={String(kpi.overdue)}
          sub={kpi.overdue > 0 ? money(kpi.overdueValue) : undefined}
          danger={kpi.overdue > 0}
        />
        <Kpi icon={CircleDollarSign} label="Total outstanding" value={money(kpi.outstanding)} />
      </div>

      <Card className="rounded-2xl">
        <CardHeader className="flex flex-row flex-wrap items-center justify-between gap-3">
          <div>
            <CardTitle>Credit sales</CardTitle>
            <p className="text-sm text-muted-foreground">
              {filtered.length} of {rows.length} credit record(s) shown.
            </p>
          </div>
          <div className="flex flex-wrap items-center gap-2">
            <ReportActions
              size="sm"
              title="Credit sales"
              fileName={`credit-sales-${statusFilter}`}
              columns={[
                ...(all ? [{ key: "factory", label: "Factory" }] : []),
                { key: "invoice", label: "Invoice" },
                { key: "customer", label: "Customer" },
                { key: "marketer", label: "Marketer" },
                { key: "amount", label: "Amount" },
                { key: "credit", label: "Credit date" },
                { key: "due", label: "Due date" },
                { key: "limit", label: "Credit limit" },
                { key: "paid", label: "Paid" },
                { key: "outstanding", label: "Outstanding" },
                { key: "recovered", label: "Recovery date" },
                { key: "status", label: "Status" },
              ]}
              rows={[
                ...filtered.map((r) => ({
                  factory: factoryName(r.factory_id),
                  invoice: invoiceOf(r),
                  customer: customerOf(r),
                  marketer: r.sales_reps?.full_name ?? "",
                  amount: money(Number(r.total_amount)),
                  credit: fmtDate(r.sales?.sale_date ?? r.created_at),
                  due: fmtDate(r.due_date),
                  limit:
                    r.customers?.credit_limit == null
                      ? "No limit"
                      : money(Number(r.customers.credit_limit)),
                  paid: money(Number(r.amount_paid)),
                  outstanding: money(Number(r.outstanding)),
                  recovered: fmtDate(r.paid_at),
                  status: STATUS[statusOf(r)].label,
                })),
                ...(filtered.length
                  ? [
                      {
                        kind: "total",
                        factory: "Total",
                        invoice: all ? "" : "Total",
                        amount: money(shown.amount),
                        paid: money(shown.paid),
                        outstanding: money(shown.outstanding),
                      },
                    ]
                  : []),
              ]}
              subtitle={[`Status: ${statusFilter}`, ...(q.trim() ? [`Search: ${q.trim()}`] : [])]}
            />
            {factories.length > 1 && (
              <Select value={scope} onValueChange={(v) => setScope(v as typeof scope)}>
                <SelectTrigger className="w-44">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="this">
                    {(factoryId && factoryName(factoryId)) || "This factory"}
                  </SelectItem>
                  <SelectItem value="all">All factories</SelectItem>
                </SelectContent>
              </Select>
            )}
            <div className="relative">
              <Search className="absolute left-2.5 top-2.5 h-4 w-4 text-muted-foreground" />
              <Input
                className="w-56 pl-8"
                placeholder="Invoice, customer, marketer…"
                value={q}
                onChange={(e) => setQ(e.target.value)}
              />
            </div>
            <Select
              value={statusFilter}
              onValueChange={(v) => setStatusFilter(v as typeof statusFilter)}
            >
              <SelectTrigger className="w-44">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="open">Open</SelectItem>
                <SelectItem value="overdue">Overdue</SelectItem>
                <SelectItem value="unpaid">Unpaid</SelectItem>
                <SelectItem value="partial">Partially paid</SelectItem>
                <SelectItem value="paid">Recovered</SelectItem>
                <SelectItem value="written_off">Written off</SelectItem>
                <SelectItem value="all">All statuses</SelectItem>
              </SelectContent>
            </Select>
          </div>
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                {all && <TableHead>Factory</TableHead>}
                <TableHead>Invoice</TableHead>
                <TableHead>Customer</TableHead>
                <TableHead>Marketer</TableHead>
                <TableHead className="text-right">Amount</TableHead>
                <TableHead>Credit date</TableHead>
                <TableHead>Due date</TableHead>
                <TableHead className="text-right">Credit limit</TableHead>
                <TableHead className="text-right">Paid</TableHead>
                <TableHead className="text-right">Outstanding</TableHead>
                <TableHead>Recovery date</TableHead>
                <TableHead>Status</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {filtered.length === 0 && (
                <TableRow>
                  <TableCell
                    colSpan={all ? 12 : 11}
                    className={`py-10 text-center ${list.isError ? "text-destructive" : "text-muted-foreground"}`}
                  >
                    {list.isLoading
                      ? "Loading…"
                      : list.isError
                        ? `Could not load the credit records: ${(list.error as { message?: string }).message ?? "unknown error"}`
                        : rows.length > 0
                          ? "No credit record matches."
                          : "No credit records. They appear here when a sale isn't fully paid."}
                  </TableCell>
                </TableRow>
              )}
              {filtered.map((r) => {
                const s = statusOf(r);
                const limit = r.customers?.credit_limit;
                const overLimit =
                  limit != null && Number(r.customers?.outstanding_balance ?? 0) > Number(limit);
                return (
                  <TableRow key={r.id}>
                    {all && <TableCell>{factoryName(r.factory_id)}</TableCell>}
                    <TableCell className="font-mono text-xs">{invoiceOf(r)}</TableCell>
                    <TableCell>{customerOf(r)}</TableCell>
                    <TableCell>{r.sales_reps?.full_name ?? "—"}</TableCell>
                    <TableCell className="text-right">{money(Number(r.total_amount))}</TableCell>
                    <TableCell className="whitespace-nowrap">
                      {fmtDate(r.sales?.sale_date ?? r.created_at)}
                    </TableCell>
                    <TableCell className="whitespace-nowrap">
                      {fmtDate(r.due_date)}
                      {s === "overdue" && (
                        <div className="text-xs text-destructive">
                          {daysOverdue(r.due_date)} day(s) late
                        </div>
                      )}
                    </TableCell>
                    <TableCell className="text-right">
                      {limit == null ? (
                        <span className="text-muted-foreground">No limit</span>
                      ) : (
                        <span className={overLimit ? "text-destructive" : ""}>
                          {money(Number(limit))}
                        </span>
                      )}
                    </TableCell>
                    <TableCell className="text-right">{money(Number(r.amount_paid))}</TableCell>
                    <TableCell className="text-right font-medium">
                      {money(Number(r.outstanding))}
                    </TableCell>
                    <TableCell className="whitespace-nowrap">{fmtDate(r.paid_at)}</TableCell>
                    <TableCell>
                      <Badge variant={STATUS[s].variant}>{STATUS[s].label}</Badge>
                    </TableCell>
                  </TableRow>
                );
              })}
            </TableBody>
            {filtered.length > 0 && (
              <TableFooter>
                <TableRow>
                  <TableCell colSpan={all ? 4 : 3}>Total</TableCell>
                  <TableCell className="text-right">{money(shown.amount)}</TableCell>
                  <TableCell colSpan={3} />
                  <TableCell className="text-right">{money(shown.paid)}</TableCell>
                  <TableCell className="text-right">{money(shown.outstanding)}</TableCell>
                  <TableCell colSpan={2} />
                </TableRow>
              </TableFooter>
            )}
          </Table>
        </CardContent>
      </Card>
    </div>
  );
}

function Kpi({
  icon: Icon,
  label,
  value,
  sub,
  danger,
}: {
  icon: typeof Wallet;
  label: string;
  value: string;
  sub?: string;
  danger?: boolean;
}) {
  return (
    <Card className="rounded-2xl">
      <CardHeader className="flex flex-row items-center gap-2 pb-2">
        <Icon className={`h-4 w-4 ${danger ? "text-destructive" : "text-primary"}`} />
        <CardTitle className="text-sm font-medium text-muted-foreground">{label}</CardTitle>
      </CardHeader>
      <CardContent>
        <div className={`text-2xl font-semibold ${danger ? "text-destructive" : ""}`}>{value}</div>
        {sub && <div className="text-xs text-muted-foreground">{sub} overdue</div>}
      </CardContent>
    </Card>
  );
}
