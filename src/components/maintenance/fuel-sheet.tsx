// Lugbe Maintenance keeps the factory's monthly maintenance sheet (user,
// 2026-12-06): diesel / petrol / engine oil / coding solvent drawn from the
// Lugbe Store (a use comes off the Store at once, a purchase comes in),
// electricity, approved purchases, repairs & services, and the month's sheet
// (sections A-G) printed on the letterhead.
// Server: supabase/migrations/20261206110000_lugbe_maintenance_fuel_sheet.sql.
import { useMemo, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import jsPDF from "jspdf";
import autoTable from "jspdf-autotable";
import { Fuel, Pencil, Plus, Printer, Trash2, PackagePlus } from "lucide-react";
import { money, num } from "@/lib/format";
import { localDay } from "@/lib/production-shift";
import { useFactorySettings } from "@/lib/use-factory";
import { useCurrentUserName } from "@/lib/use-current-user";
import {
  drawLetterhead,
  finishPdf,
  letterheadPrintedBy,
  letterheadSection,
  letterheadTable,
  type CompanyLike,
} from "@/lib/pdf";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { MoneyInput } from "@/components/ui/money-input";
import { Label } from "@/components/ui/label";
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
import { db } from "./shared";

export type SheetVehicle = { id: string; plate_number: string };

type StockItem = {
  id: string;
  name: string;
  unit: string | null;
  kind: "fuel" | "oil" | "solvent";
  stock: number;
  unit_cost: number | null;
  opening: number;
  closing: number;
};
type StockMove = {
  id: string;
  material_id: string;
  type: string;
  quantity: number;
  unit_cost: number | null;
  reference: string | null;
  reason: string | null;
  at: string;
  before: number | null;
  after: number | null;
  by: string | null;
};
type Entry = {
  id: string;
  expense_number: string;
  expense_date: string;
  category: string;
  description: string | null;
  amount: number;
  vehicle_id: string | null;
  asset_name: string | null;
  driver_name: string | null;
  line_kind: string | null;
  quantity: number | null;
  unit_price: number | null;
  material_id: string | null;
  movement_id: string | null;
  approved_by_text: string | null;
  paid_by_text: string | null;
  payment_method: string | null;
  details: Record<string, number | string | null> | null;
  approval_status: "pending_review" | "approved" | "rejected";
  vehicles?: { plate_number: string } | null;
};

const KIND_LABEL: Record<string, string> = { fuel: "Fuel", oil: "Engine oil", solvent: "Solvent" };
// Suggestions for "what it was for" when it is not a vehicle (the sheet's rows).
const ASSETS = ["600KVA GEN", "55KVA GEN", "TOP UP", "ROTWELL CODER", "BIZACODE CODER", "FACTORY"];

const monthRange = (month: string) => {
  const [y, m] = month.split("-").map(Number);
  const last = new Date(y, m, 0).getDate();
  return { from: `${month}-01`, to: `${month}-${String(last).padStart(2, "0")}` };
};
const monthLabel = (month: string) =>
  new Date(`${month}-01T12:00:00`).toLocaleDateString("en-GB", { month: "long", year: "numeric" });
const dayOf = (iso: string) =>
  new Date(iso).toLocaleDateString("en-CA", { timeZone: "Africa/Lagos" });
const ddmmyyyy = (d: string) => d.split("-").reverse().join("/");
const forOf = (e: Entry) => e.vehicles?.plate_number ?? e.asset_name ?? "—";

export function useStockSheet(factoryId: string | null | undefined, from: string, to: string) {
  return useQuery({
    queryKey: ["maintenance-stock-sheet", factoryId, from, to],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await db.rpc("maintenance_stock_sheet", {
        p_factory: factoryId,
        p_from: from,
        p_to: to,
      });
      if (error) throw error;
      return data as { items: StockItem[]; moves: StockMove[] };
    },
  });
}

function useMonthEntries(factoryId: string | null | undefined, from: string, to: string) {
  return useQuery({
    queryKey: ["maintenance-sheet-entries", factoryId, from, to],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await db
        .from("maintenance_expenses")
        .select("*, vehicles(plate_number)")
        .eq("factory_id", factoryId)
        .gte("expense_date", from)
        .lte("expense_date", to)
        .order("expense_date")
        .order("created_at")
        .limit(5000);
      if (error) throw error;
      return (data ?? []) as Entry[];
    },
  });
}

function useInvalidate() {
  const qc = useQueryClient();
  return () => {
    for (const k of [
      "maintenance-stock-sheet",
      "maintenance-sheet-entries",
      "maintenance-expenses",
      "maintenance-expense-heads",
    ])
      qc.invalidateQueries({ queryKey: [k] });
  };
}

function MonthPicker({ value, onChange }: { value: string; onChange: (v: string) => void }) {
  return (
    <div className="space-y-1">
      <Label className="text-xs">Month</Label>
      <Input
        type="month"
        className="w-44"
        value={value}
        onChange={(e) => e.target.value && onChange(e.target.value)}
      />
    </div>
  );
}

// Vehicle from the list, or a typed generator / other ("For").
function ForPicker({
  vehicles,
  vehicleId,
  asset,
  onChange,
}: {
  vehicles: SheetVehicle[];
  vehicleId: string;
  asset: string;
  onChange: (vehicleId: string, asset: string) => void;
}) {
  const OTHER = "__asset__";
  const sel = vehicleId || (asset ? OTHER : "");
  return (
    <div className="grid gap-2 sm:grid-cols-2">
      <div className="space-y-1">
        <Label>Vehicle / generator</Label>
        <Select
          value={sel}
          onValueChange={(v) => (v === OTHER ? onChange("", asset || ASSETS[0]) : onChange(v, ""))}
        >
          <SelectTrigger>
            <SelectValue placeholder="Pick…" />
          </SelectTrigger>
          <SelectContent>
            {vehicles.map((v) => (
              <SelectItem key={v.id} value={v.id}>
                {v.plate_number}
              </SelectItem>
            ))}
            <SelectItem value={OTHER}>Generator / other (type it)</SelectItem>
          </SelectContent>
        </Select>
      </div>
      {sel === OTHER && (
        <div className="space-y-1">
          <Label>Generator / other</Label>
          <Input
            list="maintenance-assets"
            value={asset}
            onChange={(e) => onChange("", e.target.value)}
            placeholder="600KVA GEN"
          />
          <datalist id="maintenance-assets">
            {ASSETS.map((a) => (
              <option key={a} value={a} />
            ))}
          </datalist>
        </div>
      )}
    </div>
  );
}

// ============================================================ Fuel & Oil
const emptyUse = () => ({
  id: "",
  material_id: "",
  expense_date: localDay(),
  vehicle_id: "",
  asset_name: "",
  driver_name: "",
  quantity: 0,
  unit_price: 0,
  amount: 0,
  description: "",
});
const emptyReceipt = () => ({
  material_id: "",
  date: localDay(),
  quantity: 0,
  unit_price: 0,
  amount: 0,
  receipt_no: "",
  supplier: "",
});

export function FuelOilTab({
  factoryId,
  vehicles,
  canCreate,
  canEdit,
  canDelete,
}: {
  factoryId: string | null | undefined;
  vehicles: SheetVehicle[];
  canCreate: boolean;
  canEdit: boolean;
  canDelete: boolean;
}) {
  const [month, setMonth] = useState(localDay().slice(0, 7));
  const { from, to } = monthRange(month);
  const sheet = useStockSheet(factoryId, from, to);
  const entries = useMonthEntries(factoryId, from, to);
  const invalidate = useInvalidate();
  const items = sheet.data?.items ?? [];
  const itemName = new Map(items.map((i) => [i.id, i]));
  const uses = (entries.data ?? []).filter((e) => e.material_id);
  const receipts = (sheet.data?.moves ?? []).filter(
    (m) => m.type === "received" && /^Bought \(Maintenance\)/.test(m.reason ?? ""),
  );

  const [useForm, setUseForm] = useState<ReturnType<typeof emptyUse> | null>(null);
  const [rcv, setRcv] = useState<ReturnType<typeof emptyReceipt> | null>(null);

  const saveUse = useMutation({
    mutationFn: async (f: ReturnType<typeof emptyUse>) => {
      const { data, error } = await db.rpc("save_maintenance_stock_use", {
        payload: {
          ...f,
          id: f.id || null,
          factory_id: factoryId,
          quantity: f.quantity || null,
          unit_price: f.unit_price || null,
          amount: f.amount || null,
        },
      });
      if (error) throw error;
      return data as { store_after: number };
    },
    onSuccess: (d) => {
      toast.success(`Saved — Store now holds ${num(d.store_after)}`);
      setUseForm(null);
      invalidate();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  const removeUse = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await db.rpc("delete_maintenance_expense", { p_id: id });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Removed — the quantity is back in the Store");
      invalidate();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  const saveRcv = useMutation({
    mutationFn: async (f: ReturnType<typeof emptyReceipt>) => {
      const { data, error } = await db.rpc("maintenance_receive_stock", {
        payload: {
          ...f,
          factory_id: factoryId,
          unit_price: f.unit_price || null,
          amount: f.amount || null,
        },
      });
      if (error) throw error;
      return data as { store_after: number };
    },
    onSuccess: (d) => {
      toast.success(`Received — Store now holds ${num(d.store_after)}`);
      setRcv(null);
      invalidate();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  const removeRcv = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await db.rpc("maintenance_remove_receipt", { p_id: id });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Receipt removed");
      invalidate();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const pickedUse = useForm ? itemName.get(useForm.material_id) : undefined;

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-end justify-between gap-2">
        <MonthPicker value={month} onChange={setMonth} />
        {canCreate && (
          <div className="flex gap-2">
            <Button variant="outline" onClick={() => setRcv(emptyReceipt())}>
              <PackagePlus className="mr-2 h-4 w-4" /> Receive (bought)
            </Button>
            <Button onClick={() => setUseForm(emptyUse())}>
              <Fuel className="mr-2 h-4 w-4" /> Log use
            </Button>
          </div>
        )}
      </div>

      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-5">
        {items.map((i) => (
          <Card key={i.id} className="rounded-2xl">
            <CardHeader className="pb-1">
              <CardTitle className="text-xs font-medium text-muted-foreground">{i.name}</CardTitle>
            </CardHeader>
            <CardContent>
              <div className="text-xl font-semibold">
                {num(i.stock)} <span className="text-xs font-normal">{i.unit}</span>
              </div>
              <div className="text-[11px] text-muted-foreground">
                {monthLabel(month)}: opened {num(i.opening)}, closes {num(i.closing)}
              </div>
            </CardContent>
          </Card>
        ))}
        {!sheet.isLoading && items.length === 0 && (
          <p className="text-sm text-muted-foreground">
            No fuel, oil or solvent items in this factory's Store yet.
          </p>
        )}
      </div>

      <Card className="rounded-2xl">
        <CardHeader>
          <CardTitle className="text-base">Used — {monthLabel(month)}</CardTitle>
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Date</TableHead>
                <TableHead>Item</TableHead>
                <TableHead>For</TableHead>
                <TableHead>Driver / officer</TableHead>
                <TableHead className="text-right">Qty</TableHead>
                <TableHead className="text-right">Rate</TableHead>
                <TableHead className="text-right">Total</TableHead>
                <TableHead>Purpose</TableHead>
                <TableHead />
              </TableRow>
            </TableHeader>
            <TableBody>
              {uses.map((e) => (
                <TableRow key={e.id}>
                  <TableCell>{ddmmyyyy(e.expense_date)}</TableCell>
                  <TableCell>{itemName.get(e.material_id!)?.name ?? e.category}</TableCell>
                  <TableCell>{forOf(e)}</TableCell>
                  <TableCell>{e.driver_name ?? "—"}</TableCell>
                  <TableCell className="text-right">{num(Number(e.quantity ?? 0))}</TableCell>
                  <TableCell className="text-right">
                    {e.unit_price ? num(Number(e.unit_price)) : "—"}
                  </TableCell>
                  <TableCell className="text-right">{money(Number(e.amount))}</TableCell>
                  <TableCell className="max-w-48 text-muted-foreground">
                    {e.description ?? "—"}
                  </TableCell>
                  <TableCell className="whitespace-nowrap">
                    {e.approval_status === "approved" ? (
                      <Badge variant="secondary">Approved</Badge>
                    ) : (
                      <>
                        {canEdit && (
                          <Button
                            variant="ghost"
                            size="icon"
                            aria-label="Correct"
                            onClick={() =>
                              setUseForm({
                                id: e.id,
                                material_id: e.material_id ?? "",
                                expense_date: e.expense_date,
                                vehicle_id: e.vehicle_id ?? "",
                                asset_name: e.asset_name ?? "",
                                driver_name: e.driver_name ?? "",
                                quantity: Number(e.quantity ?? 0),
                                unit_price: Number(e.unit_price ?? 0),
                                amount: Number(e.amount),
                                description: e.description ?? "",
                              })
                            }
                          >
                            <Pencil className="h-4 w-4" />
                          </Button>
                        )}
                        {canDelete && (
                          <Button
                            variant="ghost"
                            size="icon"
                            aria-label="Remove"
                            onClick={() =>
                              confirm("Remove this use? The quantity goes back into the Store.") &&
                              removeUse.mutate(e.id)
                            }
                          >
                            <Trash2 className="h-4 w-4 text-destructive" />
                          </Button>
                        )}
                      </>
                    )}
                  </TableCell>
                </TableRow>
              ))}
              {uses.length === 0 && (
                <TableRow>
                  <TableCell colSpan={9} className="py-6 text-center text-muted-foreground">
                    {entries.isLoading ? "Loading…" : "Nothing used this month."}
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Card className="rounded-2xl">
        <CardHeader>
          <CardTitle className="text-base">Bought — {monthLabel(month)}</CardTitle>
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Date</TableHead>
                <TableHead>Item</TableHead>
                <TableHead className="text-right">Qty</TableHead>
                <TableHead className="text-right">Price per unit</TableHead>
                <TableHead>Details</TableHead>
                <TableHead>By</TableHead>
                <TableHead />
              </TableRow>
            </TableHeader>
            <TableBody>
              {receipts.map((m) => (
                <TableRow key={m.id}>
                  <TableCell>{ddmmyyyy(dayOf(m.at))}</TableCell>
                  <TableCell>{itemName.get(m.material_id)?.name ?? "—"}</TableCell>
                  <TableCell className="text-right">{num(Number(m.quantity))}</TableCell>
                  <TableCell className="text-right">{num(Number(m.unit_cost ?? 0))}</TableCell>
                  <TableCell className="max-w-64 text-muted-foreground">{m.reason}</TableCell>
                  <TableCell>{m.by ?? "—"}</TableCell>
                  <TableCell>
                    {canEdit && (
                      <Button
                        variant="ghost"
                        size="icon"
                        aria-label="Remove receipt"
                        onClick={() =>
                          confirm("Remove this receipt? It comes off the Store.") &&
                          removeRcv.mutate(m.id)
                        }
                      >
                        <Trash2 className="h-4 w-4 text-destructive" />
                      </Button>
                    )}
                  </TableCell>
                </TableRow>
              ))}
              {receipts.length === 0 && (
                <TableRow>
                  <TableCell colSpan={7} className="py-6 text-center text-muted-foreground">
                    Nothing bought this month.
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Dialog open={!!useForm} onOpenChange={(o) => !o && setUseForm(null)}>
        <DialogContent className="max-w-lg">
          <DialogHeader>
            <DialogTitle>
              {useForm?.id ? "Correct use" : "Log fuel / oil / solvent used"}
            </DialogTitle>
          </DialogHeader>
          {useForm && (
            <div className="space-y-3">
              <div className="grid gap-2 sm:grid-cols-2">
                <div className="space-y-1">
                  <Label>Item (from the Store)</Label>
                  <Select
                    value={useForm.material_id}
                    onValueChange={(v) =>
                      setUseForm({
                        ...useForm,
                        material_id: v,
                        unit_price: useForm.unit_price || Number(itemName.get(v)?.unit_cost ?? 0),
                      })
                    }
                  >
                    <SelectTrigger>
                      <SelectValue placeholder="Pick…" />
                    </SelectTrigger>
                    <SelectContent>
                      {items.map((i) => (
                        <SelectItem key={i.id} value={i.id}>
                          {i.name} — {num(i.stock)} {i.unit}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
                <div className="space-y-1">
                  <Label>Date</Label>
                  <Input
                    type="date"
                    max={localDay()}
                    value={useForm.expense_date}
                    onChange={(e) => setUseForm({ ...useForm, expense_date: e.target.value })}
                  />
                </div>
              </div>
              <ForPicker
                vehicles={vehicles}
                vehicleId={useForm.vehicle_id}
                asset={useForm.asset_name}
                onChange={(vehicle_id, asset_name) =>
                  setUseForm({ ...useForm, vehicle_id, asset_name })
                }
              />
              <div className="space-y-1">
                <Label>Driver / officer</Label>
                <Input
                  value={useForm.driver_name}
                  onChange={(e) => setUseForm({ ...useForm, driver_name: e.target.value })}
                  placeholder="PAUL/MIKE"
                />
              </div>
              <div className="grid gap-2 sm:grid-cols-3">
                <div className="space-y-1">
                  <Label>Quantity {pickedUse?.unit ? `(${pickedUse.unit})` : ""}</Label>
                  <MoneyInput
                    value={useForm.quantity}
                    onChange={(v) => setUseForm({ ...useForm, quantity: v })}
                  />
                </div>
                <div className="space-y-1">
                  <Label>Rate (₦)</Label>
                  <MoneyInput
                    value={useForm.unit_price}
                    onChange={(v) => setUseForm({ ...useForm, unit_price: v })}
                  />
                </div>
                <div className="space-y-1">
                  <Label>Total (₦)</Label>
                  <MoneyInput
                    value={useForm.amount}
                    onChange={(v) => setUseForm({ ...useForm, amount: v })}
                    placeholder={num(useForm.quantity * useForm.unit_price)}
                  />
                </div>
              </div>
              <p className="text-xs text-muted-foreground">
                Total left empty = quantity × rate. Type it when the receipt's total differs.
              </p>
              <div className="space-y-1">
                <Label>Purpose</Label>
                <Input
                  value={useForm.description}
                  onChange={(e) => setUseForm({ ...useForm, description: e.target.value })}
                  placeholder="SERVICING / TOP UP"
                />
              </div>
            </div>
          )}
          <DialogFooter>
            <Button variant="outline" onClick={() => setUseForm(null)}>
              Cancel
            </Button>
            <Button disabled={saveUse.isPending} onClick={() => useForm && saveUse.mutate(useForm)}>
              Save
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Dialog open={!!rcv} onOpenChange={(o) => !o && setRcv(null)}>
        <DialogContent className="max-w-lg">
          <DialogHeader>
            <DialogTitle>Receive into the Store (bought)</DialogTitle>
          </DialogHeader>
          {rcv && (
            <div className="space-y-3">
              <div className="grid gap-2 sm:grid-cols-2">
                <div className="space-y-1">
                  <Label>Item</Label>
                  <Select
                    value={rcv.material_id}
                    onValueChange={(v) => setRcv({ ...rcv, material_id: v })}
                  >
                    <SelectTrigger>
                      <SelectValue placeholder="Pick…" />
                    </SelectTrigger>
                    <SelectContent>
                      {items.map((i) => (
                        <SelectItem key={i.id} value={i.id}>
                          {i.name}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
                <div className="space-y-1">
                  <Label>Date</Label>
                  <Input
                    type="date"
                    max={localDay()}
                    value={rcv.date}
                    onChange={(e) => setRcv({ ...rcv, date: e.target.value })}
                  />
                </div>
              </div>
              <div className="grid gap-2 sm:grid-cols-3">
                <div className="space-y-1">
                  <Label>Quantity</Label>
                  <MoneyInput
                    value={rcv.quantity}
                    onChange={(v) => setRcv({ ...rcv, quantity: v })}
                  />
                </div>
                <div className="space-y-1">
                  <Label>Price per unit (₦)</Label>
                  <MoneyInput
                    value={rcv.unit_price}
                    onChange={(v) => setRcv({ ...rcv, unit_price: v })}
                  />
                </div>
                <div className="space-y-1">
                  <Label>Total (₦)</Label>
                  <MoneyInput
                    value={rcv.amount}
                    onChange={(v) => setRcv({ ...rcv, amount: v })}
                    placeholder={num(rcv.quantity * rcv.unit_price)}
                  />
                </div>
              </div>
              <div className="grid gap-2 sm:grid-cols-2">
                <div className="space-y-1">
                  <Label>Receipt no.</Label>
                  <Input
                    value={rcv.receipt_no}
                    onChange={(e) => setRcv({ ...rcv, receipt_no: e.target.value })}
                  />
                </div>
                <div className="space-y-1">
                  <Label>Supplier</Label>
                  <Input
                    value={rcv.supplier}
                    onChange={(e) => setRcv({ ...rcv, supplier: e.target.value })}
                  />
                </div>
              </div>
            </div>
          )}
          <DialogFooter>
            <Button variant="outline" onClick={() => setRcv(null)}>
              Cancel
            </Button>
            <Button disabled={saveRcv.isPending} onClick={() => rcv && saveRcv.mutate(rcv)}>
              Receive
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}

// ============================================================ Bills & Repairs
type EntryKind = "purchase" | "repair" | "electricity";
const ENTRY_LABEL: Record<EntryKind, string> = {
  purchase: "Approved purchase",
  repair: "Repair / service",
  electricity: "Electricity bill",
};
const emptyEntry = (kind: EntryKind) => ({
  id: "",
  kind,
  expense_date: localDay(),
  description: "",
  amount: 0,
  vehicle_id: "",
  asset_name: "",
  approved_by: "MD/CEO",
  paid_by: "ACCT",
  payment_method: "",
  consumption: 0,
  current_bill: 0,
  vat: 0,
  arrears: 0,
  rate: 0,
});

export function BillsRepairsTab({
  factoryId,
  vehicles,
  canCreate,
  canEdit,
  canDelete,
}: {
  factoryId: string | null | undefined;
  vehicles: SheetVehicle[];
  canCreate: boolean;
  canEdit: boolean;
  canDelete: boolean;
}) {
  const [month, setMonth] = useState(localDay().slice(0, 7));
  const { from, to } = monthRange(month);
  const entries = useMonthEntries(factoryId, from, to);
  const invalidate = useInvalidate();
  const rows = (entries.data ?? []).filter((e) =>
    ["purchase", "repair", "electricity"].includes(e.line_kind ?? ""),
  );
  const [form, setForm] = useState<ReturnType<typeof emptyEntry> | null>(null);

  const save = useMutation({
    mutationFn: async (f: ReturnType<typeof emptyEntry>) => {
      const elec = f.kind === "electricity";
      const amount = elec && !f.amount ? f.current_bill + f.vat + f.arrears : f.amount;
      const { error } = await db.rpc("save_maintenance_entry", {
        payload: {
          id: f.id || null,
          factory_id: factoryId,
          kind: f.kind,
          expense_date: f.expense_date,
          description: f.description,
          amount,
          vehicle_id: f.vehicle_id || null,
          asset_name: f.asset_name,
          approved_by: f.approved_by,
          paid_by: f.paid_by,
          payment_method: f.payment_method,
          details: elec
            ? {
                consumption: f.consumption,
                current_bill: f.current_bill,
                vat: f.vat,
                arrears: f.arrears,
                rate: f.rate,
              }
            : null,
        },
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Saved");
      setForm(null);
      invalidate();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  const remove = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await db.rpc("delete_maintenance_expense", { p_id: id });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Removed");
      invalidate();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const total = rows.reduce((s, r) => s + Number(r.amount), 0);

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-end justify-between gap-2">
        <MonthPicker value={month} onChange={setMonth} />
        {canCreate && (
          <div className="flex flex-wrap gap-2">
            {(Object.keys(ENTRY_LABEL) as EntryKind[]).map((k) => (
              <Button
                key={k}
                variant={k === "repair" ? "default" : "outline"}
                onClick={() => setForm(emptyEntry(k))}
              >
                <Plus className="mr-2 h-4 w-4" /> {ENTRY_LABEL[k]}
              </Button>
            ))}
          </div>
        )}
      </div>
      <Card className="rounded-2xl">
        <CardContent className="overflow-x-auto pt-6">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Date</TableHead>
                <TableHead>Type</TableHead>
                <TableHead>Description</TableHead>
                <TableHead>Vehicle / for</TableHead>
                <TableHead className="text-right">Amount</TableHead>
                <TableHead>Approved by</TableHead>
                <TableHead>Paid by</TableHead>
                <TableHead />
              </TableRow>
            </TableHeader>
            <TableBody>
              {rows.map((e) => (
                <TableRow key={e.id}>
                  <TableCell>{ddmmyyyy(e.expense_date)}</TableCell>
                  <TableCell>{ENTRY_LABEL[e.line_kind as EntryKind]}</TableCell>
                  <TableCell className="max-w-72">{e.description}</TableCell>
                  <TableCell>{e.vehicles?.plate_number ?? e.asset_name ?? "—"}</TableCell>
                  <TableCell className="text-right">{money(Number(e.amount))}</TableCell>
                  <TableCell>{e.approved_by_text ?? "—"}</TableCell>
                  <TableCell>{e.paid_by_text ?? "—"}</TableCell>
                  <TableCell className="whitespace-nowrap">
                    {e.approval_status === "approved" ? (
                      <Badge variant="secondary">Approved</Badge>
                    ) : (
                      <>
                        {canEdit && (
                          <Button
                            variant="ghost"
                            size="icon"
                            aria-label="Correct"
                            onClick={() => {
                              const d = (e.details ?? {}) as Record<string, number>;
                              setForm({
                                ...emptyEntry(e.line_kind as EntryKind),
                                id: e.id,
                                expense_date: e.expense_date,
                                description: e.description ?? "",
                                amount: Number(e.amount),
                                vehicle_id: e.vehicle_id ?? "",
                                asset_name: e.asset_name ?? "",
                                approved_by: e.approved_by_text ?? "",
                                paid_by: e.paid_by_text ?? "",
                                payment_method: e.payment_method ?? "",
                                consumption: Number(d.consumption ?? 0),
                                current_bill: Number(d.current_bill ?? 0),
                                vat: Number(d.vat ?? 0),
                                arrears: Number(d.arrears ?? 0),
                                rate: Number(d.rate ?? 0),
                              });
                            }}
                          >
                            <Pencil className="h-4 w-4" />
                          </Button>
                        )}
                        {canDelete && (
                          <Button
                            variant="ghost"
                            size="icon"
                            aria-label="Remove"
                            onClick={() => confirm("Remove this entry?") && remove.mutate(e.id)}
                          >
                            <Trash2 className="h-4 w-4 text-destructive" />
                          </Button>
                        )}
                      </>
                    )}
                  </TableCell>
                </TableRow>
              ))}
              {rows.length === 0 ? (
                <TableRow>
                  <TableCell colSpan={8} className="py-6 text-center text-muted-foreground">
                    {entries.isLoading ? "Loading…" : "Nothing recorded this month."}
                  </TableCell>
                </TableRow>
              ) : (
                <TableRow>
                  <TableCell colSpan={4} className="font-semibold">
                    TOTAL
                  </TableCell>
                  <TableCell className="text-right font-semibold">{money(total)}</TableCell>
                  <TableCell colSpan={3} />
                </TableRow>
              )}
            </TableBody>
          </Table>
          <p className="mt-3 text-xs text-muted-foreground">
            Other expenses go on the Expenses tab, as before.
          </p>
        </CardContent>
      </Card>

      <Dialog open={!!form} onOpenChange={(o) => !o && setForm(null)}>
        <DialogContent className="max-w-lg">
          <DialogHeader>
            <DialogTitle>
              {form?.id ? "Correct" : "Record"} {form ? ENTRY_LABEL[form.kind].toLowerCase() : ""}
            </DialogTitle>
          </DialogHeader>
          {form && (
            <div className="space-y-3">
              <div className="space-y-1">
                <Label>Date</Label>
                <Input
                  type="date"
                  max={localDay()}
                  value={form.expense_date}
                  onChange={(e) => setForm({ ...form, expense_date: e.target.value })}
                />
              </div>
              {form.kind === "electricity" ? (
                <div className="grid gap-2 sm:grid-cols-3">
                  {(
                    [
                      ["consumption", "Consumption"],
                      ["current_bill", "Current bill (₦)"],
                      ["vat", "VAT (₦)"],
                      ["arrears", "Arrears (₦)"],
                      ["rate", "Rate"],
                      ["amount", "Amount due (₦)"],
                    ] as const
                  ).map(([k, label]) => (
                    <div key={k} className="space-y-1">
                      <Label>{label}</Label>
                      <MoneyInput
                        value={form[k]}
                        onChange={(v) => setForm({ ...form, [k]: v })}
                        placeholder={
                          k === "amount"
                            ? num(form.current_bill + form.vat + form.arrears)
                            : undefined
                        }
                      />
                    </div>
                  ))}
                </div>
              ) : (
                <>
                  <div className="space-y-1">
                    <Label>Description</Label>
                    <Input
                      value={form.description}
                      onChange={(e) => setForm({ ...form, description: e.target.value })}
                      placeholder="EIGHT SPARK PLUGS FOR AMEH BUS"
                    />
                  </div>
                  <ForPicker
                    vehicles={vehicles}
                    vehicleId={form.vehicle_id}
                    asset={form.asset_name}
                    onChange={(vehicle_id, asset_name) =>
                      setForm({ ...form, vehicle_id, asset_name })
                    }
                  />
                  <div className="grid gap-2 sm:grid-cols-3">
                    <div className="space-y-1">
                      <Label>Amount (₦)</Label>
                      <MoneyInput
                        value={form.amount}
                        onChange={(v) => setForm({ ...form, amount: v })}
                      />
                    </div>
                    <div className="space-y-1">
                      <Label>Approved by</Label>
                      <Input
                        value={form.approved_by}
                        onChange={(e) => setForm({ ...form, approved_by: e.target.value })}
                      />
                    </div>
                    <div className="space-y-1">
                      <Label>Paid by</Label>
                      <Input
                        value={form.paid_by}
                        onChange={(e) => setForm({ ...form, paid_by: e.target.value })}
                      />
                    </div>
                  </div>
                </>
              )}
            </div>
          )}
          <DialogFooter>
            <Button variant="outline" onClick={() => setForm(null)}>
              Cancel
            </Button>
            <Button disabled={save.isPending} onClick={() => form && save.mutate(form)}>
              Save
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}

// ============================================================ Monthly sheet
type SummaryRow = {
  for: string;
  driver: string;
  fuel: number;
  oil: number;
  repairs: number;
  other: number;
};

function buildSheet(items: StockItem[], moves: StockMove[], entries: Entry[]) {
  const byId = new Map(items.map((i) => [i.id, i]));
  const uses = entries.filter((e) => e.material_id);
  const kindOf = (e: Entry) => byId.get(e.material_id!)?.kind;
  const bought = moves.filter((m) => m.type === "received");
  const isDiesel = (id: string) => /diesel/i.test(byId.get(id)?.name ?? "");
  const isPetrol = (id: string) => /petrol|pms/i.test(byId.get(id)?.name ?? "");

  // Section G: one row per vehicle / generator / other.
  const summary = new Map<string, SummaryRow>();
  const row = (key: string, driver: string | null) => {
    let r = summary.get(key);
    if (!r) summary.set(key, (r = { for: key, driver: "", fuel: 0, oil: 0, repairs: 0, other: 0 }));
    if (driver && !r.driver) r.driver = driver;
    return r;
  };
  for (const e of entries) {
    const amt = Number(e.amount);
    const tied = e.vehicles?.plate_number ?? e.asset_name;
    if (e.material_id) {
      const r = row(tied ?? "—", e.driver_name);
      if (kindOf(e) === "fuel") r.fuel += amt;
      else if (kindOf(e) === "oil") r.oil += amt;
      else r.other += amt;
    } else if (e.line_kind === "electricity") row("ELECTRICITY (AEDC)", null).other += amt;
    else if (tied) {
      const r = row(tied, e.driver_name);
      if (e.line_kind === "fuel") r.fuel += amt;
      else r.repairs += amt;
    } else row("FACTORY EXP", null).other += amt;
  }

  return {
    dieselBought: bought.filter((m) => isDiesel(m.material_id)),
    petrolBought: bought.filter((m) => isPetrol(m.material_id)),
    dieselUses: uses.filter((e) => isDiesel(e.material_id!)),
    petrolUses: uses.filter((e) => isPetrol(e.material_id!)),
    otherFuelUses: uses.filter(
      (e) => kindOf(e) === "fuel" && !isDiesel(e.material_id!) && !isPetrol(e.material_id!),
    ),
    oilUses: uses.filter((e) => kindOf(e) === "oil"),
    solventUses: uses.filter((e) => kindOf(e) === "solvent"),
    fuelItems: items.filter((i) => i.kind === "fuel"),
    oilItems: items.filter((i) => i.kind === "oil"),
    solventItems: items.filter((i) => i.kind === "solvent"),
    electricity: entries.filter((e) => e.line_kind === "electricity"),
    purchases: entries.filter((e) => e.line_kind === "purchase"),
    repairs: entries.filter((e) => e.line_kind === "repair"),
    others: entries.filter(
      (e) => !e.material_id && !["purchase", "repair", "electricity"].includes(e.line_kind ?? ""),
    ),
    summary: [...summary.values()].sort((a, b) => a.for.localeCompare(b.for)),
    byId,
  };
}

const usedIn = (item: StockItem, moves: StockMove[]) => {
  let qin = 0;
  let out = 0;
  for (const m of moves.filter((x) => x.material_id === item.id)) {
    const d =
      m.before != null && m.after != null
        ? Number(m.after) - Number(m.before)
        : m.type === "received" || m.type === "opening_balance"
          ? Number(m.quantity)
          : -Number(m.quantity);
    if (d >= 0) qin += d;
    else out += -d;
  }
  return { qin, out };
};

export function MonthlySheetTab({ factoryId }: { factoryId: string | null | undefined }) {
  const [month, setMonth] = useState(localDay().slice(0, 7));
  const { from, to } = monthRange(month);
  const sheet = useStockSheet(factoryId, from, to);
  const entries = useMonthEntries(factoryId, from, to);
  const settings = useFactorySettings(factoryId ?? undefined);
  const me = useCurrentUserName();
  const s = useMemo(
    () => buildSheet(sheet.data?.items ?? [], sheet.data?.moves ?? [], entries.data ?? []),
    [sheet.data, entries.data],
  );
  const moves = sheet.data?.moves ?? [];
  const grand = s.summary.reduce((t, r) => t + r.fuel + r.oil + r.repairs + r.other, 0);

  const print = () =>
    printMaintenanceSheet({
      company: settings.data,
      month: monthLabel(month),
      printedBy: me.data,
      s,
      moves,
    });

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-end justify-between gap-2">
        <MonthPicker value={month} onChange={setMonth} />
        <Button onClick={print} disabled={sheet.isLoading || entries.isLoading}>
          <Printer className="mr-2 h-4 w-4" /> Print the month's sheet
        </Button>
      </div>

      <Card className="rounded-2xl">
        <CardHeader>
          <CardTitle className="text-base">Store closing — {monthLabel(month)}</CardTitle>
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Item</TableHead>
                <TableHead>Type</TableHead>
                <TableHead className="text-right">Opening</TableHead>
                <TableHead className="text-right">New stock</TableHead>
                <TableHead className="text-right">Used</TableHead>
                <TableHead className="text-right">Closing</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {(sheet.data?.items ?? []).map((i) => {
                const u = usedIn(i, moves);
                return (
                  <TableRow key={i.id}>
                    <TableCell>{i.name}</TableCell>
                    <TableCell>{KIND_LABEL[i.kind]}</TableCell>
                    <TableCell className="text-right">{num(i.opening)}</TableCell>
                    <TableCell className="text-right">{num(u.qin)}</TableCell>
                    <TableCell className="text-right">{num(u.out)}</TableCell>
                    <TableCell className="text-right font-semibold">
                      {num(i.closing)} {i.unit}
                    </TableCell>
                  </TableRow>
                );
              })}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Card className="rounded-2xl">
        <CardHeader>
          <CardTitle className="text-base">Summarised maintenance — {monthLabel(month)}</CardTitle>
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>S/N</TableHead>
                <TableHead>Vehicle / for</TableHead>
                <TableHead>Driver</TableHead>
                <TableHead className="text-right">Fueling</TableHead>
                <TableHead className="text-right">Engine oil</TableHead>
                <TableHead className="text-right">Repairs</TableHead>
                <TableHead className="text-right">Other</TableHead>
                <TableHead className="text-right">Total</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {s.summary.map((r, i) => (
                <TableRow key={r.for}>
                  <TableCell>{i + 1}</TableCell>
                  <TableCell>{r.for}</TableCell>
                  <TableCell>{r.driver || "—"}</TableCell>
                  <TableCell className="text-right">{num(r.fuel)}</TableCell>
                  <TableCell className="text-right">{num(r.oil)}</TableCell>
                  <TableCell className="text-right">{num(r.repairs)}</TableCell>
                  <TableCell className="text-right">{num(r.other)}</TableCell>
                  <TableCell className="text-right font-semibold">
                    {num(r.fuel + r.oil + r.repairs + r.other)}
                  </TableCell>
                </TableRow>
              ))}
              {s.summary.length === 0 ? (
                <TableRow>
                  <TableCell colSpan={8} className="py-6 text-center text-muted-foreground">
                    Nothing recorded this month.
                  </TableCell>
                </TableRow>
              ) : (
                <TableRow>
                  <TableCell colSpan={7} className="font-semibold">
                    TOTAL
                  </TableCell>
                  <TableCell className="text-right font-semibold">{money(grand)}</TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>
    </div>
  );
}

// ------------------------------------------------------------ the printed sheet
async function printMaintenanceSheet(opts: {
  company: CompanyLike;
  month: string;
  printedBy?: string | null;
  s: ReturnType<typeof buildSheet>;
  moves: StockMove[];
}) {
  const { s, moves } = opts;
  const doc = new jsPDF({ unit: "pt", format: "a4", orientation: "portrait" });
  const H = doc.internal.pageSize.getHeight();
  const n = (v: number) => v.toLocaleString("en-US", { maximumFractionDigits: 2 });
  let y = await drawLetterhead(doc, opts.company, `Maintenance report for ${opts.month}`);
  const lastY = () =>
    (doc as unknown as { lastAutoTable?: { finalY: number } }).lastAutoTable?.finalY ?? y;
  const section = (
    title: string,
    head: string[],
    body: (string | number)[][],
    foot?: (string | number)[],
  ) => {
    if (y > H - 120) {
      doc.addPage();
      y = 50;
    }
    y = letterheadSection(doc, title, y + 8);
    autoTable(doc, {
      ...letterheadTable(8.5),
      startY: y + 4,
      head: [head],
      body: body.length
        ? body.map((r) => r.map(String))
        : [[{ content: "Nothing this month", colSpan: head.length }] as never],
      foot: foot ? [foot.map(String)] : undefined,
      showFoot: "lastPage",
    });
    y = lastY() + 10;
  };
  const sum = (xs: Entry[]) => xs.reduce((t, e) => t + Number(e.amount), 0);
  const name = (id: string) => s.byId.get(id)?.name ?? "";
  const boughtRows = (ms: StockMove[]) =>
    ms.map((m) => [
      ddmmyyyy(dayOf(m.at)),
      name(m.material_id),
      n(Number(m.quantity)),
      n(Number(m.unit_cost ?? 0)),
      n(Number(m.quantity) * Number(m.unit_cost ?? 0)),
      m.reason?.replace(/^Bought \(Maintenance\)\s*/, "") ?? "",
    ]);
  const consumptionRows = (es: Entry[]) =>
    es.map((e) => [
      ddmmyyyy(e.expense_date),
      forOf(e),
      e.driver_name ?? "",
      n(Number(e.quantity ?? 0)),
      e.unit_price ? n(Number(e.unit_price)) : "",
      n(Number(e.amount)),
      e.description ?? "",
    ]);
  const consumptionHead = [
    "Date",
    "Vehicle / gen",
    "Driver / officer",
    "Qty",
    "Rate",
    "Total",
    "Purpose",
  ];
  const consumptionFoot = (es: Entry[]) => [
    "TOTAL",
    "",
    "",
    n(es.reduce((t, e) => t + Number(e.quantity ?? 0), 0)),
    "",
    n(sum(es)),
    "",
  ];
  const closing = (its: StockItem[]) =>
    its.map((i) => {
      const u = usedIn(i, moves);
      return [
        i.name,
        n(i.opening),
        n(u.qin),
        n(i.opening + u.qin),
        n(u.out),
        `${n(i.closing)} ${i.unit ?? ""}`,
      ];
    });
  const closeHead = ["Item", "Opening", "New stock", "Total stock", "Used", "Closing"];
  const buyHead = ["Date", "Item", "Qty", "Price per unit", "Total", "Supplier / receipt"];

  section("SECTION A NO I — DIESEL PURCHASE", buyHead, boughtRows(s.dieselBought));
  section(
    "SECTION A NO II — DIESEL CONSUMPTION",
    consumptionHead,
    consumptionRows(s.dieselUses),
    consumptionFoot(s.dieselUses),
  );
  section("SECTION B NO I — PETROL PURCHASE", buyHead, boughtRows(s.petrolBought));
  section(
    "SECTION B NO II — PETROL CONSUMPTION",
    consumptionHead,
    consumptionRows(s.petrolUses),
    consumptionFoot(s.petrolUses),
  );
  if (s.otherFuelUses.length)
    section(
      "OTHER FUEL CONSUMPTION",
      consumptionHead,
      consumptionRows(s.otherFuelUses),
      consumptionFoot(s.otherFuelUses),
    );
  section("SECTION A NO IV / B NO III — FUEL CLOSING STOCK", closeHead, closing(s.fuelItems));
  section(
    "SECTION C — ENGINE OIL CONSUMPTION",
    consumptionHead,
    consumptionRows(s.oilUses),
    consumptionFoot(s.oilUses),
  );
  section("SECTION C NO IV — ENGINE OIL CLOSING STOCK", closeHead, closing(s.oilItems));
  section(
    "SECTION D — ELECTRICITY",
    ["Date", "Consumption", "Current bill", "VAT", "Arrears", "Amount due", "Rate"],
    s.electricity.map((e) => {
      const d = (e.details ?? {}) as Record<string, number>;
      return [
        ddmmyyyy(e.expense_date),
        n(Number(d.consumption ?? 0)),
        n(Number(d.current_bill ?? 0)),
        n(Number(d.vat ?? 0)),
        n(Number(d.arrears ?? 0)),
        n(Number(e.amount)),
        n(Number(d.rate ?? 0)),
      ];
    }),
  );
  const listHead = ["Date", "Description", "Vehicle / for", "Amount", "Approved by", "Paid by"];
  const listRows = (es: Entry[]) =>
    es.map((e) => [
      ddmmyyyy(e.expense_date),
      (e.description ?? "").toUpperCase(),
      e.vehicles?.plate_number ?? e.asset_name ?? "",
      n(Number(e.amount)),
      e.approved_by_text ?? "",
      e.paid_by_text ?? "",
    ]);
  const listFoot = (es: Entry[]) => ["TOTAL", "", "", n(sum(es)), "", ""];
  section(
    "SECTION E NO I — APPROVED PURCHASES",
    listHead,
    listRows(s.purchases),
    listFoot(s.purchases),
  );
  section(
    "SECTION E NO II — APPROVED REPAIRS AND SERVICES",
    listHead,
    listRows(s.repairs),
    listFoot(s.repairs),
  );
  if (s.others.length)
    section(
      "OTHER EXPENSES",
      ["Date", "Head", "Description", "Vehicle / for", "Amount"],
      s.others.map((e) => [
        ddmmyyyy(e.expense_date),
        e.category,
        e.description ?? "",
        e.vehicles?.plate_number ?? e.asset_name ?? "",
        n(Number(e.amount)),
      ]),
      ["TOTAL", "", "", "", n(sum(s.others))],
    );
  section(
    "SECTION F — SOLVENT ON ROTWELL AND BIZACODE CODING MACHINES",
    ["Solvent", "Opening qty", "New stock", "Qty used", "Closing stock"],
    s.solventItems.map((i) => {
      const u = usedIn(i, moves);
      return [i.name, n(i.opening), n(u.qin), n(u.out), n(i.closing)];
    }),
  );
  const g = s.summary;
  section(
    "SECTION G — SUMMARISED MAINTENANCE REPORT",
    ["S/N", "Plate no / for", "Driver", "Fueling", "Engine oil", "Repairs", "Other", "Total"],
    g.map((r, i) => [
      i + 1,
      r.for,
      r.driver,
      n(r.fuel),
      n(r.oil),
      n(r.repairs),
      n(r.other),
      n(r.fuel + r.oil + r.repairs + r.other),
    ]),
    [
      "",
      "TOTAL",
      "",
      n(g.reduce((t, r) => t + r.fuel, 0)),
      n(g.reduce((t, r) => t + r.oil, 0)),
      n(g.reduce((t, r) => t + r.repairs, 0)),
      n(g.reduce((t, r) => t + r.other, 0)),
      n(g.reduce((t, r) => t + r.fuel + r.oil + r.repairs + r.other, 0)),
    ],
  );
  letterheadPrintedBy(doc, opts.printedBy);
  finishPdf(doc, `maintenance-report-${opts.month}`, "print");
}
