import { createFileRoute, redirect } from "@tanstack/react-router";
import {
  MarketerTierSelect,
  useCanSetMarketerTier,
  useMarketerTiers,
} from "@/components/accounting/marketer-tier-select";
import { MARKETER_TIERS, tierText, type MarketerTier } from "@/lib/marketer-tiers";
import { Fragment, useMemo, useState } from "react";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { useFactoryId, useFactorySettings } from "@/lib/use-factory";
import { saleLineName } from "@/lib/sale-line-name";
import { fetchCustomerStatement, periodLabel, useMarketerStatement } from "@/lib/marketer-accounts";
import {
  companyOf,
  generateCustomerAccountPdf,
  generateMarketerStatementPdf,
} from "@/lib/marketer-pdf";
import { PrintCopiesButton } from "@/components/shared/print-copies-button";
import {
  printDispatchDayInvoice,
  printDispatchInvoice,
  printDispatchSlip,
} from "@/lib/dispatch-slip";
import { printSaleInvoice, WAREHOUSE_SLIP_COPIES } from "@/lib/invoice";
import { generateReceiptPdf } from "@/lib/pdf";
import { usePermissions } from "@/lib/permissions";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { localDay } from "@/lib/production-shift";
import { MoneyInput } from "@/components/ui/money-input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { Checkbox } from "@/components/ui/checkbox";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Badge } from "@/components/ui/badge";
import {
  Plus,
  Trash2,
  Pencil,
  Undo2,
  Ban,
  Eye,
  Loader2,
  Send,
  FileDown,
  ChevronDown,
  ChevronRight,
  HandCoins,
  Printer,
} from "lucide-react";
import { money, num } from "@/lib/format";
import { exportCsv } from "@/lib/export";
import { toast } from "sonner";
import { useRealtimeInvalidate } from "@/lib/realtime";
import { logAudit } from "@/lib/audit";
import {
  fetchMyProductMatcher,
  useAssignedToDispensers,
  useMyProductMatcher,
} from "@/lib/product-rules";
import { QuickAddProductDialog, ADD_NEW_ITEM } from "@/components/shared/quick-add-item";
import { requestDelete } from "@/lib/request-delete";
import { RequestDeleteDialog } from "@/components/shared/request-delete-dialog";
import { CorrectReturnDateButton } from "@/components/shared/return-date";
import { CorrectReturnDialog } from "@/components/warehouse/correct-return-dialog";
import { PostingDiscountButton } from "@/components/accounting/posting-discount-dialog";
import { useCanDiscountPostings } from "@/lib/posting-discount";
import { CorrectionDateReason } from "@/components/warehouse/correct-posting";
import { todayLagos } from "@/lib/dates";
import { requireMethod, useStartMethod } from "@/lib/payment-method-start";

// The Distribution page moved to the Accountant page (user, 2026-11-02):
// Reps & outlets and Cash remitted are its tabs there; dispatches are
// Accountant → Postings to assess, distributors Accountant → Distributors,
// returns Warehouse → Returns. Old links and bookmarks follow. The Warehouse
// still posts to marketers from its Post menu (MarketerPostDialog below).
export const Route = createFileRoute("/_app/distribution")({
  validateSearch: (s: Record<string, unknown>): { tab?: string } => ({
    tab: typeof s.tab === "string" ? s.tab : undefined,
  }),
  beforeLoad: ({ search }) => {
    if (search.tab === "accounts") throw redirect({ to: "/marketer-accounts" });
    if (search.tab === "returns") throw redirect({ to: "/sales-returns" });
    throw redirect({
      to: "/accountant",
      search: {
        tab:
          search.tab === "remittances"
            ? "remittances"
            : search.tab === "dispatches"
              ? "postings"
              : search.tab === "distributors"
                ? "distributors"
                : "reps",
      },
    });
  },
});

export type Rep = {
  id: string;
  code: string | null;
  full_name: string;
  phone: string | null;
  // Added 2026-11-08 (Accounts edits marketer details).
  address?: string | null;
  status: string;
  employee_id: string | null;
  remarks: string | null;
  commission_tier?: MarketerTier | null;
  // 'rep' is a field sales rep; 'outlet' is the company's own retail outlet.
  // Both hold stock dispatched from the Warehouse and sell from it.
  kind: "rep" | "outlet";
};
// How a stock holder reads in pickers: outlets are marked so they aren't
// mistaken for a rep.
const repLabel = (r: { full_name: string; kind?: string }) =>
  r.kind === "outlet" ? `${r.full_name} (Retail outlet)` : r.full_name;
type Product = {
  id: string;
  name: string;
  unit: string;
  unit_price: number;
  current_stock: number;
};
type NamedRow = { id: string; name?: string; full_name?: string; plate_number?: string };
type DispatchRow = {
  id: string;
  dispatch_number: string;
  dispatch_date: string;
  status: string;
  total_value: number;
  notes: string | null;
  sales_reps: { full_name: string } | null;
  stock_dispatch_items: {
    product_id?: string;
    quantity: number;
    unit_price: number;
    line_value: number;
    jar_mode?: string | null;
    products: { name: string; unit: string } | null;
  }[];
};
type ReturnRow = {
  id: string;
  return_number: string;
  return_date: string;
  status: string;
  received_by: string;
  notes: string | null;
  sales_rep_id: string;
  sales_reps: { full_name: string; kind?: string } | null;
  carried: { dispatch_number: string; status: string } | null;
  rep_return_items: {
    id: string;
    product_id: string;
    quantity_returned: number;
    unit_price: number;
    accepted_quantity: number | null;
    damaged_quantity: number;
    rejected_quantity: number;
    charge_rep: boolean;
    jar_mode?: string | null;
    products: { name: string; unit: string } | null;
  }[];
};
type RemittanceRow = {
  id: string;
  remittance_number: string;
  remittance_date: string;
  amount: number;
  payment_method: string;
  remarks: string | null;
  sales_reps: { full_name: string } | null;
};

const statusBadge = (s: string): "default" | "secondary" | "outline" | "destructive" => {
  if (s === "completed" || s === "posted") return "secondary";
  if (s === "cancelled" || s === "reversed") return "destructive";
  return "outline";
};

type Perms = ReturnType<typeof usePermissions>;

/* ------------------------------------------------------------------ Reps --- */

export function RepsTab({
  factoryId,
  reps,
  perms,
}: {
  factoryId: string;
  reps: Rep[];
  perms: Perms;
}) {
  const qc = useQueryClient();
  const [editing, setEditing] = useState<Rep | null>(null);
  const [open, setOpen] = useState(false);
  const [deleteTarget, setDeleteTarget] = useState<Rep | null>(null);
  const [viewing, setViewing] = useState<Rep | null>(null);
  const canCreate = perms.canCreate("distribution");
  const canEdit = perms.canEdit("distribution");
  // Accounts may correct a marketer's name, phone, address and remarks
  // (user, 2026-11-08) without Distribution edit rights: update_rep_details.
  const canEditDetails = !canEdit && perms.canView("finance");
  const canDelete = perms.canDelete("distribution");
  // Commission status A / B / C (set_marketer_commission_tier, 20261203180000).
  const canSetTier =
    canEdit ||
    perms.canApprove("distribution") ||
    perms.canWrite("payments") ||
    perms.canWrite("debts") ||
    perms.canPost("finance");

  const refresh = () => {
    void qc.invalidateQueries({ queryKey: ["dist-reps"] });
    void qc.invalidateQueries({ queryKey: ["marketer-tier-commission"] });
  };

  const setTier = useMutation({
    mutationFn: async ({ rep, tier }: { rep: Rep; tier: MarketerTier }) => {
      const { error } = await supabase.rpc(
        "set_marketer_commission_tier" as never,
        { p_rep: rep.id, p_tier: tier } as never,
      );
      if (error) throw error;
      return { rep, tier };
    },
    onSuccess: ({ rep, tier }) => {
      toast.success(`${rep.full_name}: Status ${tier}`);
      refresh();
      void qc.invalidateQueries({ queryKey: ["remittance-commission"] });
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const del = useMutation({
    mutationFn: async ({ id, reason }: { id: string; reason: string }) => {
      await requestDelete("sales_reps", id, reason);
    },
    onSuccess: () => {
      toast.success("Deletion requested — pending admin approval");
      setDeleteTarget(null);
      refresh();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <Card className="rounded-2xl">
      <CardHeader className="flex flex-row items-center flex-wrap justify-between gap-2">
        <CardTitle>Sales Reps &amp; Retail Outlets</CardTitle>
        {canCreate && (
          <Button
            size="sm"
            className="gap-2"
            onClick={() => {
              setEditing(null);
              setOpen(true);
            }}
          >
            <Plus className="h-4 w-4" /> Add Rep / Outlet
          </Button>
        )}
      </CardHeader>
      <CardContent className="overflow-x-auto">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Code</TableHead>
              <TableHead>Name</TableHead>
              <TableHead>Type</TableHead>
              <TableHead>Phone</TableHead>
              <TableHead>Address</TableHead>
              <TableHead>Commission tier</TableHead>
              <TableHead>Status</TableHead>
              <TableHead></TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {reps.map((r) => (
              <TableRow
                key={r.id}
                className="cursor-pointer"
                title="Click to see this account and all its activity"
                onClick={() => setViewing(r)}
              >
                <TableCell className="font-mono text-xs">{r.code ?? "—"}</TableCell>
                <TableCell className="font-medium text-primary">{r.full_name}</TableCell>
                <TableCell>
                  <Badge variant="outline">
                    {r.kind === "outlet" ? "Retail outlet" : "Sales rep"}
                  </Badge>
                </TableCell>
                <TableCell>{r.phone ?? "—"}</TableCell>
                <TableCell className="max-w-[220px] truncate" title={r.address ?? ""}>
                  {r.address ?? "—"}
                </TableCell>
                <TableCell>
                  {r.kind !== "rep" ? (
                    "—"
                  ) : canSetTier ? (
                    // Set the status straight from the list (2026-12-03).
                    <div onClick={(e) => e.stopPropagation()}>
                      <Select
                        value={r.commission_tier ?? ""}
                        onValueChange={(v) => setTier.mutate({ rep: r, tier: v as MarketerTier })}
                        disabled={setTier.isPending}
                      >
                        <SelectTrigger className="h-8 w-32">
                          <SelectValue placeholder="Unassigned" />
                        </SelectTrigger>
                        <SelectContent>
                          {MARKETER_TIERS.map((t) => (
                            <SelectItem key={t.tier} value={t.tier}>
                              {tierText(t)}
                            </SelectItem>
                          ))}
                        </SelectContent>
                      </Select>
                    </div>
                  ) : r.commission_tier ? (
                    <Badge variant="outline">Status {r.commission_tier}</Badge>
                  ) : (
                    <span className="text-muted-foreground">Unassigned</span>
                  )}
                </TableCell>
                <TableCell>
                  <Badge variant={r.status === "active" ? "secondary" : "outline"}>
                    {r.status}
                  </Badge>
                </TableCell>
                <TableCell onClick={(e) => e.stopPropagation()}>
                  <div className="flex justify-end gap-1">
                    {(canEdit || canEditDetails) && (
                      <Button
                        variant="ghost"
                        size="icon"
                        title={canEdit ? "Edit" : "Edit name, phone, address"}
                        onClick={() => {
                          setEditing(r);
                          setOpen(true);
                        }}
                      >
                        <Pencil className="h-4 w-4" />
                      </Button>
                    )}
                    {canDelete && (
                      <Button
                        variant="ghost"
                        size="icon"
                        title="Delete"
                        onClick={() => setDeleteTarget(r)}
                      >
                        <Trash2 className="h-4 w-4 text-destructive" />
                      </Button>
                    )}
                  </div>
                </TableCell>
              </TableRow>
            ))}
            {reps.length === 0 && (
              <TableRow>
                <TableCell colSpan={8} className="py-8 text-center text-muted-foreground">
                  No sales reps or outlets yet.
                </TableCell>
              </TableRow>
            )}
          </TableBody>
        </Table>
      </CardContent>

      <Dialog open={!!viewing} onOpenChange={(v) => !v && setViewing(null)}>
        {viewing && <RepDetailsDialog factoryId={factoryId} rep={viewing} />}
      </Dialog>

      <Dialog open={open} onOpenChange={setOpen}>
        {open && (
          <RepDialog
            factoryId={factoryId}
            rep={editing}
            detailsOnly={!!editing && !canEdit}
            onDone={() => {
              setOpen(false);
              refresh();
            }}
          />
        )}
      </Dialog>

      <RequestDeleteDialog
        open={!!deleteTarget}
        onOpenChange={(v) => !v && setDeleteTarget(null)}
        isPending={del.isPending}
        title={deleteTarget ? `Request deletion — ${deleteTarget.full_name}` : "Request deletion"}
        onConfirm={(reason) => deleteTarget && del.mutate({ id: deleteTarget.id, reason })}
      />
    </Card>
  );
}

export function RepDialog({
  factoryId,
  rep,
  detailsOnly = false,
  onDone,
}: {
  factoryId: string;
  rep: Rep | null;
  // Accounts: name, phone, address and remarks only (update_rep_details).
  detailsOnly?: boolean;
  onDone: () => void;
}) {
  const [fullName, setFullName] = useState(rep?.full_name ?? "");
  // Auto-generated by a DB trigger on insert (sales_reps_set_code: SR-01…,
  // OUTLET-01…) — never user-editable, so it is read from `rep` only.
  const code = rep?.code ?? "";
  const [phone, setPhone] = useState(rep?.phone ?? "");
  const [address, setAddress] = useState(rep?.address ?? "");
  const [status, setStatus] = useState(rep?.status ?? "active");
  const [remarks, setRemarks] = useState(rep?.remarks ?? "");
  const [kind, setKind] = useState<Rep["kind"]>(rep?.kind ?? "rep");
  const [commissionTier, setCommissionTier] = useState(rep?.commission_tier ?? "");

  const save = useMutation({
    mutationFn: async () => {
      if (!fullName.trim()) throw new Error("Name is required");
      if (rep && detailsOnly) {
        const { error } = await supabase.rpc(
          "update_rep_details" as never,
          {
            p_id: rep.id,
            p_full_name: fullName.trim(),
            p_phone: phone.trim() || null,
            p_address: address.trim() || null,
            p_remarks: remarks.trim() || null,
          } as never,
        );
        if (error) throw error;
        return;
      }
      const body = {
        factory_id: factoryId,
        full_name: fullName.trim(),
        phone: phone.trim() || null,
        status,
        kind,
        remarks: remarks.trim() || null,
        commission_tier: kind === "rep" ? commissionTier || null : null,
        // Only sent when filled, so saving still works before the address
        // column is added (20261108100000).
        ...(address.trim() || rep?.address ? { address: address.trim() || null } : {}),
      };
      if (kind === "rep" && !commissionTier) {
        throw new Error("Choose a commission status for this marketer");
      }
      if (rep) {
        const { error } = await supabase.from("sales_reps").update(body).eq("id", rep.id);
        if (error) throw error;
      } else {
        const { error } = await supabase.from("sales_reps").insert(body);
        if (error) throw error;
      }
    },
    onSuccess: () => {
      const what = kind === "outlet" ? "Outlet" : "Rep";
      toast.success(rep ? `${what} updated` : `${what} added`);
      logAudit({ action: rep ? "update" : "create", entity: "sales_reps", factoryId });
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent className="max-w-md">
      <DialogHeader>
        <DialogTitle>
          {detailsOnly
            ? `Edit ${rep?.kind === "outlet" ? "outlet" : "marketer"} details`
            : rep
              ? "Edit Rep / Outlet"
              : "Add Rep / Outlet"}
        </DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <div className={detailsOnly ? "hidden" : ""}>
          <Label>Type</Label>
          <Select value={kind} onValueChange={(v) => setKind(v as Rep["kind"])}>
            <SelectTrigger>
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="rep">Sales rep — sells from a van, earns commission</SelectItem>
              <SelectItem value="outlet">
                Retail outlet — company shop, sells to walk-ins
              </SelectItem>
            </SelectContent>
          </Select>
        </div>
        <div>
          <Label>{kind === "outlet" ? "Outlet name" : "Full name"}</Label>
          <Input value={fullName} onChange={(e) => setFullName(e.target.value)} />
        </div>
        <div className="grid grid-cols-2 gap-3">
          <div>
            <Label>Code</Label>
            <Input value={rep ? code : "Auto-generated on save"} disabled />
          </div>
          <div>
            <Label>Phone</Label>
            <Input value={phone} onChange={(e) => setPhone(e.target.value)} />
          </div>
        </div>
        <div>
          <Label>Address</Label>
          <Input value={address} onChange={(e) => setAddress(e.target.value)} />
        </div>
        <div className={detailsOnly ? "hidden" : ""}>
          <Label>Status</Label>
          <Select value={status} onValueChange={setStatus}>
            <SelectTrigger>
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="active">Active</SelectItem>
              <SelectItem value="inactive">Inactive</SelectItem>
            </SelectContent>
          </Select>
        </div>
        {kind === "rep" && !detailsOnly && (
          <div>
            <Label>Commission status</Label>
            <Select value={commissionTier} onValueChange={setCommissionTier}>
              <SelectTrigger>
                <SelectValue placeholder="Choose Status A, B or C" />
              </SelectTrigger>
              <SelectContent>
                {MARKETER_TIERS.map((t) => (
                  <SelectItem key={t.tier} value={t.tier}>
                    {tierText(t)}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
        )}
        <div>
          <Label>Remarks</Label>
          <Textarea value={remarks} onChange={(e) => setRemarks(e.target.value)} />
        </div>
      </div>
      <DialogFooter>
        <Button onClick={() => save.mutate()} disabled={save.isPending}>
          {save.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          {rep ? "Save" : "Add"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

/* ------------------------------------------------------------- Dispatches --- */

// discount / surcharge: per pack, on a Warehouse posting (2026-11-04); the
// line posts at price - discount + surcharge.
// jar_mode "permanent": a Dispenser Water line posted as Jug + Water (2026-11-09).
type Line = {
  product_id: string;
  quantity: number;
  discount?: number;
  surcharge?: number;
  jar_mode?: string | null;
};
// A marketer's completed return not yet carried into a posting.
type OpenReturn = {
  id: string;
  return_number: string;
  return_date: string;
  carried: { status: string } | null;
  rep_return_items: {
    product_id: string;
    quantity_returned: number;
    accepted_quantity: number | null;
    jar_mode?: string | null;
    products?: { name: string } | null;
    // Per line (20261104110000): the posting that carried it back on.
    carried?: { status: string } | null;
  }[];
};

// Lines for the same product added together.
const mergeLines = (lines: Line[]) => {
  const by = new Map<string, Line>();
  for (const l of lines) {
    if (!l.product_id || !(l.quantity > 0)) continue;
    const key = `${l.product_id}|${l.jar_mode ?? ""}`;
    const g: Line = by.get(key) ?? {
      product_id: l.product_id,
      quantity: 0,
      ...(l.jar_mode ? { jar_mode: l.jar_mode } : {}),
    };
    g.quantity += l.quantity;
    by.set(key, g);
  }
  return [...by.values()];
};

const isDispenserWater = (name?: string | null) => name?.trim().toLowerCase() === "dispenser water";
// "Dispenser Empty" is its name until 20261109120000 renames it.
const isEmptyJug = (name?: string | null) =>
  ["empty jug", "dispenser empty"].includes(name?.trim().toLowerCase() ?? "");
// A line's price before any discount: Jug + Water is Dispenser Water + Empty Jug.
const typedPrice = (products: Product[], product: Product, l: Line) =>
  Number(product.unit_price) +
  (l.jar_mode === "permanent"
    ? Number(products.find((p) => isEmptyJug(p.name))?.unit_price ?? 0)
    : 0);

const linePrice = (price: number, l: Line) =>
  Math.max(0, price - (l.discount ?? 0) + (l.surcharge ?? 0));

// A posting's lines: one per product and discount / surcharge, so a line
// with a discount keeps its own price (2026-11-04).
const mergePostingLines = (lines: Line[]) => {
  const by = new Map<string, Line>();
  for (const l of lines) {
    if (!l.product_id || !(l.quantity > 0)) continue;
    const key = `${l.product_id}|${l.jar_mode ?? ""}|${l.discount ?? 0}|${l.surcharge ?? 0}`;
    const g = by.get(key) ?? { ...l, quantity: 0 };
    g.quantity += l.quantity;
    by.set(key, g);
  }
  return [...by.values()];
};

function LineEditor({
  products,
  lines,
  setLines,
  stockOf,
  qtyLabel = "Qty",
  factoryId,
  adjustable = false,
  typed = false,
  showTotals = false,
}: {
  products: Product[];
  lines: Line[];
  setLines: (l: Line[]) => void;
  stockOf: (productId: string) => number;
  qtyLabel?: string;
  // Discount / surcharge per pack on each line (a posting).
  adjustable?: boolean;
  // Dispenser Water lines say which type they are: Dispenser Water / Jug + Water.
  typed?: boolean;
  // Line totals for someone outside Accounts allowed them on this form.
  showTotals?: boolean;
  // When set, the product dropdown offers "+ Add new product…".
  factoryId?: string;
}) {
  const [addingFor, setAddingFor] = useState<number | null>(null);
  // Line values are Accounts' only, apart from showTotals.
  const canSeeMoney = usePermissions().canSeeMoney;
  const showValues = canSeeMoney || showTotals;
  const add = () => setLines([...lines, { product_id: "", quantity: 0 }]);
  const update = (i: number, patch: Partial<Line>) =>
    setLines(lines.map((l, idx) => (idx === i ? { ...l, ...patch } : l)));
  const remove = (i: number) => setLines(lines.filter((_, idx) => idx !== i));

  return (
    <div className="space-y-2">
      {lines.map((l, i) => {
        const p = products.find((x) => x.id === l.product_id);
        const avail = l.product_id ? stockOf(l.product_id) : null;
        return (
          <div key={i} className="flex items-end gap-2">
            <div className="flex-1">
              <Label className="text-xs">Product</Label>
              <Select
                value={l.product_id}
                onValueChange={(v) =>
                  v === ADD_NEW_ITEM
                    ? setAddingFor(i)
                    : update(i, { product_id: v, jar_mode: null })
                }
              >
                <SelectTrigger>
                  <SelectValue placeholder="Select…" />
                </SelectTrigger>
                <SelectContent>
                  {products.map((p) => (
                    <SelectItem key={p.id} value={p.id}>
                      {p.name}
                    </SelectItem>
                  ))}
                  {factoryId && (
                    <SelectItem value={ADD_NEW_ITEM} className="font-medium text-primary">
                      + Add new product…
                    </SelectItem>
                  )}
                </SelectContent>
              </Select>
            </div>
            {typed && (isDispenserWater(p?.name) || isEmptyJug(p?.name)) && (
              <div className="w-36">
                <Label className="text-xs">Type</Label>
                <Select
                  value={isEmptyJug(p?.name) ? "empty" : (l.jar_mode ?? "water")}
                  onValueChange={(v) =>
                    // Empty Jug is its own product with its own stock.
                    update(i, {
                      product_id:
                        products.find((x) =>
                          v === "empty" ? isEmptyJug(x.name) : isDispenserWater(x.name),
                        )?.id ?? l.product_id,
                      jar_mode: v === "permanent" ? "permanent" : null,
                    })
                  }
                >
                  <SelectTrigger>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="water">Dispenser Water</SelectItem>
                    <SelectItem value="permanent">Jug + Water</SelectItem>
                    {products.some((x) => isEmptyJug(x.name)) && (
                      <SelectItem value="empty">Empty Jug</SelectItem>
                    )}
                  </SelectContent>
                </Select>
              </div>
            )}
            <div className="w-28">
              <Label className="text-xs">
                {qtyLabel}
                {avail != null && (
                  <span className="ml-1 text-muted-foreground">({num(avail)})</span>
                )}
              </Label>
              <MoneyInput
                min={0}
                value={l.quantity || 0}
                onChange={(v) => update(i, { quantity: v })}
              />
            </div>
            {adjustable &&
              (
                [
                  ["discount", "Discount/pack"],
                  ["surcharge", "Surcharge/pack"],
                ] as const
              ).map(([k, label]) => (
                <div key={k} className="w-28">
                  <Label className="text-xs">{label}</Label>
                  <MoneyInput
                    min={0}
                    value={l[k] ?? 0}
                    onChange={(v) => update(i, { [k]: Math.max(0, v) })}
                  />
                </div>
              ))}
            {showValues && (
              <div className="w-24 pb-2 text-right text-xs text-muted-foreground">
                {p ? money(linePrice(typedPrice(products, p, l), l) * (l.quantity || 0)) : "—"}
              </div>
            )}
            <Button variant="ghost" size="icon" onClick={() => remove(i)}>
              <Trash2 className="h-4 w-4 text-destructive" />
            </Button>
          </div>
        );
      })}
      <Button variant="outline" size="sm" className="gap-2" onClick={add}>
        <Plus className="h-4 w-4" /> Add line
      </Button>
      {factoryId && (
        <QuickAddProductDialog
          open={addingFor !== null}
          onOpenChange={(v) => !v && setAddingFor(null)}
          factoryId={factoryId}
          onCreated={(id) => {
            if (addingFor !== null) update(addingFor, { product_id: id });
          }}
        />
      )}
    </div>
  );
}

function NewDispatchDialog({
  factoryId,
  reps,
  products: allProducts,
  onDone,
  kind,
  fixedRepId,
  embedded,
  carryReturn,
}: {
  factoryId: string;
  reps: Rep[];
  products: Product[];
  onDone: () => void;
  // Marketer returns → "Add products": the returned products are still on
  // the van, so the dispatch starts with them and is linked to the return.
  carryReturn?: { id: string; return_number: string; lines: Line[] };
  // Set when opened for one kind of holder (Warehouse "Post" menu): the
  // picker only offers that kind, and a lone holder is preselected.
  kind?: Rep["kind"];
  // Holder already chosen by the caller: no picker is shown.
  fixedRepId?: string;
  // Render just the form, for use inside another dialog.
  embedded?: boolean;
}) {
  // Only the products this Warehouse officer handles (Kemi bottles, Gideon
  // dispensers and sachet), whatever list was passed in (2026-11-04: a
  // shared cache once handed the Retail Shop form every product).
  const mine = useMyProductMatcher();
  const products = allProducts.filter((p) => mine(p.name));
  const [pickedRepId, setRepId] = useState(kind && reps.length === 1 ? reps[0].id : "");
  const repId = fixedRepId ?? pickedRepId;
  const holderLabel =
    kind === "outlet" ? "Retail shop" : kind === "rep" ? "Marketer" : "Rep / outlet";
  const [date, setDate] = useState(todayLagos());
  const [notes, setNotes] = useState(
    carryReturn ? `Carried over from return ${carryReturn.return_number}` : "",
  );
  const [lines, setLines] = useState<Line[]>(
    carryReturn?.lines.length ? carryReturn.lines : [{ product_id: "", quantity: 0 }],
  );

  // Once a marketer is picked, their returns not yet carried over: the
  // products are still on the van, so they go on this posting (user,
  // 2026-10-31). Each can be left out with its tick box.
  const repKind = reps.find((r) => r.id === repId)?.kind ?? kind;
  const openReturns = useQuery({
    queryKey: ["dispatch-open-returns", factoryId, repId],
    // Marketers and the Retail Shop (its returns are back, 2026-11-16).
    enabled: !!repId && !carryReturn && (repKind === "rep" || repKind === "outlet"),
    queryFn: async () => {
      const read = (lineCarry: boolean) =>
        supabase
          .from("rep_returns")
          .select(
            `id,return_number,return_date,carried:stock_dispatches!rep_returns_carried_dispatch_id_fkey(status),rep_return_items(product_id,quantity_returned,accepted_quantity,jar_mode,products(name)${
              lineCarry
                ? ",carried:stock_dispatches!rep_return_items_carried_dispatch_id_fkey(status)"
                : ""
            })`,
          )
          .eq("factory_id", factoryId)
          .eq("sales_rep_id", repId)
          .eq("status", "completed")
          .order("received_at");
      let { data, error } = await read(true);
      // Before 20261104110000 is in: whole returns only.
      const perLine = !error;
      if (error) ({ data, error } = await read(false));
      if (error) throw error;
      // The officer's own products, read fresh (not the on-screen default
      // that allows everything until the rules have loaded).
      const handles = await fetchMyProductMatcher();
      const isMine = (it: { products?: { name: string } | null }) =>
        !!it.products?.name && handles(it.products.name);
      const open = (c?: { status: string } | null) => !c || c.status === "reversed";
      // Only the lines still open and handled by this Warehouse officer
      // (products is their list): Kemi's bottles, Gideon's dispensers and
      // sachet -- the rest stays for the other officer (2026-11-04).
      return (
        ((data ?? []) as unknown as OpenReturn[])
          .filter((r) => open(r.carried))
          // Without the per-line update a return is carried whole, so one
          // with another officer's products is left for them / an Admin.
          .filter((r) => perLine || r.rep_return_items.every(isMine))
          .map((r) => ({
            ...r,
            rep_return_items: r.rep_return_items.filter((it) => open(it.carried) && isMine(it)),
          }))
          .filter((r) => r.rep_return_items.length > 0)
      );
    },
  });
  const [skipped, setSkipped] = useState<Set<string>>(new Set());
  const carried = (openReturns.data ?? []).filter((r) => !skipped.has(r.id));
  const returnLines = (r: OpenReturn): Line[] =>
    r.rep_return_items.map((it) => ({
      product_id: it.product_id,
      quantity: Number(it.accepted_quantity ?? it.quantity_returned),
      ...(it.jar_mode ? { jar_mode: it.jar_mode } : {}),
    }));
  const carriedLines = mergeLines(carried.flatMap(returnLines));
  const productName = (id: string) => products.find((p) => p.id === id)?.name ?? "—";

  // The posting's value is Accounts' only (2026-11-02), and the officer
  // assigned to dispensers sees it on this form (Gideon, 2026-11-09).
  const canSeeMoney = usePermissions().canSeeMoney;
  const assignedToDispensers = useAssignedToDispensers();
  const showValue = canSeeMoney || assignedToDispensers;
  const total = useMemo(
    () =>
      [...lines, ...carriedLines].reduce((sum, l) => {
        const p = products.find((x) => x.id === l.product_id);
        return sum + (p ? linePrice(typedPrice(allProducts, p, l), l) * (l.quantity || 0) : 0);
      }, 0),
    [lines, carriedLines, products, allProducts],
  );

  const submit = useMutation({
    mutationFn: async () => {
      if (!repId) throw new Error(`Select a ${holderLabel.toLowerCase()}`);
      const clean = mergePostingLines([...lines, ...carriedLines]);
      if (clean.length === 0) throw new Error("Add at least one product line");
      const priceOf = (l: Line) => {
        const p = products.find((x) => x.id === l.product_id);
        return p ? typedPrice(allProducts, p, l) : 0;
      };
      // What was taken off / added per pack, in the notes for Accounts.
      const adjNote = clean
        .filter((l) => (l.discount ?? 0) > 0 || (l.surcharge ?? 0) > 0)
        .map(
          (l) =>
            `${saleLineName(productName(l.product_id), l.jar_mode)}: ${[
              (l.discount ?? 0) > 0 ? `discount ${money(l.discount!)}` : null,
              (l.surcharge ?? 0) > 0 ? `surcharge ${money(l.surcharge!)}` : null,
            ]
              .filter(Boolean)
              .join(", ")} per pack`,
        )
        .join(" · ");
      const { data, error } = await supabase.rpc("create_stock_dispatch", {
        payload: {
          factory_id: factoryId,
          sales_rep_id: repId,
          dispatch_date: date,
          notes: [notes, adjNote].filter(Boolean).join(" · ") || undefined,
          carry_return_id: carryReturn?.id,
          carry_return_ids: carried.map((r) => r.id),
          items: clean.map((l) => ({
            product_id: l.product_id,
            quantity: l.quantity,
            ...(l.jar_mode ? { jar_mode: l.jar_mode } : {}),
            // Jug + Water posts at exactly the price shown on the form.
            ...((l.discount ?? 0) > 0 ||
            (l.surcharge ?? 0) > 0 ||
            (l.jar_mode && allProducts.some((p) => isEmptyJug(p.name)))
              ? { unit_price: linePrice(priceOf(l), l) }
              : {}),
          })),
        } as never,
      });
      if (error) throw error;
      return data as { dispatch_number?: string; id?: string };
    },
    onSuccess: (data) => {
      toast.success(`Dispatch ${data?.dispatch_number ?? ""} posted`);
      logAudit({ action: "create", entity: "stock_dispatches", entityId: data?.id, factoryId });
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const body = (
    <>
      <div className="grid gap-3">
        {kind && !fixedRepId && reps.length === 0 && (
          <p className="rounded-md border border-dashed p-3 text-sm text-muted-foreground">
            {kind === "outlet"
              ? "No active retail shop is set up. Add one under Distribution → Reps & Outlets."
              : "No active marketer is set up. Add one under Distribution → Reps & Outlets."}
          </p>
        )}
        <div className="grid grid-cols-2 gap-3">
          {!fixedRepId && (
            <div>
              <Label>{holderLabel}</Label>
              <Select
                value={repId}
                onValueChange={(v) => {
                  setRepId(v);
                  setSkipped(new Set());
                }}
              >
                <SelectTrigger>
                  <SelectValue placeholder={`Select ${holderLabel.toLowerCase()}…`} />
                </SelectTrigger>
                <SelectContent>
                  {reps.map((r) => (
                    <SelectItem key={r.id} value={r.id}>
                      {repLabel(r)}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          )}
          <div>
            <Label>Date</Label>
            <Input type="date" value={date} onChange={(e) => setDate(e.target.value)} />
          </div>
        </div>

        {(openReturns.data?.length ?? 0) > 0 && (
          <div className="rounded-md border border-primary/40 bg-primary/5 p-3 text-sm">
            <p className="font-medium">
              Returns: Products with {reps.find((r) => r.id === repId)?.full_name ?? "the marketer"}{" "}
              — added to this posting
            </p>
            <p className="text-xs text-muted-foreground">
              {repKind === "outlet"
                ? "What the shop returned unsold goes back on its stock with this posting."
                : "What this marketer returned goes back on their supplies with this posting."}{" "}
              Untick a return to leave it out.
            </p>
            <div className="mt-2 grid gap-2">
              {openReturns.data!.map((r) => (
                <label key={r.id} className="flex cursor-pointer items-start gap-2">
                  <Checkbox
                    className="mt-0.5"
                    checked={!skipped.has(r.id)}
                    onCheckedChange={(on) =>
                      setSkipped((s) => {
                        const next = new Set(s);
                        if (on) next.delete(r.id);
                        else next.add(r.id);
                        return next;
                      })
                    }
                  />
                  <span>
                    <span className="font-mono text-xs">{r.return_number}</span>
                    <span className="text-muted-foreground"> · {r.return_date} — </span>
                    {returnLines(r)
                      .filter((l) => l.quantity > 0)
                      .map(
                        (l) =>
                          `${saleLineName(productName(l.product_id), l.jar_mode)} × ${num(l.quantity)}`,
                      )
                      .join(", ")}
                  </span>
                </label>
              ))}
            </div>
          </div>
        )}

        <div>
          <Label>
            {carriedLines.length > 0
              ? "Extra products (warehouse stock shown in brackets)"
              : "Products (warehouse stock shown in brackets)"}
          </Label>
          <LineEditor
            products={products}
            lines={lines}
            setLines={setLines}
            stockOf={(id) => products.find((p) => p.id === id)?.current_stock ?? 0}
            factoryId={factoryId}
            adjustable
            typed
            showTotals={showValue}
          />
        </div>

        <div>
          <Label>Notes</Label>
          <Textarea value={notes} onChange={(e) => setNotes(e.target.value)} />
        </div>

        {showValue && (
          <div className="flex justify-between border-t pt-2 text-sm font-medium">
            <span>Dispatch value</span>
            <span>{money(total)}</span>
          </div>
        )}
      </div>
      <DialogFooter>
        <Button onClick={() => submit.mutate()} disabled={submit.isPending}>
          {submit.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          Post dispatch
        </Button>
      </DialogFooter>
    </>
  );

  if (embedded) return body;
  return (
    <DialogContent className="max-h-[90vh] max-w-3xl overflow-y-auto">
      <DialogHeader>
        <DialogTitle>
          {kind === "outlet"
            ? "Post to Company Retail Shop"
            : kind === "rep"
              ? "Post to Marketer"
              : "New Dispatch — warehouse → rep / outlet"}
        </DialogTitle>
      </DialogHeader>
      {body}
    </DialogContent>
  );
}

// Everything the dispatch form picks from, for the Warehouse "Post" dialogs
// (same query keys as the Distribution page, so the caches are shared).
function useDispatchPickers(factoryId: string) {
  const reps = useQuery({
    queryKey: ["dist-reps", factoryId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("sales_reps")
        .select("*")
        .eq("factory_id", factoryId)
        .order("full_name");
      if (error) throw error;
      return (data ?? []) as Rep[];
    },
  });
  const products = useQuery({
    queryKey: ["dist-products", factoryId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("products")
        .select("id,name,unit,unit_price,current_stock")
        .eq("factory_id", factoryId)
        .eq("active", true)
        .eq("product_type", "finished")
        .order("name");
      if (error) throw error;
      // Only the products this Warehouse officer handles (20261101140000).
      const mine = await fetchMyProductMatcher();
      return ((data ?? []) as Product[]).filter((p) => mine(p.name));
    },
  });
  const vehicles = useQuery({
    queryKey: ["dist-vehicles", factoryId],
    queryFn: async () => {
      const { data } = await supabase
        .from("vehicles")
        .select("id,plate_number")
        .eq("factory_id", factoryId)
        .order("plate_number");
      return (data ?? []) as NamedRow[];
    },
  });
  const drivers = useQuery({
    queryKey: ["dist-drivers", factoryId],
    queryFn: async () => {
      const { data } = await supabase
        .from("drivers")
        .select("id,full_name")
        .eq("factory_id", factoryId)
        .order("full_name");
      return (data ?? []) as NamedRow[];
    },
  });
  const routes = useQuery({
    queryKey: ["dist-routes", factoryId],
    queryFn: async () => {
      const { data } = await supabase
        .from("delivery_routes")
        .select("id,name")
        .eq("factory_id", factoryId)
        .order("name");
      return (data ?? []) as NamedRow[];
    },
  });
  return {
    loading: reps.isLoading || products.isLoading,
    holders: (kind: Rep["kind"]) =>
      (reps.data ?? []).filter((r) => r.kind === kind && r.status === "active"),
    products: products.data ?? [],
    vehicles: vehicles.data ?? [],
    drivers: drivers.data ?? [],
    routes: routes.data ?? [],
  };
}

function LoadingDialog({ title }: { title: string }) {
  return (
    <DialogContent className="max-w-2xl">
      <DialogHeader>
        <DialogTitle>{title}</DialogTitle>
      </DialogHeader>
      <div className="flex justify-center py-8">
        <Loader2 className="h-5 w-5 animate-spin text-muted-foreground" />
      </div>
    </DialogContent>
  );
}

// Warehouse "Post → Company Retail Shop": the same dispatch as Distribution →
// Dispatches, offering only the active retail outlet(s).
export function PostToHolderDialog({
  factoryId,
  kind,
  onDone,
}: {
  factoryId: string;
  kind: Rep["kind"];
  onDone: () => void;
}) {
  const p = useDispatchPickers(factoryId);
  if (p.loading)
    return (
      <LoadingDialog
        title={kind === "outlet" ? "Post to Company Retail Shop" : "Post to Marketer"}
      />
    );
  return (
    <NewDispatchDialog
      factoryId={factoryId}
      kind={kind}
      reps={p.holders(kind)}
      products={p.products}
      onDone={onDone}
    />
  );
}

// The Warehouse's view of one marketer: stock only. What they hold now, what
// was posted to them, and the customers/offices under their name. Cash
// remitted, credit and balances are Accounting's (Finance → Marketer & Retail
// Accounts), so none of it is shown here.
function RepStockView({ repId }: { repId: string }) {
  const vanStock = useQuery({
    queryKey: ["dist-rep-stock", repId, "van-table"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("rep_stock")
        .select("quantity,products(name,unit,unit_price)")
        .eq("sales_rep_id", repId)
        .gt("quantity", 0);
      if (error) throw error;
      return (data ?? []) as unknown as {
        quantity: number;
        products: { name: string; unit: string } | null;
      }[];
    },
  });
  const postings = useQuery({
    queryKey: ["dist-dispatches", "rep", repId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("stock_dispatches")
        .select(
          "id,dispatch_number,dispatch_date,status,stock_dispatch_items(quantity,jar_mode,products(name,unit))",
        )
        .eq("sales_rep_id", repId)
        .order("created_at", { ascending: false })
        .limit(10);
      if (error) throw error;
      return (data ?? []) as unknown as {
        id: string;
        dispatch_number: string;
        dispatch_date: string;
        status: string;
        stock_dispatch_items: {
          quantity: number;
          jar_mode?: string | null;
          products: { name: string; unit: string } | null;
        }[];
      }[];
    },
  });
  const customers = useQuery({
    queryKey: ["dist-rep-customer-accounts", repId],
    queryFn: async () => {
      const { data, error } = await supabase.rpc("rep_customers", { p_sales_rep_id: repId });
      if (error) throw error;
      return (data ?? []) as RepCustomer[];
    },
  });

  return (
    <div className="space-y-4">
      <Card className="rounded-2xl">
        <CardHeader>
          <CardTitle>Stock on hand</CardTitle>
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Product</TableHead>
                <TableHead className="text-right">Qty</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {(vanStock.data ?? []).map((v, i) => (
                <TableRow key={i}>
                  <TableCell>{v.products?.name ?? "—"}</TableCell>
                  <TableCell className="text-right">
                    {num(Number(v.quantity))} {v.products?.unit}
                  </TableCell>
                </TableRow>
              ))}
              {(vanStock.data ?? []).length === 0 && (
                <TableRow>
                  <TableCell colSpan={2} className="py-6 text-center text-muted-foreground">
                    {vanStock.isLoading ? "Loading…" : "Holding no stock."}
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Card className="rounded-2xl">
        <CardHeader>
          <CardTitle>Customers &amp; offices</CardTitle>
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Name</TableHead>
                <TableHead>Phone</TableHead>
                <TableHead>Under this marketer</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {(customers.data ?? []).map((c) => (
                <TableRow key={c.customer_id}>
                  <TableCell className="font-medium">{c.name}</TableCell>
                  <TableCell>{c.phone ?? "—"}</TableCell>
                  <TableCell>
                    <Badge variant={c.assigned ? "secondary" : "outline"}>
                      {c.assigned ? "Assigned" : "Sold to"}
                    </Badge>
                  </TableCell>
                </TableRow>
              ))}
              {(customers.data ?? []).length === 0 && (
                <TableRow>
                  <TableCell colSpan={3} className="py-6 text-center text-muted-foreground">
                    {customers.isLoading
                      ? "Loading…"
                      : "No customers yet. Assign them under Customers → Marketer."}
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Card className="rounded-2xl">
        <CardHeader>
          <CardTitle>Recent postings</CardTitle>
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Dispatch #</TableHead>
                <TableHead>Date</TableHead>
                <TableHead>Products</TableHead>
                <TableHead>Status</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {(postings.data ?? []).map((d) => (
                <TableRow key={d.id}>
                  <TableCell className="font-mono text-xs">{d.dispatch_number}</TableCell>
                  <TableCell className="whitespace-nowrap text-xs">
                    {new Date(d.dispatch_date).toLocaleDateString()}
                  </TableCell>
                  <TableCell className="text-xs">
                    {d.stock_dispatch_items
                      .map(
                        (it) =>
                          `${saleLineName(it.products?.name, it.jar_mode)} × ${num(Number(it.quantity))}`,
                      )
                      .join(", ")}
                  </TableCell>
                  <TableCell>
                    <Badge variant={statusBadge(d.status)} className="capitalize">
                      {d.status}
                    </Badge>
                  </TableCell>
                </TableRow>
              ))}
              {(postings.data ?? []).length === 0 && (
                <TableRow>
                  <TableCell colSpan={4} className="py-6 text-center text-muted-foreground">
                    {postings.isLoading ? "Loading…" : "Nothing posted yet."}
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>
    </div>
  );
}

// Warehouse "Post → Marketers". Picking a marketer opens the form for posting
// them new stock, next to their postings (to correct) and returns.
export function MarketerPostDialog({
  factoryId,
  onDone,
}: {
  factoryId: string;
  onDone: () => void;
}) {
  const perms = usePermissions();
  const qc = useQueryClient();
  const p = useDispatchPickers(factoryId);
  const [repId, setRepId] = useState("");
  const [tab, setTab] = useState<"post" | "history">(
    perms.canCreate("distribution") ? "post" : "history",
  );
  // "+ New marketer": the Warehouse adds a marketer on the spot. The new
  // sales_reps row is their account — every posting to them lands on it.
  const [adding, setAdding] = useState(false);
  const [newName, setNewName] = useState("");
  const [newPhone, setNewPhone] = useState("");
  const addMarketer = useMutation({
    mutationFn: async () => {
      if (!newName.trim()) throw new Error("Enter the marketer's name");
      const { data, error } = await supabase
        .from("sales_reps")
        .insert({
          factory_id: factoryId,
          full_name: newName.trim(),
          phone: newPhone.trim() || null,
          status: "active",
          kind: "rep",
        })
        .select("id")
        .single();
      if (error) throw error;
      return data.id as string;
    },
    onSuccess: async (id) => {
      toast.success(`Marketer "${newName.trim()}" added`);
      logAudit({ action: "create", entity: "sales_reps", entityId: id, factoryId });
      await qc.invalidateQueries({ queryKey: ["dist-reps"] });
      setRepId(id);
      setTab("post");
      setAdding(false);
      setNewName("");
      setNewPhone("");
    },
    onError: (e: Error) => toast.error(e.message),
  });
  if (p.loading) return <LoadingDialog title="Post to Marketer" />;

  const marketers = p.holders("rep");
  const marketer = marketers.find((r) => r.id === repId);
  const canAdd = perms.canCreate("distribution");

  return (
    <DialogContent className="max-h-[90vh] max-w-5xl overflow-y-auto">
      <DialogHeader>
        <DialogTitle>Marketers — stock &amp; posting</DialogTitle>
      </DialogHeader>
      <div className="space-y-4">
        <div className="flex flex-wrap items-end gap-2">
          <div className="w-full max-w-sm">
            <Label>Marketer</Label>
            <Select
              value={repId}
              onValueChange={(v) => (v === ADD_NEW_ITEM ? setAdding(true) : setRepId(v))}
            >
              <SelectTrigger>
                <SelectValue placeholder="Select marketer…" />
              </SelectTrigger>
              <SelectContent>
                {marketers.map((r) => (
                  <SelectItem key={r.id} value={r.id}>
                    {r.full_name}
                    {r.code ? ` · ${r.code}` : ""}
                  </SelectItem>
                ))}
                {canAdd && (
                  <SelectItem value={ADD_NEW_ITEM} className="font-medium text-primary">
                    + New marketer…
                  </SelectItem>
                )}
              </SelectContent>
            </Select>
          </div>
          {canAdd && !adding && (
            <Button variant="outline" className="gap-2" onClick={() => setAdding(true)}>
              <Plus className="h-4 w-4" /> New marketer
            </Button>
          )}
        </div>

        {adding && (
          <Card className="rounded-2xl">
            <CardHeader>
              <CardTitle className="text-base">New marketer</CardTitle>
            </CardHeader>
            <CardContent className="grid gap-3 sm:grid-cols-3">
              <div>
                <Label>Full name</Label>
                <Input value={newName} onChange={(e) => setNewName(e.target.value)} autoFocus />
              </div>
              <div>
                <Label>Phone</Label>
                <Input value={newPhone} onChange={(e) => setNewPhone(e.target.value)} />
              </div>
              <div>
                <Label>Code</Label>
                <Input value="Auto-generated on save" disabled />
              </div>
              <div className="flex gap-2 sm:col-span-3">
                <Button disabled={addMarketer.isPending} onClick={() => addMarketer.mutate()}>
                  {addMarketer.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
                  Add marketer
                </Button>
                <Button variant="ghost" onClick={() => setAdding(false)}>
                  Cancel
                </Button>
              </div>
            </CardContent>
          </Card>
        )}

        {marketers.length === 0 && !adding && (
          <p className="rounded-md border border-dashed p-3 text-sm text-muted-foreground">
            No marketer yet. Click New marketer to add one.
          </p>
        )}

        {marketer && (
          <Tabs value={tab} onValueChange={(v) => setTab(v as typeof tab)}>
            <TabsList>
              {perms.canCreate("distribution") && (
                <TabsTrigger value="post">Post products</TabsTrigger>
              )}
              <TabsTrigger value="history">Postings &amp; returns</TabsTrigger>
            </TabsList>
            {perms.canCreate("distribution") && (
              <TabsContent value="post" className="pt-2">
                <NewDispatchDialog
                  key={marketer.id}
                  embedded
                  kind="rep"
                  fixedRepId={marketer.id}
                  factoryId={factoryId}
                  reps={marketers}
                  products={p.products}
                  onDone={onDone}
                />
              </TabsContent>
            )}
            <TabsContent value="history" className="space-y-4 pt-2">
              <MarketerPostingsCard
                factoryId={factoryId}
                repId={marketer.id}
                products={p.products}
                canCorrect={perms.canCreate("distribution")}
              />
              <ReturnsTab
                factoryId={factoryId}
                reps={[marketer]}
                products={p.products}
                perms={perms}
                currentUserId={null}
                title="Returns"
                repId={marketer.id}
              />
            </TabsContent>
          </Tabs>
        )}
      </div>
    </DialogContent>
  );
}

function ReverseDialog({ row, onDone }: { row: DispatchRow; onDone: () => void }) {
  const [reason, setReason] = useState("");
  const run = useMutation({
    mutationFn: async () => {
      if (!reason.trim()) throw new Error("A reason is required");
      const { error } = await supabase.rpc("reverse_stock_dispatch", {
        p_id: row.id,
        p_reason: reason.trim(),
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Dispatch reversed");
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  return (
    <DialogContent className="max-w-md">
      <DialogHeader>
        <DialogTitle>Reverse {row.dispatch_number}</DialogTitle>
      </DialogHeader>
      <p className="text-sm text-muted-foreground">
        Only possible while every dispatched unit is still on the rep's van. Stock goes back to the
        warehouse.
      </p>
      <div>
        <Label>Reason</Label>
        <Textarea value={reason} onChange={(e) => setReason(e.target.value)} />
      </div>
      <DialogFooter>
        <Button variant="destructive" onClick={() => run.mutate()} disabled={run.isPending}>
          {run.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          Reverse
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

// One marketer's postings, newest first, with "Correct" on a live posting:
// fix the figures or products and post again (correct_stock_dispatch).
function MarketerPostingsCard({
  factoryId,
  repId,
  products,
  canCorrect,
}: {
  factoryId: string;
  repId: string;
  products: Product[];
  canCorrect: boolean;
}) {
  const qc = useQueryClient();
  const settings = useFactorySettings(factoryId);
  // Values are Accounts' only (2026-11-02): products and quantities here.
  const showValues = usePermissions().canSeeMoney;
  const [target, setTarget] = useState<DispatchRow | null>(null);
  // Reverse moved here with the Distribution page's Dispatches tab (2026-11-02).
  const canReverse = usePermissions().canReverse("distribution");
  const [reverseTarget, setReverseTarget] = useState<DispatchRow | null>(null);
  const list = useQuery({
    queryKey: ["dist-dispatches", factoryId, repId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("stock_dispatches")
        .select(
          "id,dispatch_number,dispatch_date,status,total_value,notes,reverse_reason,sales_reps(full_name),stock_dispatch_items(product_id,quantity,unit_price,line_value,jar_mode,products(name,unit))",
        )
        .eq("factory_id", factoryId)
        .eq("sales_rep_id", repId)
        .order("created_at", { ascending: false })
        .limit(50);
      if (error) throw error;
      return (data ?? []) as unknown as (DispatchRow & { reverse_reason: string | null })[];
    },
  });

  return (
    <Card className="rounded-2xl">
      <CardHeader>
        <CardTitle className="text-base">Postings</CardTitle>
        <p className="text-xs text-muted-foreground">
          Posted the wrong figure or product? Click the pencil, fix the lines and post again — the
          old posting is reversed and the corrected one takes its place on the same date.
        </p>
      </CardHeader>
      <CardContent className="overflow-x-auto">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Posting #</TableHead>
              <TableHead>Date</TableHead>
              <TableHead>Products</TableHead>
              {showValues && <TableHead className="text-right">Value</TableHead>}
              <TableHead>Status</TableHead>
              <TableHead></TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {(list.data ?? []).map((d) => (
              <TableRow key={d.id}>
                <TableCell className="font-mono text-xs">{d.dispatch_number}</TableCell>
                <TableCell className="whitespace-nowrap text-xs">
                  {new Date(d.dispatch_date).toLocaleDateString()}
                </TableCell>
                <TableCell className="text-xs">
                  {d.stock_dispatch_items
                    ?.map(
                      (it) =>
                        `${saleLineName(it.products?.name, it.jar_mode)} × ${num(Number(it.quantity))}`,
                    )
                    .join(", ")}
                </TableCell>
                {showValues && (
                  <TableCell className="text-right">{money(Number(d.total_value))}</TableCell>
                )}
                <TableCell>
                  <Badge variant={statusBadge(d.status)} className="capitalize">
                    {d.status}
                  </Badge>
                  {d.status === "reversed" && d.reverse_reason && (
                    <div className="mt-1 text-xs text-muted-foreground">{d.reverse_reason}</div>
                  )}
                </TableCell>
                <TableCell className="whitespace-nowrap text-right">
                  <PrintCopiesButton
                    defaultCopies={WAREHOUSE_SLIP_COPIES}
                    onPrint={(copies) =>
                      printDispatchSlip(
                        { id: d.id },
                        settings.data,
                        "print",
                        copies,
                        !showValues,
                        true,
                      )
                    }
                  />
                  {d.status === "posted" && canCorrect && (
                    <Button
                      variant="ghost"
                      size="icon"
                      title="Correct"
                      aria-label="Correct"
                      onClick={() => setTarget(d)}
                    >
                      <Pencil className="h-4 w-4" />
                    </Button>
                  )}
                  {d.status === "posted" && canReverse && (
                    <Button
                      variant="ghost"
                      size="icon"
                      title="Reverse"
                      aria-label="Reverse"
                      onClick={() => setReverseTarget(d)}
                    >
                      <Undo2 className="h-4 w-4 text-destructive" />
                    </Button>
                  )}
                </TableCell>
              </TableRow>
            ))}
            {(list.data ?? []).length === 0 && (
              <TableRow>
                <TableCell
                  colSpan={showValues ? 6 : 5}
                  className="py-6 text-center text-muted-foreground"
                >
                  {list.isLoading ? "Loading…" : "Nothing posted to this marketer yet."}
                </TableCell>
              </TableRow>
            )}
          </TableBody>
        </Table>
      </CardContent>
      <Dialog open={!!target} onOpenChange={(v) => !v && setTarget(null)}>
        {target && (
          <CorrectDispatchDialog
            row={target}
            products={products}
            onDone={() => {
              setTarget(null);
              for (const key of [
                "dist-dispatches",
                "dist-products",
                "dist-rep-stock",
                "dist-account",
                "dist-returns",
                "finished-goods",
              ])
                qc.invalidateQueries({ queryKey: [key] });
            }}
          />
        )}
      </Dialog>
      <Dialog open={!!reverseTarget} onOpenChange={(v) => !v && setReverseTarget(null)}>
        {reverseTarget && (
          <ReverseDialog
            row={reverseTarget}
            onDone={() => {
              setReverseTarget(null);
              for (const key of [
                "dist-dispatches",
                "dist-products",
                "dist-rep-stock",
                "dist-account",
                "finished-goods",
              ])
                qc.invalidateQueries({ queryKey: [key] });
            }}
          />
        )}
      </Dialog>
    </Card>
  );
}

function CorrectDispatchDialog({
  row,
  products,
  onDone,
}: {
  row: DispatchRow;
  products: Product[];
  onDone: () => void;
}) {
  const original = row.stock_dispatch_items
    .filter((it) => it.product_id)
    .map((it) => ({
      product_id: it.product_id!,
      quantity: Number(it.quantity),
      jar_mode: it.jar_mode ?? null,
    }));
  const [lines, setLines] = useState<Line[]>(original);
  const [date, setDate] = useState(row.dispatch_date.slice(0, 10));
  const [reason, setReason] = useState("");
  // What a line can take: the Warehouse stock plus what this posting already
  // took of it (it goes back before the corrected posting is made).
  const stockOf = (pid: string) =>
    Number(products.find((p) => p.id === pid)?.current_stock ?? 0) +
    original.filter((l) => l.product_id === pid).reduce((s, l) => s + l.quantity, 0);

  const run = useMutation({
    mutationFn: async () => {
      const clean = lines.filter((l) => l.product_id && l.quantity > 0);
      if (clean.length === 0) throw new Error("Add at least one product line");
      if (!reason.trim()) throw new Error("Enter the reason for the correction");
      const { data, error } = await supabase.rpc(
        "correct_stock_dispatch" as never,
        {
          p_id: row.id,
          payload: {
            dispatch_date: date,
            reason: reason.trim() || undefined,
            items: clean.map((l) => ({
              product_id: l.product_id,
              quantity: l.quantity,
              ...(l.jar_mode ? { jar_mode: l.jar_mode } : {}),
            })),
          },
        } as never,
      );
      if (error) throw error;
      return data as unknown as { dispatch_number?: string };
    },
    onSuccess: (data) => {
      toast.success(`${row.dispatch_number} corrected — now ${data?.dispatch_number ?? ""}`);
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent className="max-w-2xl">
      <DialogHeader>
        <DialogTitle>Correct {row.dispatch_number}</DialogTitle>
      </DialogHeader>
      <p className="text-sm text-muted-foreground">
        Change the figures or products, then repost. The marketer&apos;s stock and account follow
        the corrected posting. Something they have already sold or returned can&apos;t be taken off
        them.
      </p>
      <div className="grid gap-3">
        <CorrectionDateReason
          date={date}
          setDate={setDate}
          original={row.dispatch_date.slice(0, 10)}
          reason={reason}
          setReason={setReason}
          placeholder="e.g. typed 100 instead of 60, or posted on the wrong day"
        />
        <div>
          <Label>Products (available in brackets)</Label>
          <LineEditor
            products={products}
            lines={lines}
            setLines={setLines}
            stockOf={stockOf}
            typed
          />
        </div>
      </div>
      <DialogFooter>
        <Button onClick={() => run.mutate()} disabled={run.isPending || !reason.trim()}>
          {run.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          Repost corrected
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

/* ---------------------------------------------------------------- Returns --- */

export function ReturnsTab({
  factoryId,
  reps,
  products,
  perms,
  currentUserId,
  title = "Rep Returns",
  hideLog,
  repId,
}: {
  factoryId: string;
  reps: Rep[];
  products: Product[];
  perms: Perms;
  currentUserId: string | null;
  title?: string;
  // Warehouse → Returns logs marketer returns from its own "Log Return" form
  // and shows this list for inspecting them, without a second button.
  hideLog?: boolean;
  // Only this marketer's returns (Warehouse → Marketers dialog).
  repId?: string;
}) {
  const qc = useQueryClient();
  const [open, setOpen] = useState(false);
  const [inspectTarget, setInspectTarget] = useState<ReturnRow | null>(null);
  const [cancelTarget, setCancelTarget] = useState<ReturnRow | null>(null);
  const [carryTarget, setCarryTarget] = useState<ReturnRow | null>(null);
  // Fix a wrong figure on a completed return (2026-11-03).
  const [correctTarget, setCorrectTarget] = useState<ReturnRow | null>(null);
  const canSubmit = perms.canSubmit("distribution");
  // "Add products": send a marketer's returned (still on the van) products
  // back out to them in a new dispatch. Marketers only, not the retail shop.
  const canCarry = perms.canCreate("distribution");
  const carriedOver = (r: ReturnRow) => !!r.carried && r.carried.status !== "reversed";
  const canConfirm = perms.canConfirm("distribution");
  const canCancel = perms.canCancel("distribution");

  const list = useQuery({
    queryKey: ["dist-returns", factoryId, repId ?? "all"],
    enabled: !!factoryId,
    queryFn: async () => {
      let q = supabase
        .from("rep_returns")
        .select(
          "id,return_number,return_date,status,received_by,notes,sales_rep_id,sales_reps(full_name,kind),carried:stock_dispatches!rep_returns_carried_dispatch_id_fkey(dispatch_number,status),rep_return_items(id,product_id,quantity_returned,unit_price,accepted_quantity,damaged_quantity,rejected_quantity,charge_rep,jar_mode,products(name,unit))",
        )
        .eq("factory_id", factoryId!);
      if (repId) q = q.eq("sales_rep_id", repId);
      const { data, error } = await q.order("received_at", { ascending: false }).limit(300);
      if (error) throw error;
      return (data ?? []) as unknown as ReturnRow[];
    },
  });

  const refresh = () => {
    qc.invalidateQueries({ queryKey: ["dist-returns"] });
    qc.invalidateQueries({ queryKey: ["dist-products"] });
    qc.invalidateQueries({ queryKey: ["dist-rep-stock"] });
    qc.invalidateQueries({ queryKey: ["dist-account"] });
    qc.invalidateQueries({ queryKey: ["finished-goods"] });
  };

  return (
    <Card className="rounded-2xl">
      <CardHeader className="flex flex-row items-center flex-wrap justify-between gap-2">
        <CardTitle>{title}</CardTitle>
        {canSubmit && !hideLog && (
          <Button size="sm" className="gap-2" onClick={() => setOpen(true)}>
            <Plus className="h-4 w-4" /> Log Return
          </Button>
        )}
      </CardHeader>
      <CardContent className="overflow-x-auto">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Return #</TableHead>
              <TableHead>Date</TableHead>
              <TableHead>Rep</TableHead>
              <TableHead className="text-right">Lines</TableHead>
              <TableHead>Status</TableHead>
              <TableHead></TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {(list.data ?? []).map((r) => (
              <TableRow key={r.id}>
                <TableCell className="font-mono text-xs">{r.return_number}</TableCell>
                <TableCell className="whitespace-nowrap text-xs">
                  {new Date(r.return_date).toLocaleDateString()}
                </TableCell>
                <TableCell className="font-medium">{r.sales_reps?.full_name ?? "—"}</TableCell>
                <TableCell className="text-right">{r.rep_return_items?.length ?? 0}</TableCell>
                <TableCell>
                  <Badge variant={statusBadge(r.status)} className="capitalize">
                    {r.status}
                  </Badge>
                  {carriedOver(r) && (
                    <div className="mt-1 text-xs text-muted-foreground">
                      Added to {r.carried!.dispatch_number}
                    </div>
                  )}
                </TableCell>
                <TableCell>
                  <div className="flex justify-end gap-1">
                    {r.status === "completed" && canSubmit && !carriedOver(r) && (
                      <Button
                        variant="ghost"
                        size="icon"
                        title="Correct this return (wrong figure, or entered by mistake)"
                        onClick={() => setCorrectTarget(r)}
                      >
                        <Pencil className="h-4 w-4" />
                      </Button>
                    )}
                    {/* A wrong date can be corrected (2026-11-03). */}
                    {r.status === "completed" &&
                      (canSubmit || perms.canSubmit("sales-returns")) && (
                        <CorrectReturnDateButton
                          kind="rep"
                          reference={r.return_number}
                          date={r.return_date}
                        />
                      )}
                    {r.status === "completed" &&
                      canCarry &&
                      r.sales_reps?.kind !== "outlet" &&
                      !carriedOver(r) && (
                        <Button
                          variant="outline"
                          size="sm"
                          className="gap-1"
                          title="The returned products are still on the van: add them, plus anything extra, to the marketer's next dispatch"
                          onClick={() => setCarryTarget(r)}
                        >
                          <Plus className="h-4 w-4" /> Add products
                        </Button>
                      )}
                    {r.status === "received" && canConfirm && r.received_by !== currentUserId && (
                      <Button
                        variant="ghost"
                        size="icon"
                        title="Inspect"
                        onClick={() => setInspectTarget(r)}
                      >
                        <Undo2 className="h-4 w-4 text-warning" />
                      </Button>
                    )}
                    {r.status === "received" && canCancel && (
                      <Button
                        variant="ghost"
                        size="icon"
                        title="Cancel"
                        onClick={() => setCancelTarget(r)}
                      >
                        <Ban className="h-4 w-4 text-destructive" />
                      </Button>
                    )}
                  </div>
                </TableCell>
              </TableRow>
            ))}
            {(list.data ?? []).length === 0 && (
              <TableRow>
                <TableCell colSpan={6} className="py-8 text-center text-muted-foreground">
                  No rep returns yet.
                </TableCell>
              </TableRow>
            )}
          </TableBody>
        </Table>
      </CardContent>

      <Dialog open={open} onOpenChange={setOpen}>
        {open && (
          <LogReturnDialog
            factoryId={factoryId}
            reps={reps}
            products={products}
            onDone={() => {
              setOpen(false);
              refresh();
            }}
          />
        )}
      </Dialog>
      <Dialog open={!!inspectTarget} onOpenChange={(v) => !v && setInspectTarget(null)}>
        {inspectTarget && (
          <InspectReturnDialog
            row={inspectTarget}
            onDone={() => {
              setInspectTarget(null);
              refresh();
            }}
          />
        )}
      </Dialog>
      {correctTarget && (
        <CorrectReturnDialog
          ret={{
            id: correctTarget.id,
            return_number: correctTarget.return_number,
            return_date: correctTarget.return_date,
            party: correctTarget.sales_reps?.full_name ?? "the marketer",
            lines: (correctTarget.rep_return_items ?? []).map((i) => ({
              product_id: i.product_id,
              name: i.products?.name ?? "Product",
              unit: i.products?.unit ?? "",
              quantity: Number(i.quantity_returned),
            })),
          }}
          onClose={() => setCorrectTarget(null)}
        />
      )}
      <Dialog open={!!carryTarget} onOpenChange={(v) => !v && setCarryTarget(null)}>
        {carryTarget && (
          <CarryOverDialog
            factoryId={factoryId}
            row={carryTarget}
            onDone={() => {
              setCarryTarget(null);
              refresh();
              qc.invalidateQueries({ queryKey: ["dist-dispatches"] });
              qc.invalidateQueries({ queryKey: ["inventory-overview-products"] });
            }}
          />
        )}
      </Dialog>
      <Dialog open={!!cancelTarget} onOpenChange={(v) => !v && setCancelTarget(null)}>
        {cancelTarget && (
          <CancelReturnDialog
            row={cancelTarget}
            onDone={() => {
              setCancelTarget(null);
              refresh();
            }}
          />
        )}
      </Dialog>
    </Card>
  );
}

// Marketer returns → "Add products": a dispatch to the same marketer that
// starts with what they returned (accepted quantities), for the products that
// never left the van. More lines can be added for what else they carry.
function CarryOverDialog({
  factoryId,
  row,
  onDone,
}: {
  factoryId: string;
  row: ReturnRow;
  onDone: () => void;
}) {
  const p = useDispatchPickers(factoryId);
  const title = `Add products — ${row.sales_reps?.full_name ?? "marketer"}`;
  if (p.loading) return <LoadingDialog title={title} />;
  const lines = row.rep_return_items
    .map((it) => ({
      product_id: it.product_id,
      quantity: Number(it.accepted_quantity ?? it.quantity_returned),
      ...(it.jar_mode ? { jar_mode: it.jar_mode } : {}),
    }))
    .filter((l) => l.quantity > 0);
  const rep = p.holders("rep").find((r) => r.id === row.sales_rep_id);
  return (
    <DialogContent className="max-w-2xl">
      <DialogHeader>
        <DialogTitle>{title}</DialogTitle>
      </DialogHeader>
      <p className="text-sm text-muted-foreground">
        What was recorded as returned on {row.return_number} is filled in below, since it is still
        on the van. Add any extra products they are carrying, then post. The total goes back on the
        marketer&apos;s stock and account, and comes off the Warehouse count.
      </p>
      {rep ? (
        <NewDispatchDialog
          factoryId={factoryId}
          kind="rep"
          fixedRepId={row.sales_rep_id}
          reps={[rep]}
          products={p.products}
          carryReturn={{ id: row.id, return_number: row.return_number, lines }}
          embedded
          onDone={onDone}
        />
      ) : (
        <p className="rounded-md border border-dashed p-3 text-sm text-muted-foreground">
          This marketer is no longer active, so nothing can be dispatched to them.
        </p>
      )}
    </DialogContent>
  );
}

function LogReturnDialog({
  factoryId,
  reps,
  products,
  onDone,
}: {
  factoryId: string;
  reps: Rep[];
  products: Product[];
  onDone: () => void;
}) {
  // A lone rep (opened for one marketer) is preselected. The date can be set
  // back, e.g. to yesterday, for goods returned unsold from that day.
  const [repId, setRepId] = useState(reps.length === 1 ? reps[0].id : "");
  const [date, setDate] = useState(todayLagos());
  const [notes, setNotes] = useState("");
  const [lines, setLines] = useState<Line[]>([{ product_id: "", quantity: 0 }]);

  const repStock = useQuery({
    queryKey: ["dist-rep-stock", repId],
    enabled: !!repId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("rep_stock")
        .select("product_id,quantity")
        .eq("sales_rep_id", repId);
      if (error) throw error;
      return (data ?? []) as { product_id: string; quantity: number }[];
    },
  });
  const stockOf = (pid: string) =>
    Number(repStock.data?.find((r) => r.product_id === pid)?.quantity ?? 0);

  const submit = useMutation({
    mutationFn: async () => {
      if (!repId) throw new Error("Select a sales rep");
      const clean = lines.filter((l) => l.product_id && l.quantity > 0);
      if (clean.length === 0) throw new Error("Add at least one line");
      const { data, error } = await supabase.rpc("create_rep_return", {
        payload: {
          factory_id: factoryId,
          sales_rep_id: repId,
          return_date: date,
          notes: notes || undefined,
          items: clean.map((l) => ({
            product_id: l.product_id,
            quantity_returned: l.quantity,
            ...(l.jar_mode ? { jar_mode: l.jar_mode } : {}),
          })),
        } as never,
      });
      if (error) throw error;
      return data as { return_number?: string; id?: string };
    },
    onSuccess: (data) => {
      toast.success(`Return ${data?.return_number ?? ""} received — back in the Warehouse`);
      logAudit({ action: "create", entity: "rep_returns", entityId: data?.id, factoryId });
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent className="max-w-2xl">
      <DialogHeader>
        <DialogTitle>Log a Rep Return</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <div className="grid grid-cols-2 gap-3">
          <div>
            <Label>Rep / outlet</Label>
            <Select value={repId} onValueChange={setRepId}>
              <SelectTrigger>
                <SelectValue placeholder="Select rep or outlet…" />
              </SelectTrigger>
              <SelectContent>
                {reps.map((r) => (
                  <SelectItem key={r.id} value={r.id}>
                    {repLabel(r)}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div>
            <Label>Date</Label>
            <Input type="date" value={date} onChange={(e) => setDate(e.target.value)} />
          </div>
        </div>
        <div>
          <Label>Products (van stock shown in brackets)</Label>
          <LineEditor
            products={products}
            lines={lines}
            setLines={setLines}
            stockOf={stockOf}
            qtyLabel="Return"
            typed
          />
        </div>
        <div>
          <Label>Notes</Label>
          <Textarea value={notes} onChange={(e) => setNotes(e.target.value)} />
        </div>
      </div>
      <DialogFooter>
        <Button onClick={() => submit.mutate()} disabled={submit.isPending}>
          {submit.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          Log return
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

type InspectLine = {
  item_id: string;
  name: string;
  unit: string;
  returned: number;
  accepted: number;
  damaged: number;
  rejected: number;
  charge_rep: boolean;
};

function InspectReturnDialog({ row, onDone }: { row: ReturnRow; onDone: () => void }) {
  const [lines, setLines] = useState<InspectLine[]>(
    row.rep_return_items.map((it) => ({
      item_id: it.id,
      name: saleLineName(it.products?.name, it.jar_mode),
      unit: it.products?.unit ?? "",
      returned: Number(it.quantity_returned),
      accepted: Number(it.quantity_returned),
      damaged: 0,
      rejected: 0,
      charge_rep: true,
    })),
  );
  const [notes, setNotes] = useState("");

  const patch = (i: number, p: Partial<InspectLine>) =>
    setLines(lines.map((l, idx) => (idx === i ? { ...l, ...p } : l)));

  const run = useMutation({
    mutationFn: async () => {
      for (const l of lines) {
        if (l.accepted + l.damaged + l.rejected !== l.returned) {
          throw new Error(`${l.name}: accepted + damaged + rejected must equal ${l.returned}`);
        }
      }
      const { error } = await supabase.rpc("inspect_rep_return", {
        p_id: row.id,
        p_items: lines.map((l) => ({
          item_id: l.item_id,
          accepted_quantity: l.accepted,
          damaged_quantity: l.damaged,
          rejected_quantity: l.rejected,
          charge_rep: l.charge_rep,
        })) as never,
        p_notes: notes || undefined,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Return inspected — accepted stock posted to warehouse");
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent className="max-w-2xl">
      <DialogHeader>
        <DialogTitle>Inspect {row.return_number}</DialogTitle>
      </DialogHeader>
      <div className="space-y-4">
        {lines.map((l, i) => (
          <div key={l.item_id} className="rounded-lg border p-3">
            <div className="mb-2 flex justify-between text-sm font-medium">
              <span>{l.name}</span>
              <span className="text-muted-foreground">
                {num(l.returned)} {l.unit} returned
              </span>
            </div>
            <div className="grid grid-cols-3 gap-2">
              <div>
                <Label className="text-xs">Accepted</Label>
                <MoneyInput
                  min={0}
                  value={l.accepted || 0}
                  onChange={(v) => patch(i, { accepted: v })}
                />
              </div>
              <div>
                <Label className="text-xs">Damaged</Label>
                <MoneyInput
                  min={0}
                  value={l.damaged || 0}
                  onChange={(v) => patch(i, { damaged: v })}
                />
              </div>
              <div>
                <Label className="text-xs">Rejected</Label>
                <MoneyInput
                  min={0}
                  value={l.rejected || 0}
                  onChange={(v) => patch(i, { rejected: v })}
                />
              </div>
            </div>
            {(l.damaged > 0 || l.rejected > 0) && (
              <label className="mt-2 flex items-center gap-2 text-xs text-muted-foreground">
                <Checkbox
                  checked={l.charge_rep}
                  onCheckedChange={(v) => patch(i, { charge_rep: !!v })}
                />
                Charge the rep for the damaged / rejected value (uncheck to write it off to the
                company)
              </label>
            )}
          </div>
        ))}
        <div>
          <Label>Notes</Label>
          <Textarea value={notes} onChange={(e) => setNotes(e.target.value)} />
        </div>
      </div>
      <DialogFooter>
        <Button onClick={() => run.mutate()} disabled={run.isPending}>
          {run.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          Complete inspection
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

function CancelReturnDialog({ row, onDone }: { row: ReturnRow; onDone: () => void }) {
  const [reason, setReason] = useState("");
  const run = useMutation({
    mutationFn: async () => {
      const { error } = await supabase.rpc("cancel_rep_return", {
        p_id: row.id,
        p_reason: reason.trim() || undefined,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Return cancelled — goods returned to van stock");
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  return (
    <DialogContent className="max-w-md">
      <DialogHeader>
        <DialogTitle>Cancel {row.return_number}</DialogTitle>
      </DialogHeader>
      <div>
        <Label>Reason</Label>
        <Textarea value={reason} onChange={(e) => setReason(e.target.value)} />
      </div>
      <DialogFooter>
        <Button variant="destructive" onClick={() => run.mutate()} disabled={run.isPending}>
          {run.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          Cancel return
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

/* ----------------------------------------------------------- Remittances --- */

export function RemittancesTab({
  factoryId,
  reps,
  perms,
}: {
  factoryId: string;
  reps: Rep[];
  perms: Perms;
}) {
  const qc = useQueryClient();
  const [open, setOpen] = useState(false);
  const canPost = perms.canPost("distribution");

  const list = useQuery({
    queryKey: ["dist-remittances", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("rep_remittances")
        .select(
          "id,remittance_number,remittance_date,amount,payment_method,remarks,sales_reps(full_name)",
        )
        .eq("factory_id", factoryId!)
        .order("created_at", { ascending: false })
        .limit(300);
      if (error) throw error;
      return (data ?? []) as unknown as RemittanceRow[];
    },
  });

  return (
    <Card className="rounded-2xl">
      <CardHeader className="flex flex-row items-center flex-wrap justify-between gap-2">
        <CardTitle>Remittances</CardTitle>
        {canPost && (
          <Button size="sm" className="gap-2" onClick={() => setOpen(true)}>
            <Plus className="h-4 w-4" /> Record Remittance
          </Button>
        )}
      </CardHeader>
      <CardContent className="overflow-x-auto">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Remittance #</TableHead>
              <TableHead>Date</TableHead>
              <TableHead>Rep</TableHead>
              <TableHead>Method</TableHead>
              <TableHead className="text-right">Amount</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {(list.data ?? []).map((r) => (
              <TableRow key={r.id}>
                <TableCell className="font-mono text-xs">{r.remittance_number}</TableCell>
                <TableCell className="whitespace-nowrap text-xs">
                  {new Date(r.remittance_date).toLocaleDateString()}
                </TableCell>
                <TableCell className="font-medium">{r.sales_reps?.full_name ?? "—"}</TableCell>
                <TableCell className="capitalize">{r.payment_method}</TableCell>
                <TableCell className="text-right">{money(Number(r.amount))}</TableCell>
              </TableRow>
            ))}
            {(list.data ?? []).length === 0 && (
              <TableRow>
                <TableCell colSpan={5} className="py-8 text-center text-muted-foreground">
                  No remittances recorded yet.
                </TableCell>
              </TableRow>
            )}
          </TableBody>
        </Table>
      </CardContent>

      <Dialog open={open} onOpenChange={setOpen}>
        {open && (
          <RemittanceDialog
            factoryId={factoryId}
            reps={reps}
            onDone={() => {
              setOpen(false);
              qc.invalidateQueries({ queryKey: ["dist-remittances"] });
              qc.invalidateQueries({ queryKey: ["dist-account"] });
            }}
          />
        )}
      </Dialog>
    </Card>
  );
}

// Also opened from the Accountant page's Postings tab, preset to the marketer
// or outlet of the dispatch being paid for.
export function RemittanceDialog({
  factoryId,
  reps,
  presetRepId = "",
  presetRemarks = "",
  onDone,
}: {
  factoryId: string;
  reps: Rep[];
  presetRepId?: string;
  presetRemarks?: string;
  onDone: () => void;
}) {
  const [repId, setRepId] = useState(presetRepId);
  const [amount, setAmount] = useState(0);
  const [method, setMethod] = useState<string>(useStartMethod<string>("cash"));
  const [date, setDate] = useState(todayLagos());
  const [remarks, setRemarks] = useState(presetRemarks);

  const submit = useMutation({
    mutationFn: async () => {
      if (!repId) throw new Error("Select a sales rep");
      if (amount <= 0) throw new Error("Amount must be > 0");
      requireMethod(method);
      const { data, error } = await supabase.rpc("record_rep_remittance", {
        payload: {
          factory_id: factoryId,
          sales_rep_id: repId,
          amount,
          payment_method: method,
          remittance_date: date,
          remarks: remarks || undefined,
        } as never,
      });
      if (error) throw error;
      return data as { remittance_number?: string; id?: string };
    },
    onSuccess: (data) => {
      toast.success(`Remittance ${data?.remittance_number ?? ""} recorded`);
      logAudit({ action: "payment", entity: "rep_remittances", entityId: data?.id, factoryId });
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent className="max-w-md">
      <DialogHeader>
        <DialogTitle>Record Remittance</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <div>
          <Label>Rep / outlet</Label>
          <Select value={repId} onValueChange={setRepId}>
            <SelectTrigger>
              <SelectValue placeholder="Select rep or outlet…" />
            </SelectTrigger>
            <SelectContent>
              {reps.map((r) => (
                <SelectItem key={r.id} value={r.id}>
                  {repLabel(r)}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
        <div className="grid grid-cols-2 gap-3">
          <div>
            <Label>Amount</Label>
            <MoneyInput value={amount} onChange={setAmount} />
          </div>
          <div>
            <Label>Method</Label>
            <Select value={method} onValueChange={setMethod}>
              <SelectTrigger>
                <SelectValue placeholder="Choose…" />
              </SelectTrigger>
              <SelectContent>
                {["cash", "transfer", "pos", "card", "cheque"].map((m) => (
                  <SelectItem key={m} value={m} className="capitalize">
                    {m}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
        </div>
        <div>
          <Label>Date</Label>
          <Input type="date" value={date} onChange={(e) => setDate(e.target.value)} />
        </div>
        <div>
          <Label>Remarks</Label>
          <Textarea value={remarks} onChange={(e) => setRemarks(e.target.value)} />
        </div>
      </div>
      <DialogFooter>
        <Button onClick={() => submit.mutate()} disabled={submit.isPending}>
          {submit.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          Record
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

/* -------------------------------------------------------------- Accounts --- */

type AccountSummary = {
  goods_out_value: number;
  accepted_returns_value: number;
  accepted_only_value: number;
  written_off_value: number;
  damaged_value: number;
  rejected_value: number;
  cash_remitted: number;
  credit_outstanding: number;
  credit_collected: number;
  van_stock_value: number;
  sales_count: number;
  sales_value: number;
  // Empty jugs QC counted back, credited at the jug price (20261101100000).
  empty_jugs_returned?: number;
  empty_jugs_value?: number;
  // Every empty jug returned in the period, however QC entered it (20261110170000).
  jugs_returned?: number;
  // Rule A (20261103210000): jugs that went out and haven't come back.
  jugs_owed?: number;
  jugs_owed_value?: number;
  net_balance_owed: number;
};

// Marketer & retail accounts: one rep's or outlet's account at a time. Shown
// on the Accountant page (Accounting's, not the Warehouse's).
export function AccountsTab({
  factoryId,
  reps,
  perms,
}: {
  factoryId: string;
  reps: Rep[];
  perms: Perms;
}) {
  const [repId, setRepId] = useState("");
  const [from, setFrom] = useState("");
  const [to, setTo] = useState("");
  const selectedRep = reps.find((rep) => rep.id === repId);
  // Commission status A / B / C per marketer (2026-12-03).
  const tiers = useMarketerTiers(factoryId);
  const canSetTier = useCanSetMarketerTier();
  const marketers = reps.filter((r) => r.kind === "rep" && r.status === "active");

  return (
    <div className="space-y-4">
      <Card className="rounded-2xl">
        <CardContent className="flex flex-wrap items-end gap-3 pt-6">
          <div className="min-w-48">
            <Label>Marketer / outlet</Label>
            <Select value={selectedRep?.id ?? ""} onValueChange={setRepId}>
              <SelectTrigger>
                <SelectValue placeholder="Select rep or outlet…" />
              </SelectTrigger>
              <SelectContent>
                {reps.map((r) => (
                  <SelectItem key={r.id} value={r.id}>
                    {repLabel(r)}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          {selectedRep?.kind === "rep" && (
            <div>
              <Label>Commission status</Label>
              <MarketerTierSelect
                repId={selectedRep.id}
                name={selectedRep.full_name}
                tier={tiers.data?.get(selectedRep.id)}
                canSet={canSetTier}
              />
            </div>
          )}
          <div>
            <Label>From</Label>
            <Input type="date" value={from} onChange={(e) => setFrom(e.target.value)} />
          </div>
          <div>
            <Label>To</Label>
            <Input type="date" value={to} onChange={(e) => setTo(e.target.value)} />
          </div>
          <div className="flex gap-2">
            <Button
              size="sm"
              variant="outline"
              onClick={() => {
                const today = localDay(new Date());
                setFrom(today);
                setTo(today);
              }}
            >
              Today
            </Button>
            <Button
              size="sm"
              variant="ghost"
              disabled={!from && !to}
              onClick={() => {
                setFrom("");
                setTo("");
              }}
            >
              Clear dates
            </Button>
          </div>
          <p className="w-full text-xs text-muted-foreground">
            Customer printouts use these dates. Set From and To to the same date for a daily
            printout.
          </p>
        </CardContent>
      </Card>

      {!selectedRep && (
        <Card className="rounded-2xl border-dashed">
          <CardContent className="pt-6 text-sm text-muted-foreground">
            Select a marketer or outlet above to view its account details, transactions, customers,
            and customer statement printouts.
          </CardContent>
        </Card>
      )}

      {!selectedRep && marketers.length > 0 && (
        <Card className="rounded-2xl">
          <CardContent className="space-y-3 pt-6">
            <div>
              <p className="font-medium">Marketers&apos; commission status</p>
              <p className="text-xs text-muted-foreground">
                {MARKETER_TIERS.map((t) => tierText(t)).join(" | ")}
              </p>
            </div>
            <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-3">
              {marketers.map((r) => (
                <div
                  key={r.id}
                  className="flex items-center justify-between gap-2 rounded-lg border px-3 py-2"
                >
                  <span className="text-sm font-medium">{repLabel(r)}</span>
                  <MarketerTierSelect
                    repId={r.id}
                    name={r.full_name}
                    tier={tiers.data?.get(r.id)}
                    canSet={canSetTier}
                  />
                </div>
              ))}
            </div>
          </CardContent>
        </Card>
      )}

      {selectedRep && (
        <RepAccountView
          factoryId={factoryId}
          repId={selectedRep.id}
          repName={selectedRep.full_name}
          perms={perms}
          from={from}
          to={to}
          showActivity
        />
      )}
    </div>
  );
}

// Everything that happened on one marketer's (or the shop's) account, newest
// first: dispatches to them, their returns, their sales and the cash they
// remitted. Values show only to whoever may see that account.
type RepActivity = {
  key: string;
  date: string;
  kind: "Dispatch" | "Return" | "Sale" | "Cash remitted";
  reference: string;
  status: string;
  value: number;
  // What a voucher needs: the sale to print, or the remittance's details.
  saleId?: string;
  method?: string;
  remarks?: string | null;
  // A posting, return or sale: its products show when the row is clicked.
  lines?: { kind: "dispatch" | "return" | "sale"; id: string };
  // Postings: their day. A day's postings are one row (user, 2026-11-03).
  day?: string;
  dayPostings?: { id: string; reference: string; status: string; value: number; date: string }[];
  dayReturns?: { id: string; reference: string; status: string; value: number; date: string }[];
};

type PostingLine = {
  product_name: string;
  unit: string;
  quantity: number;
  unit_price: number;
  line_total: number;
  note: string | null;
};

// The products on one posting / return / sale, read through
// rep_posting_lines (accountants can't read products directly).
function RepTransactionLines({
  kind,
  id,
  showValues,
}: {
  kind: "dispatch" | "return" | "sale";
  id: string;
  showValues: boolean;
}) {
  const lines = useQuery({
    queryKey: ["rep-posting-lines", kind, id],
    queryFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { data, error } = await (supabase as any).rpc("rep_posting_lines", {
        p_kind: kind,
        p_id: id,
      });
      if (error) throw error;
      return (data ?? []) as PostingLine[];
    },
  });
  if (lines.isLoading)
    return <div className="py-2 text-xs text-muted-foreground">Loading products…</div>;
  if (lines.isError)
    return <div className="py-2 text-xs text-destructive">{(lines.error as Error).message}</div>;
  const rows = lines.data ?? [];
  if (rows.length === 0)
    return <div className="py-2 text-xs text-muted-foreground">No products on it.</div>;
  const qty = rows.reduce((t, r) => t + Number(r.quantity), 0);
  const value = rows.reduce((t, r) => t + Number(r.line_total), 0);
  return (
    <table className="w-full text-sm">
      <thead className="text-xs text-muted-foreground">
        <tr>
          <th className="py-1 text-left font-medium">Product</th>
          <th className="py-1 text-right font-medium">Qty</th>
          {showValues && <th className="py-1 text-right font-medium">Price</th>}
          {showValues && <th className="py-1 text-right font-medium">Amount</th>}
          {kind === "return" && <th className="py-1 pl-3 text-left font-medium">Outcome</th>}
        </tr>
      </thead>
      <tbody>
        {rows.map((r, i) => (
          <tr key={i} className="border-t border-border/50">
            <td className="py-1">{r.product_name}</td>
            <td className="py-1 text-right">
              {num(Number(r.quantity))}{" "}
              <span className="text-xs text-muted-foreground">{r.unit}</span>
            </td>
            {showValues && <td className="py-1 text-right">{money(Number(r.unit_price))}</td>}
            {showValues && <td className="py-1 text-right">{money(Number(r.line_total))}</td>}
            {kind === "return" && (
              <td className="py-1 pl-3 text-xs text-muted-foreground">{r.note ?? "—"}</td>
            )}
          </tr>
        ))}
        <tr className="border-t font-medium">
          <td className="py-1">Total</td>
          <td className="py-1 text-right">{num(qty)}</td>
          {showValues && <td />}
          {showValues && <td className="py-1 text-right">{money(value)}</td>}
          {kind === "return" && <td />}
        </tr>
      </tbody>
    </table>
  );
}

// One day with a marketer / the shop, in one place (user, 2026-11-03): every
// product posted that day and every product returned, side by side with the
// net. The day's row prints its one invoice.
type DayItem = NonNullable<RepActivity["dayPostings"]>[number];
function RepDayLines({
  postings,
  returns,
  showValues,
}: {
  postings: DayItem[];
  returns: DayItem[];
  showValues: boolean;
}) {
  const live = postings.filter((p) => p.status !== "reversed");
  const lines = useQuery({
    queryKey: [
      "rep-posting-lines",
      "day",
      live.map((p) => p.id).join(","),
      returns.map((r) => r.id).join(","),
    ],
    queryFn: async () => {
      const read = async (kind: "dispatch" | "return", id: string) => {
        // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
        const { data, error } = await (supabase as any).rpc("rep_posting_lines", {
          p_kind: kind,
          p_id: id,
        });
        if (error) throw error;
        return (data ?? []) as PostingLine[];
      };
      const [posted, back] = await Promise.all([
        Promise.all(live.map((p) => read("dispatch", p.id))),
        Promise.all(returns.map((r) => read("return", r.id))),
      ]);
      type Row = {
        product_name: string;
        unit: string;
        unit_price: number;
        posted: number;
        returned: number;
        posted_value: number;
        returned_value: number;
      };
      // One row per product AND price: a product posted at two prices shows
      // twice, so a wrong price can't hide behind another (2026-11-03).
      // Returns join the row of the same product at their price, else the
      // product's first row.
      const byProduct = new Map<string, Row>();
      const row = (l: PostingLine, isReturn = false) => {
        const key = `${l.product_name}|${Number(l.unit_price)}`;
        let r =
          byProduct.get(key) ??
          (isReturn
            ? [...byProduct.values()].find((x) => x.product_name === l.product_name)
            : undefined);
        if (!r) {
          r = {
            product_name: l.product_name,
            unit: l.unit,
            unit_price: Number(l.unit_price),
            posted: 0,
            returned: 0,
            posted_value: 0,
            returned_value: 0,
          };
          byProduct.set(key, r);
        }
        return r;
      };
      for (const l of posted.flat()) {
        const r = row(l);
        r.posted += Number(l.quantity);
        r.posted_value += Number(l.line_total);
      }
      for (const l of back.flat()) {
        const r = row(l, true);
        r.returned += Number(l.quantity);
        r.returned_value += Number(l.line_total);
      }
      return [...byProduct.values()].sort(
        (a, b) => a.product_name.localeCompare(b.product_name) || a.unit_price - b.unit_price,
      );
    },
  });
  const rows = lines.data ?? [];
  const sum = (k: "posted" | "returned" | "posted_value" | "returned_value") =>
    rows.reduce((t, r) => t + r[k], 0);
  return (
    <div className="space-y-2">
      {lines.isLoading ? (
        <div className="py-2 text-xs text-muted-foreground">Loading products…</div>
      ) : lines.isError ? (
        <div className="py-2 text-xs text-destructive">{(lines.error as Error).message}</div>
      ) : (
        <table className="w-full text-sm">
          <thead className="text-xs text-muted-foreground">
            <tr>
              <th className="py-1 text-left font-medium">Product</th>
              <th className="py-1 text-right font-medium">Posted</th>
              <th className="py-1 text-right font-medium">Returned</th>
              <th className="py-1 text-right font-medium">Net</th>
              {showValues && <th className="py-1 text-right font-medium">Price</th>}
              {showValues && <th className="py-1 text-right font-medium">Posted value</th>}
              {showValues && <th className="py-1 text-right font-medium">Returned value</th>}
              {showValues && <th className="py-1 text-right font-medium">Net value</th>}
            </tr>
          </thead>
          <tbody>
            {rows.map((r) => (
              <tr key={`${r.product_name}|${r.unit_price}`} className="border-t border-border/50">
                <td className="py-1">{r.product_name}</td>
                <td className="py-1 text-right">
                  {num(r.posted)} <span className="text-xs text-muted-foreground">{r.unit}</span>
                </td>
                <td className="py-1 text-right">{r.returned ? num(r.returned) : "—"}</td>
                <td className="py-1 text-right font-medium">{num(r.posted - r.returned)}</td>
                {showValues && <td className="py-1 text-right">{money(r.unit_price)}</td>}
                {showValues && <td className="py-1 text-right">{money(r.posted_value)}</td>}
                {showValues && (
                  <td className="py-1 text-right">
                    {r.returned_value ? money(r.returned_value) : "—"}
                  </td>
                )}
                {showValues && (
                  <td className="py-1 text-right font-medium">
                    {money(r.posted_value - r.returned_value)}
                  </td>
                )}
              </tr>
            ))}
            <tr className="border-t font-medium">
              <td className="py-1">Total</td>
              <td className="py-1 text-right">{num(sum("posted"))}</td>
              <td className="py-1 text-right">{num(sum("returned"))}</td>
              <td className="py-1 text-right">{num(sum("posted") - sum("returned"))}</td>
              {showValues && <td />}
              {showValues && <td className="py-1 text-right">{money(sum("posted_value"))}</td>}
              {showValues && <td className="py-1 text-right">{money(sum("returned_value"))}</td>}
              {showValues && (
                <td className="py-1 text-right">
                  {money(sum("posted_value") - sum("returned_value"))}
                </td>
              )}
            </tr>
          </tbody>
        </table>
      )}
    </div>
  );
}

export function RepActivityCard({
  factoryId,
  repId,
  repName,
  showValues,
  allowDiscount = false,
}: {
  factoryId: string;
  repId: string;
  repName: string;
  showValues: boolean;
  // Accounts' discount per pack on the day's postings (the shop, 2026-11-03).
  allowDiscount?: boolean;
}) {
  const settings = useFactorySettings(factoryId);
  const canDiscount = useCanDiscountPostings() && allowDiscount;
  // Print a voucher for one transaction, to hand over there and then: the
  // invoice for a sale, a receipt for cash the marketer remitted.
  const printVoucher = (r: RepActivity) => {
    if (r.kind === "Sale" && r.saleId) {
      printSaleInvoice(r.saleId, settings.data, "print");
      return;
    }
    // A posting's invoice: the company's A4 invoice, with prices.
    if (r.kind === "Dispatch" && r.lines?.kind === "dispatch") {
      printDispatchInvoice({ id: r.lines.id }, settings.data, "print");
      return;
    }
    generateReceiptPdf(
      {
        company: {
          name: settings.data?.company_name ?? "Elim Table Water",
          address: settings.data?.address,
          phone: settings.data?.phone,
          logo_url: settings.data?.logo_url,
        },
        receipt_number: r.reference,
        payment_date: r.date,
        customer_name: repName,
        amount: r.value,
        payment_method: r.method ?? "cash",
        remarks: r.remarks,
        currency: settings.data?.currency ?? "NGN",
      },
      "print",
    );
  };
  // Calendar (2026-11-03): no dates = everything posted (and the latest 100
  // of the rest); a day or range = everything dated then.
  const [from, setFrom] = useState("");
  const [to, setTo] = useState("");
  const range = from ? { from, to: to && to >= from ? to : from } : null;
  const activity = useQuery({
    queryKey: ["dist-rep-activity", repId, range?.from ?? null, range?.to ?? null],
    queryFn: async () => {
      // Each kind by its own date column; a range lifts the 100-row cap.
      const dated = <
        Q extends { gte: (c: string, v: string) => Q; lte: (c: string, v: string) => Q },
      >(
        q: Q,
        col: string,
      ) => (range ? q.gte(col, range.from).lte(col, range.to) : q);
      const cap = range ? 100000 : 100;
      const [dispatches, returns, sales, remits] = await Promise.all([
        dated(
          supabase
            .from("stock_dispatches")
            .select("id,dispatch_number,dispatch_date,created_at,status,total_value")
            .eq("sales_rep_id", repId),
          "dispatch_date",
        )
          // Every posting, all time, so each one's invoice can be printed
          // (user, 2026-11-03); the other kinds show the latest 100.
          .order("created_at", { ascending: false }),
        dated(
          supabase
            .from("rep_returns")
            .select(
              "id,return_number,return_date,received_at,status,rep_return_items(quantity_returned,unit_price)",
            )
            .eq("sales_rep_id", repId)
            .neq("status", "cancelled"),
          "return_date",
        )
          .order("received_at", { ascending: false })
          .limit(cap),
        dated(
          supabase
            .from("sales")
            .select("id,invoice_number,sale_date,created_at,status,grand_total,is_pr")
            .eq("sales_rep_id", repId)
            .is("deleted_at", null),
          "sale_date",
        )
          .order("created_at", { ascending: false })
          .limit(cap),
        dated(
          supabase
            .from("rep_remittances")
            .select("id,remittance_number,remittance_date,created_at,amount,payment_method,remarks")
            .eq("sales_rep_id", repId),
          "remittance_date",
        )
          .order("created_at", { ascending: false })
          .limit(cap),
      ]);
      for (const r of [dispatches, returns, sales, remits]) if (r.error) throw r.error;
      const rows: RepActivity[] = [
        ...(dispatches.data ?? []).map((d) => ({
          key: `d-${d.id}`,
          date: d.created_at ?? d.dispatch_date,
          day: d.dispatch_date,
          kind: "Dispatch" as const,
          reference: d.dispatch_number,
          status: d.status,
          value: Number(d.total_value ?? 0),
          lines: { kind: "dispatch" as const, id: d.id },
        })),
        ...(
          (returns.data ?? []) as unknown as {
            id: string;
            return_number: string;
            return_date: string;
            received_at: string | null;
            status: string;
            rep_return_items: { quantity_returned: number; unit_price: number }[];
          }[]
        ).map((r) => ({
          key: `r-${r.id}`,
          date: r.received_at ?? r.return_date,
          day: r.return_date,
          kind: "Return" as const,
          lines: { kind: "return" as const, id: r.id },
          reference: r.return_number,
          status: r.status,
          value: r.rep_return_items.reduce(
            (t, i) => t + Number(i.quantity_returned) * Number(i.unit_price),
            0,
          ),
        })),
        ...(sales.data ?? []).map((s) => ({
          key: `s-${s.id}`,
          date: s.created_at ?? s.sale_date,
          kind: "Sale" as const,
          reference: s.invoice_number,
          status: s.is_pr ? "PR" : String(s.status),
          value: Number(s.grand_total ?? 0),
          saleId: s.id,
          lines: { kind: "sale" as const, id: s.id },
        })),
        ...(remits.data ?? []).map((m) => ({
          key: `m-${m.id}`,
          date: m.created_at ?? m.remittance_date,
          kind: "Cash remitted" as const,
          reference: m.remittance_number,
          status: "received",
          value: Number(m.amount ?? 0),
          method: m.payment_method ?? undefined,
          remarks: m.remarks,
        })),
      ];
      // Newest first by the actual time, not the text of the date.
      const time = (r: RepActivity) => new Date(r.date).getTime() || 0;
      return rows.sort((a, b) => time(b) - time(a));
    },
  });
  // A day is ONE row: everything posted to them that day and everything
  // they returned (user, 2026-11-03). One click shows it all; Print gives the
  // day's invoice. The row sits where the day's latest entry was.
  const rows = useMemo(() => {
    const out: RepActivity[] = [];
    const byDay = new Map<string, RepActivity>();
    for (const r of activity.data ?? []) {
      if (!showValues && r.kind === "Cash remitted") continue;
      const isPosting = r.kind === "Dispatch" && r.lines?.kind === "dispatch";
      const isReturn = r.kind === "Return" && r.lines?.kind === "return";
      if (!r.day || !r.lines || !(isPosting || isReturn)) {
        out.push(r);
        continue;
      }
      const item = {
        id: r.lines.id,
        reference: r.reference,
        status: r.status,
        value: r.value,
        date: r.date,
      };
      let g = byDay.get(r.day);
      if (!g) {
        g = { ...r, key: "day-" + r.day, dayPostings: [], dayReturns: [] };
        byDay.set(r.day, g);
        out.push(g);
      }
      (isPosting ? g.dayPostings! : g.dayReturns!).push(item);
    }
    for (const g of byDay.values()) {
      const ps = g.dayPostings!;
      const rs = g.dayReturns!;
      const live = ps.filter((p) => p.status !== "reversed");
      const posted = live.reduce((t, p) => t + p.value, 0);
      const returned = rs.reduce((t, p) => t + p.value, 0);
      g.reference = [
        ps.length ? ps.length + (ps.length === 1 ? " posting" : " postings") : null,
        rs.length ? rs.length + (rs.length === 1 ? " return" : " returns") : null,
      ]
        .filter(Boolean)
        .join(" · ");
      // Net for the day: what went out less what came back.
      g.value = posted - returned;
      g.status = ps.length ? (live.length ? "posted" : "reversed") : "returned";
    }
    return out;
  }, [activity.data, showValues]);
  // Rows opened to show their products.
  const [open, setOpen] = useState<Set<string>>(new Set());
  const toggle = (key: string) =>
    setOpen((prev) => {
      const next = new Set(prev);
      if (next.has(key)) next.delete(key);
      else next.add(key);
      return next;
    });
  const cols = showValues ? 6 : 4;

  return (
    <Card className="rounded-2xl">
      <CardHeader className="flex flex-row flex-wrap items-start justify-between gap-3 space-y-0">
        <div>
          <CardTitle>All postings</CardTitle>
          <p className="text-sm text-muted-foreground">
            Warehouse postings and returns are grouped by day, with that day&apos;s products
            combined. Customer sales remain invoice-by-invoice. Expand a daily posting to see its
            products; pick dates to see an earlier day.
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <Input
            type="date"
            className="w-40"
            title="From"
            value={from}
            max={localDay()}
            onChange={(e) => setFrom(e.target.value)}
          />
          <span className="text-sm text-muted-foreground">to</span>
          <Input
            type="date"
            className="w-40"
            title="To (leave empty for one day)"
            value={to}
            min={from || undefined}
            max={localDay()}
            onChange={(e) => setTo(e.target.value)}
          />
          {from && (
            <Button
              variant="ghost"
              size="sm"
              onClick={() => {
                setFrom("");
                setTo("");
              }}
            >
              All dates
            </Button>
          )}
        </div>
      </CardHeader>
      <CardContent>
        <Table containerClassName="max-h-96">
          <TableHeader>
            <TableRow>
              <TableHead>Date</TableHead>
              <TableHead>Activity</TableHead>
              <TableHead>Reference</TableHead>
              <TableHead>Status</TableHead>
              {showValues && <TableHead className="text-right">Value</TableHead>}
              {showValues && <TableHead></TableHead>}
            </TableRow>
          </TableHeader>
          <TableBody>
            {rows.map((r) => (
              <Fragment key={r.key}>
                <TableRow
                  className={r.lines ? "cursor-pointer" : undefined}
                  onClick={r.lines ? () => toggle(r.key) : undefined}
                  data-state={open.has(r.key) ? "selected" : undefined}
                >
                  <TableCell className="whitespace-nowrap text-xs">
                    {r.lines &&
                      (open.has(r.key) ? (
                        <ChevronDown className="mr-1 inline h-3.5 w-3.5" />
                      ) : (
                        <ChevronRight className="mr-1 inline h-3.5 w-3.5" />
                      ))}
                    {r.dayPostings && r.day
                      ? new Date(`${r.day}T00:00:00`).toLocaleDateString(undefined, {
                          weekday: "short",
                          day: "numeric",
                          month: "short",
                          year: "numeric",
                        })
                      : new Date(r.date).toLocaleString()}
                  </TableCell>
                  <TableCell>
                    <Badge variant="outline">
                      {r.dayPostings
                        ? r.dayPostings.length && r.dayReturns?.length
                          ? "Daily posting & return"
                          : r.dayPostings.length
                            ? "Daily warehouse posting"
                            : "Daily return"
                        : r.kind}
                    </Badge>
                  </TableCell>
                  <TableCell className="font-mono text-xs">{r.reference}</TableCell>
                  <TableCell className="text-xs capitalize">
                    {r.status.replace(/_/g, " ")}
                  </TableCell>
                  {showValues && <TableCell className="text-right">{money(r.value)}</TableCell>}
                  {showValues && (
                    <TableCell>
                      {(r.kind === "Sale" ||
                        !!r.dayPostings?.length ||
                        r.kind === "Cash remitted") && (
                        <Button
                          size="sm"
                          variant="ghost"
                          className="gap-1"
                          title={
                            r.kind === "Cash remitted" ? "Print this receipt" : "Print this invoice"
                          }
                          onClick={(e) => {
                            e.stopPropagation();
                            if (r.dayPostings)
                              void printDispatchDayInvoice(
                                r.dayPostings.map((p) => p.id),
                                settings.data,
                                "print",
                                (r.dayReturns ?? []).map((p) => p.id),
                              );
                            else printVoucher(r);
                          }}
                        >
                          <Printer className="h-4 w-4" /> Print
                        </Button>
                      )}
                      {canDiscount && !!r.dayPostings?.length && (
                        <PostingDiscountButton
                          dispatchIds={r.dayPostings
                            .filter((p) => p.status !== "reversed")
                            .map((p) => p.id)}
                          title={`${repName}, ${r.day ?? ""}`}
                          size="icon"
                        />
                      )}
                    </TableCell>
                  )}
                </TableRow>
                {r.lines && open.has(r.key) && (
                  <TableRow className="bg-muted/30 hover:bg-muted/30">
                    <TableCell />
                    <TableCell colSpan={cols - 1}>
                      {r.dayPostings ? (
                        <RepDayLines
                          postings={r.dayPostings}
                          returns={r.dayReturns ?? []}
                          showValues={showValues}
                        />
                      ) : (
                        <RepTransactionLines
                          kind={r.lines.kind}
                          id={r.lines.id}
                          showValues={showValues}
                        />
                      )}
                    </TableCell>
                  </TableRow>
                )}
              </Fragment>
            ))}
            {rows.length === 0 && (
              <TableRow>
                <TableCell
                  colSpan={showValues ? 6 : 4}
                  className="py-6 text-center text-muted-foreground"
                >
                  {activity.isLoading
                    ? "Loading…"
                    : activity.isError
                      ? "Couldn't load the activity."
                      : range
                        ? "Nothing on these dates."
                        : "No activity yet."}
                </TableCell>
              </TableRow>
            )}
          </TableBody>
        </Table>
      </CardContent>
    </Card>
  );
}

// A marketer's (or the shop's) full details, opened by clicking their row on
// Reps & Outlets or picking them from the top search. Whoever may see the
// account (Finance/Payments/Debts, or Marketer & Retail Accounts) gets the
// account and its values; anyone else gets stock and activity only.
export function RepDetailsDialog({ factoryId, rep }: { factoryId: string; rep: Rep }) {
  const perms = usePermissions();
  // A marketer's account (money) is Accounts' only (2026-11-02); everyone
  // else sees their name, van stock and postings in quantities.
  const canAccount = perms.canSeeMoney;
  const settings = useFactorySettings(factoryId);
  // The whole account on paper, for the accountant (2026-11-02).
  const statement = useMarketerStatement(rep.id, null, null, canAccount);
  const printStatement = () =>
    statement.data &&
    generateMarketerStatementPdf(
      {
        company: companyOf(settings.data),
        statement: statement.data,
        periodLabel: "All records",
        currency: settings.data?.currency ?? "NGN",
      },
      "print",
    );
  return (
    // Wide enough for the whole account without scrolling sideways (user,
    // 2026-11-02); wide tables scroll inside their own cards.
    <DialogContent className="max-h-[92vh] w-[96vw] max-w-[1400px] overflow-y-auto overflow-x-hidden">
      <DialogHeader>
        <DialogTitle className="flex flex-wrap items-center gap-2">
          {rep.full_name}
          <Badge variant="outline" className="font-normal">
            {rep.kind === "outlet" ? "Retail outlet" : "Marketer"}
          </Badge>
          {rep.code && <span className="font-mono text-xs text-muted-foreground">{rep.code}</span>}
          {rep.phone && (
            <span className="text-sm font-normal text-muted-foreground">{rep.phone}</span>
          )}
          {canAccount && (
            <Button
              size="sm"
              variant="outline"
              className="ml-auto mr-8 gap-2"
              disabled={!statement.data}
              onClick={() => printStatement()}
            >
              <Printer className="h-4 w-4" /> Print statement
            </Button>
          )}
        </DialogTitle>
      </DialogHeader>
      <div className="space-y-4">
        {/* All that was posted to them comes first (user, 2026-11-03). */}
        <RepActivityCard
          factoryId={factoryId}
          repId={rep.id}
          repName={rep.full_name}
          showValues={canAccount}
          allowDiscount={rep.kind === "outlet"}
        />
        {canAccount ? (
          <RepAccountView
            factoryId={factoryId}
            repId={rep.id}
            repName={rep.full_name}
            perms={perms}
          />
        ) : (
          <RepStockView repId={rep.id} />
        )}
      </div>
    </DialogContent>
  );
}

// A marketer's van stock with product name, unit and price (rep_van_stock):
// readable by accountants too, who can't read products directly. Shaped as
// the rep_stock + products join it replaces.
type VanStockRow = {
  product_id: string;
  quantity: number;
  products: { name: string; unit: string; unit_price: number } | null;
};
async function fetchVanStock(repId: string): Promise<VanStockRow[]> {
  // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
  const { data, error } = await (supabase as any).rpc("rep_van_stock", { p_rep: repId });
  if (error) throw error;
  return (
    (data ?? []) as {
      product_id: string;
      name: string;
      unit: string;
      unit_price: number;
      quantity: number;
    }[]
  ).map((r) => ({
    product_id: r.product_id,
    quantity: Number(r.quantity),
    products: { name: r.name, unit: r.unit, unit_price: Number(r.unit_price) },
  }));
}

type DispenserBreakdown = {
  posted: number;
  unsold_back: number;
  on_van: number;
  sold: number;
  empties_back: number;
  jug_water_sold: number;
  water_sold: number;
  jw_posted: number;
  jw_marked?: number;
  jw_back: number;
  empties_to_return?: number;
  water_price: number | null;
  jug_price: number | null;
  jug_water_price: number;
};

// The dispensers posted to a marketer, as the Warehouse posted or marked them
// at the return (user, 2026-11-16): Jug + Water sold (the customer kept the
// jug); Dispenser Water whose empty jug came back; Dispenser Water whose
// empty jug is still to return (water + jug until it comes back). The same
// money as the balance below.
function DispenserBreakdownCard({ d }: { d: DispenserBreakdown }) {
  const water = Number(d.water_price ?? 0);
  const jugWater = Number(d.jug_water_price ?? 0);
  const jwSold = Number(d.jug_water_sold);
  const wSold = Number(d.water_sold);
  const onVan = Number(d.on_van);
  // Before the 20261116100000 database update: worked out here, without the
  // Jug + Water the old function still guesses (so nothing counts twice).
  const toReturn = Number(
    d.empties_to_return ??
      Math.max(
        Number(d.posted) -
          Number(d.unsold_back) -
          Number(d.empties_back) -
          Number(d.jug_water_sold),
        0,
      ),
  );
  const lines: { label: string; qty: number; price: number | null }[] = [
    { label: "Jug + Water sold (jug kept by the customer)", qty: jwSold, price: jugWater },
    { label: "Dispenser Water, empty jug returned", qty: wSold, price: water },
    {
      label: `Dispenser Water, empty jug still to return${onVan > 0 ? ` (${num(onVan)} still on the van)` : ""}`,
      qty: toReturn,
      price: jugWater,
    },
  ];
  const total = lines.reduce((t, l) => t + l.qty * Number(l.price ?? 0), 0);
  return (
    <Card className="rounded-2xl">
      <CardHeader className="pb-2">
        <CardTitle className="text-base">Dispensers</CardTitle>
        <p className="text-sm text-muted-foreground">
          {num(Number(d.posted) + Number(d.jw_posted))} dispensers posted (
          {num(Number(d.jw_posted))} Jug + Water) · {num(Number(d.unsold_back) + Number(d.jw_back))}{" "}
          returned unsold · {num(Number(d.empties_back))} empty jugs returned (QC) · {num(toReturn)}{" "}
          empty jugs to return
        </p>
      </CardHeader>
      <CardContent className="overflow-x-auto">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Type</TableHead>
              <TableHead className="text-right">Qty</TableHead>
              <TableHead className="text-right">Price</TableHead>
              <TableHead className="text-right">Amount</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {lines.map((l) => (
              <TableRow key={l.label}>
                <TableCell>{l.label}</TableCell>
                <TableCell className="text-right">{num(l.qty)}</TableCell>
                <TableCell className="text-right">{money(Number(l.price ?? 0))}</TableCell>
                <TableCell className="text-right">{money(l.qty * Number(l.price ?? 0))}</TableCell>
              </TableRow>
            ))}
            <TableRow>
              <TableCell className="font-semibold">Dispensers total</TableCell>
              <TableCell className="text-right font-semibold">
                {num(lines.reduce((t, l) => t + l.qty, 0))}
              </TableCell>
              <TableCell />
              <TableCell className="text-right font-semibold">{money(total)}</TableCell>
            </TableRow>
          </TableBody>
        </Table>
      </CardContent>
    </Card>
  );
}

// One rep's (marketer's) account: balance and reconciliation, the customers/
// offices under them (RepCustomersCard: what each owes, invoices, collecting
// payments), and van stock. Used by Distribution → Accounts and by the
// Warehouse "Post → Marketers" dialog.
export function RepAccountView({
  factoryId,
  repId,
  repName,
  perms,
  from = "",
  to = "",
  showActivity = false,
}: {
  factoryId: string;
  repId: string;
  repName: string;
  perms: Perms;
  from?: string;
  to?: string;
  showActivity?: boolean;
}) {
  const qc = useQueryClient();
  // Cash the marketer brings in for goods taken earlier (a remittance),
  // recorded straight from their account.
  const canRecordPayment = perms.canPost("distribution");
  const [paying, setPaying] = useState(false);
  const summary = useQuery({
    queryKey: ["dist-account", repId, from, to],
    enabled: !!repId,
    queryFn: async () => {
      const { data, error } = await supabase.rpc("rep_account_summary", {
        p_sales_rep_id: repId,
        p_from: from || undefined,
        p_to: to || undefined,
      });
      if (error) throw error;
      return data as unknown as AccountSummary;
    },
  });

  // The four cards, worked out from the sales booked (rep_sales_account,
  // 20261203200000): balance owed = what customers paid on the marketer's
  // sales (and credit b/f) less the cash the marketer remitted.
  const salesAcct = useQuery({
    queryKey: ["dist-rep-sales-account", repId, from, to],
    enabled: !!repId,
    queryFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { data, error } = await (supabase as any).rpc("rep_sales_account", {
        p_rep: repId,
        p_from: from || null,
        p_to: to || null,
      });
      if (error) return null; // SQL not run yet: the old figures show.
      const n = (k: string) => Number((data as Record<string, unknown>)?.[k] ?? 0);
      return {
        sales_count: n("sales_count"),
        sales_booked: n("sales_booked"),
        credit_on_sales: n("credit_on_sales"),
        credit_bf: n("credit_bf"),
        credit_bf_outstanding: n("credit_bf_outstanding"),
        paid_by_customers: n("paid_by_customers"),
        credit_outstanding: n("credit_outstanding"),
        cash_remitted: n("cash_remitted"),
        balance_owed: n("balance_owed"),
      };
    },
  });
  const sa = salesAcct.data;

  const vanStock = useQuery({
    queryKey: ["dist-rep-stock", repId, "van-table"],
    enabled: !!repId,
    queryFn: () => fetchVanStock(repId),
  });

  // How the Dispenser Water posted to them went: sold as Jug + Water (the
  // jug kept by the customer), as Dispenser Water (empty back), or still on
  // the van (rep_dispenser_breakdown, 2026-11-12).
  const dispensers = useQuery({
    queryKey: ["dist-rep-dispensers", repId, from, to],
    enabled: !!repId,
    queryFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { data, error } = await (supabase as any).rpc("rep_dispenser_breakdown", {
        p_rep: repId,
        p_from: from || null,
        p_to: to || null,
      });
      // Before its database update there is nothing to show.
      if (error) return null;
      return data as DispenserBreakdown;
    },
  });
  const d = dispensers.data;

  const s = summary.data;
  const rows: { label: string; value: number; strong?: boolean }[] = s
    ? [
        { label: "Goods out (dispatched value)", value: s.goods_out_value },
        { label: "Less: accepted returns", value: -s.accepted_only_value },
        { label: "Less: damage/rejects written off", value: -s.written_off_value },
        // Old jug credits (before 2026-11-03), only where there are any.
        ...(Number(s.empty_jugs_value ?? 0) !== 0
          ? [
              {
                label: `Less: empty jugs returned, counted by QC (${num(Number(s.empty_jugs_returned ?? 0))})`,
                value: -Number(s.empty_jugs_value ?? 0),
              },
            ]
          : []),
        {
          label: `Add: empty jugs still to return (${num(Number(s.jugs_owed ?? 0))} × jug price; ${num(Number(s.jugs_returned ?? 0))} empty jugs returned${d && Number(d.jug_water_sold) > 0 ? `; ${num(Number(d.jug_water_sold))} Jug + Water are in goods out` : ""})`,
          value: Number(s.jugs_owed_value ?? 0),
        },
        { label: "Less: cash remitted", value: -s.cash_remitted },
        { label: "Less: customer credit outstanding", value: -s.credit_outstanding },
        {
          label: "Less: customer payments received on rep credit",
          value: -(s.credit_collected ?? 0),
        },
        { label: "Balance on goods (goods out basis)", value: s.net_balance_owed, strong: true },
      ]
    : [];

  if (summary.isLoading)
    return (
      <div className="flex justify-center py-8">
        <Loader2 className="h-5 w-5 animate-spin text-muted-foreground" />
      </div>
    );

  return (
    <div className="space-y-4">
      {s && (
        <>
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            {sa ? (
              <>
                <Stat
                  label="Sales booked"
                  value={`${sa.sales_count} · ${money(sa.sales_booked)}`}
                  hint={`Paid by customers ${money(sa.paid_by_customers)}`}
                />
                <Stat label="Cash remitted" value={money(sa.cash_remitted)} />
                <Stat
                  label="Credit outstanding"
                  value={money(sa.credit_outstanding)}
                  hint={
                    sa.credit_bf > 0
                      ? `On these sales ${money(sa.credit_on_sales)} · credit b/f ${money(sa.credit_bf_outstanding)}`
                      : "What customers still owe on these sales"
                  }
                />
                <Stat
                  label={
                    sa.balance_owed < 0 ? "Remitted more than collected" : "Balance owed by rep"
                  }
                  value={money(Math.abs(sa.balance_owed))}
                  tone={sa.balance_owed > 0 ? "warn" : "ok"}
                  hint={`Sales ${sa.credit_bf > 0 ? "+ credit b/f " : ""}− credit outstanding − cash remitted`}
                />
              </>
            ) : (
              <>
                <Stat label="Sales booked" value={`${s.sales_count} · ${money(s.sales_value)}`} />
                <Stat label="Cash remitted" value={money(s.cash_remitted)} />
                <Stat label="Credit outstanding" value={money(s.credit_outstanding)} />
                <Stat
                  label="Balance owed by rep"
                  value={money(s.net_balance_owed)}
                  tone={s.net_balance_owed > 0 ? "warn" : "ok"}
                />
              </>
            )}
          </div>

          {showActivity && (
            <RepActivityCard factoryId={factoryId} repId={repId} repName={repName} showValues />
          )}

          {d && Number(d.posted) + Number(d.jw_posted) > 0 && <DispenserBreakdownCard d={d} />}

          <Card className="rounded-2xl">
            <CardHeader className="flex flex-row items-center flex-wrap justify-between gap-2">
              <CardTitle>Account reconciliation</CardTitle>
              <div className="flex gap-2">
                {canRecordPayment && (
                  <Button size="sm" className="gap-1" onClick={() => setPaying(true)}>
                    <HandCoins className="h-4 w-4" /> Record payment
                  </Button>
                )}
                <Button
                  variant="outline"
                  size="sm"
                  className="gap-2"
                  onClick={() =>
                    exportCsv(
                      `rep-account-${repName}`,
                      [
                        { key: "label", label: "Line" },
                        { key: "value", label: "Amount" },
                      ],
                      rows.map((r) => ({ label: r.label, value: r.value })),
                    )
                  }
                >
                  <FileDown className="h-4 w-4" /> CSV
                </Button>
              </div>
            </CardHeader>
            <CardContent>
              <Table>
                <TableBody>
                  {rows.map((r) => (
                    <TableRow key={r.label}>
                      <TableCell className={r.strong ? "font-semibold" : ""}>{r.label}</TableCell>
                      <TableCell
                        className={`text-right ${r.strong ? "font-semibold" : ""} ${
                          r.value < 0 ? "text-muted-foreground" : ""
                        }`}
                      >
                        {money(r.value)}
                      </TableCell>
                    </TableRow>
                  ))}
                </TableBody>
              </Table>
              <p className="mt-2 text-xs text-muted-foreground">
                Damaged value in period: {money(s.damaged_value)} · Rejected:{" "}
                {money(s.rejected_value)} · Van stock at cost-of-sale price:{" "}
                {money(s.van_stock_value)}
              </p>
            </CardContent>
          </Card>

          <Dialog open={paying} onOpenChange={setPaying}>
            {paying && (
              <RemittanceDialog
                factoryId={factoryId}
                reps={[{ id: repId, full_name: repName, status: "active" } as Rep]}
                presetRepId={repId}
                presetRemarks={`Payment from ${repName}`}
                onDone={() => {
                  setPaying(false);
                  for (const key of [
                    "dist-account",
                    "dist-remittances",
                    "dist-rep-activity",
                    "acct-postings",
                  ])
                    qc.invalidateQueries({ queryKey: [key] });
                }}
              />
            )}
          </Dialog>

          <RepPerformanceCard factoryId={factoryId} repId={repId} from={from} to={to} />

          <RepCustomersCard
            factoryId={factoryId}
            canCollect={perms.canWrite("payments") || perms.canWrite("debts")}
            canTakeOff={perms.canEdit("customers") || perms.canEdit("marketer-accounts")}
            canEditCustomer={
              perms.canEdit("customers") ||
              perms.canEdit("distribution") ||
              perms.canView("finance")
            }
            repId={repId}
            repName={repName}
            from={from}
            to={to}
          />

          <Card className="rounded-2xl">
            <CardHeader>
              <CardTitle>Van stock on hand</CardTitle>
            </CardHeader>
            <CardContent className="overflow-x-auto">
              <Table>
                <TableHeader>
                  <TableRow>
                    <TableHead>Product</TableHead>
                    <TableHead className="text-right">Qty</TableHead>
                    <TableHead className="text-right">Value</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {(vanStock.data ?? []).map((v, i) => (
                    <TableRow key={i}>
                      <TableCell>{v.products?.name ?? "—"}</TableCell>
                      <TableCell className="text-right">
                        {num(Number(v.quantity))} {v.products?.unit}
                      </TableCell>
                      <TableCell className="text-right">
                        {money(Number(v.quantity) * Number(v.products?.unit_price ?? 0))}
                      </TableCell>
                    </TableRow>
                  ))}
                  {(vanStock.data ?? []).length === 0 && (
                    <TableRow>
                      <TableCell colSpan={3} className="py-6 text-center text-muted-foreground">
                        No van stock.
                      </TableCell>
                    </TableRow>
                  )}
                </TableBody>
              </Table>
            </CardContent>
          </Card>
        </>
      )}
    </div>
  );
}

type PerfRow = {
  sales_rep_id: string;
  sales_count: number;
  units_sold: number;
  sales_value: number;
  commission_earned: number;
  units_returned: number;
  commission_reversed: number;
  net_commission: number;
};

type TierCommissionRow = {
  month: string;
  sales_rep_id: string;
  marketer: string;
  tier: MarketerTier | null;
  target: number;
  net_posted: number;
  remitted: number;
  achievement: number | null;
  commission: number;
};

// The marketer's monthly target commission; sales statistics continue to
// follow the account's selected date range.
function RepPerformanceCard({
  factoryId,
  repId,
  from,
  to,
}: {
  factoryId: string;
  repId: string;
  from: string;
  to: string;
}) {
  useRealtimeInvalidate(
    ["sales", "sales_returns", "rep_remittances", "stock_dispatches", "rep_returns", "sales_reps"],
    [["marketer-performance"], ["marketer-tier-commission"]],
  );
  const today = todayLagos();
  const pFrom = from || `${today.slice(0, 8)}01`;
  const pTo = to || today;
  const perf = useQuery({
    queryKey: ["marketer-performance", factoryId, pFrom, pTo],
    enabled: pFrom <= pTo,
    queryFn: async () => {
      const { data, error } = await supabase.rpc("marketer_performance", {
        p_factory: factoryId,
        p_from: pFrom,
        p_to: pTo,
      });
      if (error) throw error;
      return (data ?? []) as PerfRow[];
    },
  });
  const tierCommission = useQuery({
    queryKey: ["marketer-tier-commission", factoryId, pFrom, pTo],
    enabled: pFrom <= pTo,
    queryFn: async () => {
      const { data, error } = await supabase.rpc("marketer_monthly_tier_commission", {
        p_factory: factoryId,
        p_from: pFrom,
        p_to: pTo,
      });
      if (error) throw error;
      return (data ?? []) as TierCommissionRow[];
    },
  });
  const r = (perf.data ?? []).find((x) => x.sales_rep_id === repId);
  const tierRows = (tierCommission.data ?? []).filter((x) => x.sales_rep_id === repId);

  return (
    <Card className="rounded-2xl">
      <CardHeader>
        <CardTitle>Performance &amp; Commission</CardTitle>
        <p className="text-sm text-muted-foreground">
          What this marketer sold from {new Date(pFrom).toLocaleDateString()} to{" "}
          {new Date(pTo).toLocaleDateString()}
          {!from && !to && " (this month — pick dates above to change)"}. Monthly tier commission
          requires the full target to be remitted, capped at posted value after returns.
        </p>
      </CardHeader>
      <CardContent>
        {perf.isLoading ? (
          <div className="flex justify-center py-6">
            <Loader2 className="h-5 w-5 animate-spin text-muted-foreground" />
          </div>
        ) : (
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
            <Stat
              label="Sales · units sold"
              value={`${r?.sales_count ?? 0} · ${num(Number(r?.units_sold ?? 0))}`}
            />
            <Stat label="Sales value" value={money(Number(r?.sales_value ?? 0))} />
            <Stat
              label="Legacy per-unit commission balance"
              value={money(Number(r?.net_commission ?? 0))}
            />
            <Stat
              label="Monthly tier commission due"
              value={money(tierRows.reduce((total, row) => total + Number(row.commission), 0))}
              tone="ok"
            />
          </div>
        )}
        {tierCommission.isError ? (
          <p className="mt-4 text-sm text-destructive">
            Could not load monthly commission: {(tierCommission.error as Error).message}
          </p>
        ) : (
          <div className="mt-4 overflow-x-auto">
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Month</TableHead>
                  <TableHead>Status</TableHead>
                  <TableHead className="text-right">Target</TableHead>
                  <TableHead className="text-right">Net posted</TableHead>
                  <TableHead className="text-right">Remitted</TableHead>
                  <TableHead className="text-right">Progress</TableHead>
                  <TableHead className="text-right">Commission</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {tierRows.map((row) => (
                  <TableRow key={row.month}>
                    <TableCell>
                      {new Date(`${row.month}T00:00:00`).toLocaleDateString(undefined, {
                        month: "long",
                        year: "numeric",
                      })}
                    </TableCell>
                    <TableCell>{row.tier ? `Status ${row.tier}` : "Unassigned"}</TableCell>
                    <TableCell className="text-right">
                      {row.target ? money(Number(row.target)) : "—"}
                    </TableCell>
                    <TableCell className="text-right">{money(Number(row.net_posted))}</TableCell>
                    <TableCell className="text-right">{money(Number(row.remitted))}</TableCell>
                    <TableCell className="text-right">
                      {row.achievement == null ? "—" : `${Number(row.achievement).toFixed(2)}%`}
                    </TableCell>
                    <TableCell className="text-right font-semibold">
                      {money(Number(row.commission))}
                    </TableCell>
                  </TableRow>
                ))}
                {tierRows.length === 0 && (
                  <TableRow>
                    <TableCell colSpan={7} className="text-center text-muted-foreground">
                      {tierCommission.isLoading ? "Loading…" : "No monthly commission details."}
                    </TableCell>
                  </TableRow>
                )}
              </TableBody>
            </Table>
          </div>
        )}
      </CardContent>
    </Card>
  );
}

function Stat({
  label,
  value,
  tone,
  hint,
}: {
  label: string;
  value: string;
  tone?: "warn" | "ok";
  hint?: string;
}) {
  return (
    <Card className="rounded-2xl">
      <CardContent className="pt-6">
        <p className="text-xs text-muted-foreground">{label}</p>
        <p
          className={`mt-1 text-lg font-semibold ${
            tone === "warn" ? "text-destructive" : tone === "ok" ? "text-emerald-600" : ""
          }`}
        >
          {value}
        </p>
        {hint && <p className="mt-1 text-xs text-muted-foreground">{hint}</p>}
      </CardContent>
    </Card>
  );
}

type RepInvoice = {
  sale_id: string;
  invoice_number: string;
  sale_date: string;
  customer_id: string | null;
  customer_name: string;
  customer_phone: string | null;
  grand_total: number;
  cash_paid: number;
  advance_applied: number;
  written_off: number;
  outstanding: number;
  due_date: string | null;
  paid_at: string | null;
  debt_status: string | null;
  sold_by_rep: boolean;
};

type RepCustomer = {
  customer_id: string;
  name: string;
  phone: string | null;
  assigned: boolean;
  total_owed: number;
  advance_balance: number;
  collected_by_rep: number;
  last_collection: string | null;
  // Still owed on debts with no invoice (balances brought forward).
  brought_forward: number;
  brought_forward_due: string | null;
};

type CustomerRow = {
  key: string;
  customerId: string | null;
  name: string;
  phone: string | null;
  walkIn: boolean;
  assigned: boolean;
  account: RepCustomer | null;
  invoices: RepInvoice[];
  goods: number;
  paid: number;
  owes: number;
  overdue: number;
  last: string | null;
};

// The marketer's customers: everyone assigned to them (Customers -> Marketer)
// plus everyone they sold to. Per customer: goods taken, paid (cash at the
// sale, later payments, advance drawn), still owed and overdue in the period,
// and what the marketer has collected from them. Invoices of an assigned
// customer that someone else sold are listed too, since this marketer
// collects on them. "Record payment" records money the marketer brought in
// from the customer (record_payment with collected_by_rep): it settles the
// customer's oldest debts first and counts toward the marketer's account, so
// it is not also entered as a remittance.
function RepCustomersCard({
  factoryId,
  repId,
  repName,
  from,
  to,
  canCollect,
  canTakeOff = false,
  canEditCustomer = false,
}: {
  factoryId: string;
  repId: string;
  repName: string;
  from: string;
  to: string;
  canCollect: boolean;
  // Edit a customer's name / phone / address / email (update_marketer_customer).
  canEditCustomer?: boolean;
  // Take a customer off this marketer (reassign_customer_marketer to none).
  canTakeOff?: boolean;
}) {
  const [open, setOpen] = useState<string | null>(null);
  const [takingOff, setTakingOff] = useState<CustomerRow | null>(null);
  const [editing, setEditing] = useState<CustomerRow | null>(null);
  const settings = useFactorySettings(factoryId);
  const [printing, setPrinting] = useState<string | null>(null);
  const [owingOnly, setOwingOnly] = useState(false);
  const [paying, setPaying] = useState<CustomerRow | null>(null);
  const [adding, setAdding] = useState(false);
  const [selling, setSelling] = useState<CustomerRow | null>(null);

  const invoices = useQuery({
    queryKey: ["dist-rep-customers", repId, from, to],
    enabled: !!repId,
    queryFn: async () => {
      const { data, error } = await supabase.rpc("rep_customer_invoices", {
        p_sales_rep_id: repId,
        p_from: from || undefined,
        p_to: to || undefined,
      });
      if (error) throw error;
      return (data ?? []) as RepInvoice[];
    },
  });
  const accounts = useQuery({
    queryKey: ["dist-rep-customer-accounts", repId],
    enabled: !!repId,
    queryFn: async () => {
      const { data, error } = await supabase.rpc("rep_customers", { p_sales_rep_id: repId });
      if (error) throw error;
      return (data ?? []) as RepCustomer[];
    },
  });

  const today = todayLagos();
  const overdueOf = (r: RepInvoice) =>
    Number(r.outstanding) > 0 && r.due_date && r.due_date < today ? Number(r.outstanding) : 0;

  const customers = useMemo(() => {
    const map = new Map<string, CustomerRow>();
    for (const a of accounts.data ?? []) {
      const bf = Number(a.brought_forward ?? 0);
      map.set(a.customer_id, {
        key: a.customer_id,
        customerId: a.customer_id,
        name: a.name,
        phone: a.phone,
        walkIn: false,
        assigned: a.assigned,
        account: a,
        invoices: [],
        goods: 0,
        paid: 0,
        owes: bf,
        overdue: bf > 0 && a.brought_forward_due && a.brought_forward_due < today ? bf : 0,
        last: null,
      });
    }
    for (const r of invoices.data ?? []) {
      const key = r.customer_id ?? `walk-in:${r.customer_name.toLowerCase()}`;
      const c = map.get(key) ?? {
        key,
        customerId: r.customer_id,
        name: r.customer_name,
        phone: r.customer_phone,
        walkIn: !r.customer_id,
        assigned: false,
        account: null,
        invoices: [],
        goods: 0,
        paid: 0,
        owes: 0,
        overdue: 0,
        last: null,
      };
      c.invoices.push(r);
      c.goods += Number(r.grand_total);
      c.paid += Number(r.cash_paid) + Number(r.advance_applied);
      c.owes += Number(r.outstanding);
      c.overdue += overdueOf(r);
      if (!c.last || r.sale_date > c.last) c.last = r.sale_date;
      map.set(key, c);
    }
    return [...map.values()]
      .filter((c) => !owingOnly || c.owes > 0 || Number(c.account?.total_owed ?? 0) > 0)
      .sort((a, b) => b.owes - a.owes || b.goods - a.goods || a.name.localeCompare(b.name));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [invoices.data, accounts.data, owingOnly]);

  const totals = customers.reduce(
    (t, c) => ({
      goods: t.goods + c.goods,
      paid: t.paid + c.paid,
      owes: t.owes + c.owes,
      overdue: t.overdue + c.overdue,
      collected: t.collected + Number(c.account?.collected_by_rep ?? 0),
    }),
    { goods: 0, paid: 0, owes: 0, overdue: 0, collected: 0 },
  );

  const exportRows = () =>
    exportCsv(
      `rep-customers-${repName}`,
      [
        { key: "customer", label: "Customer" },
        { key: "phone", label: "Phone" },
        { key: "assigned", label: "Assigned" },
        { key: "invoice", label: "Invoice" },
        { key: "sold_by", label: "Sold by" },
        { key: "date", label: "Date" },
        { key: "goods", label: "Goods taken" },
        { key: "paid", label: "Paid" },
        { key: "advance", label: "From advance" },
        { key: "written_off", label: "Written off" },
        { key: "owes", label: "Owes" },
        { key: "due", label: "Due date" },
      ],
      customers.flatMap((c) =>
        c.invoices.map((r) => ({
          customer: c.name,
          phone: c.phone ?? "",
          assigned: c.assigned ? "Yes" : "",
          invoice: r.invoice_number,
          sold_by: r.sold_by_rep ? repName : "Warehouse / other",
          date: r.sale_date,
          goods: Number(r.grand_total),
          paid: Number(r.cash_paid),
          advance: Number(r.advance_applied),
          written_off: Number(r.written_off),
          owes: Number(r.outstanding),
          due: r.due_date ?? "",
        })),
      ),
    );

  const statusOf = (r: RepInvoice) =>
    Number(r.written_off) > 0
      ? "Written off"
      : Number(r.outstanding) <= 0
        ? "Paid"
        : overdueOf(r) > 0
          ? "Overdue"
          : Number(r.cash_paid) + Number(r.advance_applied) > 0
            ? "Part paid"
            : "Unpaid";

  const printCustomerAccount = async (customer: CustomerRow) => {
    if (from && to && from > to) {
      toast.error("From date must be on or before To date.");
      return;
    }

    setPrinting(customer.key);
    try {
      if (customer.customerId) {
        const range = { from: from || null, to: to || null };
        const statement = await fetchCustomerStatement(customer.customerId, range.from, range.to);
        await generateCustomerAccountPdf(
          {
            company: companyOf(settings.data),
            statement,
            periodLabel: periodLabel(range),
            currency: settings.data?.currency ?? "NGN",
          },
          "print",
        );
      } else if (customer.invoices.length > 0) {
        if (!settings.data) throw new Error("Factory settings are still loading.");
        await printSaleInvoice(
          customer.invoices.map((invoice) => invoice.sale_id),
          settings.data,
          "print",
        );
      }
    } catch (error) {
      toast.error(error instanceof Error ? error.message : "Could not print customer account.");
    } finally {
      setPrinting(null);
    }
  };

  return (
    <Card className="rounded-2xl">
      <CardHeader className="flex flex-row flex-wrap items-start justify-between gap-3">
        <div>
          <CardTitle>{repName}&apos;s Customer</CardTitle>
          <p className="text-sm text-muted-foreground">
            {customers.length} customer(s) · goods {money(totals.goods)} · paid {money(totals.paid)}{" "}
            ·{" "}
            <span className={totals.owes > 0 ? "font-medium text-destructive" : ""}>
              owing {money(totals.owes)}
            </span>
            {totals.overdue > 0 && (
              <span className="text-destructive"> ({money(totals.overdue)} overdue)</span>
            )}{" "}
            · collected by {repName}: {money(totals.collected)}. Click a customer for their
            invoices. Print icons produce account statements or invoices for the selected dates.
          </p>
        </div>
        <div className="flex items-center gap-2">
          {canCollect && (
            <Button size="sm" className="gap-2" onClick={() => setAdding(true)}>
              <Plus className="h-4 w-4" /> Add customer
            </Button>
          )}
          <Button
            variant={owingOnly ? "default" : "outline"}
            size="sm"
            onClick={() => setOwingOnly((v) => !v)}
          >
            Owing only
          </Button>
          <Button
            variant="outline"
            size="sm"
            className="gap-2"
            disabled={!customers.length}
            onClick={exportRows}
          >
            <FileDown className="h-4 w-4" /> CSV
          </Button>
        </div>
      </CardHeader>
      <CardContent className="overflow-x-auto">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead className="w-8" />
              <TableHead>Customer</TableHead>
              <TableHead>Phone</TableHead>
              <TableHead className="text-right">Invoices</TableHead>
              <TableHead className="text-right">Goods taken</TableHead>
              <TableHead className="text-right">Paid</TableHead>
              <TableHead className="text-right">Owes</TableHead>
              <TableHead className="text-right">Overdue</TableHead>
              <TableHead className="text-right">Collected by rep</TableHead>
              <TableHead>Last purchase</TableHead>
              <TableHead className="w-56">
                <span className="sr-only">Actions</span>
              </TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {customers.length === 0 && (
              <TableRow>
                <TableCell colSpan={11} className="py-8 text-center text-muted-foreground">
                  {invoices.isLoading || accounts.isLoading
                    ? "Loading…"
                    : owingOnly
                      ? "None of this marketer's customers owes anything."
                      : `No customers yet. Use "Add customer" to put ${repName}'s customers here.`}
                </TableCell>
              </TableRow>
            )}
            {customers.map((c) => {
              const expanded = open === c.key;
              return (
                <Fragment key={c.key}>
                  <TableRow
                    className="cursor-pointer"
                    onClick={() => setOpen(expanded ? null : c.key)}
                  >
                    <TableCell>
                      {expanded ? (
                        <ChevronDown className="h-4 w-4" />
                      ) : (
                        <ChevronRight className="h-4 w-4" />
                      )}
                    </TableCell>
                    <TableCell className="font-medium">
                      {c.name}
                      {c.assigned && (
                        <Badge variant="secondary" className="ml-2">
                          assigned
                        </Badge>
                      )}
                      {c.walkIn && (
                        <Badge variant="outline" className="ml-2 text-muted-foreground">
                          walk-in
                        </Badge>
                      )}
                    </TableCell>
                    <TableCell>{c.phone ?? "—"}</TableCell>
                    <TableCell className="text-right">{c.invoices.length}</TableCell>
                    <TableCell className="text-right">{money(c.goods)}</TableCell>
                    <TableCell className="text-right">{money(c.paid)}</TableCell>
                    <TableCell
                      className={`text-right font-semibold ${c.owes > 0 ? "text-destructive" : ""}`}
                    >
                      {c.owes > 0 ? money(c.owes) : "—"}
                    </TableCell>
                    <TableCell className="text-right text-destructive">
                      {c.overdue > 0 ? money(c.overdue) : ""}
                    </TableCell>
                    <TableCell className="text-right">
                      {Number(c.account?.collected_by_rep ?? 0) > 0
                        ? money(Number(c.account!.collected_by_rep))
                        : "—"}
                    </TableCell>
                    <TableCell className="whitespace-nowrap">
                      {c.last ? new Date(c.last).toLocaleDateString() : "—"}
                    </TableCell>
                    <TableCell onClick={(e) => e.stopPropagation()}>
                      <div className="flex flex-wrap justify-end gap-1">
                        {(c.customerId || c.invoices.length > 0) && (
                          <Button
                            size="icon"
                            variant="ghost"
                            aria-label={`Print ${c.name}'s ${c.customerId ? "statement" : "invoice"}`}
                            title={`Print ${c.name}'s ${
                              c.customerId ? "statement" : "invoice(s)"
                            } (${periodLabel({ from: from || null, to: to || null })})`}
                            disabled={!!printing || (!c.customerId && !settings.data)}
                            onClick={() => void printCustomerAccount(c)}
                          >
                            {printing === c.key ? (
                              <Loader2 className="h-4 w-4 animate-spin" />
                            ) : (
                              <Printer className="h-4 w-4" />
                            )}
                          </Button>
                        )}
                        {c.customerId && canCollect && (
                          <>
                            <Button size="sm" variant="outline" onClick={() => setSelling(c)}>
                              Record sale
                            </Button>
                            <Button size="sm" variant="outline" onClick={() => setPaying(c)}>
                              Record payment
                            </Button>
                          </>
                        )}
                        {c.customerId && canEditCustomer && (
                          <Button
                            size="sm"
                            variant="outline"
                            className="gap-1"
                            title={`Edit ${c.name}'s name, phone and address`}
                            onClick={() => setEditing(c)}
                          >
                            <Pencil className="h-3.5 w-3.5" /> Edit
                          </Button>
                        )}
                        {c.customerId && canTakeOff && c.assigned && (
                          <Button
                            size="sm"
                            variant="ghost"
                            className="text-destructive"
                            title={`Take ${c.name} off ${repName}'s account`}
                            onClick={() => setTakingOff(c)}
                          >
                            Take off
                          </Button>
                        )}
                      </div>
                    </TableCell>
                  </TableRow>
                  {expanded && (
                    <TableRow className="bg-muted/30 hover:bg-muted/30">
                      <TableCell />
                      <TableCell colSpan={10}>
                        {c.account && (
                          <p className="mb-2 text-xs text-muted-foreground">
                            Whole account: owes {money(Number(c.account.total_owed))} · advance{" "}
                            {money(Number(c.account.advance_balance))} · collected by {repName}{" "}
                            {money(Number(c.account.collected_by_rep))}
                            {c.account.last_collection &&
                              ` (last ${new Date(c.account.last_collection).toLocaleDateString()})`}
                          </p>
                        )}
                        {Number(c.account?.brought_forward ?? 0) > 0 && (
                          <p className="mb-2 text-sm">
                            Balance brought forward:{" "}
                            <span className="font-semibold text-destructive">
                              {money(Number(c.account!.brought_forward))}
                            </span>
                            {c.account!.brought_forward_due &&
                              ` · due ${new Date(c.account!.brought_forward_due).toLocaleDateString()}`}
                          </p>
                        )}
                        {c.customerId && (
                          <CustomerPaymentsList customerId={c.customerId} canFix={canCollect} />
                        )}
                        {c.invoices.length === 0 ? (
                          <p className="text-sm text-muted-foreground">
                            No invoices in this period.
                          </p>
                        ) : (
                          <Table>
                            <TableHeader>
                              <TableRow>
                                <TableHead>Invoice</TableHead>
                                <TableHead>Date</TableHead>
                                <TableHead className="text-right">Goods</TableHead>
                                <TableHead className="text-right">Paid</TableHead>
                                <TableHead className="text-right">From advance</TableHead>
                                <TableHead className="text-right">Owes</TableHead>
                                <TableHead>Due</TableHead>
                                <TableHead>Status</TableHead>
                              </TableRow>
                            </TableHeader>
                            <TableBody>
                              {c.invoices.map((r) => {
                                const status = statusOf(r);
                                return (
                                  <TableRow key={r.sale_id}>
                                    <TableCell className="font-mono text-xs">
                                      {r.invoice_number}
                                      {!r.sold_by_rep && (
                                        <Badge
                                          variant="outline"
                                          className="ml-2 font-sans text-muted-foreground"
                                        >
                                          sold by warehouse
                                        </Badge>
                                      )}
                                    </TableCell>
                                    <TableCell className="whitespace-nowrap">
                                      {new Date(r.sale_date).toLocaleDateString()}
                                    </TableCell>
                                    <TableCell className="text-right">
                                      {money(Number(r.grand_total))}
                                    </TableCell>
                                    <TableCell className="text-right">
                                      {money(Number(r.cash_paid))}
                                    </TableCell>
                                    <TableCell className="text-right">
                                      {Number(r.advance_applied) > 0
                                        ? money(Number(r.advance_applied))
                                        : "—"}
                                    </TableCell>
                                    <TableCell className="text-right">
                                      {Number(r.outstanding) > 0
                                        ? money(Number(r.outstanding))
                                        : "—"}
                                    </TableCell>
                                    <TableCell className="whitespace-nowrap">
                                      {r.due_date ? new Date(r.due_date).toLocaleDateString() : "—"}
                                    </TableCell>
                                    <TableCell>
                                      <Badge
                                        variant={
                                          status === "Overdue" || status === "Unpaid"
                                            ? "destructive"
                                            : status === "Paid"
                                              ? "secondary"
                                              : "outline"
                                        }
                                      >
                                        {status}
                                      </Badge>
                                    </TableCell>
                                  </TableRow>
                                );
                              })}
                            </TableBody>
                          </Table>
                        )}
                      </TableCell>
                    </TableRow>
                  )}
                </Fragment>
              );
            })}
          </TableBody>
        </Table>
      </CardContent>

      <Dialog open={!!paying} onOpenChange={(v) => !v && setPaying(null)}>
        {paying?.customerId && (
          <CollectPaymentDialog
            factoryId={factoryId}
            repId={repId}
            repName={repName}
            customerId={paying.customerId}
            customerName={paying.name}
            owed={Number(paying.account?.total_owed ?? paying.owes)}
            onDone={() => setPaying(null)}
          />
        )}
      </Dialog>
      <Dialog open={!!takingOff} onOpenChange={(v) => !v && setTakingOff(null)}>
        {takingOff?.customerId && (
          <TakeOffCustomerDialog
            repName={repName}
            customerId={takingOff.customerId}
            customerName={takingOff.name}
            owes={Number(takingOff.account?.total_owed ?? takingOff.owes ?? 0)}
            onDone={() => setTakingOff(null)}
          />
        )}
      </Dialog>
      <Dialog open={!!selling} onOpenChange={(v) => !v && setSelling(null)}>
        {selling?.customerId && (
          <RecordCustomerSaleDialog
            factoryId={factoryId}
            repId={repId}
            repName={repName}
            customerId={selling.customerId}
            customerName={selling.name}
            onDone={() => setSelling(null)}
          />
        )}
      </Dialog>
      <Dialog open={!!editing} onOpenChange={(v) => !v && setEditing(null)}>
        {editing?.customerId && (
          <EditMarketerCustomerDialog
            customerId={editing.customerId}
            fallbackName={editing.name}
            fallbackPhone={editing.phone}
            onDone={() => setEditing(null)}
          />
        )}
      </Dialog>
      <Dialog open={adding} onOpenChange={setAdding}>
        {adding && (
          <AddMarketerCustomerDialog
            factoryId={factoryId}
            repId={repId}
            repName={repName}
            onDone={() => setAdding(false)}
          />
        )}
      </Dialog>
    </Card>
  );
}

// Every payment on one customer's account, newest first (at the sale, later
// collections, from any page) -- shown when the customer is opened, above
// their invoices, so the whole history sits under the marketer.
function CustomerPaymentsList({ customerId, canFix }: { customerId: string; canFix: boolean }) {
  const [fixing, setFixing] = useState<{
    id: string;
    receipt_number: string;
    amount: number;
    payment_method: string;
  } | null>(null);
  const payments = useQuery({
    queryKey: ["dist-rep-customer-payments", customerId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("payments_received")
        .select("id,receipt_number,payment_date,amount,payment_method,status,sales(invoice_number)")
        .eq("customer_id", customerId)
        .order("payment_date", { ascending: false })
        .limit(200);
      if (error) throw error;
      return (data ?? []) as unknown as {
        id: string;
        receipt_number: string;
        payment_date: string;
        amount: number;
        payment_method: string;
        status: string;
        sales: { invoice_number: string } | null;
      }[];
    },
  });
  const rows = payments.data ?? [];
  if (!rows.length) return null;
  const live = rows.filter((r) => !["reversed", "rejected", "cancelled"].includes(r.status));
  return (
    <div className="mb-3">
      <p className="mb-1 text-xs font-semibold">
        Payments ({live.length}) · {money(live.reduce((t, r) => t + Number(r.amount), 0))}
      </p>
      <Table>
        <TableHeader>
          <TableRow>
            <TableHead>Date</TableHead>
            <TableHead>Receipt</TableHead>
            <TableHead>Invoice</TableHead>
            <TableHead>Method</TableHead>
            <TableHead className="text-right">Amount</TableHead>
            <TableHead>Status</TableHead>
          </TableRow>
        </TableHeader>
        <TableBody>
          {rows.map((r) => {
            const isLive = !["reversed", "rejected", "cancelled"].includes(r.status);
            return (
              <TableRow key={r.id}>
                <TableCell className="whitespace-nowrap">
                  {new Date(r.payment_date).toLocaleDateString()}
                </TableCell>
                <TableCell className="font-mono text-xs">{r.receipt_number}</TableCell>
                <TableCell className="font-mono text-xs">
                  {r.sales?.invoice_number ?? "on account"}
                </TableCell>
                <TableCell className="capitalize">
                  <span className="inline-flex items-center gap-1">
                    {r.payment_method.replace(/_/g, " ")}
                    {canFix && isLive && (
                      <Button
                        size="icon"
                        variant="ghost"
                        className="h-6 w-6"
                        aria-label={`Change the method of ${r.receipt_number}`}
                        title="Wrong method? Change it"
                        onClick={(e) => {
                          e.stopPropagation();
                          setFixing(r);
                        }}
                      >
                        <Pencil className="h-3 w-3" />
                      </Button>
                    )}
                  </span>
                </TableCell>
                <TableCell className="text-right">{money(Number(r.amount))}</TableCell>
                <TableCell className="capitalize">{r.status.replace(/_/g, " ")}</TableCell>
              </TableRow>
            );
          })}
        </TableBody>
      </Table>
      <Dialog open={!!fixing} onOpenChange={(v) => !v && setFixing(null)}>
        {fixing && <ChangePaymentMethodDialog payment={fixing} onDone={() => setFixing(null)} />}
      </Dialog>
    </div>
  );
}

// Correct a payment recorded with the wrong method (cash vs transfer, ...).
// Only the method changes -- amount, date and what it paid stay -- on the
// payment, its ledger rows, its debt settlements and the invoice; final at
// once and kept in the audit trail (correct_payment_method).
function ChangePaymentMethodDialog({
  payment,
  onDone,
}: {
  payment: { id: string; receipt_number: string; amount: number; payment_method: string };
  onDone: () => void;
}) {
  const qc = useQueryClient();
  const current = payment.payment_method;
  const [method, setMethod] = useState<string>(
    COLLECT_METHODS.find((m) => m !== current) ?? "transfer",
  );
  const [reason, setReason] = useState("");
  const save = useMutation({
    mutationFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { error } = await (supabase as any).rpc("correct_payment_method", {
        p_payment: payment.id,
        p_method: method,
        p_reason: reason.trim() || null,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(`${payment.receipt_number} changed to ${method}`);
      void qc.invalidateQueries();
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  return (
    <DialogContent className="max-w-md">
      <DialogHeader>
        <DialogTitle>Change payment method</DialogTitle>
      </DialogHeader>
      <p className="text-sm text-muted-foreground">
        Receipt <span className="font-mono">{payment.receipt_number}</span> ·{" "}
        {money(Number(payment.amount))} · recorded as{" "}
        <span className="font-semibold capitalize">{current.replace(/_/g, " ")}</span>. The amount
        and date stay the same; only the method is corrected.
      </p>
      <div>
        <Label>Correct method</Label>
        <Select value={method} onValueChange={setMethod}>
          <SelectTrigger>
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            {COLLECT_METHODS.filter((m) => m !== current).map((m) => (
              <SelectItem key={m} value={m} className="capitalize">
                {m === "pos" ? "POS" : m}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      </div>
      <div>
        <Label>Reason (optional)</Label>
        <Input
          value={reason}
          onChange={(e) => setReason(e.target.value)}
          placeholder="e.g. customer paid by transfer, entered as cash"
        />
      </div>
      <DialogFooter>
        <Button variant="outline" onClick={onDone} disabled={save.isPending}>
          Cancel
        </Button>
        <Button onClick={() => save.mutate()} disabled={save.isPending || method === current}>
          {save.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          Save
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

// "Take off" on a marketer's customer: the customer leaves this marketer's
// account (reassign_customer_marketer to no marketer, with a reason; the
// move is kept in the customer's marketer history). The customer, its
// account and its past sales stay -- e.g. a distributor assigned by mistake
// goes back to being only a distributor. Assign a marketer again under
// Customers.
function TakeOffCustomerDialog({
  repName,
  customerId,
  customerName,
  owes,
  onDone,
}: {
  repName: string;
  customerId: string;
  customerName: string;
  owes: number;
  onDone: () => void;
}) {
  const qc = useQueryClient();
  const [reason, setReason] = useState("");
  const save = useMutation({
    mutationFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { error } = await (supabase as any).rpc("reassign_customer_marketer", {
        p_customer: customerId,
        p_rep: null,
        p_reason: reason.trim(),
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(`${customerName} taken off ${repName}'s account`);
      for (const key of [
        "dist-rep-customers",
        "dist-rep-customer-accounts",
        "dist-account",
        "customers",
      ])
        qc.invalidateQueries({ queryKey: [key] });
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  return (
    <DialogContent className="max-w-md">
      <DialogHeader>
        <DialogTitle>
          Take {customerName} off {repName}'s account
        </DialogTitle>
      </DialogHeader>
      <div className="space-y-3 text-sm">
        <p className="text-muted-foreground">
          {customerName} will no longer be {repName}'s customer. The customer, their account and
          past sales stay in the system; assign a marketer again under Customers.
        </p>
        {owes > 0 && (
          <p className="rounded-md border border-warning/40 bg-warning/10 p-2 text-warning">
            {customerName} still owes {money(owes)}. That debt stays on {repName}'s account until it
            is collected.
          </p>
        )}
        <div>
          <Label>Reason</Label>
          <Textarea
            value={reason}
            onChange={(e) => setReason(e.target.value)}
            placeholder="e.g. Added to this marketer by mistake"
          />
        </div>
      </div>
      <DialogFooter>
        <Button
          variant="destructive"
          disabled={reason.trim().length < 3 || save.isPending}
          onClick={() => save.mutate()}
        >
          {save.isPending ? "Saving…" : "Take off"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

// "Record sale" on a marketer's customer: what the customer took from the
// marketer's van -- products, packs, price and discount per pack -- and
// anything paid there and then. Posted at once (record_marketer_customer_sale):
// out of the van stock, receipted, the rest owed on the marketer's account.
// Later payments: "Record payment", as many times as needed.
function RecordCustomerSaleDialog({
  factoryId,
  repId,
  repName,
  customerId,
  customerName,
  onDone,
}: {
  factoryId: string;
  repId: string;
  repName: string;
  customerId: string;
  customerName: string;
  onDone: () => void;
}) {
  const qc = useQueryClient();
  const today = todayLagos();
  type Line = {
    product_id: string;
    quantity: number;
    price: number;
    discount: number;
    jar_mode?: string | null;
  };
  // Dispenser Water / Jug + Water prices: Accounts can't read products directly.
  const typePrices = useQuery({
    queryKey: ["dispenser-type-prices", factoryId],
    queryFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { data, error } = await (supabase as any).rpc("dispenser_type_prices", {
        p_factory: factoryId,
      });
      if (error) throw error;
      return ((data ?? []) as { water_price: number; with_jug: number }[])[0] ?? null;
    },
  });
  const [lines, setLines] = useState<Line[]>([
    { product_id: "", quantity: 0, price: 0, discount: 0 },
  ]);
  const [date, setDate] = useState(today);
  const [paid, setPaid] = useState(0);
  const [method, setMethod] = useState<(typeof COLLECT_METHODS)[number]>(
    useStartMethod<(typeof COLLECT_METHODS)[number]>("cash"),
  );
  const [remarks, setRemarks] = useState("");

  // Through rep_van_stock: an accountant can't read products directly, so a
  // plain join gave no names and no price per pack.
  const van = useQuery({
    queryKey: ["dist-rep-stock", repId, "sale-form"],
    queryFn: () => fetchVanStock(repId),
  });
  const stockOf = (id: string) => van.data?.find((v) => v.product_id === id);
  const setLine = (i: number, patch: Partial<Line>) =>
    setLines((ls) => ls.map((l, k) => (k === i ? { ...l, ...patch } : l)));
  const lineTotal = (l: Line) => Math.max(l.quantity * (l.price - l.discount), 0);
  const total = lines.reduce((t, l) => t + lineTotal(l), 0);
  const clean = lines.filter((l) => l.product_id && l.quantity > 0);
  const problem = lines.find(
    (l) =>
      l.product_id &&
      (l.quantity > Number(stockOf(l.product_id)?.quantity ?? 0) || l.discount > l.price),
  );

  const save = useMutation({
    mutationFn: async () => {
      if (clean.length === 0) throw new Error("Add at least one product with its packs");
      if (paid > 0) requireMethod(method);
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { data, error } = await (supabase as any).rpc("record_marketer_customer_sale", {
        payload: {
          sales_rep_id: repId,
          customer_id: customerId,
          sale_date: date,
          remarks: remarks.trim() || null,
          items: clean.map((l) => ({
            product_id: l.product_id,
            quantity: l.quantity,
            unit_price: l.price,
            discount: l.discount,
            ...(l.jar_mode ? { jar_mode: l.jar_mode } : {}),
          })),
          payment: paid > 0 ? { amount: paid, method } : null,
        },
      });
      if (error) throw error;
      return data as { invoice_number: string; balance: number };
    },
    onSuccess: (res) => {
      toast.success(
        `${res.invoice_number} recorded for ${customerName} — owes ${money(Number(res.balance ?? 0))}`,
      );
      for (const key of [
        "dist-rep-customers",
        "dist-rep-customer-accounts",
        "dist-rep-customer-payments",
        "dist-rep-stock",
        "dist-account",
        "acct-sales",
        "acct-payments",
        "party-sheets",
      ])
        qc.invalidateQueries({ queryKey: [key] });
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent className="max-h-[90vh] max-w-3xl overflow-y-auto">
      <DialogHeader>
        <DialogTitle>
          Sale to {customerName} — from {repName}
        </DialogTitle>
      </DialogHeader>
      <p className="text-sm text-muted-foreground">
        What {customerName} took from {repName}&apos;s stock. It is posted at once: out of {repName}
        &apos;s van stock, and anything not paid now is owed on {repName}&apos;s account.
      </p>
      <div className="overflow-x-auto">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead className="min-w-48">Product</TableHead>
              <TableHead className="w-24">Packs</TableHead>
              <TableHead className="w-32">Price per pack</TableHead>
              <TableHead className="w-32">Discount per pack</TableHead>
              <TableHead className="text-right">Amount</TableHead>
              <TableHead className="w-8" />
            </TableRow>
          </TableHeader>
          <TableBody>
            {lines.map((l, i) => {
              const st = stockOf(l.product_id);
              return (
                <TableRow key={i}>
                  <TableCell>
                    <Select
                      value={l.product_id}
                      onValueChange={(v) =>
                        setLine(i, {
                          product_id: v,
                          jar_mode: null,
                          price: Number(stockOf(v)?.products?.unit_price ?? 0),
                        })
                      }
                    >
                      <SelectTrigger>
                        <SelectValue
                          placeholder={van.isLoading ? "Loading…" : "Pick from van stock…"}
                        />
                      </SelectTrigger>
                      <SelectContent>
                        {(van.data ?? []).map((v) => (
                          <SelectItem key={v.product_id} value={v.product_id}>
                            {v.products?.name ?? "Product"} ({num(Number(v.quantity))} on hand)
                          </SelectItem>
                        ))}
                      </SelectContent>
                    </Select>
                    {isDispenserWater(st?.products?.name) && (
                      <Select
                        value={l.jar_mode ?? "water"}
                        onValueChange={(v) => {
                          const withJug = v === "permanent";
                          const fallback = Number(st?.products?.unit_price ?? 0);
                          setLine(i, {
                            jar_mode: withJug ? "permanent" : null,
                            price: Number(
                              (withJug
                                ? typePrices.data?.with_jug
                                : typePrices.data?.water_price) ?? fallback,
                            ),
                          });
                        }}
                      >
                        <SelectTrigger className="mt-1 h-8 text-xs" aria-label="Type">
                          <SelectValue />
                        </SelectTrigger>
                        <SelectContent>
                          <SelectItem value="water">Dispenser Water</SelectItem>
                          <SelectItem value="permanent">Jug + Water</SelectItem>
                        </SelectContent>
                      </Select>
                    )}
                    {st && l.quantity > Number(st.quantity) && (
                      <p className="mt-1 text-xs text-destructive">
                        Only {num(Number(st.quantity))} on hand
                      </p>
                    )}
                  </TableCell>
                  <TableCell>
                    <MoneyInput
                      value={l.quantity}
                      onChange={(v) => setLine(i, { quantity: v })}
                      groupThousands={false}
                    />
                  </TableCell>
                  <TableCell>
                    <MoneyInput value={l.price} onChange={(v) => setLine(i, { price: v })} />
                  </TableCell>
                  <TableCell>
                    <MoneyInput value={l.discount} onChange={(v) => setLine(i, { discount: v })} />
                    {l.discount > l.price && (
                      <p className="mt-1 text-xs text-destructive">More than the price</p>
                    )}
                  </TableCell>
                  <TableCell className="text-right font-medium">{money(lineTotal(l))}</TableCell>
                  <TableCell>
                    {lines.length > 1 && (
                      <Button
                        variant="ghost"
                        size="icon"
                        onClick={() => setLines((ls) => ls.filter((_, k) => k !== i))}
                      >
                        <Trash2 className="h-4 w-4" />
                      </Button>
                    )}
                  </TableCell>
                </TableRow>
              );
            })}
          </TableBody>
        </Table>
      </div>
      <Button
        variant="outline"
        size="sm"
        className="w-fit gap-2"
        onClick={() =>
          setLines((ls) => [...ls, { product_id: "", quantity: 0, price: 0, discount: 0 }])
        }
      >
        <Plus className="h-4 w-4" /> Add product
      </Button>
      <div className="grid gap-3 sm:grid-cols-2">
        <div>
          <Label>Date</Label>
          <Input type="date" value={date} max={today} onChange={(e) => setDate(e.target.value)} />
        </div>
        <div>
          <Label>Remarks (optional)</Label>
          <Input value={remarks} onChange={(e) => setRemarks(e.target.value)} />
        </div>
        <div>
          <Label>Paid now (optional)</Label>
          <MoneyInput value={paid} onChange={setPaid} />
        </div>
        <div>
          <Label>Method</Label>
          <Select value={method} onValueChange={(v) => setMethod(v as typeof method)}>
            <SelectTrigger>
              <SelectValue placeholder="Choose…" />
            </SelectTrigger>
            <SelectContent>
              {COLLECT_METHODS.map((m) => (
                <SelectItem key={m} value={m} className="capitalize">
                  {m}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
      </div>
      <div className="grid grid-cols-2 gap-x-3 gap-y-1 rounded-lg border p-3 text-sm">
        <span className="text-muted-foreground">Total</span>
        <span className="text-right font-medium">{money(total)}</span>
        <span className="text-muted-foreground">Paid now</span>
        <span className="text-right">{money(paid)}</span>
        <span className="text-muted-foreground">
          {paid > total ? "Kept as advance" : "Owed on account"}
        </span>
        <span className="text-right font-medium">{money(Math.abs(total - paid))}</span>
      </div>
      <DialogFooter>
        <Button
          disabled={save.isPending || clean.length === 0 || !!problem}
          onClick={() => save.mutate()}
        >
          {save.isPending ? "Saving…" : "Record sale"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

// "Add customer" on a marketer's customers: a new customer created already
// under the marketer, or an existing one moved under them
// (add_marketer_customer). Then their payments are recorded right here.
// Edit one of a marketer's customers (user, 2026-11-08): name, phone,
// address and email, read and saved through marketer_customer_details /
// update_marketer_customer so Accounts can do it without Customers rights.
// Invoices already printed keep the name they were made with.
function EditMarketerCustomerDialog({
  customerId,
  fallbackName,
  fallbackPhone,
  onDone,
}: {
  customerId: string;
  fallbackName: string;
  fallbackPhone: string | null;
  onDone: () => void;
}) {
  const qc = useQueryClient();
  const details = useQuery({
    queryKey: ["marketer-customer-details", customerId],
    queryFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { data, error } = await (supabase as any).rpc("marketer_customer_details", {
        p_customer: customerId,
      });
      if (error) throw error;
      return ((data ?? [])[0] ?? null) as {
        name: string;
        phone: string | null;
        address: string | null;
        email: string | null;
      } | null;
    },
  });
  const [form, setForm] = useState<{
    name: string;
    phone: string;
    address: string;
    email: string;
  } | null>(null);
  const loaded = details.data;
  const f = form ?? {
    name: loaded?.name ?? fallbackName,
    phone: loaded?.phone ?? fallbackPhone ?? "",
    address: loaded?.address ?? "",
    email: loaded?.email ?? "",
  };
  const set = (patch: Partial<typeof f>) => setForm({ ...f, ...patch });

  const save = useMutation({
    mutationFn: async () => {
      if (!f.name.trim()) throw new Error("Enter the customer's name");
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { error } = await (supabase as any).rpc("update_marketer_customer", {
        p_customer: customerId,
        p_name: f.name.trim(),
        p_phone: f.phone.trim() || null,
        p_address: f.address.trim() || null,
        p_email: f.email.trim() || null,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(`${f.name.trim()} updated`);
      for (const key of [
        "dist-rep-customer-accounts",
        "dist-rep-customers",
        "marketer-customer-details",
        "customers",
      ])
        qc.invalidateQueries({ queryKey: [key] });
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent className="max-w-md">
      <DialogHeader>
        <DialogTitle>Edit customer</DialogTitle>
      </DialogHeader>
      {details.isLoading ? (
        <p className="py-6 text-center text-sm text-muted-foreground">Loading…</p>
      ) : (
        <div className="grid gap-3">
          {details.isError && (
            <p className="text-xs text-destructive">{(details.error as Error).message}</p>
          )}
          <div>
            <Label>Name</Label>
            <Input value={f.name} onChange={(e) => set({ name: e.target.value })} autoFocus />
          </div>
          <div>
            <Label>Phone</Label>
            <Input value={f.phone} onChange={(e) => set({ phone: e.target.value })} />
          </div>
          <div>
            <Label>Address</Label>
            <Input value={f.address} onChange={(e) => set({ address: e.target.value })} />
          </div>
          <div>
            <Label>Email</Label>
            <Input value={f.email} onChange={(e) => set({ email: e.target.value })} />
          </div>
        </div>
      )}
      <DialogFooter>
        <Button
          disabled={save.isPending || details.isLoading || !f.name.trim()}
          onClick={() => save.mutate()}
        >
          {save.isPending ? "Saving…" : "Save"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

function AddMarketerCustomerDialog({
  factoryId,
  repId,
  repName,
  onDone,
}: {
  factoryId: string;
  repId: string;
  repName: string;
  onDone: () => void;
}) {
  const qc = useQueryClient();
  const [mode, setMode] = useState<"new" | "existing">("new");
  const [name, setName] = useState("");
  const [phone, setPhone] = useState("");
  const [address, setAddress] = useState("");
  const [search, setSearch] = useState("");
  const [picked, setPicked] = useState<{ id: string; name: string } | null>(null);

  const existing = useQuery({
    queryKey: ["dist-add-customer-list", factoryId],
    enabled: mode === "existing",
    queryFn: async () => {
      const { data, error } = await supabase
        .from("customers")
        .select("id,name,phone,sales_rep_id")
        .eq("factory_id", factoryId)
        .is("removed_at", null)
        .order("name")
        .limit(1000);
      if (error) throw error;
      return (data ?? []) as {
        id: string;
        name: string;
        phone: string | null;
        sales_rep_id: string | null;
      }[];
    },
  });
  const q = search.trim().toLowerCase();
  const matches = (existing.data ?? [])
    .filter((c) => c.sales_rep_id !== repId)
    .filter((c) => !q || c.name.toLowerCase().includes(q) || (c.phone ?? "").includes(q))
    .slice(0, 50);

  const save = useMutation({
    mutationFn: async () => {
      if (mode === "new" && !name.trim()) throw new Error("Enter the customer's name");
      if (mode === "existing" && !picked) throw new Error("Pick the customer");
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { data, error } = await (supabase as any).rpc("add_marketer_customer", {
        p_rep: repId,
        p_customer: mode === "existing" ? picked!.id : null,
        p_name: mode === "new" ? name.trim() : null,
        p_phone: mode === "new" ? phone.trim() || null : null,
        p_address: mode === "new" ? address.trim() || null : null,
      });
      if (error) throw error;
      return data as { name: string };
    },
    onSuccess: (res) => {
      toast.success(`${res?.name ?? "Customer"} added to ${repName}'s customers`);
      for (const key of [
        "dist-rep-customer-accounts",
        "dist-rep-customers",
        "dist-add-customer-list",
        "customers",
      ])
        qc.invalidateQueries({ queryKey: [key] });
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent className="max-w-md">
      <DialogHeader>
        <DialogTitle>Add a customer to {repName}</DialogTitle>
      </DialogHeader>
      <div className="flex gap-1">
        <Button
          size="sm"
          variant={mode === "new" ? "default" : "outline"}
          onClick={() => setMode("new")}
        >
          New customer
        </Button>
        <Button
          size="sm"
          variant={mode === "existing" ? "default" : "outline"}
          onClick={() => setMode("existing")}
        >
          Existing customer
        </Button>
      </div>
      {mode === "new" ? (
        <div className="grid gap-3">
          <div>
            <Label>Name</Label>
            <Input value={name} onChange={(e) => setName(e.target.value)} autoFocus />
          </div>
          <div>
            <Label>Phone (optional)</Label>
            <Input value={phone} onChange={(e) => setPhone(e.target.value)} />
          </div>
          <div>
            <Label>Address (optional)</Label>
            <Input value={address} onChange={(e) => setAddress(e.target.value)} />
          </div>
        </div>
      ) : (
        <div className="grid gap-2">
          <Input
            placeholder="Search name or phone…"
            value={search}
            onChange={(e) => {
              setSearch(e.target.value);
              setPicked(null);
            }}
            autoFocus
          />
          <div className="max-h-64 overflow-y-auto rounded-md border">
            {matches.map((c) => (
              <button
                key={c.id}
                type="button"
                className={`flex w-full items-center justify-between px-3 py-2 text-left text-sm hover:bg-muted ${
                  picked?.id === c.id ? "bg-muted font-medium" : ""
                }`}
                onClick={() => setPicked({ id: c.id, name: c.name })}
              >
                <span>{c.name}</span>
                <span className="text-xs text-muted-foreground">
                  {c.phone ?? ""}
                  {c.sales_rep_id ? " · another marketer's" : ""}
                </span>
              </button>
            ))}
            {matches.length === 0 && (
              <p className="p-3 text-sm text-muted-foreground">
                {existing.isLoading ? "Loading…" : "No matching customer."}
              </p>
            )}
          </div>
          {picked && (
            <p className="text-xs text-muted-foreground">
              {picked.name} will be moved under {repName}.
            </p>
          )}
        </div>
      )}
      <DialogFooter>
        <Button
          disabled={save.isPending || (mode === "new" ? !name.trim() : !picked)}
          onClick={() => save.mutate()}
        >
          {save.isPending ? "Saving…" : "Add customer"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

const COLLECT_METHODS = ["cash", "transfer", "pos", "card", "cheque"] as const;

// Money the marketer brought in from one of their customers. Recorded as a
// customer payment (settles the oldest debts first; anything over what is
// owed becomes the customer's advance) and credited to the marketer.
function CollectPaymentDialog({
  factoryId,
  repId,
  repName,
  customerId,
  customerName,
  owed,
  onDone,
}: {
  factoryId: string;
  repId: string;
  repName: string;
  customerId: string;
  customerName: string;
  owed: number;
  onDone: () => void;
}) {
  const qc = useQueryClient();
  const [amount, setAmount] = useState(owed > 0 ? String(owed) : "");
  const [method, setMethod] = useState<(typeof COLLECT_METHODS)[number]>(
    useStartMethod<(typeof COLLECT_METHODS)[number]>("cash"),
  );
  const [remarks, setRemarks] = useState("");
  // One key per dialog: a double-click replays the first result.
  const [idempotencyKey] = useState(() => crypto.randomUUID());
  const value = Number(amount);

  const save = useMutation({
    mutationFn: async () => {
      if (!(value > 0)) throw new Error("Enter the amount collected");
      requireMethod(method);
      const { data, error } = await supabase.rpc("record_payment", {
        payload: {
          factory_id: factoryId,
          customer_id: customerId,
          amount: value,
          payment_method: method,
          remarks: remarks.trim() || `Collected by ${repName}`,
          collected_by_rep: repId,
          idempotency_key: idempotencyKey,
        },
      });
      if (error) throw error;
      return data as { receipt_number?: string; settled_debt?: number; credit_added?: number };
    },
    onSuccess: (res) => {
      const extra = Number(res?.credit_added ?? 0);
      toast.success(
        `Receipt ${res?.receipt_number ?? ""} recorded${extra > 0 ? ` — ${money(extra)} kept as advance` : ""}`,
      );
      qc.invalidateQueries({ queryKey: ["dist-rep-customers"] });
      qc.invalidateQueries({ queryKey: ["dist-rep-customer-accounts"] });
      qc.invalidateQueries({ queryKey: ["dist-rep-customer-payments"] });
      qc.invalidateQueries({ queryKey: ["dist-account"] });
      qc.invalidateQueries({ queryKey: ["credit-sales"] });
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent>
      <DialogHeader>
        <DialogTitle>Payment from {customerName}</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <p className="text-sm text-muted-foreground">
          Collected by {repName}. {customerName} owes {money(owed)} in total. The payment clears
          their oldest debts first; anything more is kept as their advance.
        </p>
        <div className="grid grid-cols-2 gap-3">
          <div>
            <Label>Amount</Label>
            <MoneyInput
              value={Number(amount) || 0}
              onChange={(v) => setAmount(v ? String(v) : "")}
            />
          </div>
          <div>
            <Label>Method</Label>
            <Select value={method} onValueChange={(v) => setMethod(v as typeof method)}>
              <SelectTrigger>
                <SelectValue placeholder="Choose…" />
              </SelectTrigger>
              <SelectContent>
                {COLLECT_METHODS.map((m) => (
                  <SelectItem key={m} value={m} className="capitalize">
                    {m}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
        </div>
        <div>
          <Label>Remarks</Label>
          <Input
            value={remarks}
            onChange={(e) => setRemarks(e.target.value)}
            placeholder={`Collected by ${repName}`}
          />
        </div>
        <p className="text-xs text-muted-foreground">
          This counts toward {repName}&apos;s account, so don&apos;t also record it as a remittance.
        </p>
      </div>
      <DialogFooter>
        <Button disabled={save.isPending || !(value > 0) || !method} onClick={() => save.mutate()}>
          {save.isPending ? "Saving…" : "Record payment"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}
