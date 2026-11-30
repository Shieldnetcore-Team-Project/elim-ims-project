import { useState, type ComponentType } from "react";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import {
  Boxes,
  Package,
  PackageCheck,
  Factory,
  PackageX,
  ShoppingCart,
  HandCoins,
  Wallet,
  Receipt,
  Landmark,
} from "lucide-react";
import { Switch } from "@/components/ui/switch";
import { Input } from "@/components/ui/input";
import { FactorySwitcher } from "@/components/layout/factory-switcher";
import { money, num } from "@/lib/format";
import {
  josDb,
  useJosAccess,
  useJosFactoryId,
  useJosTable,
  today,
  daysAgo,
  JOS_DEPTS,
  DEPT_LABEL,
  type JosDept,
} from "@/lib/jos";
import { Link } from "@tanstack/react-router";
import { JOS_GROUPS, josPage } from "@/lib/jos-nav";
import { DateRange, JTable, JosHeader, KPI, NoAccess, Section, fmtDateTime } from "./kit";
import * as S from "./store";
import * as P from "./production";
import * as SA from "./sales";
import * as A from "./accounting";
import { useItemName } from "./store";

// /jos/<dept>/<slug> -> page component.
const PAGES: Record<string, ComponentType> = {
  "store/dashboard": S.StoreDashboard,
  "store/raw-materials": () => <S.ItemsPage kind="raw" />,
  "store/packaging": () => <S.ItemsPage kind="packaging" />,
  "store/finished-goods": () => <S.ItemsPage kind="finished" />,
  "store/receiving": S.ReceivingPage,
  "store/issuing": S.IssuingPage,
  "store/requests": S.RequestsPage,
  "store/returns": () => <S.MaterialReturnsPage dept="store" />,
  "store/adjustments": S.AdjustmentsPage,
  "store/transfers": S.TransfersPage,
  "store/history": S.InventoryHistoryPage,
  "store/reports": S.StockReportPage,
  "production/dashboard": P.ProductionDashboard,
  "production/planning": P.PlanningPage,
  "production/entries": P.EntriesPage,
  "production/shifts": P.ShiftRecordsPage,
  "production/consumption": P.ConsumptionPage,
  "production/output": P.OutputPage,
  "production/damaged": P.DamagedPage,
  "production/returns": P.ProductionReturnsPage,
  "production/transfer": P.FinishedTransferPage,
  "production/history": P.ProductionHistoryPage,
  "production/reports": P.ProductionReportsPage,
  "sales/dashboard": SA.SalesDashboard,
  "sales/new": SA.NewSalePage,
  "sales/transactions": SA.TransactionsPage,
  "sales/customers": SA.CustomersPage,
  "sales/accounts": () => <SA.CustomerAccountsPage />,
  "sales/dispatch": SA.DispatchPage,
  "sales/returns": SA.SalesReturnsPage,
  "sales/payments": SA.PaymentRecordsPage,
  "sales/closing": SA.DailyClosingPage,
  "sales/reports": SA.SalesReportsPage,
  "accounting/dashboard": A.AccountingDashboard,
  "accounting/revenue": A.RevenuePage,
  "accounting/payments": A.PaymentsReceivedPage,
  "accounting/debts": A.CustomerDebtsPage,
  "accounting/expenses": A.ExpensesPage,
  "accounting/cash-bank": A.CashBankPage,
  "accounting/reconciliation": A.ReconciliationPage,
  "accounting/reports": A.FinancialReportsPage,
};

function Loading() {
  return <p className="text-sm text-muted-foreground">Loading…</p>;
}

export function JosDeptPage({ dept, slug }: { dept: string; slug: string }) {
  const access = useJosAccess();
  const def = josPage(dept, slug);
  const Page = PAGES[`${dept}/${slug}`];
  if (access.loading) return <Loading />;
  if (!def || !Page) return <NoAccess what="this page (it does not exist)" />;
  if (!access.can(dept as JosDept)) return <NoAccess what={`Jos ${def.group.title}`} />;
  return (
    <div className="space-y-4">
      <JosDeptTabs dept={def.group.dept} active={slug} />
      <JosHeader title={def.page.title} hint={def.page.hint} />
      <Page />
    </div>
  );
}

// A department's pages as a tab bar at the top of each of its pages (same
// look as SectionTabs on the Kubwa pages).
function JosDeptTabs({ dept, active }: { dept: JosDept; active: string }) {
  const group = JOS_GROUPS.find((g) => g.dept === dept);
  if (!group) return null;
  return (
    <div className="flex gap-1 overflow-x-auto border-b">
      {group.pages.map((p) => (
        <Link
          key={p.slug}
          to="/jos/$dept/$page"
          params={{ dept, page: p.slug }}
          className={`-mb-px whitespace-nowrap border-b-2 px-3 py-2 text-sm font-medium transition-colors ${
            p.slug === active
              ? "border-primary text-foreground"
              : "border-transparent text-muted-foreground hover:text-foreground"
          }`}
        >
          {p.title}
        </Link>
      ))}
    </div>
  );
}

// ---------------------------------------------------------------- overview
export function JosOverview() {
  const access = useJosAccess();
  const d = A.useJosDashboard().data ?? {};
  const n = (k: string) => Number(d[k] ?? 0);
  const name = useItemName();
  const moves = useJosTable<Record<string, unknown>>("jos_stock_movements", {
    order: "created_at",
    limit: 20,
    key: ["overview"],
    enabled: access.any,
  });
  if (access.loading) return <Loading />;
  if (!access.any) return <NoAccess what="Jos Factory" />;
  return (
    <div className="space-y-4">
      <JosHeader
        title="Jos Factory Overview"
        hint="Live figures from Jos records only. Store → Production → Store → Sales → Accounting."
        actions={<FactorySwitcher />}
      />
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <KPI
          icon={Boxes}
          label="Raw materials in Store"
          value={num(n("raw_qty"))}
          hint={money(n("raw_value"))}
        />
        <KPI
          icon={Package}
          label="Packaging in Store"
          value={num(n("packaging_qty"))}
          hint={money(n("packaging_value"))}
        />
        <KPI
          icon={PackageCheck}
          label="Finished goods available"
          value={num(n("finished_qty"))}
          hint={`${num(n("finished_in_hall"))} still in the production hall`}
          tone="success"
        />
        <KPI
          icon={Factory}
          label="Today's good output"
          value={num(n("output_good"))}
          hint={`${n("pending_runs")} record(s) to verify`}
        />
        <KPI
          icon={PackageX}
          label="Today's damaged / losses"
          value={`${num(n("output_damaged"))} / ${num(n("output_loss"))}`}
          tone="warning"
        />
        {d.show_money ? (
          <>
            <KPI
              icon={ShoppingCart}
              label="Today's sales"
              value={money(n("sales_today"))}
              hint={`${n("sales_count_today")} sale(s)`}
            />
            <KPI
              icon={HandCoins}
              label="Outstanding customer balances"
              value={money(n("outstanding"))}
              tone="warning"
            />
            <KPI
              icon={Wallet}
              label="Payments received today"
              value={money(n("payments_today"))}
              tone="success"
            />
            <KPI
              icon={Receipt}
              label="Expenses today"
              value={money(n("expenses_today"))}
              tone="destructive"
            />
            <KPI
              icon={Landmark}
              label="Daily financial summary"
              value={money(n("payments_today") - n("expenses_today"))}
              hint={`Cash ${money(n("cash_balance"))} · Bank ${money(n("bank_balance"))}`}
            />
          </>
        ) : null}
      </div>
      <Section title="Waiting for action">
        <div className="grid gap-2 text-sm sm:grid-cols-3">
          <div>
            Material requests open: <b>{n("pending_requests")}</b>
          </div>
          <div>
            Production records to verify: <b>{n("pending_runs")}</b>
          </div>
          <div>
            Stock adjustments to approve: <b>{n("pending_adjustments")}</b>
          </div>
        </div>
      </Section>
      <Section title="Recent activity (stock movements across departments)">
        <JTable
          rows={moves.data ?? []}
          loading={moves.isLoading}
          empty="No Jos activity yet."
          columns={[
            { key: "created_at", label: "When", value: (r) => fmtDateTime(r.created_at as string) },
            { key: "ref", label: "Reference" },
            {
              key: "movement_type",
              label: "Activity",
              value: (r) => String(r.movement_type).replace(/_/g, " "),
            },
            { key: "item", label: "Item", value: (r) => name(r.item_id as string) },
            { key: "location", label: "Location" },
            { key: "qty", label: "Qty", align: "right", value: (r) => num(r.qty as number) },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- settings (access)
type AccessRow = {
  user_id: string;
  full_name: string | null;
  email: string | null;
  home_factory: string | null;
  departments: Partial<Record<JosDept, boolean>>;
};

export function JosSettings() {
  const access = useJosAccess();
  const qc = useQueryClient();
  const [search, setSearch] = useState("");
  const list = useQuery({
    queryKey: ["jos-access-list"],
    enabled: access.isAdmin,
    queryFn: async () => {
      const { data, error } = await josDb.rpc("jos_access_list");
      if (error) throw error;
      return (data ?? []) as AccessRow[];
    },
  });
  const set = useMutation({
    mutationFn: async (v: { user: string; dept: JosDept; granted: boolean; write: boolean }) => {
      const { error } = await josDb.rpc("jos_set_dept_access", {
        _user_id: v.user,
        _department: v.dept,
        _granted: v.granted,
        _can_write: v.write,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Jos access updated");
      qc.invalidateQueries({ queryKey: ["jos-access-list"] });
      qc.invalidateQueries({ queryKey: ["my-factories"] });
    },
    onError: (e: Error) => toast.error(e.message),
  });
  if (access.loading) return <Loading />;
  if (!access.isAdmin) return <NoAccess what="Jos Settings (Chairman / Admin only)" />;
  const rows = (list.data ?? []).filter((r) =>
    `${r.full_name ?? ""} ${r.email ?? ""}`.toLowerCase().includes(search.toLowerCase()),
  );
  return (
    <div className="space-y-4">
      <JosHeader
        title="Jos Settings"
        hint="Who may work in Jos, by department. The Chairman and Admin always have every department. Granting a department also lets the account open Jos."
        actions={<FactorySwitcher />}
      />
      <Section
        title="Department access"
        actions={
          <Input
            placeholder="Search"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            className="w-[220px]"
          />
        }
      >
        <JTable
          rows={rows}
          loading={list.isLoading}
          rowKey={(r) => r.user_id}
          columns={[
            {
              key: "name",
              label: "Account",
              value: (r) => `${r.full_name ?? "—"} (${r.email ?? ""})`,
            },
            { key: "home_factory", label: "Home factory" },
            ...JOS_DEPTS.map((dept) => ({
              key: dept,
              label: DEPT_LABEL[dept].replace(" Management", ""),
              value: (r: AccessRow) =>
                dept in r.departments ? (r.departments[dept] ? "Post" : "View") : "—",
              render: (r: AccessRow) => {
                const has = dept in r.departments;
                const write = r.departments[dept] === true;
                return (
                  <div className="flex items-center gap-3 text-xs">
                    <label className="flex items-center gap-1">
                      <Switch
                        checked={has}
                        disabled={set.isPending}
                        onCheckedChange={(v) =>
                          set.mutate({ user: r.user_id, dept, granted: v, write: true })
                        }
                      />
                      Access
                    </label>
                    {has && (
                      <label className="flex items-center gap-1">
                        <Switch
                          checked={write}
                          disabled={set.isPending}
                          onCheckedChange={(v) =>
                            set.mutate({ user: r.user_id, dept, granted: true, write: v })
                          }
                        />
                        Post
                      </label>
                    )}
                  </div>
                );
              },
            })),
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- audit
type AuditRow = {
  id: string;
  created_at: string;
  user_name: string | null;
  action: string;
  entity: string;
  department: string | null;
  ref: string | null;
  old_value: unknown;
  new_value: unknown;
};

export function JosAudit() {
  const access = useJosAccess();
  const { data: factoryId } = useJosFactoryId();
  const [range, setRange] = useState({ from: daysAgo(7), to: today() });
  const [dept, setDept] = useState("all");
  const q = useQuery({
    queryKey: ["jos", "audit", factoryId, range],
    enabled: !!factoryId && access.isAdmin,
    queryFn: async () => {
      const { data, error } = await josDb.rpc("jos_audit_log", {
        _factory: factoryId,
        _from: range.from,
        _to: range.to,
        _limit: 2000,
      });
      if (error) throw error;
      return (data ?? []) as AuditRow[];
    },
  });
  if (access.loading) return <Loading />;
  if (!access.isAdmin) return <NoAccess what="the Jos audit log (Chairman / Admin only)" />;
  const rows = (q.data ?? []).filter((r) => dept === "all" || r.department === dept);
  const short = (v: unknown) => (v ? JSON.stringify(v).slice(0, 160) : "");
  return (
    <div className="space-y-4">
      <JosHeader
        title="Jos Audit Logs"
        hint="Every Jos posting: who, when, department, reference, before and after."
      />
      <Section
        title={`${rows.length} entr${rows.length === 1 ? "y" : "ies"}`}
        actions={
          <div className="flex flex-wrap gap-2">
            <DateRange
              from={range.from}
              to={range.to}
              onChange={(from, to) => setRange({ from, to })}
            />
            <select
              className="h-9 rounded-md border bg-background px-2 text-sm"
              value={dept}
              onChange={(e) => setDept(e.target.value)}
            >
              <option value="all">All departments</option>
              {JOS_DEPTS.map((d) => (
                <option key={d} value={d}>
                  {DEPT_LABEL[d]}
                </option>
              ))}
            </select>
          </div>
        }
      >
        <JTable
          rows={rows}
          loading={q.isLoading}
          exportTitle="Audit log"
          rowKey={(r) => r.id}
          columns={[
            { key: "created_at", label: "When", value: (r) => fmtDateTime(r.created_at) },
            { key: "user_name", label: "User" },
            { key: "department", label: "Department" },
            {
              key: "action",
              label: "Action",
              value: (r) => r.action.replace(/^jos_/, "").replace(/_/g, " "),
            },
            { key: "ref", label: "Reference" },
            { key: "old_value", label: "Before", value: (r) => short(r.old_value) },
            { key: "new_value", label: "After", value: (r) => short(r.new_value) },
          ]}
        />
      </Section>
    </div>
  );
}
