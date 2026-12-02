import { useMemo, useState } from "react";
import { Wallet, HandCoins, Receipt, Landmark, TrendingUp, Banknote } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { DatePicker } from "@/components/shared/date-picker";
import { money } from "@/lib/format";
import {
  useJosAccess,
  useJosAction,
  useJosFactoryId,
  useJosNames,
  useJosRpc,
  useJosTable,
  today,
  daysAgo,
  monthStart,
} from "@/lib/jos";
import {
  DateRange,
  Field,
  JTable,
  KPI,
  ReasonButton,
  Section,
  SimpleSelect,
  StatusBadge,
  fmtDate,
} from "./kit";
import {
  ACCOUNTS,
  CustomerAccountsPage,
  METHODS,
  PaymentsTable,
  usePayments,
  useSales,
} from "./sales";
import { useItemName } from "./store";

type Dash = Record<string, number | boolean | null>;

export function useJosDashboard(day = today()) {
  return useJosRpc<Dash>("jos_dashboard", { _day: day }, ["dash", day]);
}

// ---------------------------------------------------------------- dashboard
export function AccountingDashboard() {
  const d = useJosDashboard().data ?? {};
  const n = (k: string) => Number(d[k] ?? 0);
  const [range] = useState({ from: monthStart(), to: today() });
  const sales = useSales(range, { status: "posted" });
  const pays = usePayments(range);
  const exps = useExpenses(range);
  const mSales = (sales.data ?? []).reduce((t, s) => t + Number(s.total), 0);
  const mPaid = (pays.data ?? [])
    .filter((p) => p.status !== "reversed")
    .reduce((t, p) => t + Number(p.amount), 0);
  const mExp = (exps.data ?? [])
    .filter((e) => e.status === "posted")
    .reduce((t, e) => t + Number(e.amount), 0);
  const unverified = (pays.data ?? []).filter((p) => p.status === "recorded").length;
  return (
    <div className="space-y-4">
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <KPI icon={TrendingUp} label="Sales today" value={money(n("sales_today"))} />
        <KPI
          icon={Wallet}
          label="Received today"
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
          icon={HandCoins}
          label="Customers owe"
          value={money(n("outstanding"))}
          tone="warning"
        />
        <KPI icon={Banknote} label="Cash book: cash" value={money(n("cash_balance"))} />
        <KPI icon={Landmark} label="Cash book: bank" value={money(n("bank_balance"))} />
        <KPI
          icon={TrendingUp}
          label="This month: sales"
          value={money(mSales)}
          hint={`Received ${money(mPaid)}`}
        />
        <KPI
          icon={Receipt}
          label="This month: expenses"
          value={money(mExp)}
          hint={`${unverified} payment(s) to verify`}
        />
      </div>
    </div>
  );
}

// ---------------------------------------------------------------- revenue
export function RevenuePage() {
  const [range, setRange] = useState({ from: monthStart(), to: today() });
  const sales = useSales(range, { status: "posted" });
  const rets = useJosTable<Record<string, unknown>>("jos_sales_returns", {
    key: [range],
    filter: (q) => q.gte("return_date", range.from).lte("return_date", range.to),
  });
  const name = useItemName();
  const byDay = useMemo(() => {
    const m = new Map<
      string,
      { date: string; gross: number; discount: number; net: number; returns: number }
    >();
    const get = (d: string) => m.get(d) ?? { date: d, gross: 0, discount: 0, net: 0, returns: 0 };
    for (const s of sales.data ?? []) {
      const x = get(s.sale_date);
      x.gross += Number(s.subtotal);
      x.discount += Number(s.discount);
      x.net += Number(s.total);
      m.set(x.date, x);
    }
    for (const r of rets.data ?? []) {
      const x = get(r.return_date as string);
      x.returns += Number(r.total_credit);
      m.set(x.date, x);
    }
    return [...m.values()].sort((a, b) => b.date.localeCompare(a.date));
  }, [sales.data, rets.data]);
  const tot = byDay.reduce((t, r) => ({ net: t.net + r.net, returns: t.returns + r.returns }), {
    net: 0,
    returns: 0,
  });
  const byProduct = useMemo(() => {
    const m = new Map<string, number>();
    for (const s of sales.data ?? [])
      for (const l of s.jos_sale_lines) {
        const share = Number(s.subtotal) > 0 ? Number(s.total) / Number(s.subtotal) : 0;
        m.set(l.item_id, (m.get(l.item_id) ?? 0) + Number(l.line_total) * share);
      }
    return [...m.entries()]
      .map(([item, value]) => ({ item, value }))
      .sort((a, b) => b.value - a.value);
  }, [sales.data]);
  return (
    <div className="space-y-4">
      <Section
        title={`Revenue ${money(tot.net - tot.returns)} (sales ${money(tot.net)} less returns ${money(tot.returns)})`}
        actions={
          <DateRange
            from={range.from}
            to={range.to}
            onChange={(from, to) => setRange({ from, to })}
          />
        }
      >
        <JTable
          rows={byDay}
          loading={sales.isLoading}
          exportTitle={`Sales revenue ${range.from} to ${range.to}`}
          columns={[
            { key: "date", label: "Date", value: (r) => fmtDate(r.date) },
            { key: "gross", label: "Gross", align: "right", value: (r) => money(r.gross) },
            {
              key: "discount",
              label: "Discounts",
              align: "right",
              value: (r) => money(r.discount),
            },
            { key: "net", label: "Net sales", align: "right", value: (r) => money(r.net) },
            { key: "returns", label: "Returns", align: "right", value: (r) => money(r.returns) },
            {
              key: "revenue",
              label: "Revenue",
              align: "right",
              value: (r) => money(r.net - r.returns),
            },
          ]}
        />
      </Section>
      <Section title="Net sales by product">
        <JTable
          rows={byProduct}
          exportTitle={`Revenue by product ${range.from} to ${range.to}`}
          columns={[
            { key: "item", label: "Product", value: (r) => name(r.item) },
            { key: "value", label: "Net sales", align: "right", value: (r) => money(r.value) },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- payments received
export function PaymentsReceivedPage() {
  const access = useJosAccess();
  const who = useJosNames();
  const [range, setRange] = useState({ from: daysAgo(30), to: today() });
  const [status, setStatus] = useState("all");
  const pays = usePayments(range, status === "all" ? undefined : status);
  const verify = useJosAction<Record<string, unknown>>("jos_verify_payment", "Payment verified");
  const reverse = useJosAction<Record<string, unknown>>("jos_reverse_payment", "Payment reversed");
  const canAct = access.can("accounting", true);
  const live = (pays.data ?? []).filter((p) => p.status !== "reversed");
  return (
    <Section
      title={`Received ${money(live.reduce((n, p) => n + Number(p.amount), 0))}`}
      actions={
        <div className="flex flex-wrap gap-2">
          <DateRange
            from={range.from}
            to={range.to}
            onChange={(from, to) => setRange({ from, to })}
          />
          <SimpleSelect
            className="w-[150px]"
            value={status}
            onChange={setStatus}
            options={[
              { value: "all", label: "All" },
              { value: "recorded", label: "To verify" },
              { value: "verified", label: "Verified" },
              { value: "reversed", label: "Reversed" },
            ]}
          />
        </div>
      }
    >
      <PaymentsTable
        rows={pays.data ?? []}
        loading={pays.isLoading}
        who={who}
        actions={(p) =>
          canAct && p.status !== "reversed" ? (
            <div className="flex gap-1">
              {p.status === "recorded" && (
                <Button
                  size="sm"
                  disabled={verify.isPending}
                  onClick={() => verify.mutate({ _id: p.id })}
                >
                  Verify
                </Button>
              )}
              <JosChangeMethodButton payment={p} />
              <ReasonButton
                label="Reverse"
                variant="destructive"
                title={`Reverse ${p.ref} (${money(p.amount)})? The customer owes it again.`}
                onConfirm={(reason) => reverse.mutate({ _id: p.id, _reason: reason })}
              />
            </div>
          ) : p.status === "reversed" ? (
            <span className="text-xs text-muted-foreground">{p.reversal_reason}</span>
          ) : null
        }
      />
    </Section>
  );
}

// Correct a payment entered with the wrong method (and, if the money really
// went to the other account, cash <-> bank -- the cash book moves with it).
function JosChangeMethodButton({
  payment,
}: {
  payment: { id: string; ref: string; amount: number; method: string; account: string };
}) {
  const [method, setMethod] = useState(payment.method);
  const [account, setAccount] = useState(payment.account);
  const fix = useJosAction<Record<string, unknown>>(
    "jos_correct_payment_method",
    "Payment method changed",
  );
  return (
    <ReasonButton
      label="Change method"
      required={false}
      title={`Change the method of ${payment.ref} (${money(payment.amount)})`}
      disabled={fix.isPending}
      extra={
        <div className="grid grid-cols-2 gap-3">
          <Field label="Correct method">
            <SimpleSelect
              value={method}
              onChange={(v) => {
                setMethod(v);
                setAccount(v === "cash" ? "cash" : "bank");
              }}
              options={METHODS}
            />
          </Field>
          <Field label="Paid into">
            <SimpleSelect value={account} onChange={setAccount} options={ACCOUNTS} />
          </Field>
        </div>
      }
      onConfirm={(reason) => {
        if (method === payment.method && account === payment.account) return;
        fix.mutate({
          _id: payment.id,
          _method: method,
          _account: account,
          _reason: reason || null,
        });
      }}
    />
  );
}

export function CustomerDebtsPage() {
  return <CustomerAccountsPage debtsOnly />;
}

// ---------------------------------------------------------------- expenses
type Expense = {
  id: string;
  ref: string;
  expense_date: string;
  category_id: string;
  description: string;
  paid_to: string | null;
  amount: number;
  account: string;
  status: string;
  created_by: string;
  reversal_reason: string | null;
};

export function useExpenses(range: { from: string; to: string }) {
  return useJosTable<Expense>("jos_expenses", {
    order: "expense_date",
    key: [range],
    filter: (q) => q.gte("expense_date", range.from).lte("expense_date", range.to),
  });
}

export function useExpenseCategories() {
  return useJosTable<{ id: string; name: string; active: boolean }>("jos_expense_categories", {
    order: "name",
    ascending: true,
  });
}

export function ExpensesPage() {
  const { data: factoryId } = useJosFactoryId();
  const access = useJosAccess();
  const who = useJosNames();
  const cats = useExpenseCategories();
  const catName = (id: string) => (cats.data ?? []).find((c) => c.id === id)?.name ?? "—";
  const [range, setRange] = useState({ from: monthStart(), to: today() });
  const exps = useExpenses(range);
  const [f, setF] = useState({
    date: today(),
    cat: "",
    desc: "",
    to: "",
    amount: "",
    account: "cash",
  });
  const [newCat, setNewCat] = useState("");
  const rec = useJosAction<Record<string, unknown>>("jos_record_expense", "Expense recorded", () =>
    setF({ ...f, desc: "", to: "", amount: "" }),
  );
  const rev = useJosAction<Record<string, unknown>>("jos_reverse_expense", "Expense reversed");
  const saveCat = useJosAction<Record<string, unknown>>(
    "jos_save_expense_category",
    "Category saved",
    () => setNewCat(""),
  );
  const canPost = access.can("accounting", true);
  const posted = (exps.data ?? []).filter((e) => e.status === "posted");
  return (
    <div className="space-y-4">
      {canPost && (
        <Section title="Record an expense">
          <div className="grid gap-3 sm:grid-cols-3">
            <Field label="Date">
              <DatePicker value={f.date} max={today()} onChange={(v) => setF({ ...f, date: v })} />
            </Field>
            <Field label="Category">
              <SimpleSelect
                value={f.cat}
                onChange={(v) => setF({ ...f, cat: v })}
                options={(cats.data ?? [])
                  .filter((c) => c.active)
                  .map((c) => ({ value: c.id, label: c.name }))}
              />
            </Field>
            <Field label="Description">
              <Input value={f.desc} onChange={(e) => setF({ ...f, desc: e.target.value })} />
            </Field>
            <Field label="Paid to">
              <Input value={f.to} onChange={(e) => setF({ ...f, to: e.target.value })} />
            </Field>
            <Field label="Amount (₦)">
              <Input
                type="number"
                min={0}
                value={f.amount}
                onChange={(e) => setF({ ...f, amount: e.target.value })}
              />
            </Field>
            <Field label="Paid from">
              <SimpleSelect
                value={f.account}
                onChange={(v) => setF({ ...f, account: v })}
                options={ACCOUNTS}
              />
            </Field>
          </div>
          <Button
            className="mt-3"
            disabled={!f.cat || !f.desc.trim() || !(Number(f.amount) > 0) || rec.isPending}
            onClick={() =>
              rec.mutate({
                _factory: factoryId,
                _date: f.date,
                _category: f.cat,
                _description: f.desc,
                _paid_to: f.to || null,
                _amount: Number(f.amount),
                _account: f.account,
              })
            }
          >
            Record expense
          </Button>
        </Section>
      )}
      <Section
        title={`Expenses ${money(posted.reduce((n, e) => n + Number(e.amount), 0))}`}
        actions={
          <DateRange
            from={range.from}
            to={range.to}
            onChange={(from, to) => setRange({ from, to })}
          />
        }
      >
        <JTable
          rows={exps.data ?? []}
          loading={exps.isLoading}
          exportTitle={`Factory expenses ${range.from} to ${range.to}`}
          rowKey={(r) => r.id}
          columns={[
            { key: "ref", label: "Reference" },
            { key: "expense_date", label: "Date", value: (r) => fmtDate(r.expense_date) },
            { key: "category", label: "Category", value: (r) => catName(r.category_id) },
            { key: "description", label: "Description" },
            { key: "paid_to", label: "Paid to" },
            { key: "amount", label: "Amount", align: "right", value: (r) => money(r.amount) },
            { key: "account", label: "From" },
            {
              key: "status",
              label: "Status",
              render: (r) => <StatusBadge status={r.status} />,
              value: (r) => r.status,
            },
            { key: "by", label: "By", value: (r) => who(r.created_by) },
            {
              key: "act",
              label: "",
              value: () => "",
              render: (r) =>
                canPost && r.status === "posted" ? (
                  <ReasonButton
                    label="Reverse"
                    variant="destructive"
                    title={`Reverse ${r.ref}?`}
                    onConfirm={(reason) => rev.mutate({ _id: r.id, _reason: reason })}
                  />
                ) : r.reversal_reason ? (
                  <span className="text-xs text-muted-foreground">{r.reversal_reason}</span>
                ) : null,
            },
          ]}
        />
      </Section>
      <Section title="Expense categories">
        {canPost && (
          <div className="mb-3 flex gap-2">
            <Input
              placeholder="New category"
              value={newCat}
              onChange={(e) => setNewCat(e.target.value)}
              className="max-w-xs"
            />
            <Button
              disabled={!newCat.trim() || saveCat.isPending}
              onClick={() => saveCat.mutate({ _factory: factoryId, _id: null, _name: newCat })}
            >
              Add
            </Button>
          </div>
        )}
        <JTable
          rows={cats.data ?? []}
          loading={cats.isLoading}
          rowKey={(r) => r.id}
          columns={[
            { key: "name", label: "Category" },
            { key: "active", label: "Status", value: (r) => (r.active ? "Active" : "Inactive") },
            {
              key: "act",
              label: "",
              value: () => "",
              render: (r) =>
                canPost ? (
                  <Button
                    size="sm"
                    variant="outline"
                    onClick={() =>
                      saveCat.mutate({
                        _factory: factoryId,
                        _id: r.id,
                        _name: r.name,
                        _active: !r.active,
                      })
                    }
                  >
                    {r.active ? "Deactivate" : "Activate"}
                  </Button>
                ) : null,
            },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- cash book
type CashRow = {
  id: string;
  ref: string;
  entry_date: string;
  account: string;
  amount: number;
  source: string;
  description: string | null;
  created_by: string;
  created_at: string;
};

function useCashBook() {
  return useJosTable<CashRow>("jos_cash_book", {
    order: "created_at",
    ascending: true,
    limit: 10000,
  });
}

export function CashBankPage() {
  const { data: factoryId } = useJosFactoryId();
  const access = useJosAccess();
  const who = useJosNames();
  const book = useCashBook();
  const [account, setAccount] = useState("cash");
  const [range, setRange] = useState({ from: monthStart(), to: today() });
  const [f, setF] = useState({
    date: today(),
    kind: "deposit",
    account: "cash",
    amount: "",
    desc: "",
  });
  const entry = useJosAction<Record<string, unknown>>("jos_cash_entry", "Entry posted", () =>
    setF({ ...f, amount: "", desc: "" }),
  );
  const rows = useMemo(() => {
    const all = (book.data ?? [])
      .filter((r) => r.account === account)
      .sort((a, b) =>
        a.entry_date === b.entry_date
          ? a.created_at.localeCompare(b.created_at)
          : a.entry_date.localeCompare(b.entry_date),
      );
    let bal = 0;
    const withBal = all.map((r) => ({ ...r, balance: (bal += Number(r.amount)) }));
    const opening = withBal.filter((r) => r.entry_date < range.from).at(-1)?.balance ?? 0;
    const inRange = withBal.filter((r) => r.entry_date >= range.from && r.entry_date <= range.to);
    return { opening, inRange, closing: inRange.at(-1)?.balance ?? opening };
  }, [book.data, account, range]);
  return (
    <div className="space-y-4">
      {access.can("accounting", true) && (
        <Section title="Post a cash / bank entry">
          <p className="mb-3 text-sm text-muted-foreground">
            Payments, refunds and expenses post here on their own. Use this for bank deposits,
            withdrawals and other money in or out.
          </p>
          <div className="grid gap-3 sm:grid-cols-5">
            <Field label="Date">
              <DatePicker value={f.date} max={today()} onChange={(v) => setF({ ...f, date: v })} />
            </Field>
            <Field label="Type">
              <SimpleSelect
                value={f.kind}
                onChange={(v) => setF({ ...f, kind: v })}
                options={[
                  { value: "deposit", label: "Deposit cash to bank" },
                  { value: "withdrawal", label: "Withdraw cash from bank" },
                  { value: "other_in", label: "Other money in" },
                  { value: "other_out", label: "Other money out" },
                ]}
              />
            </Field>
            {(f.kind === "other_in" || f.kind === "other_out") && (
              <Field label="Account">
                <SimpleSelect
                  value={f.account}
                  onChange={(v) => setF({ ...f, account: v })}
                  options={ACCOUNTS}
                />
              </Field>
            )}
            <Field label="Amount (₦)">
              <Input
                type="number"
                min={0}
                value={f.amount}
                onChange={(e) => setF({ ...f, amount: e.target.value })}
              />
            </Field>
            <Field label="Description">
              <Input value={f.desc} onChange={(e) => setF({ ...f, desc: e.target.value })} />
            </Field>
          </div>
          <Button
            className="mt-3"
            disabled={!(Number(f.amount) > 0) || !f.desc.trim() || entry.isPending}
            onClick={() =>
              entry.mutate({
                _factory: factoryId,
                _date: f.date,
                _kind: f.kind,
                _account: f.account,
                _amount: Number(f.amount),
                _description: f.desc,
              })
            }
          >
            Post entry
          </Button>
        </Section>
      )}
      <Section
        title={`${account === "cash" ? "Cash" : "Bank"}: opening ${money(rows.opening)} · closing ${money(rows.closing)}`}
        actions={
          <div className="flex flex-wrap gap-2">
            <DateRange
              from={range.from}
              to={range.to}
              onChange={(from, to) => setRange({ from, to })}
            />
            <SimpleSelect
              className="w-[120px]"
              value={account}
              onChange={setAccount}
              options={ACCOUNTS}
            />
          </div>
        }
      >
        <JTable
          rows={rows.inRange}
          loading={book.isLoading}
          exportTitle={`${account} book ${range.from} to ${range.to}`}
          rowKey={(r) => r.id}
          columns={[
            { key: "entry_date", label: "Date", value: (r) => fmtDate(r.entry_date) },
            { key: "ref", label: "Reference" },
            { key: "source", label: "Source", value: (r) => r.source.replace(/_/g, " ") },
            { key: "description", label: "Description" },
            {
              key: "in",
              label: "In",
              align: "right",
              value: (r) => (r.amount > 0 ? money(r.amount) : ""),
            },
            {
              key: "out",
              label: "Out",
              align: "right",
              value: (r) => (r.amount < 0 ? money(-r.amount) : ""),
            },
            { key: "balance", label: "Balance", align: "right", value: (r) => money(r.balance) },
            { key: "by", label: "By", value: (r) => who(r.created_by) },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- reconciliation
export function ReconciliationPage() {
  const { data: factoryId } = useJosFactoryId();
  const access = useJosAccess();
  const who = useJosNames();
  const book = useCashBook();
  const recs = useJosTable<Record<string, unknown>>("jos_reconciliations", { order: "recon_date" });
  const [f, setF] = useState({ date: today(), account: "cash", actual: "", note: "" });
  const sales = useSales({ from: f.date, to: f.date }, { status: "posted" });
  const pays = usePayments({ from: f.date, to: f.date });
  const bookBal = (book.data ?? [])
    .filter((r) => r.account === f.account && r.entry_date <= f.date)
    .reduce((n, r) => n + Number(r.amount), 0);
  const daySales = (sales.data ?? []).reduce((n, s) => n + Number(s.total), 0);
  const dayPaid = (pays.data ?? [])
    .filter((p) => p.status !== "reversed")
    .reduce((n, p) => n + Number(p.amount), 0);
  const rec = useJosAction<Record<string, unknown>>("jos_reconcile", "Reconciliation saved", () =>
    setF({ ...f, actual: "", note: "" }),
  );
  return (
    <div className="space-y-4">
      <Section title="Reconcile a day">
        <div className="grid gap-3 sm:grid-cols-4">
          <Field label="Date">
            <DatePicker value={f.date} max={today()} onChange={(v) => setF({ ...f, date: v })} />
          </Field>
          <Field label="Account">
            <SimpleSelect
              value={f.account}
              onChange={(v) => setF({ ...f, account: v })}
              options={ACCOUNTS}
            />
          </Field>
          <Field label={f.account === "cash" ? "Cash counted (₦)" : "Bank statement balance (₦)"}>
            <Input
              type="number"
              value={f.actual}
              onChange={(e) => setF({ ...f, actual: e.target.value })}
            />
          </Field>
          <Field label="Note">
            <Input value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} />
          </Field>
        </div>
        <div className="mt-3 grid gap-2 rounded-xl bg-muted/50 p-3 text-sm sm:grid-cols-4">
          <div>
            Sales that day: <b>{money(daySales)}</b>
          </div>
          <div>
            Payments that day: <b>{money(dayPaid)}</b>
          </div>
          <div>
            Book balance: <b>{money(bookBal)}</b>
          </div>
          <div>
            Variance: <b>{f.actual === "" ? "—" : money(Number(f.actual) - bookBal)}</b>
          </div>
        </div>
        {access.can("accounting", true) && (
          <Button
            className="mt-3"
            disabled={f.actual === "" || rec.isPending}
            onClick={() =>
              rec.mutate({
                _factory: factoryId,
                _date: f.date,
                _account: f.account,
                _actual: Number(f.actual),
                _note: f.note || null,
              })
            }
          >
            Save reconciliation
          </Button>
        )}
      </Section>
      <Section title="Reconciliations">
        <JTable
          rows={recs.data ?? []}
          loading={recs.isLoading}
          exportTitle="Daily reconciliations"
          columns={[
            { key: "recon_date", label: "Date", value: (r) => fmtDate(r.recon_date as string) },
            { key: "account", label: "Account" },
            {
              key: "sales_total",
              label: "Sales",
              align: "right",
              value: (r) => money(r.sales_total as number),
            },
            {
              key: "payments_total",
              label: "Payments",
              align: "right",
              value: (r) => money(r.payments_total as number),
            },
            {
              key: "book_balance",
              label: "Book",
              align: "right",
              value: (r) => money(r.book_balance as number),
            },
            {
              key: "actual_balance",
              label: "Actual",
              align: "right",
              value: (r) => money(r.actual_balance as number),
            },
            {
              key: "variance",
              label: "Variance",
              align: "right",
              value: (r) => money(r.variance as number),
            },
            { key: "note", label: "Note" },
            { key: "by", label: "By", value: (r) => who(r.reconciled_by as string) },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- financial reports
export function FinancialReportsPage() {
  const [range, setRange] = useState({ from: monthStart(), to: today() });
  const sales = useSales(range, { status: "posted" });
  const pays = usePayments(range);
  const exps = useExpenses(range);
  const cats = useExpenseCategories();
  const rets = useJosTable<Record<string, unknown>>("jos_sales_returns", {
    key: [range],
    filter: (q) => q.gte("return_date", range.from).lte("return_date", range.to),
  });
  const book = useCashBook();
  const catName = (id: string) => (cats.data ?? []).find((c) => c.id === id)?.name ?? "—";
  const netSales = (sales.data ?? []).reduce((n, s) => n + Number(s.total), 0);
  const returns = (rets.data ?? []).reduce((n, r) => n + Number(r.total_credit), 0);
  const revenue = netSales - returns;
  const live = (exps.data ?? []).filter((e) => e.status === "posted");
  const expenses = live.reduce((n, e) => n + Number(e.amount), 0);
  const received = (pays.data ?? [])
    .filter((p) => p.status !== "reversed")
    .reduce((n, p) => n + Number(p.amount), 0);
  const byCat = useMemo(() => {
    const m = new Map<string, number>();
    for (const e of live) m.set(e.category_id, (m.get(e.category_id) ?? 0) + Number(e.amount));
    return [...m.entries()]
      .map(([cat, amount]) => ({ cat, amount }))
      .sort((a, b) => b.amount - a.amount);
  }, [live]);
  const bal = (acct: string, upTo: string, strict: boolean) =>
    (book.data ?? [])
      .filter((r) => r.account === acct && (strict ? r.entry_date < upTo : r.entry_date <= upTo))
      .reduce((n, r) => n + Number(r.amount), 0);
  const statement = [
    { line: "Sales (after discounts)", amount: netSales },
    { line: "Less: sales returns", amount: -returns },
    { line: "Revenue", amount: revenue },
    { line: "Less: factory expenses", amount: -expenses },
    { line: "Surplus / (deficit)", amount: revenue - expenses },
    { line: "", amount: NaN },
    { line: "Payments received", amount: received },
    { line: "Sold on credit (revenue not yet received)", amount: revenue - received },
    {
      line: "Cash: opening → closing",
      amount: NaN,
      text: `${money(bal("cash", range.from, true))} → ${money(bal("cash", range.to, false))}`,
    },
    {
      line: "Bank: opening → closing",
      amount: NaN,
      text: `${money(bal("bank", range.from, true))} → ${money(bal("bank", range.to, false))}`,
    },
  ];
  return (
    <div className="space-y-4">
      <div className="flex justify-end">
        <DateRange
          from={range.from}
          to={range.to}
          onChange={(from, to) => setRange({ from, to })}
        />
      </div>
      <Section title="Income and expenditure">
        <JTable
          rows={statement}
          loading={sales.isLoading || exps.isLoading}
          exportTitle={`Income and expenditure ${range.from} to ${range.to}`}
          columns={[
            { key: "line", label: "" },
            {
              key: "amount",
              label: "Amount",
              align: "right",
              value: (r) =>
                "text" in r && r.text ? r.text : Number.isNaN(r.amount) ? "" : money(r.amount),
            },
          ]}
        />
      </Section>
      <Section title="Expenses by category">
        <JTable
          rows={byCat}
          exportTitle={`Expenses by category ${range.from} to ${range.to}`}
          columns={[
            { key: "cat", label: "Category", value: (r) => catName(r.cat) },
            { key: "amount", label: "Amount", align: "right", value: (r) => money(r.amount) },
          ]}
        />
      </Section>
    </div>
  );
}
