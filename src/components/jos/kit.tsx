import { useState, type ReactNode } from "react";
import { Plus, Trash2, ShieldAlert } from "lucide-react";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { Badge } from "@/components/ui/badge";
import {
  Table,
  TableBody,
  TableCell,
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
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { DatePicker } from "@/components/shared/date-picker";
import { ReportActions } from "@/components/shared/report-actions";
import { num } from "@/lib/format";
import type { JosItem } from "@/lib/jos";

export { KPI } from "@/lib/dashboard-kit";

export function JosHeader({
  title,
  hint,
  actions,
}: {
  title: string;
  hint: string;
  actions?: ReactNode;
}) {
  return (
    <div className="flex flex-wrap items-start justify-between gap-3">
      <div>
        <div className="text-xs font-medium uppercase tracking-wider text-primary">Jos Factory</div>
        <h1 className="text-2xl font-semibold tracking-tight">{title}</h1>
        <p className="text-sm text-muted-foreground">{hint}</p>
      </div>
      {actions && <div className="flex flex-wrap items-center gap-2">{actions}</div>}
    </div>
  );
}

export function NoAccess({ what }: { what: string }) {
  return (
    <Card className="rounded-2xl border-dashed">
      <CardHeader>
        <CardTitle className="flex items-center gap-2">
          <ShieldAlert className="h-5 w-5 text-destructive" /> Access restricted
        </CardTitle>
      </CardHeader>
      <CardContent className="text-sm text-muted-foreground">
        You don&apos;t have access to {what}. The Chairman or Admin grants Jos departments on Jos ›
        Settings.
      </CardContent>
    </Card>
  );
}

export function Section({
  title,
  children,
  actions,
}: {
  title: string;
  children: ReactNode;
  actions?: ReactNode;
}) {
  return (
    <Card className="rounded-2xl">
      <CardHeader className="flex flex-row flex-wrap items-center justify-between gap-2 space-y-0">
        <CardTitle className="text-base">{title}</CardTitle>
        {actions}
      </CardHeader>
      <CardContent>{children}</CardContent>
    </Card>
  );
}

export function DateRange({
  from,
  to,
  onChange,
}: {
  from: string;
  to: string;
  onChange: (from: string, to: string) => void;
}) {
  return (
    <div className="flex flex-wrap items-center gap-2 text-sm">
      <span className="text-muted-foreground">From</span>
      <DatePicker value={from} max={to} onChange={(v) => onChange(v, to)} className="w-[150px]" />
      <span className="text-muted-foreground">to</span>
      <DatePicker value={to} min={from} onChange={(v) => onChange(from, v)} className="w-[150px]" />
    </div>
  );
}

export type Col<T> = {
  key: string;
  label: string;
  render?: (r: T) => ReactNode;
  value?: (r: T) => unknown;
  align?: "right";
};

// A table with Print / Excel / CSV of exactly the rows shown.
export function JTable<T>({
  columns,
  rows,
  empty = "Nothing recorded yet.",
  exportTitle,
  loading,
  rowKey,
}: {
  columns: Col<T>[];
  rows: T[];
  empty?: string;
  exportTitle?: string;
  loading?: boolean;
  rowKey?: (r: T, i: number) => string;
}) {
  const get = (r: T, c: Col<T>) => (c.value ? c.value(r) : (r as Record<string, unknown>)[c.key]);
  return (
    <div className="space-y-2">
      {exportTitle && (
        <div className="flex justify-end">
          <ReportActions
            size="sm"
            title={`Jos Factory — ${exportTitle}`}
            fileName={`jos-${exportTitle.toLowerCase().replace(/[^a-z0-9]+/g, "-")}`}
            columns={columns.map((c) => ({ key: c.key, label: c.label }))}
            rows={rows.map((r) => Object.fromEntries(columns.map((c) => [c.key, get(r, c) ?? ""])))}
          />
        </div>
      )}
      <div className="overflow-x-auto rounded-xl border">
        <Table>
          <TableHeader>
            <TableRow>
              {columns.map((c) => (
                <TableHead key={c.key} className={c.align === "right" ? "text-right" : undefined}>
                  {c.label}
                </TableHead>
              ))}
            </TableRow>
          </TableHeader>
          <TableBody>
            {loading ? (
              <TableRow>
                <TableCell colSpan={columns.length} className="text-center text-muted-foreground">
                  Loading…
                </TableCell>
              </TableRow>
            ) : rows.length === 0 ? (
              <TableRow>
                <TableCell colSpan={columns.length} className="text-center text-muted-foreground">
                  {empty}
                </TableCell>
              </TableRow>
            ) : (
              rows.map((r, i) => (
                <TableRow key={rowKey ? rowKey(r, i) : i}>
                  {columns.map((c) => (
                    <TableCell
                      key={c.key}
                      className={c.align === "right" ? "text-right tabular-nums" : undefined}
                    >
                      {c.render ? c.render(r) : String(get(r, c) ?? "—")}
                    </TableCell>
                  ))}
                </TableRow>
              ))
            )}
          </TableBody>
        </Table>
      </div>
    </div>
  );
}

const STATUS_TONE: Record<string, "default" | "secondary" | "destructive" | "outline"> = {
  pending: "outline",
  submitted: "outline",
  recorded: "outline",
  planned: "outline",
  approved: "default",
  verified: "default",
  issued: "default",
  posted: "default",
  dispatched: "default",
  rejected: "destructive",
  voided: "destructive",
  reversed: "destructive",
  cancelled: "destructive",
};
export function StatusBadge({ status }: { status: string }) {
  return (
    <Badge variant={STATUS_TONE[status] ?? "secondary"} className="capitalize">
      {status}
    </Badge>
  );
}

export function Field({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="space-y-1.5">
      <Label>{label}</Label>
      {children}
    </div>
  );
}

export function SimpleSelect({
  value,
  onChange,
  options,
  placeholder = "Select…",
  className,
}: {
  value: string;
  onChange: (v: string) => void;
  options: { value: string; label: string }[];
  placeholder?: string;
  className?: string;
}) {
  return (
    <Select value={value || undefined} onValueChange={onChange}>
      <SelectTrigger className={className}>
        <SelectValue placeholder={placeholder} />
      </SelectTrigger>
      <SelectContent>
        {options.map((o) => (
          <SelectItem key={o.value} value={o.value}>
            {o.label}
          </SelectItem>
        ))}
      </SelectContent>
    </Select>
  );
}

export type Line = { item_id: string; qty: string; price: string };
export const emptyLine = (): Line => ({ item_id: "", qty: "", price: "" });

// Item lines for receipts, requests, consumption and sales. `available`
// shows the stock a line may draw on; `price` adds a price/cost column.
export function LinesEditor({
  items,
  lines,
  setLines,
  price,
  available,
}: {
  items: JosItem[];
  lines: Line[];
  setLines: (l: Line[]) => void;
  price?: "cost" | "price";
  available?: (i: JosItem) => number;
}) {
  const set = (i: number, patch: Partial<Line>) =>
    setLines(lines.map((l, j) => (j === i ? { ...l, ...patch } : l)));
  return (
    <div className="space-y-2">
      {lines.map((l, i) => {
        const it = items.find((x) => x.item_id === l.item_id);
        return (
          <div key={i} className="grid grid-cols-12 items-end gap-2">
            <div className={price ? "col-span-12 sm:col-span-5" : "col-span-12 sm:col-span-7"}>
              <SimpleSelect
                value={l.item_id}
                onChange={(v) => {
                  const x = items.find((y) => y.item_id === v);
                  set(i, {
                    item_id: v,
                    price:
                      price === "price"
                        ? String(x?.selling_price ?? "")
                        : price === "cost"
                          ? String(x?.unit_cost ?? "")
                          : "",
                  });
                }}
                options={items
                  .filter((x) => x.active)
                  .map((x) => ({
                    value: x.item_id,
                    label: available
                      ? `${x.name} (${num(available(x))} ${x.unit} available)`
                      : `${x.name} (${x.unit})`,
                  }))}
                placeholder="Item"
              />
            </div>
            <div className="col-span-5 sm:col-span-3">
              <Input
                type="number"
                min={0}
                step="any"
                placeholder={`Qty${it ? ` (${it.unit})` : ""}`}
                value={l.qty}
                onChange={(e) => set(i, { qty: e.target.value })}
              />
            </div>
            {price && (
              <div className="col-span-5 sm:col-span-3">
                <Input
                  type="number"
                  min={0}
                  step="any"
                  placeholder={price === "cost" ? "Unit cost" : "Unit price"}
                  value={l.price}
                  onChange={(e) => set(i, { price: e.target.value })}
                />
              </div>
            )}
            <div className="col-span-2 sm:col-span-1">
              <Button
                type="button"
                variant="ghost"
                size="icon"
                onClick={() => setLines(lines.filter((_, j) => j !== i))}
                disabled={lines.length === 1}
              >
                <Trash2 className="h-4 w-4" />
              </Button>
            </div>
          </div>
        );
      })}
      <Button
        type="button"
        variant="outline"
        size="sm"
        onClick={() => setLines([...lines, emptyLine()])}
      >
        <Plus className="mr-1 h-4 w-4" /> Add line
      </Button>
    </div>
  );
}

export type LinePayload = { item_id: string; qty: number; unit_cost?: number; unit_price?: number };
export const linesPayload = (lines: Line[], priceKey?: "unit_cost" | "unit_price"): LinePayload[] =>
  lines
    .filter((l) => l.item_id && Number(l.qty) > 0)
    .map((l) => ({
      item_id: l.item_id,
      qty: Number(l.qty),
      ...(priceKey ? { [priceKey]: Number(l.price || 0) } : {}),
    }));

// A button that asks for a reason / note before acting.
export function ReasonButton({
  label,
  title,
  onConfirm,
  variant = "outline",
  required = true,
  disabled,
  extra,
}: {
  label: string;
  title: string;
  onConfirm: (reason: string) => void;
  variant?: "outline" | "destructive" | "default";
  required?: boolean;
  disabled?: boolean;
  extra?: ReactNode;
}) {
  const [open, setOpen] = useState(false);
  const [reason, setReason] = useState("");
  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm" variant={variant} disabled={disabled}>
          {label}
        </Button>
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>{title}</DialogTitle>
        </DialogHeader>
        {extra}
        <Field label={required ? "Reason (required)" : "Note (optional)"}>
          <Textarea value={reason} onChange={(e) => setReason(e.target.value)} />
        </Field>
        <DialogFooter>
          <Button
            variant={variant === "destructive" ? "destructive" : "default"}
            disabled={required && !reason.trim()}
            onClick={() => {
              onConfirm(reason.trim());
              setOpen(false);
              setReason("");
            }}
          >
            Confirm
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

export const fmtDate = (d: string | null | undefined) =>
  d ? new Date(d.length === 10 ? d + "T00:00:00" : d).toLocaleDateString("en-GB") : "—";
export const fmtDateTime = (d: string | null | undefined) =>
  d ? new Date(d).toLocaleString("en-GB") : "—";
export const shiftLabel = (s: string) => (s === "morning" ? "Morning" : "Afternoon");
