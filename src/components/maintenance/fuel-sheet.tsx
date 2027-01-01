// Maintenance keeps the factory's monthly maintenance sheet (user,
// 2026-12-06 Lugbe, 2027-01-01 Kubwa): diesel / petrol / engine oil / coding
// solvent drawn from the factory's Store (a use comes off the Store at once, a purchase comes in),
// electricity, approved purchases, repairs & services, and the month's sheet
// (sections A-G) printed on the letterhead.
// Server: supabase/migrations/20261206110000_lugbe_maintenance_fuel_sheet.sql.
import { useMemo, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Fuel, Pencil, Plus, Printer, Trash2, PackagePlus } from "lucide-react";
import { money, num } from "@/lib/format";
import { localDay } from "@/lib/production-shift";
import { useActiveFactoryCode } from "@/lib/factory-store";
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
import {
  areaOf,
  dayOf,
  ddmmyyyy,
  monthLabel,
  monthRange,
  siteFor,
  type Entry,
  type PetrolLedger,
  type StockItem,
  type StockMove,
} from "./maintenance-report";

export type SheetVehicle = { id: string; plate_number: string; driver_name?: string | null };

const KIND_LABEL: Record<string, string> = { fuel: "Fuel", oil: "Engine oil", solvent: "Solvent" };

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

export function usePetrolLedger(factoryId: string | null | undefined, from: string, to: string) {
  return useQuery({
    queryKey: ["maintenance-petrol-ledger", factoryId, from, to],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await db.rpc("maintenance_petrol_ledger", {
        p_factory: factoryId,
        p_from: from,
        p_to: to,
      });
      if (error) throw error;
      return data as PetrolLedger;
    },
  });
}

export function useMonthEntries(factoryId: string | null | undefined, from: string, to: string) {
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
      "maintenance-petrol-ledger",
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
  const { assets } = siteFor(useActiveFactoryCode());
  const OTHER = "__asset__";
  const sel = vehicleId || (asset ? OTHER : "");
  return (
    <div className="grid gap-2 sm:grid-cols-2">
      <div className="space-y-1">
        <Label>Vehicle / generator</Label>
        <Select
          value={sel}
          onValueChange={(v) => (v === OTHER ? onChange("", asset || assets[0]) : onChange(v, ""))}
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
            placeholder={assets[0]}
          />
          <datalist id="maintenance-assets">
            {assets.map((a) => (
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
  const [newItem, setNewItem] = useState<{ name: string; unit: string; kind: string } | null>(null);
  const addItem = useMutation({
    mutationFn: async (f: { name: string; unit: string; kind: string }) => {
      const { data, error } = await db.rpc("maintenance_add_item", {
        p_factory: factoryId,
        p_name: f.name,
        p_unit: f.unit,
        p_kind: f.kind,
      });
      if (error) throw error;
      return data as string;
    },
    onSuccess: (id) => {
      toast.success("Item added to the Store");
      setNewItem(null);
      setRcv((r) => (r ? { ...r, material_id: id } : r));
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

      <PetrolSection
        factoryId={factoryId}
        month={month}
        entries={entries.data ?? []}
        vehicles={vehicles}
        canCreate={canCreate}
        canEdit={canEdit}
        canDelete={canDelete}
      />

      <Card className="rounded-2xl">
        <CardHeader>
          <CardTitle className="text-base">
            Diesel, engine oil &amp; solvent used — {monthLabel(month)}
          </CardTitle>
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

      <Dialog open={!!newItem} onOpenChange={(o) => !o && setNewItem(null)}>
        <DialogContent className="max-w-sm">
          <DialogHeader>
            <DialogTitle>Add an oil / fuel / solvent item</DialogTitle>
          </DialogHeader>
          {newItem && (
            <div className="space-y-3">
              <div className="space-y-1">
                <Label>Name</Label>
                <Input
                  value={newItem.name}
                  onChange={(e) => setNewItem({ ...newItem, name: e.target.value })}
                  placeholder="e.g. HYDRAULIC OIL"
                />
              </div>
              <div className="grid grid-cols-2 gap-2">
                <div className="space-y-1">
                  <Label>Type</Label>
                  <Select
                    value={newItem.kind}
                    onValueChange={(v) => setNewItem({ ...newItem, kind: v })}
                  >
                    <SelectTrigger>
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      <SelectItem value="oil">Oil</SelectItem>
                      <SelectItem value="fuel">Fuel</SelectItem>
                      <SelectItem value="solvent">Solvent</SelectItem>
                    </SelectContent>
                  </Select>
                </div>
                <div className="space-y-1">
                  <Label>Unit</Label>
                  <Select
                    value={newItem.unit}
                    onValueChange={(v) => setNewItem({ ...newItem, unit: v })}
                  >
                    <SelectTrigger>
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      <SelectItem value="Litre">Litre</SelectItem>
                      <SelectItem value="Piece">Piece</SelectItem>
                    </SelectContent>
                  </Select>
                </div>
              </div>
              <p className="text-xs text-muted-foreground">
                It is added to the Store at 0 — then receive what was bought.
              </p>
            </div>
          )}
          <DialogFooter>
            <Button
              disabled={!newItem?.name.trim() || addItem.isPending}
              onClick={() => newItem && addItem.mutate(newItem)}
            >
              Add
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
                  <div className="flex items-center justify-between">
                    <Label>Item</Label>
                    <Button
                      type="button"
                      variant="ghost"
                      size="sm"
                      className="h-6 gap-1 px-1 text-xs"
                      onClick={() => setNewItem({ name: "", unit: "Litre", kind: "oil" })}
                    >
                      <Plus className="h-3 w-3" /> Add item
                    </Button>
                  </div>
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

// ============================================================ Petrol (section B)
// Petrol is a money deposit at the filling station: a b/f balance, deposits
// paid in, and fills per vehicle / driver taken off it.
const emptyFill = () => ({
  id: "",
  expense_date: localDay(),
  vehicle_id: "",
  asset_name: "",
  driver_name: "",
  quantity: 0,
  unit_price: 0,
  amount: 0,
  description: "",
});
const emptyMoney = () => ({
  id: "",
  entry_date: localDay(),
  kind: "deposit" as "deposit" | "bf",
  amount: "",
  reference: "",
  notes: "",
});

function PetrolSection({
  factoryId,
  month,
  entries,
  vehicles,
  canCreate,
  canEdit,
  canDelete,
}: {
  factoryId: string | null | undefined;
  month: string;
  entries: Entry[];
  vehicles: SheetVehicle[];
  canCreate: boolean;
  canEdit: boolean;
  canDelete: boolean;
}) {
  const { from, to } = monthRange(month);
  const ledger = usePetrolLedger(factoryId, from, to);
  const invalidate = useInvalidate();
  const fills = entries.filter((e) => e.line_kind === "petrol");
  const moneyRows = ledger.data?.money ?? [];
  const opening = Number(ledger.data?.opening ?? 0);
  // running balance through the month; a b/f after the 1st resets it
  const events = [
    ...moneyRows.map((m) => ({
      d: m.entry_date,
      o: m.kind === "bf" ? 0 : 1,
      a: Number(m.amount),
      bf: m.kind === "bf",
    })),
    ...fills.map((f) => ({ d: f.expense_date, o: 2, a: -Number(f.amount), bf: false })),
  ].sort((a, b) => a.d.localeCompare(b.d) || a.o - b.o);
  let balance = opening;
  for (const e of events) balance = e.bf ? (e.d > from ? e.a : balance) : balance + e.a;
  const deposits = moneyRows
    .filter((m) => m.kind === "deposit")
    .reduce((t, m) => t + Number(m.amount), 0);
  const used = fills.reduce((t, f) => t + Number(f.amount), 0);

  const [fill, setFill] = useState<ReturnType<typeof emptyFill> | null>(null);
  const [mny, setMny] = useState<ReturnType<typeof emptyMoney> | null>(null);
  const saveFill = useMutation({
    mutationFn: async (f: ReturnType<typeof emptyFill>) => {
      const { error } = await db.rpc("save_maintenance_petrol", {
        payload: {
          ...f,
          id: f.id || null,
          factory_id: factoryId,
          vehicle_id: f.vehicle_id || null,
          quantity: f.quantity || null,
          unit_price: f.unit_price || null,
          amount: f.amount || null,
        },
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Petrol fill saved");
      setFill(null);
      invalidate();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  const removeFill = useMutation({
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
  const saveMoney = useMutation({
    mutationFn: async (m: ReturnType<typeof emptyMoney>) => {
      const { error } = await db.rpc("save_maintenance_petrol_money", {
        payload: { ...m, id: m.id || null, factory_id: factoryId, amount: Number(m.amount) },
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Saved");
      setMny(null);
      invalidate();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  const removeMoney = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await db.rpc("delete_maintenance_petrol_money", { p_id: id });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Removed");
      invalidate();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  const driverOf = (id: string) => vehicles.find((v) => v.id === id)?.driver_name ?? "";

  return (
    <Card className="rounded-2xl">
      <CardHeader className="flex flex-row flex-wrap items-center justify-between gap-2 space-y-0">
        <CardTitle className="text-base">Petrol deposit — {monthLabel(month)}</CardTitle>
        {canCreate && (
          <div className="flex gap-2">
            <Button variant="outline" onClick={() => setMny(emptyMoney())}>
              <PackagePlus className="mr-2 h-4 w-4" /> Petrol deposit
            </Button>
            <Button onClick={() => setFill(emptyFill())}>
              <Fuel className="mr-2 h-4 w-4" /> Log petrol fill
            </Button>
          </div>
        )}
      </CardHeader>
      <CardContent className="space-y-4 overflow-x-auto">
        <div className="grid gap-3 sm:grid-cols-4">
          {(
            [
              ["Opening balance", opening],
              ["Deposits", deposits],
              ["Fills", used],
              ["Balance", balance],
            ] as const
          ).map(([label, v]) => (
            <div key={label} className="rounded-xl border p-3">
              <div className="text-xs text-muted-foreground">{label}</div>
              <div className={`text-lg font-semibold ${v < 0 ? "text-destructive" : ""}`}>
                {money(v)}
              </div>
            </div>
          ))}
        </div>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Date</TableHead>
              <TableHead>Plate no / for</TableHead>
              <TableHead>Driver</TableHead>
              <TableHead className="text-right">Litres</TableHead>
              <TableHead className="text-right">Rate</TableHead>
              <TableHead className="text-right">Total</TableHead>
              <TableHead />
            </TableRow>
          </TableHeader>
          <TableBody>
            {moneyRows.map((m) => (
              <TableRow key={m.id} className="bg-muted/40">
                <TableCell>{ddmmyyyy(m.entry_date)}</TableCell>
                <TableCell colSpan={4} className="font-medium">
                  {m.kind === "bf" ? "Balance brought forward" : "Deposit"}
                  {m.notes ? ` — ${m.notes}` : ""}
                </TableCell>
                <TableCell className="text-right font-medium">{money(Number(m.amount))}</TableCell>
                <TableCell className="whitespace-nowrap">
                  {canEdit && (
                    <Button
                      variant="ghost"
                      size="icon"
                      aria-label="Correct"
                      onClick={() =>
                        setMny({
                          id: m.id,
                          entry_date: m.entry_date,
                          kind: m.kind,
                          amount: String(m.amount),
                          reference: m.reference ?? "",
                          notes: m.notes ?? "",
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
                      onClick={() => confirm("Remove this entry?") && removeMoney.mutate(m.id)}
                    >
                      <Trash2 className="h-4 w-4 text-destructive" />
                    </Button>
                  )}
                </TableCell>
              </TableRow>
            ))}
            {fills.map((e) => (
              <TableRow key={e.id}>
                <TableCell>{ddmmyyyy(e.expense_date)}</TableCell>
                <TableCell>{forOf(e)}</TableCell>
                <TableCell>{e.driver_name ?? "—"}</TableCell>
                <TableCell className="text-right">
                  {e.quantity ? num(Number(e.quantity)) : "—"}
                </TableCell>
                <TableCell className="text-right">
                  {e.unit_price ? num(Number(e.unit_price)) : "—"}
                </TableCell>
                <TableCell className="text-right">{money(Number(e.amount))}</TableCell>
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
                            setFill({
                              id: e.id,
                              expense_date: e.expense_date,
                              vehicle_id: e.vehicle_id ?? "",
                              asset_name: e.asset_name ?? "",
                              driver_name: e.driver_name ?? "",
                              quantity: Number(e.quantity ?? 0),
                              unit_price: Number(e.unit_price ?? 0),
                              amount: Number(e.amount),
                              description: e.description === "PETROL" ? "" : (e.description ?? ""),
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
                          onClick={() => confirm("Remove this fill?") && removeFill.mutate(e.id)}
                        >
                          <Trash2 className="h-4 w-4 text-destructive" />
                        </Button>
                      )}
                    </>
                  )}
                </TableCell>
              </TableRow>
            ))}
            {moneyRows.length + fills.length === 0 && (
              <TableRow>
                <TableCell colSpan={7} className="py-6 text-center text-muted-foreground">
                  {ledger.isLoading ? "Loading…" : "No petrol deposit or fill this month."}
                </TableCell>
              </TableRow>
            )}
          </TableBody>
        </Table>
      </CardContent>

      <Dialog open={!!fill} onOpenChange={(o) => !o && setFill(null)}>
        <DialogContent className="max-w-lg">
          <DialogHeader>
            <DialogTitle>{fill?.id ? "Correct petrol fill" : "Log petrol fill"}</DialogTitle>
          </DialogHeader>
          {fill && (
            <div className="space-y-3">
              <div className="space-y-1">
                <Label>Date</Label>
                <Input
                  type="date"
                  max={localDay()}
                  value={fill.expense_date}
                  onChange={(e) => setFill({ ...fill, expense_date: e.target.value })}
                />
              </div>
              <ForPicker
                vehicles={vehicles}
                vehicleId={fill.vehicle_id}
                asset={fill.asset_name}
                onChange={(vehicle_id, asset_name) =>
                  setFill({
                    ...fill,
                    vehicle_id,
                    asset_name,
                    driver_name: fill.driver_name || driverOf(vehicle_id),
                  })
                }
              />
              <div className="space-y-1">
                <Label>Driver</Label>
                <Input
                  value={fill.driver_name}
                  onChange={(e) => setFill({ ...fill, driver_name: e.target.value })}
                />
              </div>
              <div className="grid gap-2 sm:grid-cols-3">
                <div className="space-y-1">
                  <Label>Litres</Label>
                  <MoneyInput
                    value={fill.quantity}
                    onChange={(v) => setFill({ ...fill, quantity: v })}
                  />
                </div>
                <div className="space-y-1">
                  <Label>Rate (₦)</Label>
                  <MoneyInput
                    value={fill.unit_price}
                    onChange={(v) => setFill({ ...fill, unit_price: v })}
                  />
                </div>
                <div className="space-y-1">
                  <Label>Total (₦)</Label>
                  <MoneyInput
                    value={fill.amount}
                    onChange={(v) => setFill({ ...fill, amount: v })}
                    placeholder={num(fill.quantity * fill.unit_price)}
                  />
                </div>
              </div>
              <div className="space-y-1">
                <Label>Purpose (optional)</Label>
                <Input
                  value={fill.description}
                  onChange={(e) => setFill({ ...fill, description: e.target.value })}
                />
              </div>
              <p className="text-xs text-muted-foreground">
                The fill comes off the petrol deposit balance ({money(balance)} now).
              </p>
            </div>
          )}
          <DialogFooter>
            <Button variant="outline" onClick={() => setFill(null)}>
              Cancel
            </Button>
            <Button disabled={saveFill.isPending} onClick={() => fill && saveFill.mutate(fill)}>
              Save
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Dialog open={!!mny} onOpenChange={(o) => !o && setMny(null)}>
        <DialogContent className="max-w-md">
          <DialogHeader>
            <DialogTitle>{mny?.id ? "Correct" : "Record"} petrol deposit</DialogTitle>
          </DialogHeader>
          {mny && (
            <div className="space-y-3">
              <div className="grid gap-2 sm:grid-cols-2">
                <div className="space-y-1">
                  <Label>Date</Label>
                  <Input
                    type="date"
                    max={localDay()}
                    value={mny.entry_date}
                    onChange={(e) => setMny({ ...mny, entry_date: e.target.value })}
                  />
                </div>
                <div className="space-y-1">
                  <Label>Type</Label>
                  <Select
                    value={mny.kind}
                    onValueChange={(v) => setMny({ ...mny, kind: v as "deposit" | "bf" })}
                  >
                    <SelectTrigger>
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      <SelectItem value="deposit">Deposit paid to the station</SelectItem>
                      <SelectItem value="bf">Balance brought forward</SelectItem>
                    </SelectContent>
                  </Select>
                </div>
              </div>
              <div className="space-y-1">
                <Label>Amount (₦){mny.kind === "bf" ? " — may be below 0" : ""}</Label>
                <Input
                  type="number"
                  value={mny.amount}
                  onChange={(e) => setMny({ ...mny, amount: e.target.value })}
                />
              </div>
              <div className="space-y-1">
                <Label>Notes</Label>
                <Input
                  value={mny.notes}
                  onChange={(e) => setMny({ ...mny, notes: e.target.value })}
                />
              </div>
            </div>
          )}
          <DialogFooter>
            <Button variant="outline" onClick={() => setMny(null)}>
              Cancel
            </Button>
            <Button
              disabled={saveMoney.isPending || !mny?.amount}
              onClick={() => mny && saveMoney.mutate(mny)}
            >
              Save
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </Card>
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
  area: (kind === "electricity" ? "power" : kind === "repair" ? "vehicles" : "general") as string,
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
  const { areas, areaLabel } = siteFor(useActiveFactoryCode());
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
          area: f.kind === "electricity" ? "power" : f.area,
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
                <TableHead>Section</TableHead>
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
                  <TableCell className="whitespace-nowrap">{areaLabel[areaOf(e)]}</TableCell>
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
                                area: areaOf(e),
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
                  <TableCell colSpan={9} className="py-6 text-center text-muted-foreground">
                    {entries.isLoading ? "Loading…" : "Nothing recorded this month."}
                  </TableCell>
                </TableRow>
              ) : (
                <TableRow>
                  <TableCell colSpan={5} className="font-semibold">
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
                    <Label>Section (approved expenses on …)</Label>
                    <Select value={form.area} onValueChange={(v) => setForm({ ...form, area: v })}>
                      <SelectTrigger>
                        <SelectValue />
                      </SelectTrigger>
                      <SelectContent>
                        {areas
                          .filter((a) => a.key !== "power")
                          .map((a) => (
                            <SelectItem key={a.key} value={a.key}>
                              {a.label}
                            </SelectItem>
                          ))}
                      </SelectContent>
                    </Select>
                  </div>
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
