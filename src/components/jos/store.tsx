import { useMemo, useState } from "react";
import {
  Boxes,
  Package,
  PackageCheck,
  ClipboardList,
  AlertTriangle,
  Plus,
  Pencil,
} from "lucide-react";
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
  useJosAccess,
  useJosAction,
  useJosFactoryId,
  useJosNames,
  useJosRpc,
  useJosStock,
  useJosTable,
  today,
  daysAgo,
  monthStart,
  type JosItem,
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
  shiftLabel,
  type Line,
} from "./kit";

type Req = {
  id: string;
  ref: string;
  request_date: string;
  shift: string;
  purpose: string | null;
  status: string;
  requested_by: string;
  decided_by: string | null;
  decision_note: string | null;
  issue_ref: string | null;
  issued_at: string | null;
  jos_material_request_lines: {
    id: string;
    item_id: string;
    qty_requested: number;
    qty_approved: number | null;
    qty_issued: number | null;
  }[];
};

export type Run = {
  id: string;
  ref: string;
  production_date: string;
  shift: string;
  item_id: string;
  good_qty: number;
  damaged_qty: number;
  loss_qty: number;
  damage_reason: string | null;
  note: string | null;
  status: string;
  transferred_qty: number;
  created_by: string;
  verified_by: string | null;
  verify_note: string | null;
  created_at: string;
  jos_production_consumption: { id: string; item_id: string; qty: number }[];
};

export function useItemName() {
  const stock = useJosStock();
  const map = new Map((stock.data ?? []).map((i) => [i.item_id, i]));
  return (id: string) => map.get(id)?.name ?? "—";
}

const KIND_LABEL = { raw: "Raw material", packaging: "Packaging", finished: "Finished good" };

// ---------------------------------------------------------------- dashboard
export function StoreDashboard() {
  const stock = useJosStock();
  const items = stock.data ?? [];
  const sum = (k: JosItem["kind"]) =>
    items.filter((i) => i.kind === k).reduce((n, i) => n + i.store_qty * i.unit_cost, 0);
  const qty = (k: JosItem["kind"]) =>
    items.filter((i) => i.kind === k).reduce((n, i) => n + i.store_qty, 0);
  const low = items.filter(
    (i) => i.active && i.reorder_level > 0 && i.store_qty <= i.reorder_level,
  );
  const reqs = useJosTable<Req>("jos_material_requests", {
    select: "*, jos_material_request_lines(*)",
    filter: (q) => q.in("status", ["pending", "approved"]),
    order: "created_at",
    key: ["open"],
  });
  const moves = useJosTable<Record<string, unknown>>("jos_stock_movements", {
    order: "created_at",
    limit: 15,
    key: ["recent"],
  });
  const name = useItemName();
  return (
    <div className="space-y-4">
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <KPI icon={Boxes} label="Raw materials" value={num(qty("raw"))} hint={money(sum("raw"))} />
        <KPI
          icon={Package}
          label="Packaging"
          value={num(qty("packaging"))}
          hint={money(sum("packaging"))}
        />
        <KPI
          icon={PackageCheck}
          label="Finished goods in Store"
          value={num(qty("finished"))}
          tone="success"
        />
        <KPI
          icon={ClipboardList}
          label="Requests waiting"
          value={String(reqs.data?.length ?? 0)}
          hint="pending approval or issue"
          tone="warning"
        />
      </div>
      <VerifyProduction />
      <Section title="Low stock (at or below reorder level)">
        <JTable
          rows={low}
          empty="No item is at its reorder level."
          columns={[
            { key: "name", label: "Item" },
            { key: "kind", label: "Type", value: (r) => KIND_LABEL[r.kind] },
            { key: "store_qty", label: "In Store", align: "right", value: (r) => num(r.store_qty) },
            {
              key: "reorder_level",
              label: "Reorder at",
              align: "right",
              value: (r) => num(r.reorder_level),
            },
          ]}
          rowKey={(r) => r.item_id}
        />
      </Section>
      <Section title="Recent stock movements">
        <JTable
          rows={moves.data ?? []}
          loading={moves.isLoading}
          columns={[
            { key: "created_at", label: "When", value: (r) => fmtDateTime(r.created_at as string) },
            { key: "ref", label: "Reference" },
            { key: "item", label: "Item", value: (r) => name(r.item_id as string) },
            { key: "location", label: "Location" },
            { key: "movement_type", label: "Type" },
            { key: "qty", label: "Qty", align: "right", value: (r) => num(r.qty as number) },
          ]}
        />
      </Section>
    </div>
  );
}

// Store verifies production records before the goods count (shown on the
// Store dashboard; Chairman/Admin too).
export function VerifyProduction() {
  const access = useJosAccess();
  const name = useItemName();
  const who = useJosNames();
  const runs = useJosTable<Run>("jos_production_runs", {
    select: "*, jos_production_consumption(*)",
    filter: (q) => q.eq("status", "submitted"),
    order: "created_at",
    key: ["submitted"],
  });
  const verify = useJosAction<Record<string, unknown>>(
    "jos_verify_production",
    "Production record updated",
  );
  const canVerify = access.isAdmin || access.can("store", true);
  return (
    <Section title="Production records waiting for verification">
      <JTable
        rows={runs.data ?? []}
        loading={runs.isLoading}
        empty="Nothing waiting."
        rowKey={(r) => r.id}
        columns={[
          { key: "ref", label: "Reference" },
          {
            key: "production_date",
            label: "Date",
            value: (r) => `${fmtDate(r.production_date)} · ${shiftLabel(r.shift)}`,
          },
          { key: "item", label: "Product", value: (r) => name(r.item_id) },
          { key: "good_qty", label: "Good", align: "right", value: (r) => num(r.good_qty) },
          {
            key: "damaged_qty",
            label: "Damaged",
            align: "right",
            value: (r) => num(r.damaged_qty),
          },
          { key: "loss_qty", label: "Loss", align: "right", value: (r) => num(r.loss_qty) },
          {
            key: "materials",
            label: "Materials used",
            value: (r) =>
              r.jos_production_consumption
                .map((c) => `${name(c.item_id)} × ${num(c.qty)}`)
                .join(", "),
          },
          { key: "by", label: "By", value: (r) => who(r.created_by) },
          {
            key: "act",
            label: "",
            render: (r) =>
              canVerify ? (
                <div className="flex gap-1">
                  <ReasonButton
                    label="Verify"
                    variant="default"
                    required={false}
                    title={`Verify ${r.ref}: ${num(r.good_qty)} good`}
                    onConfirm={(note) => verify.mutate({ _run: r.id, _approve: true, _note: note })}
                  />
                  <ReasonButton
                    label="Reject"
                    variant="destructive"
                    title={`Reject ${r.ref}`}
                    onConfirm={(note) =>
                      verify.mutate({ _run: r.id, _approve: false, _note: note })
                    }
                  />
                </div>
              ) : null,
          },
        ]}
      />
    </Section>
  );
}

// ---------------------------------------------------------------- items
export function ItemsPage({ kind }: { kind: JosItem["kind"] }) {
  const stock = useJosStock();
  const access = useJosAccess();
  const rows = (stock.data ?? []).filter((i) => i.kind === kind);
  const total = rows.reduce((n, i) => n + i.store_qty * i.unit_cost, 0);
  return (
    <Section
      title={`${rows.length} item(s) · value in Store ${money(total)}`}
      actions={access.can("store", true) ? <ItemDialog kind={kind} /> : undefined}
    >
      <JTable
        rows={rows}
        loading={stock.isLoading}
        exportTitle={`${KIND_LABEL[kind]} stock`}
        rowKey={(r) => r.item_id}
        empty="No items yet. Add one, then receive stock or enter an opening balance (Stock Adjustments)."
        columns={[
          { key: "name", label: "Item" },
          { key: "unit", label: "Unit" },
          { key: "store_qty", label: "In Store", align: "right", value: (r) => num(r.store_qty) },
          {
            key: "production_qty",
            label: kind === "finished" ? "In production hall" : "With Production",
            align: "right",
            value: (r) => num(r.production_qty),
          },
          {
            key: "unit_cost",
            label: "Unit cost",
            align: "right",
            value: (r) => money(r.unit_cost),
          },
          ...(kind === "finished"
            ? [
                {
                  key: "selling_price",
                  label: "Selling price",
                  align: "right" as const,
                  value: (r: JosItem) => money(r.selling_price),
                },
              ]
            : []),
          {
            key: "value",
            label: "Store value",
            align: "right",
            value: (r) => money(r.store_qty * r.unit_cost),
          },
          {
            key: "reorder_level",
            label: "Reorder at",
            align: "right",
            value: (r) => num(r.reorder_level),
          },
          { key: "active", label: "Status", value: (r) => (r.active ? "Active" : "Inactive") },
          {
            key: "edit",
            label: "",
            render: (r) => (access.can("store", true) ? <ItemDialog kind={kind} item={r} /> : null),
          },
        ]}
      />
    </Section>
  );
}

function ItemDialog({ kind, item }: { kind: JosItem["kind"]; item?: JosItem }) {
  const { data: factoryId } = useJosFactoryId();
  const [open, setOpen] = useState(false);
  const [f, setF] = useState({
    name: item?.name ?? "",
    unit: item?.unit ?? (kind === "finished" ? "Pack" : "Piece"),
    unit_cost: String(item?.unit_cost ?? ""),
    selling_price: String(item?.selling_price ?? ""),
    reorder_level: String(item?.reorder_level ?? ""),
    active: item?.active ?? true,
  });
  const save = useJosAction<Record<string, unknown>>(
    "jos_save_item",
    item ? "Item updated" : "Item added",
    () => setOpen(false),
  );
  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        {item ? (
          <Button size="icon" variant="ghost">
            <Pencil className="h-4 w-4" />
          </Button>
        ) : (
          <Button size="sm">
            <Plus className="mr-1 h-4 w-4" /> Add item
          </Button>
        )}
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>
            {item ? `Edit ${item.name}` : `New ${KIND_LABEL[kind].toLowerCase()}`}
          </DialogTitle>
        </DialogHeader>
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Name">
            <Input value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} />
          </Field>
          <Field label="Unit">
            <Input value={f.unit} onChange={(e) => setF({ ...f, unit: e.target.value })} />
          </Field>
          <Field label="Unit cost">
            <Input
              type="number"
              min={0}
              value={f.unit_cost}
              onChange={(e) => setF({ ...f, unit_cost: e.target.value })}
            />
          </Field>
          {kind === "finished" && (
            <Field label="Selling price">
              <Input
                type="number"
                min={0}
                value={f.selling_price}
                onChange={(e) => setF({ ...f, selling_price: e.target.value })}
              />
            </Field>
          )}
          <Field label="Reorder level">
            <Input
              type="number"
              min={0}
              value={f.reorder_level}
              onChange={(e) => setF({ ...f, reorder_level: e.target.value })}
            />
          </Field>
          {item && (
            <label className="flex items-center gap-2 text-sm">
              <Checkbox
                checked={f.active}
                onCheckedChange={(v) => setF({ ...f, active: v === true })}
              />{" "}
              Active
            </label>
          )}
        </div>
        <DialogFooter>
          <Button
            disabled={!f.name.trim() || save.isPending}
            onClick={() =>
              save.mutate({
                _factory: factoryId,
                _id: item?.item_id ?? null,
                _kind: kind,
                _name: f.name,
                _unit: f.unit,
                _unit_cost: Number(f.unit_cost || 0),
                _selling_price: Number(f.selling_price || 0),
                _reorder_level: Number(f.reorder_level || 0),
                _active: f.active,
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

// ---------------------------------------------------------------- receiving
type Receipt = {
  id: string;
  ref: string;
  receipt_date: string;
  supplier: string;
  invoice_no: string | null;
  total_value: number;
  created_by: string;
  jos_receipt_lines: { item_id: string; qty: number; unit_cost: number }[];
};

export function ReceivingPage() {
  const { data: factoryId } = useJosFactoryId();
  const access = useJosAccess();
  const stock = useJosStock();
  const name = useItemName();
  const who = useJosNames();
  const materials = (stock.data ?? []).filter((i) => i.kind !== "finished");
  const [date, setDate] = useState(today());
  const [supplier, setSupplier] = useState("");
  const [invoice, setInvoice] = useState("");
  const [note, setNote] = useState("");
  const [lines, setLines] = useState<Line[]>([emptyLine()]);
  const [range, setRange] = useState({ from: daysAgo(30), to: today() });
  const receipts = useJosTable<Receipt>("jos_receipts", {
    select: "*, jos_receipt_lines(*)",
    filter: (q) => q.gte("receipt_date", range.from).lte("receipt_date", range.to),
    order: "created_at",
    key: [range],
  });
  const receive = useJosAction<Record<string, unknown>>(
    "jos_receive_stock",
    "Stock received",
    () => {
      setSupplier("");
      setInvoice("");
      setNote("");
      setLines([emptyLine()]);
    },
  );
  const payload = linesPayload(lines, "unit_cost");
  return (
    <div className="space-y-4">
      {access.can("store", true) && (
        <Section title="Receive from supplier">
          <div className="grid gap-3 sm:grid-cols-3">
            <Field label="Date">
              <DatePicker value={date} max={today()} onChange={setDate} />
            </Field>
            <Field label="Supplier">
              <Input value={supplier} onChange={(e) => setSupplier(e.target.value)} />
            </Field>
            <Field label="Supplier invoice / waybill no.">
              <Input value={invoice} onChange={(e) => setInvoice(e.target.value)} />
            </Field>
          </div>
          <div className="mt-3">
            <LinesEditor items={materials} lines={lines} setLines={setLines} price="cost" />
          </div>
          <div className="mt-3">
            <Field label="Note">
              <Textarea value={note} onChange={(e) => setNote(e.target.value)} />
            </Field>
          </div>
          <Button
            className="mt-3"
            disabled={!supplier.trim() || payload.length === 0 || receive.isPending}
            onClick={() =>
              receive.mutate({
                _factory: factoryId,
                _date: date,
                _supplier: supplier,
                _invoice_no: invoice || null,
                _note: note || null,
                _lines: payload,
              })
            }
          >
            Post receipt
          </Button>
        </Section>
      )}
      <Section
        title="Receipts"
        actions={
          <DateRange
            from={range.from}
            to={range.to}
            onChange={(from, to) => setRange({ from, to })}
          />
        }
      >
        <JTable
          rows={receipts.data ?? []}
          loading={receipts.isLoading}
          exportTitle="Stock receipts"
          rowKey={(r) => r.id}
          columns={[
            { key: "ref", label: "Reference" },
            { key: "receipt_date", label: "Date", value: (r) => fmtDate(r.receipt_date) },
            { key: "supplier", label: "Supplier" },
            { key: "invoice_no", label: "Invoice" },
            {
              key: "items",
              label: "Items",
              value: (r) =>
                r.jos_receipt_lines.map((l) => `${name(l.item_id)} × ${num(l.qty)}`).join(", "),
            },
            {
              key: "total_value",
              label: "Value",
              align: "right",
              value: (r) => money(r.total_value),
            },
            { key: "by", label: "By", value: (r) => who(r.created_by) },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- requests / issuing
function useRequests(statuses: string[], key: string) {
  return useJosTable<Req>("jos_material_requests", {
    select: "*, jos_material_request_lines(*)",
    filter: (q) => q.in("status", statuses),
    order: "created_at",
    key: [key],
  });
}

export function RequestsPage() {
  const access = useJosAccess();
  const name = useItemName();
  const who = useJosNames();
  const stock = useJosStock();
  const inStore = new Map((stock.data ?? []).map((i) => [i.item_id, i.store_qty]));
  const pending = useRequests(["pending"], "pending");
  const decided = useRequests(["approved", "rejected", "issued"], "decided");
  const decide = useJosAction<Record<string, unknown>>("jos_decide_request", "Request updated");
  const canDecide = access.can("store", true);
  return (
    <div className="space-y-4">
      <Section title="Waiting for the Store">
        <JTable
          rows={pending.data ?? []}
          loading={pending.isLoading}
          empty="No pending requests."
          rowKey={(r) => r.id}
          columns={[
            { key: "ref", label: "Reference" },
            {
              key: "request_date",
              label: "Date",
              value: (r) => `${fmtDate(r.request_date)} · ${shiftLabel(r.shift)}`,
            },
            { key: "purpose", label: "Purpose" },
            {
              key: "lines",
              label: "Materials (in Store)",
              value: (r) =>
                r.jos_material_request_lines
                  .map(
                    (l) =>
                      `${name(l.item_id)} × ${num(l.qty_requested)} (${num(inStore.get(l.item_id) ?? 0)})`,
                  )
                  .join(", "),
            },
            { key: "by", label: "Requested by", value: (r) => who(r.requested_by) },
            {
              key: "act",
              label: "",
              render: (r) =>
                canDecide ? (
                  <div className="flex gap-1">
                    <ApproveDialog
                      req={r}
                      name={name}
                      onApprove={(lines, note) =>
                        decide.mutate({
                          _request: r.id,
                          _approve: true,
                          _note: note || null,
                          _lines: lines,
                        })
                      }
                    />
                    <ReasonButton
                      label="Reject"
                      variant="destructive"
                      title={`Reject ${r.ref}`}
                      onConfirm={(note) =>
                        decide.mutate({ _request: r.id, _approve: false, _note: note })
                      }
                    />
                  </div>
                ) : null,
            },
          ]}
        />
      </Section>
      <Section title="Decided requests">
        <JTable
          rows={decided.data ?? []}
          loading={decided.isLoading}
          exportTitle="Material requests"
          rowKey={(r) => r.id}
          columns={[
            { key: "ref", label: "Reference" },
            { key: "request_date", label: "Date", value: (r) => fmtDate(r.request_date) },
            {
              key: "lines",
              label: "Requested → approved",
              value: (r) =>
                r.jos_material_request_lines
                  .map(
                    (l) =>
                      `${name(l.item_id)} ${num(l.qty_requested)} → ${num(l.qty_approved ?? 0)}`,
                  )
                  .join(", "),
            },
            {
              key: "status",
              label: "Status",
              render: (r) => <StatusBadge status={r.status} />,
              value: (r) => r.status,
            },
            { key: "decision_note", label: "Note" },
            { key: "by", label: "Decided by", value: (r) => who(r.decided_by) },
          ]}
        />
      </Section>
    </div>
  );
}

function ApproveDialog({
  req,
  name,
  onApprove,
}: {
  req: Req;
  name: (id: string) => string;
  onApprove: (lines: { line_id: string; qty: number }[], note: string) => void;
}) {
  const [open, setOpen] = useState(false);
  const [qty, setQty] = useState<Record<string, string>>({});
  const [note, setNote] = useState("");
  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm">Approve</Button>
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Approve {req.ref}</DialogTitle>
        </DialogHeader>
        <p className="text-sm text-muted-foreground">
          Lower a quantity to approve less than requested.
        </p>
        {req.jos_material_request_lines.map((l) => (
          <Field key={l.id} label={`${name(l.item_id)} (requested ${num(l.qty_requested)})`}>
            <Input
              type="number"
              min={0}
              max={l.qty_requested}
              value={qty[l.id] ?? String(l.qty_requested)}
              onChange={(e) => setQty({ ...qty, [l.id]: e.target.value })}
            />
          </Field>
        ))}
        <Field label="Note (optional)">
          <Textarea value={note} onChange={(e) => setNote(e.target.value)} />
        </Field>
        <DialogFooter>
          <Button
            onClick={() => {
              onApprove(
                req.jos_material_request_lines.map((l) => ({
                  line_id: l.id,
                  qty: Number(qty[l.id] ?? l.qty_requested),
                })),
                note,
              );
              setOpen(false);
            }}
          >
            Approve
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

export function IssuingPage() {
  const access = useJosAccess();
  const name = useItemName();
  const who = useJosNames();
  const approved = useRequests(["approved"], "approved");
  const issued = useRequests(["issued"], "issued");
  const issue = useJosAction<Record<string, unknown>>(
    "jos_issue_request",
    "Materials issued to Production",
  );
  return (
    <div className="space-y-4">
      <Section title="Approved — ready to issue">
        <JTable
          rows={approved.data ?? []}
          loading={approved.isLoading}
          empty="Nothing approved and waiting. Approve requests on Material Requests."
          rowKey={(r) => r.id}
          columns={[
            { key: "ref", label: "Request" },
            {
              key: "request_date",
              label: "Date",
              value: (r) => `${fmtDate(r.request_date)} · ${shiftLabel(r.shift)}`,
            },
            {
              key: "lines",
              label: "To issue",
              value: (r) =>
                r.jos_material_request_lines
                  .filter((l) => (l.qty_approved ?? 0) > 0)
                  .map((l) => `${name(l.item_id)} × ${num(l.qty_approved ?? 0)}`)
                  .join(", "),
            },
            {
              key: "act",
              label: "",
              render: (r) =>
                access.can("store", true) ? (
                  <Button
                    size="sm"
                    disabled={issue.isPending}
                    onClick={() => issue.mutate({ _request: r.id })}
                  >
                    Issue
                  </Button>
                ) : null,
            },
          ]}
        />
      </Section>
      <Section title="Issued to Production">
        <JTable
          rows={issued.data ?? []}
          loading={issued.isLoading}
          exportTitle="Materials issued"
          rowKey={(r) => r.id}
          columns={[
            { key: "issue_ref", label: "Issue ref" },
            { key: "ref", label: "Request" },
            { key: "issued_at", label: "Issued", value: (r) => fmtDateTime(r.issued_at) },
            {
              key: "lines",
              label: "Issued",
              value: (r) =>
                r.jos_material_request_lines
                  .filter((l) => (l.qty_issued ?? 0) > 0)
                  .map((l) => `${name(l.item_id)} × ${num(l.qty_issued ?? 0)}`)
                  .join(", "),
            },
            { key: "by", label: "Requested by", value: (r) => who(r.requested_by) },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- returns (Production -> Store)
export function MaterialReturnsPage({ dept }: { dept: "store" | "production" }) {
  const { data: factoryId } = useJosFactoryId();
  const access = useJosAccess();
  const stock = useJosStock();
  const name = useItemName();
  const who = useJosNames();
  const inHall = (stock.data ?? []).filter((i) => i.kind !== "finished" && i.production_qty > 0);
  const [f, setF] = useState({ date: today(), item: "", qty: "", reason: "" });
  const rows = useJosTable<Record<string, unknown>>("jos_material_returns", {
    order: "created_at",
  });
  const ret = useJosAction<Record<string, unknown>>(
    "jos_return_materials",
    "Returned to the Store",
    () => setF({ ...f, item: "", qty: "", reason: "" }),
  );
  const canPost = access.can(dept, true);
  return (
    <div className="space-y-4">
      {canPost && (
        <Section title="Return unused materials to the Store">
          <div className="grid gap-3 sm:grid-cols-4">
            <Field label="Date">
              <DatePicker value={f.date} max={today()} onChange={(v) => setF({ ...f, date: v })} />
            </Field>
            <Field label="Material (held by Production)">
              <SimpleSelect
                value={f.item}
                onChange={(v) => setF({ ...f, item: v })}
                options={inHall.map((i) => ({
                  value: i.item_id,
                  label: `${i.name} (${num(i.production_qty)} ${i.unit})`,
                }))}
              />
            </Field>
            <Field label="Quantity">
              <Input
                type="number"
                min={0}
                value={f.qty}
                onChange={(e) => setF({ ...f, qty: e.target.value })}
              />
            </Field>
            <Field label="Reason">
              <Input value={f.reason} onChange={(e) => setF({ ...f, reason: e.target.value })} />
            </Field>
          </div>
          <Button
            className="mt-3"
            disabled={!f.item || !(Number(f.qty) > 0) || ret.isPending}
            onClick={() =>
              ret.mutate({
                _factory: factoryId,
                _date: f.date,
                _item: f.item,
                _qty: Number(f.qty),
                _reason: f.reason || null,
              })
            }
          >
            Post return
          </Button>
        </Section>
      )}
      <Section title="Returns to the Store">
        <JTable
          rows={rows.data ?? []}
          loading={rows.isLoading}
          exportTitle="Material returns"
          columns={[
            { key: "ref", label: "Reference" },
            { key: "return_date", label: "Date", value: (r) => fmtDate(r.return_date as string) },
            { key: "item", label: "Material", value: (r) => name(r.item_id as string) },
            { key: "qty", label: "Qty", align: "right", value: (r) => num(r.qty as number) },
            { key: "reason", label: "Reason" },
            { key: "by", label: "By", value: (r) => who(r.created_by as string) },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- adjustments
export function AdjustmentsPage() {
  const { data: factoryId } = useJosFactoryId();
  const access = useJosAccess();
  const stock = useJosStock();
  const name = useItemName();
  const who = useJosNames();
  const [f, setF] = useState({
    date: today(),
    item: "",
    location: "store",
    dir: "add",
    qty: "",
    reason: "",
    opening: false,
  });
  const rows = useJosTable<Record<string, unknown>>("jos_stock_adjustments", {
    order: "created_at",
  });
  const req = useJosAction<Record<string, unknown>>(
    "jos_request_adjustment",
    "Adjustment sent for approval",
    () => setF({ ...f, item: "", qty: "", reason: "", opening: false }),
  );
  const decide = useJosAction<Record<string, unknown>>(
    "jos_decide_adjustment",
    "Adjustment decided",
  );
  const it = (stock.data ?? []).find((i) => i.item_id === f.item);
  return (
    <div className="space-y-4">
      {access.can("store", true) && (
        <Section title="Request a stock adjustment">
          <p className="mb-3 text-sm text-muted-foreground">
            Nothing changes until the Chairman or Admin approves. Use “Opening balance” to load
            stock counted when Jos starts on this system.
          </p>
          <div className="grid gap-3 sm:grid-cols-3">
            <Field label="Date">
              <DatePicker value={f.date} max={today()} onChange={(v) => setF({ ...f, date: v })} />
            </Field>
            <Field label="Item">
              <SimpleSelect
                value={f.item}
                onChange={(v) => setF({ ...f, item: v })}
                options={(stock.data ?? []).map((i) => ({
                  value: i.item_id,
                  label: `${i.name} (${i.kind})`,
                }))}
              />
            </Field>
            <Field label="Location">
              <SimpleSelect
                value={f.location}
                onChange={(v) => setF({ ...f, location: v })}
                options={[
                  { value: "store", label: `Store${it ? ` — now ${num(it.store_qty)}` : ""}` },
                  {
                    value: "production",
                    label: `Production hall${it ? ` — now ${num(it.production_qty)}` : ""}`,
                  },
                ]}
              />
            </Field>
            <Field label="Add or remove">
              <SimpleSelect
                value={f.dir}
                onChange={(v) => setF({ ...f, dir: v })}
                options={[
                  { value: "add", label: "Add (increase)" },
                  { value: "remove", label: "Remove (decrease)" },
                ]}
              />
            </Field>
            <Field label="Quantity">
              <Input
                type="number"
                min={0}
                value={f.qty}
                onChange={(e) => setF({ ...f, qty: e.target.value })}
              />
            </Field>
            <Field label="Reason">
              <Input value={f.reason} onChange={(e) => setF({ ...f, reason: e.target.value })} />
            </Field>
          </div>
          <label className="mt-3 flex items-center gap-2 text-sm">
            <Checkbox
              checked={f.opening}
              onCheckedChange={(v) => setF({ ...f, opening: v === true })}
            />{" "}
            Opening balance
          </label>
          <Button
            className="mt-3"
            disabled={!f.item || !(Number(f.qty) > 0) || !f.reason.trim() || req.isPending}
            onClick={() =>
              req.mutate({
                _factory: factoryId,
                _date: f.date,
                _item: f.item,
                _location: f.location,
                _qty_change: (f.dir === "add" ? 1 : -1) * Number(f.qty),
                _reason: f.reason,
                _is_opening: f.opening,
              })
            }
          >
            Send for approval
          </Button>
        </Section>
      )}
      <Section title="Adjustments">
        <JTable
          rows={rows.data ?? []}
          loading={rows.isLoading}
          exportTitle="Stock adjustments"
          columns={[
            { key: "ref", label: "Reference" },
            {
              key: "adjustment_date",
              label: "Date",
              value: (r) => fmtDate(r.adjustment_date as string),
            },
            { key: "item", label: "Item", value: (r) => name(r.item_id as string) },
            { key: "location", label: "Location" },
            {
              key: "qty_change",
              label: "Change",
              align: "right",
              value: (r) => num(r.qty_change as number),
            },
            {
              key: "reason",
              label: "Reason",
              value: (r) => `${r.is_opening ? "[Opening] " : ""}${r.reason}`,
            },
            {
              key: "status",
              label: "Status",
              render: (r) => <StatusBadge status={r.status as string} />,
              value: (r) => r.status,
            },
            { key: "by", label: "Requested by", value: (r) => who(r.requested_by as string) },
            {
              key: "act",
              label: "",
              render: (r) =>
                access.isAdmin && r.status === "pending" ? (
                  <div className="flex gap-1">
                    <ReasonButton
                      label="Approve"
                      variant="default"
                      required={false}
                      title={`Approve ${r.ref}`}
                      onConfirm={(note) =>
                        decide.mutate({ _id: r.id, _approve: true, _note: note || null })
                      }
                    />
                    <ReasonButton
                      label="Reject"
                      variant="destructive"
                      title={`Reject ${r.ref}`}
                      onConfirm={(note) =>
                        decide.mutate({ _id: r.id, _approve: false, _note: note })
                      }
                    />
                  </div>
                ) : null,
            },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- transfers
export function TransfersPage() {
  const { data: factoryId } = useJosFactoryId();
  const access = useJosAccess();
  const stock = useJosStock();
  const name = useItemName();
  const who = useJosNames();
  const [f, setF] = useState({ date: today(), item: "", qty: "", dest: "", by: "", note: "" });
  const rows = useJosTable<Record<string, unknown>>("jos_stock_transfers", { order: "created_at" });
  const send = useJosAction<Record<string, unknown>>("jos_transfer_out", "Transfer posted", () =>
    setF({ ...f, item: "", qty: "", note: "" }),
  );
  return (
    <div className="space-y-4">
      {access.can("store", true) && (
        <Section title="Send stock out of the Jos Store">
          <p className="mb-3 text-sm text-muted-foreground">
            Stock leaves the Jos Store. It is not added to another factory&apos;s stock (factories
            are kept separate); the receiving site records its own receipt.
          </p>
          <div className="grid gap-3 sm:grid-cols-3">
            <Field label="Date">
              <DatePicker value={f.date} max={today()} onChange={(v) => setF({ ...f, date: v })} />
            </Field>
            <Field label="Item">
              <SimpleSelect
                value={f.item}
                onChange={(v) => setF({ ...f, item: v })}
                options={(stock.data ?? [])
                  .filter((i) => i.store_qty > 0)
                  .map((i) => ({
                    value: i.item_id,
                    label: `${i.name} (${num(i.store_qty)} ${i.unit})`,
                  }))}
              />
            </Field>
            <Field label="Quantity">
              <Input
                type="number"
                min={0}
                value={f.qty}
                onChange={(e) => setF({ ...f, qty: e.target.value })}
              />
            </Field>
            <Field label="Destination">
              <Input value={f.dest} onChange={(e) => setF({ ...f, dest: e.target.value })} />
            </Field>
            <Field label="Collected by">
              <Input value={f.by} onChange={(e) => setF({ ...f, by: e.target.value })} />
            </Field>
            <Field label="Note">
              <Input value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} />
            </Field>
          </div>
          <Button
            className="mt-3"
            disabled={!f.item || !(Number(f.qty) > 0) || !f.dest.trim() || send.isPending}
            onClick={() =>
              send.mutate({
                _factory: factoryId,
                _date: f.date,
                _item: f.item,
                _qty: Number(f.qty),
                _destination: f.dest,
                _collected_by: f.by || null,
                _note: f.note || null,
              })
            }
          >
            Post transfer
          </Button>
        </Section>
      )}
      <Section title="Transfers out">
        <JTable
          rows={rows.data ?? []}
          loading={rows.isLoading}
          exportTitle="Stock transfers"
          columns={[
            { key: "ref", label: "Reference" },
            {
              key: "transfer_date",
              label: "Date",
              value: (r) => fmtDate(r.transfer_date as string),
            },
            { key: "item", label: "Item", value: (r) => name(r.item_id as string) },
            { key: "qty", label: "Qty", align: "right", value: (r) => num(r.qty as number) },
            { key: "destination", label: "Destination" },
            { key: "collected_by", label: "Collected by" },
            { key: "by", label: "Posted by", value: (r) => who(r.created_by as string) },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- history / reports
const MOVE_TYPES = [
  "receipt",
  "issue",
  "material_return",
  "consumption",
  "production_output",
  "finished_transfer",
  "adjustment",
  "transfer_out",
  "sale",
  "sale_void",
  "sales_return",
];

export function InventoryHistoryPage() {
  const stock = useJosStock();
  const name = useItemName();
  const who = useJosNames();
  const [range, setRange] = useState({ from: daysAgo(7), to: today() });
  const [item, setItem] = useState("all");
  const [type, setType] = useState("all");
  const [loc, setLoc] = useState("all");
  const rows = useJosTable<Record<string, unknown>>("jos_stock_movements", {
    order: "created_at",
    key: [range, item, type, loc],
    limit: 5000,
    filter: (q) => {
      let x = q.gte("movement_date", range.from).lte("movement_date", range.to);
      if (item !== "all") x = x.eq("item_id", item);
      if (type !== "all") x = x.eq("movement_type", type);
      if (loc !== "all") x = x.eq("location", loc);
      return x;
    },
  });
  return (
    <Section
      title="Stock movements"
      actions={
        <div className="flex flex-wrap gap-2">
          <DateRange
            from={range.from}
            to={range.to}
            onChange={(from, to) => setRange({ from, to })}
          />
          <SimpleSelect
            className="w-[180px]"
            value={item}
            onChange={setItem}
            options={[
              { value: "all", label: "All items" },
              ...(stock.data ?? []).map((i) => ({ value: i.item_id, label: i.name })),
            ]}
          />
          <SimpleSelect
            className="w-[170px]"
            value={type}
            onChange={setType}
            options={[
              { value: "all", label: "All types" },
              ...MOVE_TYPES.map((t) => ({ value: t, label: t.replace(/_/g, " ") })),
            ]}
          />
          <SimpleSelect
            className="w-[150px]"
            value={loc}
            onChange={setLoc}
            options={[
              { value: "all", label: "All locations" },
              { value: "store", label: "Store" },
              { value: "production", label: "Production hall" },
            ]}
          />
        </div>
      }
    >
      <JTable
        rows={rows.data ?? []}
        loading={rows.isLoading}
        exportTitle="Inventory history"
        columns={[
          { key: "created_at", label: "Posted", value: (r) => fmtDateTime(r.created_at as string) },
          { key: "movement_date", label: "Date", value: (r) => fmtDate(r.movement_date as string) },
          { key: "ref", label: "Reference" },
          { key: "item", label: "Item", value: (r) => name(r.item_id as string) },
          { key: "location", label: "Location" },
          {
            key: "movement_type",
            label: "Type",
            value: (r) => String(r.movement_type).replace(/_/g, " "),
          },
          { key: "qty", label: "Qty", align: "right", value: (r) => num(r.qty as number) },
          { key: "party", label: "Party" },
          { key: "by", label: "User", value: (r) => who(r.created_by as string) },
        ]}
      />
    </Section>
  );
}

type PeriodRow = {
  item_id: string;
  kind: string;
  name: string;
  unit: string;
  opening: number;
  qty_in: number;
  qty_out: number;
  closing: number;
};

export function StockReportPage() {
  const [range, setRange] = useState({ from: monthStart(), to: today() });
  const [loc, setLoc] = useState("store");
  const [kind, setKind] = useState("all");
  const q = useJosRpc<PeriodRow[]>(
    "jos_stock_period",
    { _from: range.from, _to: range.to, _location: loc },
    [range, loc],
  );
  const rows = useMemo(
    () => (q.data ?? []).filter((r) => kind === "all" || r.kind === kind),
    [q.data, kind],
  );
  return (
    <Section
      title={`Opening, in, out and closing stock — ${loc === "store" ? "Store" : "Production hall"}`}
      actions={
        <div className="flex flex-wrap gap-2">
          <DateRange
            from={range.from}
            to={range.to}
            onChange={(from, to) => setRange({ from, to })}
          />
          <SimpleSelect
            className="w-[160px]"
            value={loc}
            onChange={setLoc}
            options={[
              { value: "store", label: "Store" },
              { value: "production", label: "Production hall" },
            ]}
          />
          <SimpleSelect
            className="w-[160px]"
            value={kind}
            onChange={setKind}
            options={[
              { value: "all", label: "All types" },
              { value: "raw", label: "Raw materials" },
              { value: "packaging", label: "Packaging" },
              { value: "finished", label: "Finished goods" },
            ]}
          />
        </div>
      }
    >
      <JTable
        rows={rows}
        loading={q.isLoading}
        exportTitle={`Stock report ${range.from} to ${range.to}`}
        rowKey={(r) => r.item_id}
        columns={[
          { key: "name", label: "Item" },
          { key: "kind", label: "Type" },
          { key: "unit", label: "Unit" },
          { key: "opening", label: "Opening", align: "right", value: (r) => num(r.opening) },
          { key: "qty_in", label: "In", align: "right", value: (r) => num(r.qty_in) },
          { key: "qty_out", label: "Out", align: "right", value: (r) => num(r.qty_out) },
          { key: "closing", label: "Closing", align: "right", value: (r) => num(r.closing) },
          {
            key: "alert",
            label: "",
            render: (r) =>
              r.closing < 0 ? <AlertTriangle className="h-4 w-4 text-destructive" /> : null,
            value: () => "",
          },
        ]}
      />
    </Section>
  );
}
