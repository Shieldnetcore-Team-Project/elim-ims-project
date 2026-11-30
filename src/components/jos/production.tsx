import { useMemo, useState } from "react";
import { Factory, AlertTriangle, PackageX, ClipboardCheck } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { DatePicker } from "@/components/shared/date-picker";
import { num } from "@/lib/format";
import {
  useJosAccess,
  useJosAction,
  useJosFactoryId,
  useJosNames,
  useJosStock,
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
  LinesEditor,
  ReasonButton,
  Section,
  SimpleSelect,
  StatusBadge,
  emptyLine,
  fmtDate,
  linesPayload,
  shiftLabel,
  type Line,
} from "./kit";
import { MaterialReturnsPage, useItemName, type Run } from "./store";

const SHIFTS = [
  { value: "morning", label: "Morning" },
  { value: "afternoon", label: "Afternoon" },
];

function useRuns(range: { from: string; to: string } | null, status?: string[]) {
  return useJosTable<Run>("jos_production_runs", {
    select: "*, jos_production_consumption(*)",
    order: "production_date",
    key: [range, status],
    filter: (q) => {
      let x = q;
      if (range) x = x.gte("production_date", range.from).lte("production_date", range.to);
      if (status) x = x.in("status", status);
      return x;
    },
  });
}

// ---------------------------------------------------------------- dashboard
export function ProductionDashboard() {
  const stock = useJosStock();
  const name = useItemName();
  const runs = useRuns({ from: today(), to: today() });
  const pending = useRuns(null, ["submitted"]);
  const live = (runs.data ?? []).filter((r) => r.status !== "rejected");
  const sum = (k: "good_qty" | "damaged_qty" | "loss_qty") =>
    live.reduce((n, r) => n + Number(r[k]), 0);
  const hall = (stock.data ?? []).filter((i) => i.production_qty !== 0);
  return (
    <div className="space-y-4">
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <KPI icon={Factory} label="Good output today" value={num(sum("good_qty"))} tone="success" />
        <KPI icon={PackageX} label="Damaged today" value={num(sum("damaged_qty"))} tone="warning" />
        <KPI
          icon={AlertTriangle}
          label="Losses today"
          value={num(sum("loss_qty"))}
          tone="destructive"
        />
        <KPI
          icon={ClipboardCheck}
          label="Awaiting verification"
          value={String(pending.data?.length ?? 0)}
        />
      </div>
      <Section title="Held in the production hall">
        <JTable
          rows={hall}
          loading={stock.isLoading}
          empty="Nothing in the production hall."
          rowKey={(r) => r.item_id}
          columns={[
            { key: "name", label: "Item" },
            { key: "kind", label: "Type" },
            {
              key: "production_qty",
              label: "Quantity",
              align: "right",
              value: (r) => `${num(r.production_qty)} ${r.unit}`,
            },
          ]}
        />
      </Section>
      <Section title="Today's records">
        <JTable
          rows={runs.data ?? []}
          loading={runs.isLoading}
          rowKey={(r) => r.id}
          columns={[
            { key: "ref", label: "Reference" },
            { key: "shift", label: "Shift", value: (r) => shiftLabel(r.shift) },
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
              key: "status",
              label: "Status",
              render: (r) => <StatusBadge status={r.status} />,
              value: (r) => r.status,
            },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- planning
export function PlanningPage() {
  const { data: factoryId } = useJosFactoryId();
  const access = useJosAccess();
  const stock = useJosStock();
  const name = useItemName();
  const finished = (stock.data ?? []).filter((i) => i.kind === "finished" && i.active);
  const [f, setF] = useState({ date: today(), shift: "morning", item: "", target: "", note: "" });
  const [range, setRange] = useState({ from: daysAgo(7), to: daysAgo(-14) });
  const plans = useJosTable<Record<string, unknown>>("jos_production_plans", {
    order: "plan_date",
    key: [range],
    filter: (q) => q.gte("plan_date", range.from).lte("plan_date", range.to),
  });
  const runs = useRuns(range, ["submitted", "approved"]);
  const actual = (p: Record<string, unknown>) =>
    (runs.data ?? [])
      .filter(
        (r) => r.production_date === p.plan_date && r.shift === p.shift && r.item_id === p.item_id,
      )
      .reduce((n, r) => n + Number(r.good_qty), 0);
  const save = useJosAction<Record<string, unknown>>("jos_save_plan", "Plan saved", () =>
    setF({ ...f, item: "", target: "", note: "" }),
  );
  const cancel = useJosAction<Record<string, unknown>>("jos_cancel_plan", "Plan cancelled");
  const canPost = access.can("production", true);
  return (
    <div className="space-y-4">
      {canPost && (
        <Section title="Plan production">
          <div className="grid gap-3 sm:grid-cols-5">
            <Field label="Date">
              <DatePicker value={f.date} onChange={(v) => setF({ ...f, date: v })} />
            </Field>
            <Field label="Shift">
              <SimpleSelect
                value={f.shift}
                onChange={(v) => setF({ ...f, shift: v })}
                options={SHIFTS}
              />
            </Field>
            <Field label="Product">
              <SimpleSelect
                value={f.item}
                onChange={(v) => setF({ ...f, item: v })}
                options={finished.map((i) => ({ value: i.item_id, label: i.name }))}
              />
            </Field>
            <Field label="Target quantity">
              <Input
                type="number"
                min={0}
                value={f.target}
                onChange={(e) => setF({ ...f, target: e.target.value })}
              />
            </Field>
            <Field label="Note">
              <Input value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} />
            </Field>
          </div>
          <Button
            className="mt-3"
            disabled={!f.item || !(Number(f.target) > 0) || save.isPending}
            onClick={() =>
              save.mutate({
                _factory: factoryId,
                _date: f.date,
                _shift: f.shift,
                _item: f.item,
                _target: Number(f.target),
                _note: f.note || null,
              })
            }
          >
            Save plan
          </Button>
        </Section>
      )}
      <Section
        title="Plans against output"
        actions={
          <DateRange
            from={range.from}
            to={range.to}
            onChange={(from, to) => setRange({ from, to })}
          />
        }
      >
        <JTable
          rows={plans.data ?? []}
          loading={plans.isLoading}
          exportTitle="Production plans"
          columns={[
            { key: "ref", label: "Reference" },
            { key: "plan_date", label: "Date", value: (r) => fmtDate(r.plan_date as string) },
            { key: "shift", label: "Shift", value: (r) => shiftLabel(r.shift as string) },
            { key: "item", label: "Product", value: (r) => name(r.item_id as string) },
            {
              key: "target_qty",
              label: "Target",
              align: "right",
              value: (r) => num(r.target_qty as number),
            },
            {
              key: "actual",
              label: "Produced (good)",
              align: "right",
              value: (r) => num(actual(r)),
            },
            {
              key: "pct",
              label: "Achieved",
              align: "right",
              value: (r) => `${Math.round((actual(r) / Number(r.target_qty)) * 100)}%`,
            },
            {
              key: "status",
              label: "Status",
              render: (r) => <StatusBadge status={r.status as string} />,
              value: (r) => r.status,
            },
            {
              key: "act",
              label: "",
              render: (r) =>
                canPost && r.status === "planned" ? (
                  <ReasonButton
                    label="Cancel"
                    variant="destructive"
                    title={`Cancel ${r.ref}`}
                    onConfirm={(reason) => cancel.mutate({ _id: r.id, _reason: reason })}
                  />
                ) : null,
            },
          ]}
        />
      </Section>
    </div>
  );
}

// ---------------------------------------------------------------- entries
export function EntriesPage() {
  const { data: factoryId } = useJosFactoryId();
  const access = useJosAccess();
  const stock = useJosStock();
  const name = useItemName();
  const who = useJosNames();
  const items = stock.data ?? [];
  const materials = items.filter((i) => i.kind !== "finished");
  const inHall = materials.filter((i) => i.production_qty > 0);
  const finished = items.filter((i) => i.kind === "finished" && i.active);
  const canPost = access.can("production", true);

  // Request materials
  const [rq, setRq] = useState({ date: today(), shift: "morning", purpose: "" });
  const [rqLines, setRqLines] = useState<Line[]>([emptyLine()]);
  const request = useJosAction<Record<string, unknown>>(
    "jos_request_materials",
    "Request sent to the Store",
    () => {
      setRqLines([emptyLine()]);
      setRq({ ...rq, purpose: "" });
    },
  );
  const myReqs = useJosTable<Record<string, unknown>>("jos_material_requests", {
    select: "*, jos_material_request_lines(*)",
    order: "created_at",
    limit: 20,
    key: ["recent"],
  });

  // Production entry
  const [p, setP] = useState({
    date: today(),
    shift: "morning",
    item: "",
    good: "",
    damaged: "",
    loss: "",
    reason: "",
    note: "",
  });
  const [cons, setCons] = useState<Line[]>([emptyLine()]);
  const submit = useJosAction<Record<string, unknown>>(
    "jos_submit_production",
    "Production submitted for verification",
    () => {
      setP({ ...p, good: "", damaged: "", loss: "", reason: "", note: "" });
      setCons([emptyLine()]);
    },
  );
  const recent = useRuns({ from: daysAgo(7), to: today() });
  const needsReason = Number(p.damaged || 0) + Number(p.loss || 0) > 0;
  const consPayload = linesPayload(cons);

  return (
    <div className="space-y-4">
      {canPost && (
        <Section title="1. Request materials from the Store">
          <div className="grid gap-3 sm:grid-cols-3">
            <Field label="Date">
              <DatePicker value={rq.date} onChange={(v) => setRq({ ...rq, date: v })} />
            </Field>
            <Field label="Shift">
              <SimpleSelect
                value={rq.shift}
                onChange={(v) => setRq({ ...rq, shift: v })}
                options={SHIFTS}
              />
            </Field>
            <Field label="Purpose">
              <Input
                value={rq.purpose}
                onChange={(e) => setRq({ ...rq, purpose: e.target.value })}
              />
            </Field>
          </div>
          <div className="mt-3">
            <LinesEditor
              items={materials}
              lines={rqLines}
              setLines={setRqLines}
              available={(i) => i.store_qty}
            />
          </div>
          <Button
            className="mt-3"
            disabled={linesPayload(rqLines).length === 0 || request.isPending}
            onClick={() =>
              request.mutate({
                _factory: factoryId,
                _date: rq.date,
                _shift: rq.shift,
                _purpose: rq.purpose || null,
                _lines: linesPayload(rqLines),
              })
            }
          >
            Send request
          </Button>
          <div className="mt-4">
            <JTable
              rows={myReqs.data ?? []}
              loading={myReqs.isLoading}
              empty="No requests yet."
              columns={[
                { key: "ref", label: "Request" },
                {
                  key: "request_date",
                  label: "Date",
                  value: (r) => fmtDate(r.request_date as string),
                },
                {
                  key: "lines",
                  label: "Materials",
                  value: (r) =>
                    (r.jos_material_request_lines as { item_id: string; qty_requested: number }[])
                      .map((l) => `${name(l.item_id)} × ${num(l.qty_requested)}`)
                      .join(", "),
                },
                {
                  key: "status",
                  label: "Status",
                  render: (r) => <StatusBadge status={r.status as string} />,
                  value: (r) => r.status,
                },
                { key: "decision_note", label: "Store note" },
              ]}
            />
          </div>
        </Section>
      )}
      {canPost && (
        <Section title="2. Record a shift's production">
          <div className="grid gap-3 sm:grid-cols-3">
            <Field label="Date">
              <DatePicker value={p.date} max={today()} onChange={(v) => setP({ ...p, date: v })} />
            </Field>
            <Field label="Shift">
              <SimpleSelect
                value={p.shift}
                onChange={(v) => setP({ ...p, shift: v })}
                options={SHIFTS}
              />
            </Field>
            <Field label="Product made">
              <SimpleSelect
                value={p.item}
                onChange={(v) => setP({ ...p, item: v })}
                options={finished.map((i) => ({
                  value: i.item_id,
                  label: `${i.name} (${i.unit})`,
                }))}
              />
            </Field>
            <Field label="Good output">
              <Input
                type="number"
                min={0}
                value={p.good}
                onChange={(e) => setP({ ...p, good: e.target.value })}
              />
            </Field>
            <Field label="Damaged / rejected products">
              <Input
                type="number"
                min={0}
                value={p.damaged}
                onChange={(e) => setP({ ...p, damaged: e.target.value })}
              />
            </Field>
            <Field label="Production losses / wastage">
              <Input
                type="number"
                min={0}
                value={p.loss}
                onChange={(e) => setP({ ...p, loss: e.target.value })}
              />
            </Field>
          </div>
          {needsReason && (
            <div className="mt-3">
              <Field label="Reason for damage / losses">
                <Input value={p.reason} onChange={(e) => setP({ ...p, reason: e.target.value })} />
              </Field>
            </div>
          )}
          <div className="mt-3 space-y-1">
            <div className="text-sm font-medium">
              Materials consumed (from what Production holds)
            </div>
            <LinesEditor
              items={inHall}
              lines={cons}
              setLines={setCons}
              available={(i) => i.production_qty}
            />
          </div>
          <div className="mt-3">
            <Field label="Note">
              <Textarea value={p.note} onChange={(e) => setP({ ...p, note: e.target.value })} />
            </Field>
          </div>
          <Button
            className="mt-3"
            disabled={
              !p.item ||
              Number(p.good || 0) + Number(p.damaged || 0) + Number(p.loss || 0) <= 0 ||
              consPayload.length === 0 ||
              (needsReason && !p.reason.trim()) ||
              submit.isPending
            }
            onClick={() =>
              submit.mutate({
                _factory: factoryId,
                _date: p.date,
                _shift: p.shift,
                _item: p.item,
                _good: Number(p.good || 0),
                _damaged: Number(p.damaged || 0),
                _loss: Number(p.loss || 0),
                _damage_reason: p.reason || null,
                _note: p.note || null,
                _consumption: consPayload,
              })
            }
          >
            Submit for verification
          </Button>
        </Section>
      )}
      <Section title="Last 7 days">
        <RunsTable rows={recent.data ?? []} loading={recent.isLoading} name={name} who={who} />
      </Section>
    </div>
  );
}

function RunsTable({
  rows,
  loading,
  name,
  who,
  title,
}: {
  rows: Run[];
  loading?: boolean;
  name: (id: string) => string;
  who: (id: string | null) => string;
  title?: string;
}) {
  return (
    <JTable
      rows={rows}
      loading={loading}
      exportTitle={title}
      rowKey={(r) => r.id}
      columns={[
        { key: "ref", label: "Reference" },
        { key: "production_date", label: "Date", value: (r) => fmtDate(r.production_date) },
        { key: "shift", label: "Shift", value: (r) => shiftLabel(r.shift) },
        { key: "item", label: "Product", value: (r) => name(r.item_id) },
        { key: "good_qty", label: "Good", align: "right", value: (r) => num(r.good_qty) },
        { key: "damaged_qty", label: "Damaged", align: "right", value: (r) => num(r.damaged_qty) },
        { key: "loss_qty", label: "Loss", align: "right", value: (r) => num(r.loss_qty) },
        {
          key: "transferred_qty",
          label: "To Store",
          align: "right",
          value: (r) => num(r.transferred_qty),
        },
        {
          key: "status",
          label: "Status",
          render: (r) => <StatusBadge status={r.status} />,
          value: (r) => r.status,
        },
        { key: "by", label: "By", value: (r) => who(r.created_by) },
        {
          key: "verified",
          label: "Verified by",
          value: (r) => (r.verified_by ? who(r.verified_by) : "—"),
        },
      ]}
    />
  );
}

// ---------------------------------------------------------------- views over runs
function useRangeRuns() {
  const [range, setRange] = useState({ from: daysAgo(7), to: today() });
  const runs = useRuns(range);
  const picker = (
    <DateRange from={range.from} to={range.to} onChange={(from, to) => setRange({ from, to })} />
  );
  return { range, runs, picker };
}

export function ShiftRecordsPage() {
  const { runs, picker } = useRangeRuns();
  const rows = useMemo(() => {
    const m = new Map<
      string,
      { date: string; shift: string; records: number; good: number; damaged: number; loss: number }
    >();
    for (const r of runs.data ?? []) {
      if (r.status === "rejected") continue;
      const k = `${r.production_date}|${r.shift}`;
      const x = m.get(k) ?? {
        date: r.production_date,
        shift: r.shift,
        records: 0,
        good: 0,
        damaged: 0,
        loss: 0,
      };
      x.records++;
      x.good += Number(r.good_qty);
      x.damaged += Number(r.damaged_qty);
      x.loss += Number(r.loss_qty);
      m.set(k, x);
    }
    return [...m.values()].sort((a, b) =>
      a.date === b.date ? a.shift.localeCompare(b.shift) : b.date.localeCompare(a.date),
    );
  }, [runs.data]);
  return (
    <Section title="Output by day and shift (rejected records excluded)" actions={picker}>
      <JTable
        rows={rows}
        loading={runs.isLoading}
        exportTitle="Shift records"
        columns={[
          { key: "date", label: "Date", value: (r) => fmtDate(r.date) },
          { key: "shift", label: "Shift", value: (r) => shiftLabel(r.shift) },
          { key: "records", label: "Records", align: "right" },
          { key: "good", label: "Good", align: "right", value: (r) => num(r.good) },
          { key: "damaged", label: "Damaged", align: "right", value: (r) => num(r.damaged) },
          { key: "loss", label: "Loss", align: "right", value: (r) => num(r.loss) },
        ]}
      />
    </Section>
  );
}

export function ConsumptionPage() {
  const { runs, picker } = useRangeRuns();
  const name = useItemName();
  const rows = (runs.data ?? []).flatMap((r) =>
    r.jos_production_consumption.map((c) => ({
      ...c,
      ref: r.ref,
      date: r.production_date,
      shift: r.shift,
      status: r.status,
      product: r.item_id,
    })),
  );
  return (
    <Section title="Materials consumed (rejected records were put back)" actions={picker}>
      <JTable
        rows={rows}
        loading={runs.isLoading}
        exportTitle="Material consumption"
        columns={[
          { key: "ref", label: "Record" },
          { key: "date", label: "Date", value: (r) => fmtDate(r.date) },
          { key: "shift", label: "Shift", value: (r) => shiftLabel(r.shift) },
          { key: "product", label: "Product", value: (r) => name(r.product) },
          { key: "material", label: "Material", value: (r) => name(r.item_id) },
          { key: "qty", label: "Qty", align: "right", value: (r) => num(r.qty) },
          {
            key: "status",
            label: "Status",
            render: (r) => <StatusBadge status={r.status} />,
            value: (r) => r.status,
          },
        ]}
      />
    </Section>
  );
}

export function OutputPage() {
  const { runs, picker } = useRangeRuns();
  const name = useItemName();
  const who = useJosNames();
  return (
    <Section title="Production output" actions={picker}>
      <RunsTable
        rows={(runs.data ?? []).filter((r) => r.status !== "rejected")}
        loading={runs.isLoading}
        name={name}
        who={who}
        title="Production output"
      />
    </Section>
  );
}

export function DamagedPage() {
  const { runs, picker } = useRangeRuns();
  const name = useItemName();
  const rows = (runs.data ?? []).filter(
    (r) => r.status !== "rejected" && Number(r.damaged_qty) + Number(r.loss_qty) > 0,
  );
  return (
    <Section title="Damaged products and production losses" actions={picker}>
      <JTable
        rows={rows}
        loading={runs.isLoading}
        exportTitle="Damaged products"
        rowKey={(r) => r.id}
        columns={[
          { key: "ref", label: "Record" },
          { key: "production_date", label: "Date", value: (r) => fmtDate(r.production_date) },
          { key: "shift", label: "Shift", value: (r) => shiftLabel(r.shift) },
          { key: "item", label: "Product", value: (r) => name(r.item_id) },
          {
            key: "damaged_qty",
            label: "Damaged",
            align: "right",
            value: (r) => num(r.damaged_qty),
          },
          {
            key: "loss_qty",
            label: "Loss / wastage",
            align: "right",
            value: (r) => num(r.loss_qty),
          },
          {
            key: "rate",
            label: "% of total",
            align: "right",
            value: (r) => {
              const t = Number(r.good_qty) + Number(r.damaged_qty) + Number(r.loss_qty);
              return `${((100 * (Number(r.damaged_qty) + Number(r.loss_qty))) / t).toFixed(1)}%`;
            },
          },
          { key: "damage_reason", label: "Reason" },
        ]}
      />
    </Section>
  );
}

export function ProductionReturnsPage() {
  return <MaterialReturnsPage dept="production" />;
}

export function FinishedTransferPage() {
  const access = useJosAccess();
  const name = useItemName();
  const runs = useRuns(null, ["approved"]);
  const open = (runs.data ?? []).filter((r) => Number(r.transferred_qty) < Number(r.good_qty));
  const moves = useJosTable<Record<string, unknown>>("jos_stock_movements", {
    order: "created_at",
    key: ["fgt"],
    filter: (q) => q.eq("movement_type", "finished_transfer").eq("location", "store"),
  });
  const who = useJosNames();
  return (
    <div className="space-y-4">
      <Section title="Verified output still in the production hall">
        <JTable
          rows={open}
          loading={runs.isLoading}
          empty="Nothing to transfer. Output is transferable once the Store verifies it."
          rowKey={(r) => r.id}
          columns={[
            { key: "ref", label: "Record" },
            {
              key: "production_date",
              label: "Date",
              value: (r) => `${fmtDate(r.production_date)} · ${shiftLabel(r.shift)}`,
            },
            { key: "item", label: "Product", value: (r) => name(r.item_id) },
            { key: "good_qty", label: "Good", align: "right", value: (r) => num(r.good_qty) },
            {
              key: "left",
              label: "Left to transfer",
              align: "right",
              value: (r) => num(r.good_qty - r.transferred_qty),
            },
            {
              key: "act",
              label: "",
              render: (r) =>
                access.can("production", true) ? (
                  <TransferDialog run={r} name={name(r.item_id)} />
                ) : null,
            },
          ]}
        />
      </Section>
      <Section title="Transfers received into the Store">
        <JTable
          rows={moves.data ?? []}
          loading={moves.isLoading}
          exportTitle="Finished goods transfers"
          columns={[
            { key: "ref", label: "Reference" },
            {
              key: "movement_date",
              label: "Date",
              value: (r) => fmtDate(r.movement_date as string),
            },
            { key: "item", label: "Product", value: (r) => name(r.item_id as string) },
            { key: "qty", label: "Qty", align: "right", value: (r) => num(r.qty as number) },
            { key: "note", label: "From record" },
            { key: "by", label: "By", value: (r) => who(r.created_by as string) },
          ]}
        />
      </Section>
    </div>
  );
}

function TransferDialog({ run, name }: { run: Run; name: string }) {
  const left = Number(run.good_qty) - Number(run.transferred_qty);
  const [open, setOpen] = useState(false);
  const [qty, setQty] = useState(String(left));
  const [date, setDate] = useState(today());
  const send = useJosAction<Record<string, unknown>>(
    "jos_transfer_finished",
    "Transferred to the Store",
    () => setOpen(false),
  );
  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm">Transfer to Store</Button>
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>
            {run.ref}: {name}
          </DialogTitle>
        </DialogHeader>
        <Field label={`Quantity (up to ${num(left)})`}>
          <Input
            type="number"
            min={0}
            max={left}
            value={qty}
            onChange={(e) => setQty(e.target.value)}
          />
        </Field>
        <Field label="Date">
          <DatePicker value={date} max={today()} onChange={setDate} />
        </Field>
        <DialogFooter>
          <Button
            disabled={!(Number(qty) > 0) || Number(qty) > left || send.isPending}
            onClick={() => send.mutate({ _run: run.id, _qty: Number(qty), _date: date })}
          >
            Transfer
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

export function ProductionHistoryPage() {
  const [range, setRange] = useState({ from: daysAgo(30), to: today() });
  const [status, setStatus] = useState("all");
  const runs = useRuns(range, status === "all" ? undefined : [status]);
  const name = useItemName();
  const who = useJosNames();
  return (
    <Section
      title="Production records"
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
              { value: "all", label: "All statuses" },
              { value: "submitted", label: "Submitted" },
              { value: "approved", label: "Approved" },
              { value: "rejected", label: "Rejected" },
            ]}
          />
        </div>
      }
    >
      <RunsTable
        rows={runs.data ?? []}
        loading={runs.isLoading}
        name={name}
        who={who}
        title="Production history"
      />
    </Section>
  );
}

export function ProductionReportsPage() {
  const [range, setRange] = useState({ from: monthStart(), to: today() });
  const runs = useRuns(range, ["submitted", "approved"]);
  const name = useItemName();
  const byProduct = useMemo(() => {
    const m = new Map<
      string,
      { item: string; records: number; good: number; damaged: number; loss: number }
    >();
    for (const r of runs.data ?? []) {
      const x = m.get(r.item_id) ?? { item: r.item_id, records: 0, good: 0, damaged: 0, loss: 0 };
      x.records++;
      x.good += Number(r.good_qty);
      x.damaged += Number(r.damaged_qty);
      x.loss += Number(r.loss_qty);
      m.set(r.item_id, x);
    }
    return [...m.values()];
  }, [runs.data]);
  const byMaterial = useMemo(() => {
    const m = new Map<string, number>();
    for (const r of runs.data ?? [])
      for (const c of r.jos_production_consumption)
        m.set(c.item_id, (m.get(c.item_id) ?? 0) + Number(c.qty));
    return [...m.entries()].map(([item, qty]) => ({ item, qty }));
  }, [runs.data]);
  return (
    <div className="space-y-4">
      <div className="flex justify-end">
        <DateRange
          from={range.from}
          to={range.to}
          onChange={(from, to) => setRange({ from, to })}
        />
      </div>
      <Section title="Output by product">
        <JTable
          rows={byProduct}
          loading={runs.isLoading}
          exportTitle={`Production output ${range.from} to ${range.to}`}
          columns={[
            { key: "item", label: "Product", value: (r) => name(r.item) },
            { key: "records", label: "Records", align: "right" },
            { key: "good", label: "Good", align: "right", value: (r) => num(r.good) },
            { key: "damaged", label: "Damaged", align: "right", value: (r) => num(r.damaged) },
            { key: "loss", label: "Loss", align: "right", value: (r) => num(r.loss) },
            {
              key: "yield",
              label: "Yield",
              align: "right",
              value: (r) =>
                `${((100 * r.good) / Math.max(1, r.good + r.damaged + r.loss)).toFixed(1)}%`,
            },
          ]}
        />
      </Section>
      <Section title="Materials consumed">
        <JTable
          rows={byMaterial}
          loading={runs.isLoading}
          exportTitle={`Material consumption ${range.from} to ${range.to}`}
          columns={[
            { key: "item", label: "Material", value: (r) => name(r.item) },
            { key: "qty", label: "Quantity", align: "right", value: (r) => num(r.qty) },
          ]}
        />
      </Section>
    </div>
  );
}
