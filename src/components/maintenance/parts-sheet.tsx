// Lugbe Maintenance › Parts Inventory in the factory's spare parts sheet
// columns (user, 2026-12-06): S/N, Description, Opening stock, New stock,
// Total stock, Qty out, Received by, Closing stock -- for a day or a month,
// from the parts ledger, so every row tallies. Opening = stock at the start
// (the day before's Closing), New stock = everything that came in, Qty out =
// everything that went out for any reason, Total = Opening + New, Closing =
// Total − Qty out (next day's Opening). Also loads a month's paper sheet
// (rows pasted from Excel), refused unless every row tallies.
// Server: supabase/migrations/20261206120000_maintenance_parts_monthly_sheet.sql.
import { useMemo, useState, type ReactNode } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { FileUp } from "lucide-react";
import { num } from "@/lib/format";
import { localDay } from "@/lib/production-shift";
import { Card, CardContent } from "@/components/ui/card";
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
} from "@/components/ui/dialog";
import { ReportActions } from "@/components/shared/report-actions";
import { db, MAINTENANCE_QUERY_KEYS, type PartRow } from "./shared";

type SheetRow = {
  part_id: string;
  part_number: string | null;
  name: string;
  unit: string;
  category: string;
  is_active: boolean;
  opening: number;
  new_stock: number;
  total_stock: number;
  qty_out: number;
  received_by: string | null;
  closing: number;
};

const monthRange = (month: string) => {
  const [y, m] = month.split("-").map(Number);
  const last = new Date(y, m, 0).getDate();
  return { from: `${month}-01`, to: `${month}-${String(last).padStart(2, "0")}` };
};
const monthLabel = (month: string) =>
  new Date(`${month}-01T12:00:00`).toLocaleDateString("en-GB", { month: "long", year: "numeric" });
const dayLabel = (day: string) =>
  new Date(`${day}T12:00:00`).toLocaleDateString("en-GB", {
    day: "numeric",
    month: "long",
    year: "numeric",
  });
const prevMonth = () => {
  const d = new Date(`${localDay().slice(0, 7)}-15T12:00:00`);
  d.setMonth(d.getMonth() - 1);
  return d.toISOString().slice(0, 7);
};
const qty = (v: number | string) => (Number(v) ? num(Number(v)) : "");

// ------------------------------------------------------------ pasted sheet
type Parsed = {
  line: number;
  description: string;
  opening: number | null;
  new_stock: number | null;
  total_stock: number | null;
  qty_out: number | null;
  received_by: string;
  closing: number | null;
  problem: string | null;
};

const numOrNull = (s: string | undefined) => {
  const t = (s ?? "").replace(/[,\s]/g, "");
  if (t === "" || t === "-" || t === "—") return 0;
  return /^-?\d+(\.\d+)?$/.test(t) ? Number(t) : null;
};

// One CSV line, respecting quotes ("1,041,000").
function splitCsv(line: string) {
  const out: string[] = [];
  let cur = "";
  let q = false;
  for (const ch of line) {
    if (ch === '"') q = !q;
    else if (ch === "," && !q) {
      out.push(cur);
      cur = "";
    } else cur += ch;
  }
  out.push(cur);
  return out;
}

// Columns as on the sheet: S/N, Description, Opening, New, Total, Qty out,
// Received by, Closing. A row without the S/N (7 columns) is read the same
// way from Description on. Header and blank lines are skipped.
function parseSheet(text: string): Parsed[] {
  const rows: Parsed[] = [];
  const lines = text.split(/\r?\n/);
  lines.forEach((raw, i) => {
    if (!raw.trim()) return;
    let cells = (raw.includes("\t") ? raw.split("\t") : splitCsv(raw)).map((c) => c.trim());
    if (/^s\/?n$/i.test(cells[0]) || /description/i.test(cells.join(" "))) return;
    if (/^\d+\.?$/.test(cells[0]) && cells.length >= 8) cells = cells.slice(1);
    const [description, opening, newS, total, out, who, closing] = cells;
    const p: Parsed = {
      line: i + 1,
      description: (description ?? "").replace(/\s+/g, " "),
      opening: numOrNull(opening),
      new_stock: numOrNull(newS),
      total_stock: numOrNull(total),
      qty_out: numOrNull(out),
      received_by: who ?? "",
      closing: numOrNull(closing),
      problem: null,
    };
    if (!p.description) p.problem = "no description";
    else if ([p.opening, p.new_stock, p.total_stock, p.qty_out, p.closing].some((v) => v === null))
      p.problem = "a figure is not a number";
    else if (p.opening! + p.new_stock! !== p.total_stock!)
      p.problem = `opening ${p.opening} + new ${p.new_stock} ≠ total ${p.total_stock}`;
    else if (p.total_stock! - p.qty_out! !== p.closing!)
      p.problem = `total ${p.total_stock} − out ${p.qty_out} ≠ closing ${p.closing}`;
    rows.push(p);
  });
  return rows;
}

// ------------------------------------------------------------ the table
export function PartsSheetTable({
  factoryId,
  parts,
  canLoad,
  search,
  pendingOut,
  isLow,
  renderActions,
}: {
  factoryId: string | null | undefined;
  /** the parts that pass the page's filters (category, low stock, search) */
  parts: PartRow[];
  canLoad: boolean;
  search: ReactNode;
  pendingOut: Map<string, number>;
  isLow: (p: PartRow) => boolean;
  renderActions: (p: PartRow) => ReactNode;
}) {
  const [mode, setMode] = useState<"day" | "month">("day");
  const [day, setDay] = useState(localDay());
  const [month, setMonth] = useState(localDay().slice(0, 7));
  const [movedOnly, setMovedOnly] = useState(false);
  const { from, to } = mode === "day" ? { from: day, to: day } : monthRange(month);
  const period = mode === "day" ? dayLabel(day) : monthLabel(month);

  const sheet = useQuery({
    queryKey: ["maintenance-parts-sheet", factoryId, from, to],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await db.rpc("maintenance_parts_sheet", {
        p_factory: factoryId,
        p_from: from,
        p_to: to,
      });
      if (error) throw error;
      return (data ?? []) as SheetRow[];
    },
  });

  const byId = new Map(parts.map((p) => [p.id, p]));
  const rows = (sheet.data ?? [])
    .filter((r) => byId.has(r.part_id))
    .filter((r) => !movedOnly || Number(r.new_stock) || Number(r.qty_out));
  const sum = (k: keyof SheetRow) => rows.reduce((s, r) => s + Number(r[k] ?? 0), 0);

  return (
    <Card className="rounded-2xl">
      <CardContent className="space-y-3 overflow-x-auto pt-6">
        <div className="flex flex-wrap items-end justify-between gap-2">
          <div className="flex flex-wrap items-end gap-2">
            <div className="space-y-1">
              <Label className="text-xs">Show</Label>
              <Select value={mode} onValueChange={(v) => setMode(v as "day" | "month")}>
                <SelectTrigger className="w-32">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="day">Day</SelectItem>
                  <SelectItem value="month">Month</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1">
              <Label className="text-xs">{mode === "day" ? "Date" : "Month"}</Label>
              {mode === "day" ? (
                <Input
                  type="date"
                  className="w-44"
                  value={day}
                  onChange={(e) => e.target.value && setDay(e.target.value)}
                />
              ) : (
                <Input
                  type="month"
                  className="w-44"
                  value={month}
                  onChange={(e) => e.target.value && setMonth(e.target.value)}
                />
              )}
            </div>
            <Button
              variant={movedOnly ? "default" : "outline"}
              size="sm"
              onClick={() => setMovedOnly(!movedOnly)}
            >
              Only parts that moved
            </Button>
          </div>
          <div className="flex flex-wrap items-end gap-2">
            <ReportActions
              title={`Spare parts store report — ${period}`}
              fileName={`spare-parts-${mode === "day" ? day : month}`}
              columns={[
                { key: "sn", label: "S/N" },
                { key: "name", label: "Description" },
                { key: "opening", label: "Opening stock" },
                { key: "new_stock", label: "New stock" },
                { key: "total_stock", label: "Total stock" },
                { key: "qty_out", label: "Qty out" },
                { key: "received_by", label: "Received by" },
                { key: "closing", label: "Closing stock" },
              ]}
              rows={rows.map((r) => ({
                sn: r.part_number ?? "",
                name: r.name,
                opening: num(Number(r.opening)),
                new_stock: qty(r.new_stock),
                total_stock: num(Number(r.total_stock)),
                qty_out: qty(r.qty_out),
                received_by: r.received_by ?? "",
                closing: num(Number(r.closing)),
              }))}
            />
            {canLoad && <LoadSheetButton factoryId={factoryId} />}
          </div>
        </div>
        <p className="text-xs text-muted-foreground">
          Opening stock + New stock = Total stock; Total stock − Qty out = Closing stock. A day's
          Closing stock is the next day's Opening stock.
        </p>
        {search}
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>S/N</TableHead>
              <TableHead>Description</TableHead>
              <TableHead className="text-right">Opening stock</TableHead>
              <TableHead className="text-right">New stock</TableHead>
              <TableHead className="text-right">Total stock</TableHead>
              <TableHead className="text-right">Qty out</TableHead>
              <TableHead>Received by</TableHead>
              <TableHead className="text-right">Closing stock</TableHead>
              <TableHead></TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {rows.map((r) => {
              const p = byId.get(r.part_id)!;
              return (
                <TableRow key={r.part_id} className={r.is_active ? undefined : "opacity-60"}>
                  <TableCell>{r.part_number ?? "—"}</TableCell>
                  <TableCell className="font-medium">
                    {r.name}
                    {!r.is_active && (
                      <Badge variant="outline" className="ml-2">
                        Inactive
                      </Badge>
                    )}
                    {isLow(p) && (
                      <Badge variant="destructive" className="ml-2">
                        Low
                      </Badge>
                    )}
                    {pendingOut.has(p.id) && (
                      <div className="text-xs font-normal text-muted-foreground">
                        {num(pendingOut.get(p.id))} awaiting approval
                      </div>
                    )}
                  </TableCell>
                  <TableCell className="text-right">{num(Number(r.opening))}</TableCell>
                  <TableCell className="text-right">{qty(r.new_stock)}</TableCell>
                  <TableCell className="text-right">{num(Number(r.total_stock))}</TableCell>
                  <TableCell className="text-right">{qty(r.qty_out)}</TableCell>
                  <TableCell>{r.received_by ?? ""}</TableCell>
                  <TableCell className="text-right font-semibold">
                    {num(Number(r.closing))}
                  </TableCell>
                  <TableCell>{renderActions(p)}</TableCell>
                </TableRow>
              );
            })}
            {rows.length === 0 ? (
              <TableRow>
                <TableCell colSpan={9} className="py-8 text-center text-muted-foreground">
                  {sheet.isLoading
                    ? "Loading…"
                    : sheet.isError
                      ? "Couldn't load parts."
                      : "No parts for this period."}
                </TableCell>
              </TableRow>
            ) : (
              <TableRow>
                <TableCell colSpan={2} className="font-semibold">
                  TOTAL
                </TableCell>
                <TableCell className="text-right font-semibold">{num(sum("opening"))}</TableCell>
                <TableCell className="text-right font-semibold">{num(sum("new_stock"))}</TableCell>
                <TableCell className="text-right font-semibold">
                  {num(sum("total_stock"))}
                </TableCell>
                <TableCell className="text-right font-semibold">{num(sum("qty_out"))}</TableCell>
                <TableCell />
                <TableCell className="text-right font-semibold">{num(sum("closing"))}</TableCell>
                <TableCell />
              </TableRow>
            )}
          </TableBody>
        </Table>
      </CardContent>
    </Card>
  );
}

// ------------------------------------------------------------ load a paper sheet
function LoadSheetButton({ factoryId }: { factoryId: string | null | undefined }) {
  const qc = useQueryClient();
  const [loadOpen, setLoadOpen] = useState(false);
  const [loadMonth, setLoadMonth] = useState(prevMonth());
  const [text, setText] = useState("");
  const parsed = useMemo(() => parseSheet(text), [text]);
  const bad = parsed.filter((p) => p.problem);
  const [result, setResult] = useState<{ line: number; description: string; result: string }[]>([]);

  const load = useMutation({
    mutationFn: async () => {
      const { data, error } = await db.rpc("import_maintenance_parts_sheet", {
        p_factory: factoryId,
        p_month: `${loadMonth}-01`,
        p_rows: parsed.map((p) => ({
          description: p.description,
          opening: p.opening,
          new_stock: p.new_stock,
          total_stock: p.total_stock,
          qty_out: p.qty_out,
          received_by: p.received_by,
          closing: p.closing,
        })),
      });
      if (error) throw error;
      return (data ?? []) as { line: number; description: string; result: string }[];
    },
    onSuccess: (res) => {
      const loaded = res.filter((r) => r.result.startsWith("loaded")).length;
      toast.success(`${loaded} of ${res.length} parts loaded`);
      setResult(res);
      MAINTENANCE_QUERY_KEYS.forEach((queryKey) => qc.invalidateQueries({ queryKey }));
      qc.invalidateQueries({ queryKey: ["maintenance-parts-sheet"] });
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const readFile = async (f: File | undefined) => {
    if (!f) return;
    setText(await f.text());
    setResult([]);
  };

  return (
    <>
      <Button
        size="sm"
        variant="outline"
        onClick={() => {
          setResult([]);
          setLoadOpen(true);
        }}
      >
        <FileUp className="mr-2 h-4 w-4" /> Load sheet
      </Button>
      <Dialog open={loadOpen} onOpenChange={setLoadOpen}>
        <DialogContent className="max-h-[90vh] max-w-4xl overflow-y-auto">
          <DialogHeader>
            <DialogTitle>Load the spare parts sheet</DialogTitle>
          </DialogHeader>
          <div className="space-y-3">
            <p className="text-sm text-muted-foreground">
              In Excel, select the rows from S/N to Closing stock, copy, and paste them below (or
              pick a .csv file). Columns: S/N, Description, Opening, New, Total, Qty out, Received
              by, Closing. Every row must tally before anything is loaded. A part already in Parts
              Inventory with stock is left as it is.
            </p>
            <div className="flex flex-wrap items-end gap-3">
              <div className="space-y-1">
                <Label>Sheet month</Label>
                <Input
                  type="month"
                  className="w-44"
                  value={loadMonth}
                  onChange={(e) => e.target.value && setLoadMonth(e.target.value)}
                />
              </div>
              <div className="space-y-1">
                <Label>Or a .csv file</Label>
                <Input
                  type="file"
                  accept=".csv,.txt,.tsv"
                  onChange={(e) => readFile(e.target.files?.[0])}
                />
              </div>
            </div>
            <Textarea
              rows={8}
              value={text}
              onChange={(e) => {
                setText(e.target.value);
                setResult([]);
              }}
              placeholder={"1\tELECTRIC MOTOR AUTO SHRINK\t2\t\t2\t\t\t2"}
              className="font-mono text-xs"
            />
            {parsed.length > 0 && (
              <div className="text-sm">
                {parsed.length} rows read ·{" "}
                {bad.length === 0 ? (
                  <Badge variant="secondary">all tally</Badge>
                ) : (
                  <Badge variant="destructive">{bad.length} do not tally — fix them first</Badge>
                )}
              </div>
            )}
            {parsed.length > 0 && result.length === 0 && (
              <div className="max-h-80 overflow-y-auto rounded border">
                <Table>
                  <TableHeader>
                    <TableRow>
                      <TableHead>#</TableHead>
                      <TableHead>Description</TableHead>
                      <TableHead className="text-right">Opening</TableHead>
                      <TableHead className="text-right">New</TableHead>
                      <TableHead className="text-right">Total</TableHead>
                      <TableHead className="text-right">Out</TableHead>
                      <TableHead>Received by</TableHead>
                      <TableHead className="text-right">Closing</TableHead>
                      <TableHead>Check</TableHead>
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {parsed.map((p, i) => (
                      <TableRow
                        key={p.line}
                        className={p.problem ? "bg-destructive/10" : undefined}
                      >
                        <TableCell>{i + 1}</TableCell>
                        <TableCell>{p.description}</TableCell>
                        <TableCell className="text-right">{p.opening ?? "?"}</TableCell>
                        <TableCell className="text-right">{p.new_stock || ""}</TableCell>
                        <TableCell className="text-right">{p.total_stock ?? "?"}</TableCell>
                        <TableCell className="text-right">{p.qty_out || ""}</TableCell>
                        <TableCell>{p.received_by}</TableCell>
                        <TableCell className="text-right">{p.closing ?? "?"}</TableCell>
                        <TableCell className="text-xs">
                          {p.problem ? <span className="text-destructive">{p.problem}</span> : "✓"}
                        </TableCell>
                      </TableRow>
                    ))}
                  </TableBody>
                </Table>
              </div>
            )}
            {result.length > 0 && (
              <div className="max-h-80 overflow-y-auto rounded border">
                <Table>
                  <TableHeader>
                    <TableRow>
                      <TableHead>#</TableHead>
                      <TableHead>Part</TableHead>
                      <TableHead>Result</TableHead>
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {result.map((r) => (
                      <TableRow key={r.line}>
                        <TableCell>{r.line}</TableCell>
                        <TableCell>{r.description}</TableCell>
                        <TableCell
                          className={r.result.startsWith("NOT") ? "text-destructive" : undefined}
                        >
                          {r.result}
                        </TableCell>
                      </TableRow>
                    ))}
                  </TableBody>
                </Table>
              </div>
            )}
          </div>
          <DialogFooter>
            <Button variant="outline" onClick={() => setLoadOpen(false)}>
              Close
            </Button>
            {result.length === 0 && (
              <Button
                disabled={parsed.length === 0 || bad.length > 0 || load.isPending}
                onClick={() => load.mutate()}
              >
                Load {parsed.length || ""} parts for {monthLabel(loadMonth)}
              </Button>
            )}
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </>
  );
}
