import { useMemo, useState, type ReactNode } from "react";
import { useQuery } from "@tanstack/react-query";
import { ShoppingCart, Wallet, HandCoins, PackageCheck, Plus, Pencil } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { Checkbox } from "@/components/ui/checkbox";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { DatePicker } from "@/components/shared/date-picker";
import { money, num } from "@/lib/format";
import {
  josDb,
  newClientRef,
  useJosAccess,
  useJosAction,
  useJosCustomerBalances,
  useJosFactoryId,
  useJosNames,
  useJosStock,
  useJosTable,
  today,
  daysAgo,
  monthStart,
  type JosCustomerBalance,
} from "@/lib/jos";
import {
  DateRange,
  Field,
  JTable,
  KPI,
  LinesEditor,
  ReasonButton,
  Section,
  SimpleSelect,
  StatusBadge,
  emptyLine,
  fmtDate,
  fmtDateTime,
  linesPayload,
  type Line,
} from "./kit";
import { useItemName } from "./store";
import { lagosDay } from "@/lib/dates";

export type Sale = {
  id: string;
  ref: string;
  sale_date: string;
  customer_id: string | null;
  customer_name: string;
  subtotal: number;
  discount: number;
  total: number;
  status: string;
  dispatch_status: string;
  note: string | null;
  created_by: string;
  created_at: string;
  void_reason: string | null;
  jos_sale_lines: {
    id: string;
    item_id: string;
    qty: number;
    unit_price: number;
    line_total: number;
  }[];
};

export type Payment = {
  id: string;
  ref: string;
  payment_date: string;
  customer_id: string | null;
  sale_id: string | null;
  payer_name: string;
  amount: number;
  method: string;
  account: string;
  reference_no: string | null;
  note: string | null;
  status: string;
  received_by: string;
  verified_by: string | null;
  reversal_reason: string | null;
  created_at: string;
};

export const METHODS = [
  { value: "cash", label: "Cash" },
  { value: "transfer", label: "Bank transfer" },
  { value: "pos", label: "POS" },
  { value: "cheque", label: "Cheque" },
];
export const ACCOUNTS = [
  { value: "cash", label: "Cash" },
  { value: "bank", label: "Bank" },
];

export function useSales(
  range: { from: string; to: string } | null,
  extra?: { status?: string; dispatch?: string },
) {
  return useJosTable<Sale>("jos_sales", {
    select: "*, jos_sale_lines(*)",
    order: "created_at",
    key: [range, extra],
    filter: (q) => {
      let x = q;
      if (range) x = x.gte("sale_date", range.from).lte("sale_date", range.to);
      if (extra?.status) x = x.eq("status", extra.status);
      if (extra?.dispatch) x = x.eq("dispatch_status", extra.dispatch);
      return x;
    },
  });
}

export function usePayments(range: { from: string; to: string } | null, status?: string) {
  return useJosTable<Payment>("jos_payments", {
    order: "created_at",
    key: [range, status],
    filter: (q) => {
      let x = q;
      if (range) x = x.gte("payment_date", range.from).lte("payment_date", range.to);
      if (status) x = x.eq("status", status);
      return x;
    },
  });
}

const linesText = (s: Sale, name: (id: string) => string) =>
  s.jos_sale_lines
    .map((l) => `${name(l.item_id)} × ${num(l.qty)} @ ${money(l.unit_price)}`)
    .join(", ");

// ---------------------------------------------------------------- dashboard
export function SalesDashboard() {
  const sales = useSales({ from: today(), to: today() }, { status: "posted" });
  const pays = usePayments({ from: today(), to: today() });
  const bal = useJosCustomerBalances();
  const stock = useJosStock();
  const name = useItemName();
  const total = (sales.data ?? []).reduce((n, s) => n + Number(s.total), 0);
  const received = (pays.data ?? [])
    .filter((p) => p.status !== "reversed")
    .reduce((n, p) => n + Number(p.amount), 0);
  const owed = (bal.data ?? []).reduce((n, c) => n + Math.max(0, Number(c.balance)), 0);
  const finished = (stock.data ?? []).filter((i) => i.kind === "finished" && i.active);
  return (
    <div className="space-y-4">
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <KPI
          icon={ShoppingCart}
          label="Sales today"
          value={money(total)}
          hint={`${sales.data?.length ?? 0} sale(s)`}
        />
        <KPI icon={Wallet} label="Received today" value={money(received)} tone="success" />
        <KPI icon={HandCoins} label="Customers owe" value={money(owed)} tone="warning" />
        <KPI
          icon={PackageCheck}
          label="Finished goods available"
          value={num(finished.reduce((n, i) => n + i.store_qty, 0))}
        />
      </div>
      <Section title="Available to sell">
        <JTable
          rows={finished}
          loading={stock.isLoading}
          rowKey={(r) => r.item_id}
          columns={[
            { key: "name", label: "Product" },
            {
              key: "store_qty",
              label: "In Store",
              align: "right",
              value: (r) => `${num(r.store_qty)} ${r.unit}`,
            },
            {
              key: "selling_price",
              label: "Price",
              align: "right",
              value: (r) => money(r.selling_price),
            },
          ]}
        />
      </Section>
      <Section title="Today's sales">
        <SalesTable rows={sales.data ?? []} loading={sales.isLoading} name={name} />
      </Section>
    </div>
  );
}

function SalesTable({
  rows,
  loading,
  name,
  title,
  actions,
}: {
  rows: Sale[];
  loading?: boolean;
  name: (id: string) => string;
  title?: string;
  actions?: (s: Sale) => ReactNode;
}) {
  const who = useJosNames();
  return (
    <JTable
      rows={rows}
      loading={loading}
      exportTitle={title}
      rowKey={(r) => r.id}
      columns={[
        { key: "ref", label: "Reference" },
        { key: "sale_date", label: "Date", value: (r) => fmtDate(r.sale_date) },
        { key: "customer_name", label: "Customer" },
        { key: "lines", label: "Products", value: (r) => linesText(r, name) },
        { key: "discount", label: "Discount", align: "right", value: (r) => money(r.discount) },
        { key: "total", label: "Total", align: "right", value: (r) => money(r.total) },
        {
          key: "status",
          label: "Status",
          render: (r) => <StatusBadge status={r.status} />,
          value: (r) => r.status,
        },
        {
          key: "dispatch_status",
          label: "Dispatch",
          render: (r) => <StatusBadge status={r.dispatch_status} />,
          value: (r) => r.dispatch_status,
        },
        { key: "by", label: "By", value: (r) => who(r.created_by) },
        ...(actions ? [{ key: "act", label: "", render: actions, value: () => "" }] : []),
      ]}
    />
  );
}

// ---------------------------------------------------------------- new sale
export function NewSalePage() {
  const { data: factoryId } = useJosFactoryId();
  const access = useJosAccess();
  const stock = useJosStock();
  const bal = useJosCustomerBalances();
  const finished = (stock.data ?? []).filter((i) => i.kind === "finished" && i.store_qty > 0);
  const [clientRef, setClientRef] = useState(newClientRef());
  const [f, setF] = useState({
    date: today(),
    customer: "walkin",
    walkin: "",
    discount: "",
    paid: "",
    method: "cash",
    account: "cash",
    refNo: "",
    note: "",
  });
  const [lines, setLines] = useState<Line[]>([emptyLine()]);
  const payload = linesPayload(lines, "unit_price");
  const subtotal = payload.reduce((n, l) => n + l.qty * Number(l.unit_price), 0);
  const total = Math.max(0, subtotal - Number(f.discount || 0));
  const isWalkin = f.customer === "walkin";
  const paid = isWalkin ? total : Number(f.paid || 0);
  const cust = (bal.data ?? []).find((c) => c.customer_id === f.customer);
  const overStock = payload.some((l) => {
    const it = finished.find((i) => i.item_id === l.item_id);
    const same = payload.filter((x) => x.item_id === l.item_id).reduce((n, x) => n + x.qty, 0);
    return !it || same > it.store_qty;
  });
  const sell = useJosAction<Record<string, unknown>>("jos_create_sale", "Sale posted", () => {
    setLines([emptyLine()]);
    setF({ ...f, walkin: "", discount: "", paid: "", refNo: "", note: "" });
    setClientRef(newClientRef());
  });
  if (!access.can("sales", true))
    return <p className="text-sm text-muted-foreground">You can view sales but not post them.</p>;
  return (
    <Section title="New sale">
      <div className="grid gap-3 sm:grid-cols-3">
        <Field label="Date">
          <DatePicker value={f.date} max={today()} onChange={(v) => setF({ ...f, date: v })} />
        </Field>
        <Field label="Customer">
          <SimpleSelect
            value={f.customer}
            onChange={(v) => setF({ ...f, customer: v })}
            options={[
              { value: "walkin", label: "Walk-in (pays in full)" },
              ...(bal.data ?? []).map((c) => ({
                value: c.customer_id,
                label: `${c.name} — owes ${money(c.balance)}`,
              })),
            ]}
          />
        </Field>
        {isWalkin && (
          <Field label="Walk-in name (optional)">
            <Input value={f.walkin} onChange={(e) => setF({ ...f, walkin: e.target.value })} />
          </Field>
        )}
      </div>
      <div className="mt-3">
        <LinesEditor
          items={finished}
          lines={lines}
          setLines={setLines}
          price="price"
          available={(i) => i.store_qty}
        />
        {overStock && payload.length > 0 && (
          <p className="mt-2 text-sm text-destructive">
            A line asks for more than the Store holds.
          </p>
        )}
      </div>
      <div className="mt-3 grid gap-3 sm:grid-cols-3">
        <Field label="Discount (₦)">
          <Input
            type="number"
            min={0}
            value={f.discount}
            onChange={(e) => setF({ ...f, discount: e.target.value })}
          />
        </Field>
        <Field label={isWalkin ? "Amount paid (full total)" : "Amount paid now"}>
          <Input
            type="number"
            min={0}
            value={isWalkin ? String(total) : f.paid}
            disabled={isWalkin}
            onChange={(e) => setF({ ...f, paid: e.target.value })}
          />
        </Field>
        <Field label="Payment method">
          <SimpleSelect
            value={f.method}
            onChange={(v) => setF({ ...f, method: v, account: v === "cash" ? "cash" : "bank" })}
            options={METHODS}
          />
        </Field>
        <Field label="Paid into">
          <SimpleSelect
            value={f.account}
            onChange={(v) => setF({ ...f, account: v })}
            options={ACCOUNTS}
          />
        </Field>
        <Field label="Payment reference (transfer / POS)">
          <Input value={f.refNo} onChange={(e) => setF({ ...f, refNo: e.target.value })} />
        </Field>
        <Field label="Note">
          <Input value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} />
        </Field>
      </div>
      <div className="mt-4 flex flex-wrap items-center justify-between gap-3 rounded-xl bg-muted/50 p-3 text-sm">
        <div className="space-x-4">
          <span>Subtotal {money(subtotal)}</span>
          <span>
            Total <b>{money(total)}</b>
          </span>
          <span>Paid {money(paid)}</span>
          <span>On account {money(total - paid)}</span>
          {cust && cust.credit_limit > 0 && (
            <span className="text-muted-foreground">Credit limit {money(cust.credit_limit)}</span>
          )}
        </div>
        <Button
          disabled={payload.length === 0 || overStock || paid > total || sell.isPending}
          onClick={() =>
            sell.mutate({
              _factory: factoryId,
              _client_ref: clientRef,
              _date: f.date,
              _customer: isWalkin ? null : f.customer,
              _customer_name: isWalkin ? f.walkin || null : null,
              _discount: Number(f.discount || 0),
              _note: f.note || null,
              _lines: payload,
              _amount_paid: paid,
              _method: f.method,
              _account: f.account,
              _reference_no: f.refNo || null,
            })
          }
        >
          Post sale
        </Button>
      </div>
    </Section>
  );
}

// ---------------------------------------------------------------- transactions
export function TransactionsPage() {
  const access = useJosAccess();
  const name = useItemName();
  const [range, setRange] = useState({ from: daysAgo(7), to: today() });
  const [status, setStatus] = useState("all");
  const sales = useSales(range, status === "all" ? undefined : { status });
  const voidSale = useJosAction<Record<string, unknown>>(
    "jos_void_sale",
    "Sale voided; stock returned to the Store",
  );
  const rows = sales.data ?? [];
  const posted = rows.filter((s) => s.status === "posted");
  return (
    <Section
      title={`${posted.length} posted sale(s) · ${money(posted.reduce((n, s) => n + Number(s.total), 0))}`}
      actions={
        <div className="flex flex-wrap gap-2">
          <DateRange
            from={range.from}
            to={range.to}
            onChange={(from, to) => setRange({ from, to })}
          />
          <SimpleSelect
            className="w-[140px]"
            value={status}
            onChange={setStatus}
            options={[
              { value: "all", label: "All" },
              { value: "posted", label: "Posted" },
              { value: "voided", label: "Voided" },
            ]}
          />
        </div>
      }
    >
      <SalesTable
        rows={rows}
        loading={sales.isLoading}
        name={name}
        title="Sales transactions"
        actions={(s) =>
          access.isAdmin && s.status === "posted" ? (
            <ReasonButton
              label="Void"
              variant="destructive"
              title={`Void ${s.ref}? Stock goes back to the Store. Reverse its payments first.`}
              onConfirm={(reason) => voidSale.mutate({ _id: s.id, _reason: reason })}
            />
          ) : s.status === "voided" ? (
            <span className="text-xs text-muted-foreground">{s.void_reason}</span>
          ) : null
        }
      />
    </Section>
  );
}

// ---------------------------------------------------------------- customers
export function CustomersPage() {
  const access = useJosAccess();
  const bal = useJosCustomerBalances();
  return (
    <Section
      title="Customers and distributors"
      actions={access.can("sales", true) ? <CustomerDialog /> : undefined}
    >
      <JTable
        rows={bal.data ?? []}
        loading={bal.isLoading}
        exportTitle="Customers"
        rowKey={(r) => r.customer_id}
        columns={[
          { key: "code", label: "Code" },
          { key: "name", label: "Name" },
          { key: "kind", label: "Type" },
          { key: "phone", label: "Phone" },
          {
            key: "credit_limit",
            label: "Credit limit",
            align: "right",
            value: (r) => (r.credit_limit > 0 ? money(r.credit_limit) : "None"),
          },
          { key: "balance", label: "Balance", align: "right", value: (r) => money(r.balance) },
          {
            key: "edit",
            label: "",
            render: (r) =>
              access.can("sales", true) ? <CustomerDialog id={r.customer_id} /> : null,
          },
        ]}
      />
    </Section>
  );
}

function CustomerDialog({ id }: { id?: string }) {
  const { data: factoryId } = useJosFactoryId();
  const rows = useJosTable<Record<string, unknown>>("jos_customers", {
    key: ["all"],
    enabled: !!id,
  });
  const existing = id ? (rows.data ?? []).find((c) => c.id === id) : undefined;
  const [open, setOpen] = useState(false);
  const [f, setF] = useState<Record<string, string | boolean>>({});
  const v = (k: string, d: string | boolean = "") =>
    k in f ? f[k] : ((existing?.[k] as string | boolean) ?? d);
  const save = useJosAction<Record<string, unknown>>(
    "jos_save_customer",
    id ? "Customer updated" : "Customer added",
    () => {
      setOpen(false);
      setF({});
    },
  );
  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        {id ? (
          <Button size="icon" variant="ghost">
            <Pencil className="h-4 w-4" />
          </Button>
        ) : (
          <Button size="sm">
            <Plus className="mr-1 h-4 w-4" /> Add customer
          </Button>
        )}
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>{id ? "Edit customer" : "New customer"}</DialogTitle>
        </DialogHeader>
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Name">
            <Input
              value={String(v("name"))}
              onChange={(e) => setF({ ...f, name: e.target.value })}
            />
          </Field>
          <Field label="Type">
            <SimpleSelect
              value={String(v("kind", "customer"))}
              onChange={(x) => setF({ ...f, kind: x })}
              options={[
                { value: "customer", label: "Customer" },
                { value: "distributor", label: "Distributor" },
              ]}
            />
          </Field>
          <Field label="Phone">
            <Input
              value={String(v("phone"))}
              onChange={(e) => setF({ ...f, phone: e.target.value })}
            />
          </Field>
          <Field label="Address">
            <Input
              value={String(v("address"))}
              onChange={(e) => setF({ ...f, address: e.target.value })}
            />
          </Field>
          <Field label="Opening balance owed (₦)">
            <Input
              type="number"
              value={String(v("opening_balance", "0"))}
              onChange={(e) => setF({ ...f, opening_balance: e.target.value })}
            />
          </Field>
          <Field label="Credit limit (₦, 0 = none)">
            <Input
              type="number"
              min={0}
              value={String(v("credit_limit", "0"))}
              onChange={(e) => setF({ ...f, credit_limit: e.target.value })}
            />
          </Field>
          {id && (
            <label className="flex items-center gap-2 text-sm">
              <Checkbox
                checked={v("active", true) === true}
                onCheckedChange={(x) => setF({ ...f, active: x === true })}
              />{" "}
              Active
            </label>
          )}
        </div>
        <DialogFooter>
          <Button
            disabled={!String(v("name")).trim() || save.isPending}
            onClick={() =>
              save.mutate({
                _factory: factoryId,
                _id: id ?? null,
                _name: v("name"),
                _kind: v("kind", "customer"),
                _phone: v("phone") || null,
                _address: v("address") || null,
                _opening_balance: Number(v("opening_balance", "0") || 0),
                _credit_limit: Number(v("credit_limit", "0") || 0),
                _active: v("active", true),
              })
            }
          >
            Save
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

// ---------------------------------------------------------------- customer accounts / statement
export function CustomerAccountsPage({ debtsOnly = false }: { debtsOnly?: boolean }) {
  const bal = useJosCustomerBalances();
  const [sel, setSel] = useState<string>("");
  const rows = (bal.data ?? []).filter((c) => !debtsOnly || Number(c.balance) > 0);
  const sorted = debtsOnly
    ? [...rows].sort((a, b) =>
        (a.last_payment ?? a.last_sale ?? "").localeCompare(b.last_payment ?? b.last_sale ?? ""),
      )
    : rows;
  return (
    <div className="space-y-4">
      <Section
        title={
          debtsOnly
            ? `Customers who owe · ${money(rows.reduce((n, c) => n + Number(c.balance), 0))}`
            : "Customer balances"
        }
      >
        <JTable
          rows={sorted}
          loading={bal.isLoading}
          exportTitle={debtsOnly ? "Customer debts" : "Customer balances"}
          rowKey={(r) => r.customer_id}
          columns={[
            { key: "name", label: "Customer" },
            { key: "kind", label: "Type" },
            {
              key: "opening_balance",
              label: "Opening",
              align: "right",
              value: (r) => money(r.opening_balance),
            },
            { key: "sales", label: "Sales", align: "right", value: (r) => money(r.sales) },
            { key: "payments", label: "Paid", align: "right", value: (r) => money(r.payments) },
            {
              key: "returns_credit",
              label: "Returns",
              align: "right",
              value: (r) => money(r.returns_credit),
            },
            { key: "balance", label: "Balance", align: "right", value: (r) => money(r.balance) },
            { key: "last_sale", label: "Last sale", value: (r) => fmtDate(r.last_sale) },
            { key: "last_payment", label: "Last payment", value: (r) => fmtDate(r.last_payment) },
            {
              key: "act",
              label: "",
              render: (r) => (
                <Button size="sm" variant="outline" onClick={() => setSel(r.customer_id)}>
                  Statement
                </Button>
              ),
              value: () => "",
            },
          ]}
        />
      </Section>
      {sel && <Statement customer={(bal.data ?? []).find((c) => c.customer_id === sel)!} />}
    </div>
  );
}

function Statement({ customer }: { customer: JosCustomerBalance }) {
  const sales = useJosTable<Sale>("jos_sales", {
    select: "*, jos_sale_lines(*)",
    key: ["cust", customer.customer_id],
    filter: (q) => q.eq("customer_id", customer.customer_id).eq("status", "posted"),
  });
  const pays = useJosTable<Payment>("jos_payments", {
    key: ["cust", customer.customer_id],
    filter: (q) => q.eq("customer_id", customer.customer_id),
  });
  const rets = useJosTable<Record<string, unknown>>("jos_sales_returns", {
    select: "*, jos_sales!inner(customer_id)",
    key: ["cust", customer.customer_id],
    filter: (q) => q.eq("jos_sales.customer_id", customer.customer_id).is("refund_account", null),
  });
  const rows = useMemo(() => {
    const r: {
      date: string;
      at: string;
      ref: string;
      what: string;
      debit: number;
      credit: number;
    }[] = [];
    for (const s of sales.data ?? [])
      r.push({
        date: s.sale_date,
        at: s.created_at,
        ref: s.ref,
        what: "Sale",
        debit: Number(s.total),
        credit: 0,
      });
    for (const p of pays.data ?? []) {
      r.push({
        date: p.payment_date,
        at: p.created_at,
        ref: p.ref,
        what: `Payment (${p.method})`,
        debit: 0,
        credit: Number(p.amount),
      });
      if (p.status === "reversed")
        r.push({
          date: p.payment_date,
          at: p.created_at + "z",
          ref: p.ref,
          what: `Payment reversed: ${p.reversal_reason ?? ""}`,
          debit: Number(p.amount),
          credit: 0,
        });
    }
    for (const x of rets.data ?? [])
      r.push({
        date: x.return_date as string,
        at: x.created_at as string,
        ref: x.ref as string,
        what: "Return credit",
        debit: 0,
        credit: Number(x.total_credit),
      });
    r.sort((a, b) => (a.date === b.date ? a.at.localeCompare(b.at) : a.date.localeCompare(b.date)));
    let bal = Number(customer.opening_balance);
    return [
      { date: "", at: "", ref: "", what: "Opening balance", debit: 0, credit: 0, balance: bal },
      ...r.map((x) => ({ ...x, balance: (bal += x.debit - x.credit) })),
    ];
  }, [sales.data, pays.data, rets.data, customer.opening_balance]);
  return (
    <Section title={`Statement — ${customer.name} (${customer.code})`}>
      <JTable
        rows={rows}
        loading={sales.isLoading || pays.isLoading}
        exportTitle={`Statement ${customer.name}`}
        columns={[
          { key: "date", label: "Date", value: (r) => (r.date ? fmtDate(r.date) : "") },
          { key: "ref", label: "Reference" },
          { key: "what", label: "Details" },
          {
            key: "debit",
            label: "Debit",
            align: "right",
            value: (r) => (r.debit ? money(r.debit) : ""),
          },
          {
            key: "credit",
            label: "Credit",
            align: "right",
            value: (r) => (r.credit ? money(r.credit) : ""),
          },
          { key: "balance", label: "Balance", align: "right", value: (r) => money(r.balance) },
        ]}
      />
    </Section>
  );
}

// ---------------------------------------------------------------- dispatch
export function DispatchPage() {
  const access = useJosAccess();
  const name = useItemName();
  const pending = useSales(null, { status: "posted", dispatch: "pending" });
  const done = useJosTable<Record<string, unknown>>("jos_dispatches", {
    select: "*, jos_sales(ref, customer_name)",
    order: "created_at",
  });
  return (
    <div className="space-y-4">
      <Section title="Sold, not yet dispatched">
        <SalesTable
          rows={pending.data ?? []}
          loading={pending.isLoading}
          name={name}
          actions={(s) => (access.can("sales", true) ? <DispatchDialog sale={s} /> : null)}
        />
      </Section>
      <Section title="Dispatched">
        <JTable
          rows={done.data ?? []}
          loading={done.isLoading}
          exportTitle="Dispatches"
          columns={[
            { key: "ref", label: "Dispatch" },
            { key: "sale", label: "Sale", value: (r) => (r.jos_sales as { ref: string })?.ref },
            {
              key: "customer",
              label: "Customer",
              value: (r) => (r.jos_sales as { customer_name: string })?.customer_name,
            },
            {
              key: "dispatch_date",
              label: "Date",
              value: (r) => fmtDate(r.dispatch_date as string),
            },
            { key: "vehicle", label: "Vehicle" },
            { key: "driver", label: "Driver" },
            { key: "destination", label: "Destination" },
          ]}
        />
      </Section>
    </div>
  );
}

function DispatchDialog({ sale }: { sale: Sale }) {
  const [open, setOpen] = useState(false);
  const [f, setF] = useState({ date: today(), vehicle: "", driver: "", dest: "", note: "" });
  const go = useJosAction<Record<string, unknown>>("jos_dispatch_sale", "Dispatch recorded", () =>
    setOpen(false),
  );
  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm">Dispatch</Button>
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>
            Dispatch {sale.ref} — {sale.customer_name}
          </DialogTitle>
        </DialogHeader>
        <p className="text-sm text-muted-foreground">
          Stock already left the Store at the sale; this records the goods leaving.
        </p>
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Date">
            <DatePicker value={f.date} max={today()} onChange={(v) => setF({ ...f, date: v })} />
          </Field>
          <Field label="Vehicle">
            <Input value={f.vehicle} onChange={(e) => setF({ ...f, vehicle: e.target.value })} />
          </Field>
          <Field label="Driver">
            <Input value={f.driver} onChange={(e) => setF({ ...f, driver: e.target.value })} />
          </Field>
          <Field label="Destination">
            <Input value={f.dest} onChange={(e) => setF({ ...f, dest: e.target.value })} />
          </Field>
        </div>
        <Field label="Note">
          <Textarea value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} />
        </Field>
        <DialogFooter>
          <Button
            disabled={go.isPending}
            onClick={() =>
              go.mutate({
                _sale: sale.id,
                _date: f.date,
                _vehicle: f.vehicle || null,
                _driver: f.driver || null,
                _destination: f.dest || null,
                _note: f.note || null,
              })
            }
          >
            Record dispatch
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

// ---------------------------------------------------------------- returns
export function SalesReturnsPage() {
  const access = useJosAccess();
  const name = useItemName();
  const who = useJosNames();
  const sales = useSales({ from: daysAgo(90), to: today() }, { status: "posted" });
  const rets = useJosTable<Record<string, unknown>>("jos_sales_returns", {
    select: "*, jos_sales(ref, customer_name), jos_sales_return_lines(*)",
    order: "created_at",
  });
  const [saleId, setSaleId] = useState("");
  const sale = (sales.data ?? []).find((s) => s.id === saleId);
  return (
    <div className="space-y-4">
      {access.can("sales", true) && (
        <Section title="Record a customer return">
          <Field label="Sale (last 90 days)">
            <SimpleSelect
              value={saleId}
              onChange={setSaleId}
              options={(sales.data ?? []).map((s) => ({
                value: s.id,
                label: `${s.ref} · ${fmtDate(s.sale_date)} · ${s.customer_name} · ${money(s.total)}`,
              }))}
            />
          </Field>
          {sale && (
            <ReturnForm key={sale.id} sale={sale} name={name} onDone={() => setSaleId("")} />
          )}
        </Section>
      )}
      <Section title="Returns">
        <JTable
          rows={rets.data ?? []}
          loading={rets.isLoading}
          exportTitle="Sales returns"
          columns={[
            { key: "ref", label: "Reference" },
            { key: "return_date", label: "Date", value: (r) => fmtDate(r.return_date as string) },
            { key: "sale", label: "Sale", value: (r) => (r.jos_sales as { ref: string })?.ref },
            {
              key: "customer",
              label: "Customer",
              value: (r) => (r.jos_sales as { customer_name: string })?.customer_name,
            },
            {
              key: "items",
              label: "Items",
              value: (r) =>
                (r.jos_sales_return_lines as { item_id: string; qty: number }[])
                  .map((l) => `${name(l.item_id)} × ${num(l.qty)}`)
                  .join(", "),
            },
            {
              key: "total_credit",
              label: "Value",
              align: "right",
              value: (r) => money(r.total_credit as number),
            },
            {
              key: "refund",
              label: "Settled as",
              value: (r) => (r.refund_account ? `Refund (${r.refund_account})` : "Account credit"),
            },
            { key: "reason", label: "Reason" },
            { key: "by", label: "By", value: (r) => who(r.created_by as string) },
          ]}
        />
      </Section>
    </div>
  );
}

function ReturnForm({
  sale,
  name,
  onDone,
}: {
  sale: Sale;
  name: (id: string) => string;
  onDone: () => void;
}) {
  // Line table has no factory_id: read it by this sale's lines (RLS follows the header).
  const lineIds = sale.jos_sale_lines.map((l) => l.id);
  const done = useQuery({
    queryKey: ["jos", "return-lines", sale.id],
    queryFn: async () => {
      const { data, error } = await josDb
        .from("jos_sales_return_lines")
        .select("sale_line_id, qty")
        .in("sale_line_id", lineIds);
      if (error) throw error;
      return (data ?? []) as { sale_line_id: string; qty: number }[];
    },
  });
  const [qty, setQty] = useState<Record<string, string>>({});
  const [reason, setReason] = useState("");
  const [date, setDate] = useState(today());
  const [refund, setRefund] = useState(sale.customer_id ? "credit" : "cash");
  const ret = useJosAction<Record<string, unknown>>(
    "jos_sales_return",
    "Return posted; goods back in the Store",
    onDone,
  );
  const already = (lineId: string) =>
    (done.data ?? [])
      .filter((d) => d.sale_line_id === lineId)
      .reduce((n, d) => n + Number(d.qty), 0);
  return (
    <div className="mt-3 space-y-3">
      {sale.jos_sale_lines.map((l) => (
        <Field
          key={l.id}
          label={`${name(l.item_id)} — sold ${num(l.qty)}, returned ${num(already(l.id))}`}
        >
          <Input
            type="number"
            min={0}
            max={l.qty - already(l.id)}
            value={qty[l.id] ?? ""}
            onChange={(e) => setQty({ ...qty, [l.id]: e.target.value })}
          />
        </Field>
      ))}
      <div className="grid gap-3 sm:grid-cols-3">
        <Field label="Date">
          <DatePicker value={date} max={today()} onChange={setDate} />
        </Field>
        <Field label="Settle as">
          <SimpleSelect
            value={refund}
            onChange={setRefund}
            options={[
              ...(sale.customer_id
                ? [{ value: "credit", label: "Credit the customer's account" }]
                : []),
              { value: "cash", label: "Refund in cash" },
              { value: "bank", label: "Refund by bank" },
            ]}
          />
        </Field>
        <Field label="Reason">
          <Input value={reason} onChange={(e) => setReason(e.target.value)} />
        </Field>
      </div>
      <Button
        disabled={!reason.trim() || !Object.values(qty).some((q) => Number(q) > 0) || ret.isPending}
        onClick={() =>
          ret.mutate({
            _sale: sale.id,
            _date: date,
            _reason: reason,
            _lines: Object.entries(qty)
              .filter(([, q]) => Number(q) > 0)
              .map(([id, q]) => ({ sale_line_id: id, qty: Number(q) })),
            _refund_account: refund === "credit" ? null : refund,
          })
        }
      >
        Post return
      </Button>
    </div>
  );
}

// ---------------------------------------------------------------- payments
export function PaymentRecordsPage() {
  const { data: factoryId } = useJosFactoryId();
  const access = useJosAccess();
  const bal = useJosCustomerBalances();
  const open = useSales(null, { status: "posted" });
  const [range, setRange] = useState({ from: daysAgo(7), to: today() });
  const pays = usePayments(range);
  const who = useJosNames();
  const [f, setF] = useState({
    date: today(),
    customer: "",
    sale: "all",
    amount: "",
    method: "cash",
    account: "cash",
    refNo: "",
    note: "",
  });
  const pay = useJosAction<Record<string, unknown>>("jos_record_payment", "Payment recorded", () =>
    setF({ ...f, amount: "", refNo: "", note: "" }),
  );
  const custSales = (open.data ?? []).filter((s) => s.customer_id === f.customer);
  const canPost = access.can("sales", true) || access.can("accounting", true);
  return (
    <div className="space-y-4">
      {canPost && (
        <Section title="Record a payment">
          <div className="grid gap-3 sm:grid-cols-4">
            <Field label="Date">
              <DatePicker value={f.date} max={today()} onChange={(v) => setF({ ...f, date: v })} />
            </Field>
            <Field label="Customer">
              <SimpleSelect
                value={f.customer}
                onChange={(v) => setF({ ...f, customer: v, sale: "all" })}
                options={(bal.data ?? [])
                  .filter((c) => Number(c.balance) > 0)
                  .map((c) => ({
                    value: c.customer_id,
                    label: `${c.name} — owes ${money(c.balance)}`,
                  }))}
              />
            </Field>
            <Field label="Against">
              <SimpleSelect
                value={f.sale}
                onChange={(v) => setF({ ...f, sale: v })}
                options={[
                  { value: "all", label: "Account (no specific sale)" },
                  ...custSales.map((s) => ({
                    value: s.id,
                    label: `${s.ref} · ${fmtDate(s.sale_date)} · ${money(s.total)}`,
                  })),
                ]}
              />
            </Field>
            <Field label="Amount (₦)">
              <Input
                type="number"
                min={0}
                value={f.amount}
                onChange={(e) => setF({ ...f, amount: e.target.value })}
              />
            </Field>
            <Field label="Method">
              <SimpleSelect
                value={f.method}
                onChange={(v) => setF({ ...f, method: v, account: v === "cash" ? "cash" : "bank" })}
                options={METHODS}
              />
            </Field>
            <Field label="Paid into">
              <SimpleSelect
                value={f.account}
                onChange={(v) => setF({ ...f, account: v })}
                options={ACCOUNTS}
              />
            </Field>
            <Field label="Reference no.">
              <Input value={f.refNo} onChange={(e) => setF({ ...f, refNo: e.target.value })} />
            </Field>
            <Field label="Note">
              <Input value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} />
            </Field>
          </div>
          <Button
            className="mt-3"
            disabled={!f.customer || !(Number(f.amount) > 0) || pay.isPending}
            onClick={() =>
              pay.mutate({
                _factory: factoryId,
                _date: f.date,
                _customer: f.customer,
                _sale: f.sale === "all" ? null : f.sale,
                _amount: Number(f.amount),
                _method: f.method,
                _account: f.account,
                _reference_no: f.refNo || null,
                _note: f.note || null,
              })
            }
          >
            Record payment
          </Button>
        </Section>
      )}
      <Section
        title="Payments"
        actions={
          <DateRange
            from={range.from}
            to={range.to}
            onChange={(from, to) => setRange({ from, to })}
          />
        }
      >
        <PaymentsTable rows={pays.data ?? []} loading={pays.isLoading} who={who} />
      </Section>
    </div>
  );
}

export function PaymentsTable({
  rows,
  loading,
  who,
  actions,
}: {
  rows: Payment[];
  loading?: boolean;
  who: (id: string | null) => string;
  actions?: (p: Payment) => ReactNode;
}) {
  return (
    <JTable
      rows={rows}
      loading={loading}
      exportTitle="Payments"
      rowKey={(r) => r.id}
      columns={[
        { key: "ref", label: "Reference" },
        { key: "payment_date", label: "Date", value: (r) => fmtDate(r.payment_date) },
        { key: "payer_name", label: "From" },
        { key: "amount", label: "Amount", align: "right", value: (r) => money(r.amount) },
        { key: "method", label: "Method" },
        { key: "account", label: "Into" },
        { key: "reference_no", label: "Ref no." },
        {
          key: "status",
          label: "Status",
          render: (r) => <StatusBadge status={r.status} />,
          value: (r) => r.status,
        },
        { key: "by", label: "Received by", value: (r) => who(r.received_by) },
        { key: "created_at", label: "Posted", value: (r) => fmtDateTime(r.created_at) },
        ...(actions ? [{ key: "act", label: "", render: actions, value: () => "" }] : []),
      ]}
    />
  );
}

// ---------------------------------------------------------------- daily closing
export function DailyClosingPage() {
  const { data: factoryId } = useJosFactoryId();
  const access = useJosAccess();
  const who = useJosNames();
  const [date, setDate] = useState(today());
  const [counted, setCounted] = useState("");
  const [note, setNote] = useState("");
  const sales = useSales({ from: date, to: date }, { status: "posted" });
  const pays = usePayments({ from: date, to: date });
  const closings = useJosTable<Record<string, unknown>>("jos_daily_closings", {
    order: "closing_date",
  });
  const live = (pays.data ?? []).filter((p) => p.status !== "reversed");
  const cash = live.filter((p) => p.method === "cash").reduce((n, p) => n + Number(p.amount), 0);
  const other = live.filter((p) => p.method !== "cash").reduce((n, p) => n + Number(p.amount), 0);
  const total = (sales.data ?? []).reduce((n, s) => n + Number(s.total), 0);
  const closed = (closings.data ?? []).some((c) => c.closing_date === date);
  const close = useJosAction<Record<string, unknown>>("jos_close_sales_day", "Day closed", () => {
    setCounted("");
    setNote("");
  });
  return (
    <div className="space-y-4">
      <Section
        title="Close a day"
        actions={<DatePicker value={date} max={today()} onChange={setDate} className="w-[160px]" />}
      >
        <div className="grid gap-3 text-sm sm:grid-cols-4">
          <div>
            Sales: <b>{sales.data?.length ?? 0}</b> · {money(total)}
          </div>
          <div>
            Cash received: <b>{money(cash)}</b>
          </div>
          <div>
            Transfer / POS / cheque: <b>{money(other)}</b>
          </div>
          <div>
            On credit: <b>{money(Math.max(0, total - cash - other))}</b>
          </div>
        </div>
        {closed ? (
          <p className="mt-3 text-sm text-muted-foreground">This day is closed.</p>
        ) : access.can("sales", true) ? (
          <div className="mt-3 grid gap-3 sm:grid-cols-3">
            <Field label="Cash counted (₦)">
              <Input
                type="number"
                min={0}
                value={counted}
                onChange={(e) => setCounted(e.target.value)}
              />
            </Field>
            <Field label="Note">
              <Input value={note} onChange={(e) => setNote(e.target.value)} />
            </Field>
            <div className="flex items-end">
              <Button
                disabled={counted === "" || close.isPending}
                onClick={() =>
                  close.mutate({
                    _factory: factoryId,
                    _date: date,
                    _cash_counted: Number(counted),
                    _note: note || null,
                  })
                }
              >
                Close day (variance {money(Number(counted || 0) - cash)})
              </Button>
            </div>
          </div>
        ) : null}
      </Section>
      <Section title="Closed days">
        <JTable
          rows={closings.data ?? []}
          loading={closings.isLoading}
          exportTitle="Daily sales closings"
          columns={[
            { key: "closing_date", label: "Date", value: (r) => fmtDate(r.closing_date as string) },
            { key: "sales_count", label: "Sales", align: "right" },
            {
              key: "sales_total",
              label: "Sales total",
              align: "right",
              value: (r) => money(r.sales_total as number),
            },
            {
              key: "cash_received",
              label: "Cash received",
              align: "right",
              value: (r) => money(r.cash_received as number),
            },
            {
              key: "other_received",
              label: "Other received",
              align: "right",
              value: (r) => money(r.other_received as number),
            },
            {
              key: "cash_counted",
              label: "Cash counted",
              align: "right",
              value: (r) => money(r.cash_counted as number),
            },
            {
              key: "variance",
              label: "Variance",
              align: "right",
              value: (r) => money(r.variance as number),
            },
            { key: "note", label: "Note" },
            { key: "by", label: "Closed by", value: (r) => who(r.closed_by as string) },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- reports
const isoWeek = (d: string) => {
  const t = new Date(d + "T00:00:00");
  const day = (t.getDay() + 6) % 7;
  t.setDate(t.getDate() - day);
  return lagosDay(t);
};

export function SalesReportsPage() {
  const [range, setRange] = useState({ from: monthStart(), to: today() });
  const [group, setGroup] = useState("day");
  const sales = useSales(range, { status: "posted" });
  const pays = usePayments(range);
  const name = useItemName();
  const bucket = (d: string) =>
    group === "day" ? d : group === "week" ? isoWeek(d) : d.slice(0, 7);
  const byPeriod = useMemo(() => {
    const m = new Map<string, { period: string; count: number; total: number; received: number }>();
    const get = (k: string) => m.get(k) ?? { period: k, count: 0, total: 0, received: 0 };
    for (const s of sales.data ?? []) {
      const x = get(bucket(s.sale_date));
      x.count++;
      x.total += Number(s.total);
      m.set(x.period, x);
    }
    for (const p of pays.data ?? []) {
      if (p.status === "reversed") continue;
      const x = get(bucket(p.payment_date));
      x.received += Number(p.amount);
      m.set(x.period, x);
    }
    return [...m.values()].sort((a, b) => b.period.localeCompare(a.period));
    // eslint-disable-next-line react-hooks/exhaustive-deps -- bucket depends on group only
  }, [sales.data, pays.data, group]);
  const byProduct = useMemo(() => {
    const m = new Map<string, { item: string; qty: number; value: number }>();
    for (const s of sales.data ?? [])
      for (const l of s.jos_sale_lines) {
        const x = m.get(l.item_id) ?? { item: l.item_id, qty: 0, value: 0 };
        x.qty += Number(l.qty);
        x.value += Number(l.line_total);
        m.set(l.item_id, x);
      }
    return [...m.values()].sort((a, b) => b.value - a.value);
  }, [sales.data]);
  return (
    <div className="space-y-4">
      <div className="flex flex-wrap justify-end gap-2">
        <DateRange
          from={range.from}
          to={range.to}
          onChange={(from, to) => setRange({ from, to })}
        />
        <SimpleSelect
          className="w-[130px]"
          value={group}
          onChange={setGroup}
          options={[
            { value: "day", label: "Daily" },
            { value: "week", label: "Weekly" },
            { value: "month", label: "Monthly" },
          ]}
        />
      </div>
      <Section title="Sales by period">
        <JTable
          rows={byPeriod}
          loading={sales.isLoading}
          exportTitle={`Sales report (${group}) ${range.from} to ${range.to}`}
          columns={[
            {
              key: "period",
              label: group === "week" ? "Week starting" : group === "month" ? "Month" : "Date",
            },
            { key: "count", label: "Sales", align: "right" },
            { key: "total", label: "Sales value", align: "right", value: (r) => money(r.total) },
            { key: "received", label: "Received", align: "right", value: (r) => money(r.received) },
          ]}
        />
      </Section>
      <Section title="Sales by product (before discounts)">
        <JTable
          rows={byProduct}
          loading={sales.isLoading}
          exportTitle={`Sales by product ${range.from} to ${range.to}`}
          columns={[
            { key: "item", label: "Product", value: (r) => name(r.item) },
            { key: "qty", label: "Quantity", align: "right", value: (r) => num(r.qty) },
            { key: "value", label: "Value", align: "right", value: (r) => money(r.value) },
          ]}
        />
      </Section>
    </div>
  );
}
