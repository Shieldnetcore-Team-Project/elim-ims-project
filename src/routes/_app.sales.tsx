import { createFileRoute, useRouterState } from "@tanstack/react-router";
import { RequireAccess } from "@/components/layout/require-access";
import { SectionTabs } from "@/components/layout/section-tabs";
import { Fragment, useEffect, useMemo, useRef, useState } from "react";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { useFactoryId, useFactorySettings } from "@/lib/use-factory";
import { usePermissions, useIsSuperAdmin } from "@/lib/permissions";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { MoneyInput } from "@/components/ui/money-input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { Checkbox } from "@/components/ui/checkbox";
import { saleLineName } from "@/lib/sale-line-name";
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
  DialogHeader,
  DialogTitle,
  DialogTrigger,
  DialogFooter,
} from "@/components/ui/dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Badge } from "@/components/ui/badge";
import {
  Plus,
  Trash2,
  FileDown,
  Eye,
  Receipt as ReceiptIcon,
  HandCoins,
  History,
  ShoppingCart,
  Percent,
  Check,
  X,
  Ban,
  PiggyBank,
  Pencil,
  Search,
  ChevronDown,
  ChevronRight,
  Undo2,
} from "lucide-react";
import { ShopProductReturnDialog } from "@/components/retail/shop-product-return-dialog";
import { money, num } from "@/lib/format";
import { shortLines } from "@/lib/stock-short";
import { StockShortNotice } from "@/components/warehouse/stock-short";
import { toast } from "sonner";
import { generateInvoicePdf } from "@/lib/pdf";
import { INVOICE_COMPANY_NAME, printSaleInvoice, printShopSaleSlips } from "@/lib/invoice";
import { PrintCopiesButton } from "@/components/shared/print-copies-button";
import { SaleAdjustDialog } from "@/components/accounting/sale-adjust-dialog";
import { ReportActions } from "@/components/shared/report-actions";
import { logAudit } from "@/lib/audit";
import { useMyProductMatcher } from "@/lib/product-rules";
import { useRealtimeInvalidate } from "@/lib/realtime";
import { salePaymentStatus, salePosition, useCustomerAccount } from "@/lib/customer-account";
import { AccountLedgerTable, AccountStatusBadge } from "@/components/sales/account-ledger";
import { CustomerAccountDialog } from "@/components/sales/customer-account-dialog";
import { JUG_PLUS_WATER } from "@/lib/sale-line-name";
import { ApprovalHistory } from "@/components/workflow/approval-history";
import { requestDelete } from "@/lib/request-delete";
import { RequestDeleteDialog } from "@/components/shared/request-delete-dialog";
import { QuickAddProductDialog, ADD_NEW_ITEM } from "@/components/shared/quick-add-item";
import { todayLagos } from "@/lib/dates";
import { requireMethod, useStartMethod } from "@/lib/payment-method-start";
import { useActiveFactoryCode } from "@/lib/factory-store";

export const Route = createFileRoute("/_app/sales")({
  head: () => ({
    meta: [{ title: "POS — Elim Table Water" }, { name: "robots", content: "noindex" }],
  }),
  component: () => (
    <>
      <SectionTabs section="Retail" />
      <RequireAccess module="sales">
        <SalesPage />
      </RequireAccess>
    </>
  ),
});

const missingFn = (e: { code?: string; message?: string } | null) =>
  !!e && (e.code === "PGRST202" || /could not find the function/i.test(e.message ?? ""));

type PaymentMethod = "cash" | "transfer" | "pos" | "card" | "cheque" | "credit";

type Product = {
  id: string;
  name: string;
  sku: string | null;
  unit: string;
  unit_price: number;
  current_stock: number;
  category_id: string | null;
};
type Category = { id: string; name: string };
type Customer = {
  id: string;
  name: string;
  phone: string | null;
  address: string | null;
  credit_limit?: number | null;
};
type SaleRow = {
  id: string;
  invoice_number: string;
  sale_date: string;
  created_at: string;
  customer_id: string | null;
  customer_name: string | null;
  grand_total: number;
  amount_paid: number;
  balance: number;
  credit_applied: number;
  payment_method: string;
  is_pr: boolean;
  status: string;
  created_by: string | null;
  rejected_reason: string | null;
  sales_person: string | null;
  // Posted from the Warehouse to a distributor: Accounts confirms it
  // (Accountant → Postings), not this page.
  is_warehouse_posting?: boolean;
  // Only fetched for search matching — not rendered as a column.
  sale_items?: {
    quantity: number;
    jar_mode?: string | null;
    products: { name: string; unit: string } | null;
  }[];
};
type CartItem = {
  product_id: string;
  name: string;
  unit: string;
  quantity: number;
  unit_price: number;
  stock: number;
  // Dispenser lines at the shop: what happens to the jar (user, 2026-10-31).
  jar_mode?: JarMode;
  // The product's own price, restored when a line stops being Permanent.
  base_price?: number;
  // Line id: the same dispenser can be on two lines at the shop (Water +
  // Jug, Water only); other lines are keyed by their product.
  key?: string;
  // Warehouse posting to a distributor (user, 2026-11-04): per pack, off /
  // on the price; the line posts at price - discount + surcharge.
  discount?: number;
  surcharge?: number;
};
// The price a line posts at.
const netPrice = (c: Pick<CartItem, "unit_price" | "discount" | "surcharge">) =>
  Math.max(0, c.unit_price - (c.discount ?? 0) + (c.surcharge ?? 0));
const lineKey = (c: { key?: string; product_id: string }) => c.key ?? c.product_id;
// "Dispenser Empty" and the like: an empty jug with no water.
const isEmptyDispenser = (name: string) =>
  /\bempty\b/i.test(name) && /dispenser|jug|jar/i.test(name);
type JarMode = "swap" | "return_later" | "permanent";
const JAR_MODE_LABEL: Record<JarMode, string> = {
  swap: "Dispenser Water — empty handed in",
  return_later: "Dispenser Water — empty owed",
  permanent: "Jug + Water — jug bought",
};
// A product that comes in a jug, with its jug type's prices (jug_products).
type JugProduct = {
  product_id: string;
  container_type_id: string;
  container_name: string;
  per_unit: number;
  jar_price: number | null;
  with_jar_price: number | null;
  // The empty-jug product on Costing (e.g. "Dispenser Empty"), whose price is
  // the jug's price (20261103170000).
  jar_product_name?: string | null;
};
// Full detail needed to re-open a still-pending sale in PosDialog for
// editing — a superset of SaleRow's list-view fields.
type EditingSaleData = {
  id: string;
  invoice_number: string;
  sale_date: string;
  customer_id: string | null;
  customer_name: string | null;
  customer_phone: string | null;
  customer_address: string | null;
  discount: number;
  vat: number;
  is_pr: boolean;
  sales_person: string | null;
  sales_rep_id: string | null;
  remarks: string | null;
  pending_payments: { amount: number; method: PaymentMethod }[] | null;
  amount_paid: number;
  payment_method: PaymentMethod;
  // Each line keeps its dispenser type through an edit (2026-11-12).
  items: { product_id: string; quantity: number; unit_price: number; jar_mode?: JarMode | null }[];
};

const saleStatusBadge = (s: string): "default" | "secondary" | "outline" | "destructive" =>
  s === "posted" ? "secondary" : s === "rejected" || s === "cancelled" ? "destructive" : "outline";

// What the customer bought: each product and how many, added up across the
// sales of a grouped row.
function ItemsBought({ sales }: { sales: SaleRow[] }) {
  const byName = new Map<string, { qty: number; unit: string }>();
  for (const s of sales)
    for (const it of s.sale_items ?? []) {
      const name = saleLineName(it.products?.name, it.jar_mode);
      const r = byName.get(name) ?? { qty: 0, unit: it.products?.unit ?? "" };
      r.qty += Number(it.quantity);
      byName.set(name, r);
    }
  if (byName.size === 0) return <span className="text-muted-foreground">—</span>;
  return (
    <div className="space-y-0.5 text-sm">
      {[...byName.entries()].map(([name, r]) => (
        <div key={name} className="whitespace-nowrap">
          {name} <span className="text-muted-foreground">×</span>{" "}
          <span className="font-medium">{num(r.qty)}</span>{" "}
          <span className="text-xs text-muted-foreground">{r.unit}</span>
        </div>
      ))}
    </div>
  );
}

function SalesPage() {
  const { data: factoryId } = useFactoryId();
  // The same page is Retail → POS and Warehouse → Orders; the menu it was
  // opened from (as for the tab bar) decides which sales it lists.
  const openedFrom = useRouterState({ select: (st) => st.location.state?.section });
  const warehouseView = openedFrom === "Warehouse";
  const settings = useFactorySettings(factoryId);
  const qc = useQueryClient();
  // Other users' approvals, payments and advances move a customer's account —
  // keep every open account view current without a manual refresh.
  useRealtimeInvalidate(
    ["customer_account_transactions", "sales", "payments_received"],
    [["sales-list"], ["customer-account"], ["customer-sales-full"], ["customer-payments-full"]],
  );
  const { canWrite, canApprove, canReject, canCancel, canDelete, canEdit, canSeeMoney } =
    usePermissions();
  const write = canWrite("sales");
  // The shop's staff take money at the till (PosDialog's retailMode), so on
  // POS they also see what is paid and owed and receive a payment that was
  // not taken at the sale (record_payment, 20261030110000).
  const shopMoney = canSeeMoney || (!warehouseView && write);
  const approve = canApprove("sales");
  const reject = canReject("sales");
  const cancel = canCancel("sales");
  const canRequestDelete = canDelete("sales");
  // Editing only makes sense while nothing has taken effect yet — see
  // edit_sale()'s own guard. The next approve_sale() call reviews whatever
  // the sale looks like at that point, which is the "approval" an edit is
  // subject to; there's no separate edit-approval step.
  const canEditSale = canEdit("sales");
  // Mirrors approve_sale()/reject_sale()'s own self-approval exception --
  // an admin (super_admin) can approve/reject a sale even if they're the
  // one who recorded it; every other approver role still can't.
  const isSuperAdmin = useIsSuperAdmin().data ?? false;
  const [posOpen, setPosOpen] = useState(false);
  const [presetCustomerId, setPresetCustomerId] = useState<string | undefined>(undefined);
  const [advanceOpen, setAdvanceOpen] = useState(false);
  const [payTarget, setPayTarget] = useState<SaleRow | null>(null);
  const [historyTarget, setHistoryTarget] = useState<{ id: string; name: string } | null>(null);
  // Accounts' discount per product on a shop sale (adjust_sale_lines).
  const canDiscountSale = canWrite("payments") || canWrite("debts");
  const [discounting, setDiscounting] = useState<{ id: string; invoice_number: string } | null>(
    null,
  );
  const [approveTarget, setApproveTarget] = useState<SaleRow | null>(null);
  const [rejectTarget, setRejectTarget] = useState<SaleRow | null>(null);
  const [cancelTarget, setCancelTarget] = useState<SaleRow | null>(null);
  const [deleteTarget, setDeleteTarget] = useState<SaleRow | null>(null);
  const [editOpen, setEditOpen] = useState(false);
  const [editingSale, setEditingSale] = useState<EditingSaleData | null>(null);
  const [loadingEditId, setLoadingEditId] = useState<string | null>(null);
  // Customers whose invoices are opened under their summary row.
  const [openGroups, setOpenGroups] = useState<Set<string>>(new Set());

  const currentUser = useQuery({
    queryKey: ["current-user-id"],
    queryFn: async () => (await supabase.auth.getUser()).data.user?.id ?? null,
    staleTime: Infinity,
  });

  // POS (Retail) shows the Retail Shop's sales only (user, 2026-10-29) -- the
  // shop is the outlet (sales_reps kind 'outlet') whose stock it sells from.
  // Warehouse → Orders shows the Warehouse's own sales and postings (no
  // marketer or outlet): never the shop's.
  const outlets = useQuery({
    queryKey: ["pos-outlets", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("sales_reps")
        .select("id,status")
        .eq("factory_id", factoryId!)
        .eq("kind", "outlet");
      if (error) throw error;
      return (data ?? []) as { id: string; status: string }[];
    },
  });
  // New Sale here sells from the shop, as on the Retail Outlet page.
  const shopId = (outlets.data?.find((o) => o.status === "active") ?? outlets.data?.[0])?.id;

  // Retail POS has no Delete: a customer handing a product back uses Return
  // (the Retail Outlet page's Return Product), in both factories.
  const [returning, setReturning] = useState(false);
  const returnProducts = useQuery({
    queryKey: ["pos-return-products", shopId],
    enabled: returning && !!shopId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("rep_stock")
        .select("product_id,products(name,unit,unit_price)")
        .eq("sales_rep_id", shopId!);
      if (error) throw error;
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      return ((data ?? []) as any[])
        .filter((r) => r.products)
        .map((r) => ({
          id: r.product_id as string,
          name: r.products.name as string,
          unit: r.products.unit as string,
          price: Number(r.products.unit_price ?? 0),
        }));
    },
  });

  const sales = useQuery({
    queryKey: ["sales-list", factoryId, warehouseView ? "warehouse" : "pos"],
    enabled: !!factoryId && (warehouseView || outlets.isSuccess),
    queryFn: async () => {
      // POS: the shop's sales come from retail_pos_sales (20261203110000), so
      // the Retail Shop staff see them even without read access to every sale.
      if (!warehouseView) {
        // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC not in generated types yet
        const { data, error } = await (supabase.rpc as any)("retail_pos_sales", {
          p_factory: factoryId,
          p_limit: 200,
        });
        // Until that SQL is run on the live database the function is
        // missing: fall back to reading the shop's sales directly.
        if (!missingFn(error)) {
          if (error) throw error;
          return (data ?? []) as SaleRow[];
        }
      }
      let query = supabase
        .from("sales")
        .select(
          "id,invoice_number,sale_date,customer_id,customer_name,grand_total,amount_paid,balance,credit_applied,payment_method,created_at,is_pr,status,created_by,rejected_reason,sales_person,is_warehouse_posting,sale_items(quantity,jar_mode,products(name,unit))",
        )
        .eq("factory_id", factoryId!)
        // Super admins can also read soft-deleted sales (Admin → Deleted
        // Sales); they don't belong in the live list.
        .is("deleted_at", null);
      if (warehouseView) query = query.is("sales_rep_id", null);
      else {
        const outletIds = (outlets.data ?? []).map((o) => o.id);
        if (outletIds.length === 0) return [] as SaleRow[];
        query = query.in("sales_rep_id", outletIds);
      }
      const { data, error } = await query.order("created_at", { ascending: false }).limit(200);
      if (error) throw error;
      return (data ?? []) as unknown as SaleRow[];
    },
  });
  const [q, setQ] = useState("");
  const filteredSales = (sales.data ?? []).filter((s) => {
    const query = q.trim().toLowerCase();
    if (!query) return true;
    return (
      s.invoice_number.toLowerCase().includes(query) ||
      (s.customer_name ?? "").toLowerCase().includes(query) ||
      (s.sales_person ?? "").toLowerCase().includes(query) ||
      (s.sale_items ?? []).some((it) =>
        saleLineName(it.products?.name, it.jar_mode).toLowerCase().includes(query),
      )
    );
  });

  // Print: the slim 80mm slip on the shop's POS printer, as the Warehouse
  // receipt; PDF: the A4 receipt to keep or send.
  const openInvoice = (saleId: string, action: "download" | "print", copies = 1) =>
    action === "print"
      ? printShopSaleSlips(saleId, settings.data, copies)
      : printSaleInvoice(saleId, settings.data, "download");

  // Loads the full detail (including line items) a still-pending sale needs
  // to reopen in PosDialog for editing — the list row above only carries the
  // summary fields.
  const openEditSale = async (saleId: string) => {
    setLoadingEditId(saleId);
    const { data, error } = await supabase
      .from("sales")
      .select(
        "id,invoice_number,sale_date,customer_id,customer_name,customer_phone,customer_address,discount,vat,is_pr,sales_person,sales_rep_id,remarks,pending_payments,amount_paid,payment_method,sale_items(product_id,quantity,unit_price,jar_mode)",
      )
      .eq("id", saleId)
      .single();
    setLoadingEditId(null);
    if (error) {
      toast.error(error.message);
      return;
    }
    const s = data as any;
    setEditingSale({
      id: s.id,
      invoice_number: s.invoice_number,
      sale_date: s.sale_date,
      customer_id: s.customer_id,
      customer_name: s.customer_name,
      customer_phone: s.customer_phone,
      customer_address: s.customer_address,
      discount: Number(s.discount),
      vat: Number(s.vat),
      is_pr: s.is_pr,
      sales_person: s.sales_person,
      sales_rep_id: s.sales_rep_id,
      remarks: s.remarks,
      pending_payments: s.pending_payments,
      amount_paid: Number(s.amount_paid),
      payment_method: s.payment_method,
      items: (s.sale_items ?? []).map((it: any) => ({
        product_id: it.product_id,
        quantity: Number(it.quantity),
        unit_price: Number(it.unit_price),
        jar_mode: it.jar_mode ?? null,
      })),
    });
    setEditOpen(true);
  };

  // One key per payment: a double-click sends the same key twice and the
  // server replays the first result instead of recording it again.
  const [payKey, setPayKey] = useState(() => crypto.randomUUID());
  const pay = useMutation({
    mutationFn: async (input: {
      sale: SaleRow;
      payments: { amount: number; method: PaymentMethod }[];
      remarks: string;
      date: string;
    }) => {
      input.payments.forEach((p) => requireMethod(p.method));
      const { data, error } = await supabase.rpc("record_payment", {
        payload: {
          factory_id: factoryId,
          customer_id: input.sale.customer_id,
          sale_id: input.sale.id,
          payments: input.payments,
          remarks: input.remarks,
          payment_date: input.date || undefined,
          idempotency_key: payKey,
        } as any,
      });
      if (error) throw error;
      return { res: data as any, input };
    },
    onSuccess: ({ res }) => {
      setPayKey(crypto.randomUUID());
      if (res.duplicate) return;
      const lines: { receipt_number: string; amount: number; payment_method: string }[] =
        res.payments;
      toast.success(
        lines.length > 1
          ? `${lines.length} receipts recorded`
          : `Receipt ${lines[0].receipt_number}`,
      );
      qc.invalidateQueries({ queryKey: ["sales-list"] });
      qc.invalidateQueries({ queryKey: ["customer-account"] });
      qc.invalidateQueries({ queryKey: ["customer-sales-full"] });
      qc.invalidateQueries({ queryKey: ["customer-payments-full"] });
      qc.invalidateQueries({ queryKey: ["customers"] });
      setPayTarget(null);
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const invalidateAfterApproval = () => {
    qc.invalidateQueries({ queryKey: ["sales-list"] });
    qc.invalidateQueries({ queryKey: ["customer-account"] });
    qc.invalidateQueries({ queryKey: ["customer-sales-full"] });
    qc.invalidateQueries({ queryKey: ["customer-payments-full"] });
    qc.invalidateQueries({ queryKey: ["customers"] });
    // approve_sale is what actually decrements stock -- keep the rest of
    // the app's stock-derived views in sync, same as a normal sale used to.
    qc.invalidateQueries({ queryKey: ["finished-goods"] });
    qc.invalidateQueries({ queryKey: ["products-active"] });
    qc.invalidateQueries({ queryKey: ["products-for-production"] });
  };

  const approveSale = useMutation({
    mutationFn: async (input: { sale: SaleRow; comment: string }) => {
      const { error } = await supabase.rpc("approve_sale", {
        p_id: input.sale.id,
        p_comment: input.comment || undefined,
      });
      if (error) throw error;
      return input;
    },
    onSuccess: ({ sale }) => {
      toast.success(`Sale ${sale.invoice_number} approved and posted`);
      logAudit({ action: "approve", entity: "sales", entityId: sale.id, factoryId });
      invalidateAfterApproval();
      setApproveTarget(null);
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const rejectSale = useMutation({
    mutationFn: async (input: { sale: SaleRow; reason: string }) => {
      const { error } = await supabase.rpc("reject_sale", {
        p_id: input.sale.id,
        p_reason: input.reason,
      });
      if (error) throw error;
      return input;
    },
    onSuccess: ({ sale }) => {
      toast.success(`Sale ${sale.invoice_number} rejected`);
      logAudit({ action: "reject", entity: "sales", entityId: sale.id, factoryId });
      qc.invalidateQueries({ queryKey: ["sales-list"] });
      qc.invalidateQueries({ queryKey: ["customer-account"] });
      qc.invalidateQueries({ queryKey: ["customer-sales-full"] });
      qc.invalidateQueries({ queryKey: ["customer-payments-full"] });
      setRejectTarget(null);
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const cancelSale = useMutation({
    mutationFn: async (sale: SaleRow) => {
      const { error } = await supabase.rpc("cancel_sale", { p_id: sale.id });
      if (error) throw error;
      return sale;
    },
    onSuccess: (sale) => {
      toast.success(`Sale ${sale.invoice_number} cancelled`);
      logAudit({ action: "cancel", entity: "sales", entityId: sale.id, factoryId });
      qc.invalidateQueries({ queryKey: ["sales-list"] });
      qc.invalidateQueries({ queryKey: ["customer-account"] });
      qc.invalidateQueries({ queryKey: ["customer-sales-full"] });
      qc.invalidateQueries({ queryKey: ["customer-payments-full"] });
      setCancelTarget(null);
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const deleteSale = useMutation({
    mutationFn: async ({ sale, reason }: { sale: SaleRow; reason: string }) => {
      await requestDelete("sales", sale.id, reason);
    },
    onSuccess: () => {
      toast.success("Deletion requested — pending admin approval");
      setDeleteTarget(null);
      qc.invalidateQueries({ queryKey: ["sales-list"] });
      qc.invalidateQueries({ queryKey: ["customer-account"] });
      qc.invalidateQueries({ queryKey: ["customer-sales-full"] });
      qc.invalidateQueries({ queryKey: ["customer-payments-full"] });
    },
    onError: (e: Error) => toast.error(e.message),
  });

  // One invoice's row: as the list always showed it. Inside a customer's
  // group (nested) it is indented under the customer's summary row.
  const saleRow = (s: SaleRow, nested = false) => {
    const status = salePaymentStatus(s);
    const isSelf = s.created_by === currentUser.data && !isSuperAdmin;
    // Every transaction gets a delete button for anyone holding
    // sales:delete — admin or not, any status. It only requests
    // the deletion (with a required reason); nothing is actually
    // removed until an admin approves it (request_delete /
    // approve_delete), and approve_delete() already knows how to
    // reverse a posted sale's stock/debt/customer effects, so
    // there's no status this could leave in a bad state.
    const canDeleteRow = canRequestDelete;
    return (
      <TableRow key={s.id} className={nested ? "bg-muted/30" : undefined}>
        <TableCell className={`font-mono text-xs ${nested ? "pl-8" : ""}`}>
          {s.invoice_number}
        </TableCell>
        <TableCell className="whitespace-nowrap">
          {new Date(s.created_at).toLocaleString()}
          {/* sale_date is a business/backdating field, separate
                from when the record was actually entered — flag it
                only when it doesn't match, instead of always
                showing two dates for the common case. */}
          {s.sale_date !== new Date(s.created_at).toLocaleDateString("en-CA") && (
            <div className="text-xs text-muted-foreground">Recorded for {s.sale_date}</div>
          )}
        </TableCell>
        <TableCell>
          {s.customer_id && canSeeMoney ? (
            <button
              type="button"
              className="text-left font-medium text-primary hover:underline"
              title="View this customer's products & transactions"
              onClick={() =>
                setHistoryTarget({
                  id: s.customer_id!,
                  name: s.customer_name ?? "Customer",
                })
              }
            >
              {s.customer_name ?? "Customer"}
            </button>
          ) : (
            (s.customer_name ?? "Walk-in")
          )}
        </TableCell>
        <TableCell>
          <ItemsBought sales={[s]} />
        </TableCell>
        <TableCell className="text-right">{money(Number(s.grand_total))}</TableCell>
        {shopMoney && (
          <>
            <TableCell className="text-right">{money(Number(s.amount_paid))}</TableCell>
            <TableCell className="text-right">
              <span className={Number(s.balance) > 0 ? "text-destructive font-medium" : ""}>
                {money(Number(s.balance))}
              </span>
            </TableCell>
            <TableCell>
              <Badge variant={status.variant} className={s.is_pr ? "text-warning" : "capitalize"}>
                {status.label}
              </Badge>
            </TableCell>
          </>
        )}
        <TableCell>
          <Badge variant={saleStatusBadge(s.status)} className="capitalize">
            {s.status.replace(/_/g, " ")}
          </Badge>
          {s.status === "rejected" && s.rejected_reason && (
            <div
              className="mt-1 max-w-[160px] truncate text-xs text-muted-foreground"
              title={s.rejected_reason}
            >
              {s.rejected_reason}
            </div>
          )}
        </TableCell>
        <TableCell>
          <div className="flex justify-end gap-1">
            {s.status === "pending_approval" && s.is_warehouse_posting && (
              <span
                className="self-center whitespace-nowrap text-xs text-muted-foreground"
                title="Posted from the Warehouse — Accounts confirms it and prints the receipt"
              >
                Accounts to confirm
              </span>
            )}
            {s.status === "pending_approval" && !s.is_warehouse_posting && approve && !isSelf && (
              <Button
                variant="ghost"
                size="icon"
                title="Approve & post"
                onClick={() => setApproveTarget(s)}
              >
                <Check className="h-4 w-4 text-success" />
              </Button>
            )}
            {s.status === "pending_approval" && !s.is_warehouse_posting && reject && !isSelf && (
              <Button variant="ghost" size="icon" title="Reject" onClick={() => setRejectTarget(s)}>
                <X className="h-4 w-4 text-destructive" />
              </Button>
            )}
            {s.status === "pending_approval" && cancel && (
              <Button variant="ghost" size="icon" title="Cancel" onClick={() => setCancelTarget(s)}>
                <Ban className="h-4 w-4 text-muted-foreground" />
              </Button>
            )}
            {shopMoney && s.status === "posted" && Number(s.balance) > 0 && (
              <Button variant="outline" size="sm" className="gap-1" onClick={() => setPayTarget(s)}>
                <HandCoins className="h-4 w-4" /> Receive
              </Button>
            )}
            {write && s.customer_id && (
              <Button
                variant="ghost"
                size="icon"
                title={`Add products to ${s.customer_name ?? "this customer"}'s account`}
                onClick={() => {
                  setPresetCustomerId(s.customer_id!);
                  setPosOpen(true);
                }}
              >
                <ShoppingCart className="h-4 w-4" />
              </Button>
            )}
            {canSeeMoney && s.customer_id && (
              <Button
                variant="ghost"
                size="sm"
                className="gap-1"
                onClick={() =>
                  setHistoryTarget({
                    id: s.customer_id!,
                    name: s.customer_name ?? "Customer",
                  })
                }
              >
                <History className="h-4 w-4" /> History
              </Button>
            )}
            {/* A discount per product on a posted shop sale (user, 2026-11-04). */}
            {canDiscountSale && s.status === "posted" && (
              <Button
                variant="ghost"
                size="icon"
                title="Discount / surcharge per product"
                onClick={() => setDiscounting({ id: s.id, invoice_number: s.invoice_number })}
              >
                <Percent className="h-4 w-4" />
              </Button>
            )}
            <PrintCopiesButton
              title="Print receipt"
              onPrint={(copies) => openInvoice(s.id, "print", copies)}
            />
            <Button
              variant="ghost"
              size="sm"
              className="gap-1"
              onClick={() => openInvoice(s.id, "download")}
            >
              <FileDown className="h-4 w-4" /> PDF
            </Button>
            {s.status === "pending_approval" && canEditSale && (
              <Button
                variant="ghost"
                size="icon"
                title="Edit"
                disabled={loadingEditId === s.id}
                onClick={() => openEditSale(s.id)}
              >
                <Pencil className="h-4 w-4" />
              </Button>
            )}
            {!warehouseView && write && shopId && s.status === "posted" && (
              <Button
                variant="outline"
                size="sm"
                className="gap-1"
                title="Customer returned a product"
                onClick={() => setReturning(true)}
              >
                <Undo2 className="h-4 w-4" /> Return
              </Button>
            )}
            {canDeleteRow && warehouseView && (
              <Button
                variant="ghost"
                size="icon"
                title="Request deletion"
                onClick={() => setDeleteTarget(s)}
              >
                <Trash2 className="h-4 w-4 text-destructive" />
              </Button>
            )}
          </div>
        </TableCell>
      </TableRow>
    );
  };

  // One row per customer (user, 2026-10-29: "transactions of the same
  // customer should not show multiple times; all are in the history"): the
  // customer's invoices in this list added up -- count, total, paid, balance,
  // the latest time -- with History, a combined Print / PDF and the cart.
  // Clicking the row opens their invoices underneath, each with its own
  // actions (Receive, Edit, Delete...). Walk-ins (no customer) stay one row
  // per sale, as before.
  type SaleGroup = { key: string; sales: SaleRow[] };
  const groups: SaleGroup[] = [];
  {
    const byKey = new Map<string, SaleGroup>();
    for (const s of filteredSales) {
      const key = s.customer_id ? `c:${s.customer_id}` : `s:${s.id}`;
      let g = byKey.get(key);
      if (!g) {
        g = { key, sales: [] };
        byKey.set(key, g);
        groups.push(g);
      }
      g.sales.push(s);
    }
  }

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="text-2xl font-semibold tracking-tight">
            {warehouseView ? "Orders" : "POS"}
          </h1>
          <p className="text-sm text-muted-foreground">
            {warehouseView
              ? "The Warehouse's sales and postings to customers. The Retail Shop's sales are on Retail → POS."
              : "The Retail Shop's sales. Warehouse postings and marketers' sales are on their own pages."}
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          {/* Not in the Retail Shop (user decision 2026-10-30): advances are
              taken on Warehouse Orders only. */}
          {write && canSeeMoney && warehouseView && (
            <Button variant="outline" className="gap-2" onClick={() => setAdvanceOpen(true)}>
              <PiggyBank className="h-4 w-4" /> Record Advance Payment
            </Button>
          )}
          {write && (
            <Dialog
              open={posOpen}
              onOpenChange={(v) => {
                setPosOpen(v);
                if (!v) setPresetCustomerId(undefined);
              }}
            >
              {/* On POS a sale always sells from the shop's stock: wait until
                  the shop is known, or the sale would go out as a direct
                  Warehouse sale and the shop's stock would not go down. */}
              <DialogTrigger asChild>
                <Button
                  className="gap-2"
                  disabled={!warehouseView && !shopId}
                  title={
                    !warehouseView && !shopId
                      ? outlets.isLoading
                        ? "Loading the shop…"
                        : "No Retail Shop set up"
                      : undefined
                  }
                  onClick={() => setPresetCustomerId(undefined)}
                >
                  <Plus className="h-4 w-4" /> New Sale
                </Button>
              </DialogTrigger>
              {posOpen && factoryId && (
                <PosDialog
                  factoryId={factoryId}
                  presetCustomerId={presetCustomerId}
                  presetSalesRepId={warehouseView ? undefined : shopId}
                  onDone={() => {
                    setPosOpen(false);
                    setPresetCustomerId(undefined);
                    qc.invalidateQueries({ queryKey: ["sales-list"] });
                    // The shop's stock went down: Stocks in Retail and the
                    // Transaction Summary show it at once.
                    qc.invalidateQueries({ queryKey: ["outlet-stock"] });
                    qc.invalidateQueries({ queryKey: ["outlet-movements"] });
                    qc.invalidateQueries({ queryKey: ["outlet-sales"] });
                    qc.invalidateQueries({ queryKey: ["retail-summary"] });
                    qc.invalidateQueries({ queryKey: ["customer-account"] });
                    qc.invalidateQueries({ queryKey: ["customer-sales-full"] });
                    qc.invalidateQueries({ queryKey: ["customer-payments-full"] });
                    // A sale decrements products.current_stock — make sure the
                    // Finished Goods / Warehouse page picks that up even if it's
                    // already mounted elsewhere, instead of relying only on
                    // realtime or a fresh navigation.
                    qc.invalidateQueries({ queryKey: ["finished-goods"] });
                    qc.invalidateQueries({ queryKey: ["products-active"] });
                    qc.invalidateQueries({ queryKey: ["products-for-production"] });
                  }}
                />
              )}
            </Dialog>
          )}
        </div>
      </div>

      <Card className="rounded-2xl">
        <CardHeader className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
          <CardTitle>Recent Sales</CardTitle>
          <div className="flex items-center gap-2">
            <div className="relative">
              <Search className="pointer-events-none absolute left-2.5 top-2.5 h-4 w-4 text-muted-foreground" />
              <Input
                placeholder="Search invoice, customer, product, sales person…"
                className="pl-8 h-9 w-64"
                value={q}
                onChange={(e) => setQ(e.target.value)}
              />
            </div>
            <ReportActions
              size="sm"
              title={warehouseView ? "Orders" : "Retail Shop Sales"}
              fileName={warehouseView ? "warehouse-orders" : "retail-sales"}
              columns={[
                { key: "invoice", label: "Invoice" },
                { key: "when", label: "Date & Time" },
                { key: "customer", label: "Customer" },
                { key: "products", label: "Products" },
                { key: "total", label: "Total" },
                ...(shopMoney
                  ? [
                      { key: "paid", label: "Paid" },
                      { key: "balance", label: "Balance" },
                    ]
                  : []),
                { key: "status", label: "Status" },
              ]}
              rows={filteredSales.map((s) => ({
                invoice: s.invoice_number,
                when: new Date(s.created_at).toLocaleString(),
                customer: s.customer_name ?? "Walk-in",
                products: (s.sale_items ?? [])
                  .map(
                    (it) =>
                      `${saleLineName(it.products?.name, it.jar_mode)} × ${num(Number(it.quantity))}`,
                  )
                  .join(", "),
                total: money(Number(s.grand_total)),
                paid: money(Number(s.amount_paid)),
                balance: money(Number(s.balance)),
                status: s.status.replace(/_/g, " "),
              }))}
              subtitle={q.trim() ? [`Search: ${q.trim()}`] : []}
            />
          </div>
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Invoice</TableHead>
                <TableHead>Date &amp; Time</TableHead>
                <TableHead>Customer</TableHead>
                <TableHead>Products</TableHead>
                <TableHead className="text-right">Total</TableHead>
                {shopMoney && (
                  <>
                    <TableHead className="text-right">Paid</TableHead>
                    <TableHead className="text-right">Balance</TableHead>
                    <TableHead>Payment Status</TableHead>
                  </>
                )}
                <TableHead>Approval</TableHead>
                <TableHead></TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {groups.map((g) => {
                if (g.sales.length === 1) return saleRow(g.sales[0]);
                const first = g.sales[0];
                const open = openGroups.has(g.key);
                const sum = (f: "grand_total" | "amount_paid" | "balance") =>
                  g.sales.reduce((t, x) => t + Number(x[f]), 0);
                const total = sum("grand_total");
                const paidSum = sum("amount_paid");
                const balanceSum = sum("balance");
                const pending = g.sales.filter((x) => x.status === "pending_approval").length;
                const statuses = [...new Set(g.sales.map((x) => x.status))];
                return (
                  <Fragment key={g.key}>
                    <TableRow
                      className="cursor-pointer"
                      onClick={() =>
                        setOpenGroups((prev) => {
                          const next = new Set(prev);
                          if (next.has(g.key)) next.delete(g.key);
                          else next.add(g.key);
                          return next;
                        })
                      }
                    >
                      <TableCell className="whitespace-nowrap text-xs">
                        {open ? (
                          <ChevronDown className="mr-1 inline h-4 w-4" />
                        ) : (
                          <ChevronRight className="mr-1 inline h-4 w-4" />
                        )}
                        {g.sales.length} invoices
                      </TableCell>
                      <TableCell className="whitespace-nowrap">
                        {new Date(first.created_at).toLocaleString()}
                        <div className="text-xs text-muted-foreground">latest</div>
                      </TableCell>
                      <TableCell className="font-medium">
                        {first.customer_name ?? "Customer"}
                      </TableCell>
                      <TableCell>
                        <ItemsBought sales={g.sales} />
                      </TableCell>
                      <TableCell className="text-right">{money(total)}</TableCell>
                      {shopMoney && (
                        <>
                          <TableCell className="text-right">{money(paidSum)}</TableCell>
                          <TableCell className="text-right">
                            <span className={balanceSum > 0 ? "text-destructive font-medium" : ""}>
                              {money(balanceSum)}
                            </span>
                          </TableCell>
                          <TableCell>
                            <Badge
                              variant={
                                balanceSum <= 0
                                  ? "secondary"
                                  : paidSum > 0
                                    ? "outline"
                                    : "destructive"
                              }
                            >
                              {balanceSum <= 0 ? "Paid" : paidSum > 0 ? "Part paid" : "Unpaid"}
                            </Badge>
                          </TableCell>
                        </>
                      )}
                      <TableCell>
                        {statuses.length === 1 ? (
                          <Badge variant={saleStatusBadge(statuses[0])} className="capitalize">
                            {statuses[0].replace(/_/g, " ")}
                          </Badge>
                        ) : (
                          <span className="text-xs text-muted-foreground">
                            {pending ? `${pending} pending` : "Mixed"}
                          </span>
                        )}
                      </TableCell>
                      <TableCell onClick={(e) => e.stopPropagation()}>
                        <div className="flex justify-end gap-1">
                          {write && first.customer_id && (
                            <Button
                              variant="ghost"
                              size="icon"
                              title={`Add products to ${first.customer_name ?? "this customer"}'s account`}
                              onClick={() => {
                                setPresetCustomerId(first.customer_id!);
                                setPosOpen(true);
                              }}
                            >
                              <ShoppingCart className="h-4 w-4" />
                            </Button>
                          )}
                          {canSeeMoney && first.customer_id && (
                            <Button
                              variant="ghost"
                              size="sm"
                              className="gap-1"
                              onClick={() =>
                                setHistoryTarget({
                                  id: first.customer_id!,
                                  name: first.customer_name ?? "Customer",
                                })
                              }
                            >
                              <History className="h-4 w-4" /> History
                            </Button>
                          )}
                          <PrintCopiesButton
                            title="One receipt for all of these"
                            onPrint={(copies) =>
                              printShopSaleSlips(
                                g.sales.map((x) => x.id),
                                settings.data,
                                copies,
                              )
                            }
                          />
                          <Button
                            variant="ghost"
                            size="sm"
                            className="gap-1"
                            title="One invoice for all of these"
                            onClick={() =>
                              printSaleInvoice(
                                g.sales.map((x) => x.id),
                                settings.data,
                                "download",
                              )
                            }
                          >
                            <FileDown className="h-4 w-4" /> PDF
                          </Button>
                        </div>
                      </TableCell>
                    </TableRow>
                    {open && g.sales.map((x) => saleRow(x, true))}
                  </Fragment>
                );
              })}
              {filteredSales.length === 0 && (
                <TableRow>
                  <TableCell colSpan={11} className="text-center text-muted-foreground py-8">
                    {sales.isError
                      ? `Could not load sales: ${(sales.error as Error)?.message ?? "unknown error"}`
                      : sales.isLoading
                        ? "Loading…"
                        : q.trim()
                          ? "No sales match your search."
                          : "No sales yet."}
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Dialog open={!!payTarget} onOpenChange={(v) => !v && setPayTarget(null)}>
        {payTarget && (
          <PayDialog
            sale={payTarget}
            saving={pay.isPending}
            canBackdate={warehouseView}
            onSubmit={(payments, remarks, date) =>
              pay.mutate({ sale: payTarget, payments, remarks, date })
            }
          />
        )}
      </Dialog>

      <Dialog open={!!discounting} onOpenChange={(v) => !v && setDiscounting(null)}>
        {discounting && (
          <SaleAdjustDialog
            sale={discounting}
            currency={settings.data?.currency ?? "NGN"}
            onDone={() => {
              setDiscounting(null);
              qc.invalidateQueries({ queryKey: ["sales-list"] });
            }}
          />
        )}
      </Dialog>
      <Dialog open={!!historyTarget} onOpenChange={(v) => !v && setHistoryTarget(null)}>
        {historyTarget && (
          <CustomerAccountDialog customerId={historyTarget.id} customerName={historyTarget.name} />
        )}
      </Dialog>

      <Dialog open={!!approveTarget} onOpenChange={(v) => !v && setApproveTarget(null)}>
        {approveTarget && (
          <ApproveSaleDialog
            sale={approveTarget}
            saving={approveSale.isPending}
            onSubmit={(comment) => approveSale.mutate({ sale: approveTarget, comment })}
          />
        )}
      </Dialog>
      <Dialog open={!!rejectTarget} onOpenChange={(v) => !v && setRejectTarget(null)}>
        {rejectTarget && (
          <RejectSaleDialog
            sale={rejectTarget}
            saving={rejectSale.isPending}
            onSubmit={(reason) => rejectSale.mutate({ sale: rejectTarget, reason })}
          />
        )}
      </Dialog>
      <Dialog open={!!cancelTarget} onOpenChange={(v) => !v && setCancelTarget(null)}>
        {cancelTarget && (
          <CancelSaleDialog
            sale={cancelTarget}
            saving={cancelSale.isPending}
            onConfirm={() => cancelSale.mutate(cancelTarget)}
          />
        )}
      </Dialog>

      {shopId && (
        <Dialog open={returning} onOpenChange={setReturning}>
          {returning && (
            <ShopProductReturnDialog
              outletId={shopId}
              outletName="the shop"
              products={returnProducts.data ?? []}
              onDone={() => {
                setReturning(false);
                qc.invalidateQueries({ queryKey: ["sales-list"] });
              }}
            />
          )}
        </Dialog>
      )}
      <RequestDeleteDialog
        open={!!deleteTarget}
        onOpenChange={(v) => !v && setDeleteTarget(null)}
        isPending={deleteSale.isPending}
        title={
          deleteTarget
            ? `Request deletion — ${deleteTarget.invoice_number}${
                deleteTarget.status === "posted"
                  ? " (posted — approval reverses its stock and restores any advance it used; the reversal is recorded on the customer account)"
                  : ""
              }`
            : "Request deletion"
        }
        onConfirm={(reason) => deleteTarget && deleteSale.mutate({ sale: deleteTarget, reason })}
      />

      <Dialog open={advanceOpen} onOpenChange={setAdvanceOpen}>
        {advanceOpen && factoryId && (
          <AdvancePaymentDialog
            factoryId={factoryId}
            onDone={() => {
              setAdvanceOpen(false);
              qc.invalidateQueries({ queryKey: ["customers"] });
              qc.invalidateQueries({ queryKey: ["customer-account"] });
            }}
          />
        )}
      </Dialog>

      <Dialog
        open={editOpen}
        onOpenChange={(v) => {
          setEditOpen(v);
          if (!v) setEditingSale(null);
        }}
      >
        {editOpen && editingSale && factoryId && (
          <PosDialog
            factoryId={factoryId}
            editingSale={editingSale}
            onDone={() => {
              setEditOpen(false);
              setEditingSale(null);
              qc.invalidateQueries({ queryKey: ["sales-list"] });
              qc.invalidateQueries({ queryKey: ["customer-account"] });
              qc.invalidateQueries({ queryKey: ["customer-sales-full"] });
              qc.invalidateQueries({ queryKey: ["customer-payments-full"] });
            }}
          />
        )}
      </Dialog>
    </div>
  );
}

type PaymentLine = { amount: number; method: PaymentMethod };

// Shared by the New Sale checkout and Receive Payment dialogs — one row per
// method so a customer paying part cash, part transfer can be recorded in a
// single transaction instead of forcing everything onto one payment_method.
function PaymentLinesEditor({
  payments,
  onChange,
  methods,
}: {
  payments: PaymentLine[];
  onChange: (payments: PaymentLine[]) => void;
  methods: PaymentMethod[];
}) {
  const update = (i: number, patch: Partial<PaymentLine>) =>
    onChange(payments.map((p, idx) => (idx === i ? { ...p, ...patch } : p)));
  const remove = (i: number) => onChange(payments.filter((_, idx) => idx !== i));
  const startMethod = useStartMethod<PaymentMethod>("cash");
  const add = () => onChange([...payments, { amount: 0, method: startMethod }]);

  return (
    <div className="space-y-2">
      {payments.map((p, i) => (
        <div key={i} className="flex items-center gap-2">
          <MoneyInput
            value={p.amount}
            onChange={(v) => update(i, { amount: v })}
            className="flex-1"
          />
          <Select value={p.method} onValueChange={(v) => update(i, { method: v as PaymentMethod })}>
            <SelectTrigger className="w-32 shrink-0">
              <SelectValue placeholder="Choose…" />
            </SelectTrigger>
            <SelectContent>
              {methods.map((m) => (
                <SelectItem key={m} value={m} className="capitalize">
                  {m}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
          {payments.length > 1 && (
            <Button
              type="button"
              variant="ghost"
              size="icon"
              className="shrink-0"
              onClick={() => remove(i)}
            >
              <Trash2 className="h-4 w-4" />
            </Button>
          )}
        </div>
      ))}
      <Button type="button" variant="outline" size="sm" className="gap-1.5" onClick={add}>
        <Plus className="h-3.5 w-3.5" /> Add payment method
      </Button>
    </div>
  );
}

const PAY_DIALOG_METHODS: PaymentMethod[] = ["cash", "transfer", "pos", "card", "cheque"];

const METHOD_LABEL: Partial<Record<PaymentMethod, string>> = {
  cash: "Cash",
  transfer: "Transfer",
  pos: "POS",
  card: "Card",
  cheque: "Cheque",
};

// What is still to be shared out between the methods (minus = too much).
const leftToPay = (total: number, payments: PaymentLine[]) =>
  Math.round((total - payments.reduce((t, p) => t + (p.amount || 0), 0)) * 100) / 100;

// Lugbe Retail Shop (user, 2026-12-08): the day's sales are entered together
// at the close of business, and were paid part cash, part POS, part transfer.
// One amount box per method; together they must make the sale's total.
function PaymentSplitBoxes({
  total,
  payments,
  onChange,
}: {
  total: number;
  payments: PaymentLine[];
  onChange: (payments: PaymentLine[]) => void;
}) {
  const amountOf = (m: PaymentMethod) =>
    payments.filter((p) => p.method === m).reduce((t, p) => t + (p.amount || 0), 0);
  const set = (m: PaymentMethod, amount: number) =>
    onChange(
      PAY_DIALOG_METHODS.map((x) => ({ method: x, amount: x === m ? amount : amountOf(x) })).filter(
        (p) => p.amount > 0,
      ),
    );
  const left = leftToPay(total, payments);

  return (
    <div className="space-y-2">
      {PAY_DIALOG_METHODS.map((m) => (
        <div key={m} className="flex items-center gap-2">
          <Label htmlFor={`split-${m}`} className="w-20 shrink-0 text-sm font-normal">
            {METHOD_LABEL[m]}
          </Label>
          <MoneyInput
            id={`split-${m}`}
            value={amountOf(m)}
            onChange={(v) => set(m, v)}
            className="flex-1"
          />
          <Button
            type="button"
            variant="outline"
            size="sm"
            className="shrink-0"
            disabled={left <= 0}
            onClick={() => set(m, Math.round((amountOf(m) + left) * 100) / 100)}
          >
            {payments.length ? "The rest" : "All"}
          </Button>
        </div>
      ))}
      {total > 0 && (
        <p className={`text-xs ${left === 0 ? "text-muted-foreground" : "text-destructive"}`}>
          {left === 0
            ? `The payments make up the total, ${money(total)}.`
            : left > 0
              ? `${money(left)} of ${money(total)} still to enter.`
              : `${money(-left)} more than the total, ${money(total)}.`}
        </p>
      )}
    </div>
  );
}

function PayDialog({
  sale,
  onSubmit,
  saving,
  canBackdate,
}: {
  sale: SaleRow;
  onSubmit: (payments: PaymentLine[], remarks: string, date: string) => void;
  saving: boolean;
  // Not at the shop: its money belongs to the cash-up of the day it came in.
  canBackdate: boolean;
}) {
  const startMethod = useStartMethod<PaymentMethod>("cash");
  const [payments, setPayments] = useState<PaymentLine[]>([
    { amount: Number(sale.balance), method: startMethod },
  ]);
  const [remarks, setRemarks] = useState("");
  const [date, setDate] = useState(todayLagos());
  const total = payments.reduce((s, p) => s + (p.amount || 0), 0);
  const balance = Number(sale.balance);
  return (
    <DialogContent>
      <DialogHeader>
        <DialogTitle>Receive Payment</DialogTitle>
      </DialogHeader>
      <div className="space-y-3">
        <div className="rounded-md bg-muted/30 p-3 text-sm">
          <div className="flex justify-between">
            <span>Customer</span>
            <span>{sale.customer_name ?? "Walk-in"}</span>
          </div>
          <div className="flex justify-between">
            <span>Invoice</span>
            <span className="font-mono">{sale.invoice_number}</span>
          </div>
          <div className="flex justify-between">
            <span>Outstanding</span>
            <span className="font-medium">{money(balance)}</span>
          </div>
        </div>
        <div>
          <Label>Payment{payments.length > 1 ? "s" : ""}</Label>
          <PaymentLinesEditor
            payments={payments}
            onChange={setPayments}
            methods={PAY_DIALOG_METHODS}
          />
        </div>
        <div className="flex justify-between text-sm font-medium">
          <span>Total</span>
          <span className={total > balance ? "text-destructive" : ""}>{money(total)}</span>
        </div>
        {canBackdate && (
          <div>
            <Label>Date paid</Label>
            <Input
              type="date"
              max={todayLagos()}
              value={date}
              onChange={(e) => setDate(e.target.value)}
            />
          </div>
        )}
        <div>
          <Label>Remarks</Label>
          <Textarea rows={2} value={remarks} onChange={(e) => setRemarks(e.target.value)} />
        </div>
      </div>
      <DialogFooter>
        <Button
          disabled={
            saving ||
            total <= 0 ||
            total > balance ||
            (canBackdate && (!date || date > todayLagos())) ||
            payments.some((p) => p.amount > 0 && !p.method)
          }
          onClick={() =>
            onSubmit(
              payments.filter((p) => p.amount > 0),
              remarks,
              canBackdate ? date : "",
            )
          }
        >
          {saving ? "Saving…" : "Record & Print Receipt"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

function ApproveSaleDialog({
  sale,
  onSubmit,
  saving,
}: {
  sale: SaleRow;
  onSubmit: (comment: string) => void;
  saving: boolean;
}) {
  const [comment, setComment] = useState("");
  return (
    <DialogContent>
      <DialogHeader>
        <DialogTitle>Approve & Post Sale</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <p className="text-sm text-muted-foreground">
          {sale.invoice_number} · {sale.customer_name ?? "Walk-in"} ·{" "}
          {money(Number(sale.grand_total))}
        </p>
        <p className="text-sm text-muted-foreground">
          This decrements stock, records any payment taken at the register, and — if there's a
          balance — adds it to the customer's account. It can't be undone from here.
        </p>
        <div>
          <Label>Comment (optional)</Label>
          <Textarea rows={2} value={comment} onChange={(e) => setComment(e.target.value)} />
        </div>
        <ApprovalHistory module="sales" entityId={sale.id} />
      </div>
      <DialogFooter>
        <Button disabled={saving} onClick={() => onSubmit(comment)}>
          {saving ? "Approving…" : "Approve & Post"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

function RejectSaleDialog({
  sale,
  onSubmit,
  saving,
}: {
  sale: SaleRow;
  onSubmit: (reason: string) => void;
  saving: boolean;
}) {
  const [reason, setReason] = useState("");
  return (
    <DialogContent>
      <DialogHeader>
        <DialogTitle>Reject Sale</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <p className="text-sm text-muted-foreground">
          {sale.invoice_number} · {sale.customer_name ?? "Walk-in"} ·{" "}
          {money(Number(sale.grand_total))}
        </p>
        <div>
          <Label>Reason</Label>
          <Textarea rows={2} value={reason} onChange={(e) => setReason(e.target.value)} />
        </div>
        <ApprovalHistory module="sales" entityId={sale.id} />
      </div>
      <DialogFooter>
        <Button
          variant="destructive"
          disabled={saving || !reason.trim()}
          onClick={() => onSubmit(reason)}
        >
          {saving ? "Rejecting…" : "Reject"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

function CancelSaleDialog({
  sale,
  onConfirm,
  saving,
}: {
  sale: SaleRow;
  onConfirm: () => void;
  saving: boolean;
}) {
  return (
    <DialogContent>
      <DialogHeader>
        <DialogTitle>Cancel Sale</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <p className="text-sm text-muted-foreground">
          {sale.invoice_number} · {sale.customer_name ?? "Walk-in"} ·{" "}
          {money(Number(sale.grand_total))}
        </p>
        <p className="text-sm text-muted-foreground">
          Nothing has posted to stock or the customer's account yet, so this simply withdraws the
          pending sale.
        </p>
      </div>
      <DialogFooter>
        <Button variant="destructive" disabled={saving} onClick={onConfirm}>
          {saving ? "Cancelling…" : "Cancel Sale"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

// Records money a registered customer pays. The server settles the customer's
// oldest debts first and only the excess becomes advance (record_customer_advance
// -> _customer_receive_money), so this dialog shows that split before saving.
function AdvancePaymentDialog({ factoryId, onDone }: { factoryId: string; onDone: () => void }) {
  const customers = useQuery({
    queryKey: ["customers-brief", factoryId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("customers")
        .select("id,name,phone,address")
        .eq("factory_id", factoryId)
        .is("removed_at", null)
        .order("name");
      if (error) throw error;
      return (data ?? []) as Customer[];
    },
  });

  const [customerId, setCustomerId] = useState("");
  const [amount, setAmount] = useState(0);
  const [method, setMethod] = useState<PaymentMethod>(useStartMethod<PaymentMethod>("cash"));
  const [reference, setReference] = useState("");
  const [remarks, setRemarks] = useState("");
  // One key per opening of this dialog: a double-click or a retry after a
  // dropped connection is recognised by the server and never posts twice.
  const [idempotencyKey] = useState(() => crypto.randomUUID());

  const account = useCustomerAccount(customerId || undefined);
  const availableAdvance = account.data?.summary.available_advance ?? 0;
  const debt = account.data?.summary.outstanding_debt ?? 0;
  const settlesDebt = Math.min(amount, debt);
  const becomesAdvance = Math.max(amount - debt, 0);

  const submit = useMutation({
    mutationFn: async () => {
      if (!customerId) throw new Error("Select a customer");
      if (amount <= 0) throw new Error("Amount must be greater than 0");
      requireMethod(method);
      const { data, error } = await supabase.rpc("record_customer_advance", {
        payload: {
          factory_id: factoryId,
          customer_id: customerId,
          amount,
          payment_method: method,
          reference: reference || null,
          remarks: remarks || null,
          idempotency_key: idempotencyKey,
        } as any,
      });
      if (error) throw error;
      return data as {
        receipt_number: string;
        settled_debt?: number;
        credit_added?: number;
        duplicate?: boolean;
      };
    },
    onSuccess: (data) => {
      const settled = Number(data.settled_debt ?? 0);
      const added = Number(data.credit_added ?? 0);
      const parts = [
        settled > 0 ? `${money(settled)} cleared debt` : null,
        added > 0 ? `${money(added)} added to advance` : null,
      ].filter(Boolean);
      toast.success(
        `${data.duplicate ? "Already recorded" : "Payment recorded"} — receipt ${data.receipt_number}${
          parts.length ? ` (${parts.join(", ")})` : ""
        }`,
      );
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent>
      <DialogHeader>
        <DialogTitle>Record Advance Payment</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <p className="text-sm text-muted-foreground">
          For a customer paying ahead of picking up goods. If they owe money, the oldest debts are
          settled first and only the excess becomes advance to draw on in New Sale.
        </p>
        <div>
          <Label>Customer</Label>
          <Select value={customerId} onValueChange={setCustomerId}>
            <SelectTrigger>
              <SelectValue placeholder="Select a customer…" />
            </SelectTrigger>
            <SelectContent>
              {(customers.data ?? []).map((c) => (
                <SelectItem key={c.id} value={c.id}>
                  {c.name}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
        {customerId && account.data && (
          <div className="grid grid-cols-2 gap-3 rounded-md bg-muted/30 p-3 text-sm">
            <div>
              <span className="block text-muted-foreground">Available Advance</span>
              <span className={availableAdvance > 0 ? "font-medium text-success" : "font-medium"}>
                {money(availableAdvance)}
              </span>
            </div>
            <div>
              <span className="block text-muted-foreground">Outstanding Debt</span>
              <span className={debt > 0 ? "font-medium text-destructive" : "font-medium"}>
                {money(debt)}
              </span>
            </div>
          </div>
        )}
        <div className="grid grid-cols-2 gap-3">
          <div>
            <Label>Amount</Label>
            <MoneyInput value={amount} onChange={setAmount} />
          </div>
          <div>
            <Label>Payment method</Label>
            <Select value={method} onValueChange={(v) => setMethod(v as PaymentMethod)}>
              <SelectTrigger>
                <SelectValue placeholder="Choose…" />
              </SelectTrigger>
              <SelectContent>
                {(["cash", "transfer", "pos", "card", "cheque"] as PaymentMethod[]).map((m) => (
                  <SelectItem key={m} value={m} className="capitalize">
                    {m}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
        </div>
        {customerId && amount > 0 && (
          <div className="space-y-1 rounded-md border p-3 text-sm">
            {debt > 0 && (
              <div className="flex justify-between">
                <span>Clears existing debt</span>
                <span className="text-success">{money(settlesDebt)}</span>
              </div>
            )}
            <div className="flex justify-between">
              <span>Added to advance</span>
              <span className={becomesAdvance > 0 ? "font-medium text-success" : ""}>
                {money(becomesAdvance)}
              </span>
            </div>
            <div className="flex justify-between border-t pt-1 text-xs text-muted-foreground">
              <span>Advance after this payment</span>
              <span>{money(availableAdvance + becomesAdvance)}</span>
            </div>
          </div>
        )}
        <div className="grid grid-cols-2 gap-3">
          <div>
            <Label>Reference (optional)</Label>
            <Input
              value={reference}
              onChange={(e) => setReference(e.target.value)}
              placeholder="Transfer / POS / cheque no."
            />
          </div>
          <div>
            <Label>Date</Label>
            <Input value={new Date().toLocaleDateString()} disabled />
          </div>
        </div>
        <div>
          <Label>Notes (optional)</Label>
          <Textarea rows={2} value={remarks} onChange={(e) => setRemarks(e.target.value)} />
        </div>
      </div>
      <DialogFooter>
        <Button disabled={submit.isPending} onClick={() => submit.mutate()}>
          {submit.isPending ? "Saving…" : "Record Payment"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

// Shown inline once an existing (non-Walk-in) customer is picked in the New
// Sale form: the customer's real account position from the ledger — advance,
// debt, status, recent activity — so nothing has to be looked up separately.
function CustomerAccountPanel({
  customerId,
  customerName,
}: {
  customerId: string;
  customerName: string;
}) {
  const account = useCustomerAccount(customerId);
  const [historyOpen, setHistoryOpen] = useState(false);

  if (customerId === "walkin") return null;
  if (account.isLoading || !account.data) {
    return <p className="text-xs text-muted-foreground">Loading customer account…</p>;
  }

  const { summary, ledger, pendingSales } = account.data;
  const hasHistory = ledger.length > 0 || pendingSales.length > 0;
  const hadAdvance = summary.total_advance_paid > 0 || summary.opening_credit > 0;

  return (
    <div className="space-y-2 rounded-lg border bg-muted/20 p-3 text-sm">
      <div className="flex items-center justify-between gap-2">
        <span className="text-xs font-medium uppercase tracking-wide text-muted-foreground">
          Customer account
        </span>
        <AccountStatusBadge status={summary.account_status} />
      </div>

      <div className="grid grid-cols-2 gap-3">
        <div>
          <span className="block text-xs text-muted-foreground">Available Advance</span>
          <span
            className={`text-base font-semibold ${summary.available_advance > 0 ? "text-success" : ""}`}
          >
            {money(summary.available_advance)}
          </span>
        </div>
        <div>
          <span className="block text-xs text-muted-foreground">Outstanding Debt</span>
          <span
            className={`text-base font-semibold ${summary.outstanding_debt > 0 ? "text-destructive" : ""}`}
          >
            {money(summary.outstanding_debt)}
          </span>
        </div>
      </div>

      {summary.outstanding_debt > 0 && (
        <p className="rounded-md bg-destructive/10 px-2 py-1 text-xs text-destructive">
          {customerName} still owes {money(summary.outstanding_debt)} from earlier sales. This sale
          does not clear it.
        </p>
      )}
      {summary.available_advance === 0 && hadAdvance && summary.outstanding_debt === 0 && (
        <p className="rounded-md bg-warning/15 px-2 py-1 text-xs text-warning">
          Advance exhausted — this customer has no advance left to draw on.
        </p>
      )}
      {pendingSales.length > 0 && (
        <p className="text-xs text-muted-foreground">
          {pendingSales.length} earlier sale{pendingSales.length === 1 ? " is" : "s are"} still
          awaiting approval and not counted above.
        </p>
      )}

      {hasHistory ? (
        <AccountLedgerTable ledger={ledger} pendingSales={pendingSales} compact limit={5} />
      ) : (
        <p className="text-xs text-muted-foreground">No prior transactions with this customer.</p>
      )}

      <div className="flex justify-end">
        <Button
          type="button"
          variant="link"
          size="sm"
          className="h-auto p-0"
          onClick={() => setHistoryOpen(true)}
        >
          View Account History
        </Button>
      </div>
      <Dialog open={historyOpen} onOpenChange={setHistoryOpen}>
        {historyOpen && (
          <CustomerAccountDialog customerId={customerId} customerName={customerName} />
        )}
      </Dialog>
    </div>
  );
}

// Exported so the Warehouse (Finished Goods) page can offer the exact same
// checkout flow -- same create_sale RPC, same stock/customer/debt effects --
// rather than a second, divergent way to record a sale.
export function PosDialog({
  factoryId,
  onDone,
  presetCustomerId,
  presetSalesRepId,
  editingSale,
  defaultDiscountType,
  warehousePosting,
}: {
  factoryId: string;
  onDone: () => void;
  // Warehouse → Post → Distributors: no VAT and no PR on a posting, and the
  // preview is laid out for the slim 80mm POS roll.
  warehousePosting?: boolean;
  // Warehouse → Distributors opens with the per-pack discount selected.
  defaultDiscountType?: "amount" | "percent" | "per_pack";
  // Set from the Retail Outlet page so the sale comes off the outlet's stock
  // instead of defaulting to a direct warehouse sale.
  presetSalesRepId?: string;
  // Set from the Sales table's per-row "add products to account" icon, so
  // the customer is already selected instead of defaulting to Walk-in.
  presetCustomerId?: string;
  // Set from the Sales table's per-row Edit icon (pending sales only) — the
  // whole form pre-fills from this and submits to edit_sale() instead of
  // create_sale().
  editingSale?: EditingSaleData;
}) {
  const settings = useFactorySettings(factoryId);
  const products = useQuery({
    queryKey: ["products-active", factoryId],
    refetchOnMount: "always",
    queryFn: async () => {
      const { data, error } = await supabase
        .from("products")
        .select("id,name,sku,unit,unit_price,current_stock,category_id")
        .eq("factory_id", factoryId)
        .eq("active", true)
        // Don't require a category: some finished products are uncategorized.
        // Finished products only: the empty blown bottles (semi_finished, in
        // pieces) are QC stock, never sold.
        .eq("product_type", "finished")
        .order("name");
      if (error) throw error;
      return (data ?? []) as Product[];
    },
  });
  const categories = useQuery({
    queryKey: ["product-categories", factoryId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("product_categories")
        .select("id,name")
        .eq("factory_id", factoryId)
        .order("name");
      if (error) throw error;
      return (data ?? []) as Category[];
    },
  });
  const customers = useQuery({
    queryKey: ["customers-pos", factoryId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("customers")
        .select("id,name,phone,address,credit_limit")
        .eq("factory_id", factoryId)
        .is("removed_at", null)
        .order("name");
      if (error) throw error;
      return (data ?? []) as Customer[];
    },
  });

  const [cart, setCart] = useState<CartItem[]>([]);
  const [saleDate, setSaleDate] = useState<string>(() => editingSale?.sale_date ?? todayLagos());
  const [customerId, setCustomerId] = useState<string>(
    editingSale?.customer_id ?? presetCustomerId ?? "walkin",
  );
  const [customerName, setCustomerName] = useState(editingSale?.customer_name ?? "");
  const [customerPhone, setCustomerPhone] = useState(editingSale?.customer_phone ?? "");
  const [customerAddress, setCustomerAddress] = useState(editingSale?.customer_address ?? "");

  // customers-brief loads async, so the preset id above may resolve before
  // its name/phone/address are known — fill those in as soon as the list
  // (or a still-loading customer within it) is available.
  useEffect(() => {
    if (!presetCustomerId) return;
    const c = customers.data?.find((x) => x.id === presetCustomerId);
    if (c) {
      setCustomerName(c.name);
      setCustomerPhone(c.phone ?? "");
      setCustomerAddress(c.address ?? "");
    }
  }, [presetCustomerId, customers.data]);
  const [discountInput, setDiscountInput] = useState(editingSale?.discount ?? 0);
  // "per_pack": a fixed amount off each pack (unit) bought -- e.g. ₦100 a pack
  // to a distributor -- so the discount is that amount × the packs in the cart.
  const [discountType, setDiscountType] = useState<"amount" | "percent" | "per_pack">(
    defaultDiscountType ?? "amount",
  );
  // Opened from the Retail Outlet page: the shop sells only what was posted to
  // it, with no VAT and no PR, so those controls and "Sell from" are hidden.
  const retailMode = !!presetSalesRepId && !editingSale;
  // Payments, advances and balances are Accounting's: shown only to whoever
  // holds Finance/Payments/Debts, or at the retail shop, which takes the cash
  // itself. A Warehouse-only user records the goods; Accounting enters the
  // payment against the posting (Accountant → Postings).
  const { canSeeMoney } = usePermissions();
  const moneyMode = canSeeMoney || retailMode;
  const [applyVat, setApplyVat] = useState(
    editingSale ? editingSale.vat > 0 : !presetSalesRepId && !warehousePosting,
  );
  const [isPr, setIsPr] = useState(editingSale?.is_pr ?? false);
  // One per checkout: a double tap or a retry after a dropped connection
  // gets the first sale back from create_sale instead of posting it twice.
  const [clientRef] = useState(() => crypto.randomUUID());
  const startMethod = useStartMethod<PaymentMethod>("cash");
  const [payments, setPayments] = useState<PaymentLine[]>(() => {
    if (editingSale?.pending_payments?.length) return editingSale.pending_payments;
    if (editingSale && editingSale.amount_paid > 0) {
      return [{ amount: editingSale.amount_paid, method: editingSale.payment_method }];
    }
    return [{ amount: 0, method: startMethod }];
  });
  const amountPaid = useMemo(() => payments.reduce((s, p) => s + (p.amount || 0), 0), [payments]);
  // The customer's real account (ledger-backed): advance they can draw on and
  // any debt they already owe. Both feed the live figures below.
  const customerAccount = useCustomerAccount(customerId);
  const availableCredit = customerAccount.data?.summary.available_advance ?? 0;
  const existingDebt = customerAccount.data?.summary.outstanding_debt ?? 0;
  const [salesPerson, setSalesPerson] = useState(editingSale?.sales_person ?? "");
  const [remarks, setRemarks] = useState(editingSale?.remarks ?? "");
  const [categoryFilter, setCategoryFilter] = useState<string>("all");
  const [pickerId, setPickerId] = useState<string>("");
  const [salesRepId, setSalesRepId] = useState<string>(
    editingSale?.sales_rep_id ?? presetSalesRepId ?? "none",
  );

  const currentUserName = useQuery({
    queryKey: ["current-user-full-name"],
    queryFn: async () => {
      const { data: userData } = await supabase.auth.getUser();
      if (!userData.user) return null;
      const { data } = await supabase
        .from("profiles")
        .select("full_name")
        .eq("id", userData.user.id)
        .maybeSingle();
      return data?.full_name || userData.user.email || null;
    },
    staleTime: Infinity,
  });
  useEffect(() => {
    if (!salesPerson && currentUserName.data) setSalesPerson(currentUserName.data);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [currentUserName.data]);

  const reps = useQuery({
    queryKey: ["sales-reps-active", factoryId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("sales_reps")
        .select("id,full_name,kind")
        .eq("factory_id", factoryId)
        .eq("status", "active")
        .order("full_name");
      if (error) throw error;
      return (data ?? []) as { id: string; full_name: string; kind: "rep" | "outlet" }[];
    },
  });
  const repStock = useQuery({
    queryKey: ["sales-rep-stock", salesRepId],
    enabled: salesRepId !== "none",
    queryFn: async () => {
      const { data, error } = await supabase
        .from("rep_stock")
        .select("product_id,quantity")
        .eq("sales_rep_id", salesRepId);
      if (error) throw error;
      return (data ?? []) as { product_id: string; quantity: number }[];
    },
  });
  // Shop dropdown order (user, 2026-11-17): Sachet Water first, then the
  // shop's best sellers by units sold over the last 30 days.
  const shopSold = useQuery({
    queryKey: ["shop-sold-rank", presetSalesRepId],
    enabled: !!presetSalesRepId && !editingSale,
    staleTime: 10 * 60 * 1000,
    queryFn: async () => {
      const since = new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString();
      const { data, error } = await supabase
        .from("rep_stock_movements")
        .select("product_id,quantity")
        .eq("sales_rep_id", presetSalesRepId!)
        .eq("movement_type", "sold")
        .gte("created_at", since)
        .limit(5000);
      if (error) return new Map<string, number>();
      const sold = new Map<string, number>();
      for (const m of data ?? [])
        sold.set(m.product_id, (sold.get(m.product_id) ?? 0) + Math.abs(Number(m.quantity)));
      return sold;
    },
  });
  const repMode = salesRepId !== "none";
  // When a rep is selling, the goods left the warehouse at dispatch time, so the
  // sellable quantity is what's on the rep's van — not products.current_stock.
  const effStock = (p: { id: string; current_stock: number }) =>
    repMode
      ? Number(repStock.data?.find((r) => r.product_id === p.id)?.quantity ?? 0)
      : Number(p.current_stock);

  // Rebuilds the cart from the sale being edited once products (and rep
  // stock, if this was a rep sale) have loaded — runs once, not on every
  // render, so it doesn't fight with the user's own cart edits afterward.
  const editCartInitialized = useRef(false);
  useEffect(() => {
    if (!editingSale || editCartInitialized.current) return;
    if (!products.data) return;
    if (editingSale.sales_rep_id && repStock.isLoading) return;
    setCart(
      editingSale.items.map((it) => {
        const p = products.data?.find((x) => x.id === it.product_id);
        // The item's own quantity is already "spoken for" by this same sale
        // (nothing has been decremented for a pending sale), so it's added
        // back on top of current availability rather than excluded from it.
        const avail = (p ? effStock(p) : 0) + it.quantity;
        return {
          product_id: it.product_id,
          name: it.jar_mode
            ? saleLineName(p?.name ?? "Unknown product", it.jar_mode)
            : (p?.name ?? "Unknown product"),
          unit: p?.unit ?? "",
          quantity: it.quantity,
          unit_price: it.unit_price,
          stock: avail,
          ...(it.jar_mode
            ? {
                key: `${it.product_id}::${it.jar_mode}`,
                jar_mode: it.jar_mode,
                base_price: it.unit_price,
              }
            : {}),
        };
      }),
    );
    editCartInitialized.current = true;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [editingSale, products.data, repStock.isLoading]);

  const vatRate = Number(settings.data?.vat_rate ?? 0);
  // Warehouse postings: only the products this officer handles
  // (20261101140000); the shop sells everything it holds.
  const mine = useMyProductMatcher();
  const visibleProducts = useMemo(() => {
    const all = (products.data ?? []).filter((p) =>
      // The shop sells an Empty Jug only once the Warehouse has posted it some
      // (user, 2026-11-09).
      retailMode ? !isEmptyDispenser(p.name) || effStock(p) > 0 : mine(p.name),
    );
    const list =
      categoryFilter === "all" ? all : all.filter((p) => p.category_id === categoryFilter);
    if (!retailMode) return list;
    const sold = shopSold.data;
    const rank = (p: Product) => (/sachet/i.test(p.name) ? 0 : 1);
    return [...list].sort(
      (a, b) =>
        rank(a) - rank(b) ||
        (sold?.get(b.id) ?? 0) - (sold?.get(a.id) ?? 0) ||
        a.name.localeCompare(b.name),
    );
    // eslint-disable-next-line react-hooks/exhaustive-deps -- effStock reads repStock.data
  }, [products.data, categoryFilter, retailMode, mine, repStock.data, shopSold.data]);

  const totals = useMemo(() => {
    const subtotal = cart.reduce((s, i) => s + i.quantity * netPrice(i), 0);
    const packs = cart.reduce((s, i) => s + i.quantity, 0);
    // Percentage discount is always taken off the subtotal, not off a
    // previously-discounted amount -- there's only ever one discount here.
    const discount =
      discountType === "percent"
        ? Math.min(subtotal * (Math.max(discountInput, 0) / 100), subtotal)
        : discountType === "per_pack"
          ? Math.min(Math.max(discountInput, 0) * packs, subtotal)
          : Math.min(Math.max(discountInput, 0), subtotal);
    // PR: stock still goes out (the cart/subtotal above is unaffected), but
    // nothing is billed, paid, or owed -- everything money-related is 0.
    if (isPr) return { subtotal, packs, discount, vat: 0, grand: 0, balance: 0, creditApplied: 0 };
    const vat = applyVat ? Math.max(subtotal - discount, 0) * (vatRate / 100) : 0;
    const grand = Math.max(subtotal - discount + vat, 0);
    // Automatic, not something the cashier sets: whatever the customer's
    // own advance/credit balance can cover of what cash didn't, same
    // formula approve_sale() finalizes with server-side.
    const creditApplied = Math.min(Math.max(grand - amountPaid, 0), availableCredit);
    const balance = Math.max(grand - amountPaid - creditApplied, 0);
    return { subtotal, packs, discount, vat, grand, balance, creditApplied };
  }, [cart, discountInput, discountType, amountPaid, availableCredit, vatRate, applyVat, isPr]);

  const registeredCustomer = customerId !== "walkin";
  // Retail Shop walk-in (user, 2026-11-21): no amount box -- a walk-in pays
  // the whole total, worked out from the products sold. Only how they paid
  // (cash, transfer, POS...) is picked. Registered customers keep the box:
  // they may pay part now and owe the rest.
  // Lugbe's shop shares that total between cash, POS, transfer... instead
  // (PaymentSplitBoxes); Kubwa keeps the one method.
  const walkInPays = retailMode && !registeredCustomer && !isPr && moneyMode;
  const splitPay = useActiveFactoryCode() === "lugbe" && walkInPays;
  const autoPay = walkInPays && !splitPay;
  // An amount with no method (typed before switching to walk-in) has no box.
  useEffect(() => {
    if (splitPay)
      setPayments((ps) => (ps.some((p) => !p.method) ? ps.filter((p) => p.method) : ps));
  }, [splitPay]);
  const autoPayMethod = payments[0]?.method ?? startMethod;
  useEffect(() => {
    if (!autoPay) return;
    const amount = Math.round(totals.grand * 100) / 100;
    setPayments((ps) =>
      ps.length === 1 && ps[0].amount === amount && ps[0].method === autoPayMethod
        ? ps
        : [{ amount, method: autoPayMethod }],
    );
  }, [autoPay, totals.grand, autoPayMethod]);
  // Same arithmetic approve_sale() finalises with, so the figures shown while
  // building the sale are the ones that get posted.
  const position = useMemo(
    () =>
      salePosition({
        grand: totals.grand,
        paid: amountPaid,
        availableAdvance: availableCredit,
        previousDebt: existingDebt,
      }),
    [totals.grand, amountPaid, availableCredit, existingDebt],
  );
  // approve_sale() refuses a sale that takes the customer over their credit
  // limit (only an admin can approve it), so flag it before it is submitted.
  const creditLimit =
    customerId === "walkin"
      ? null
      : ((customers.data ?? []).find((c) => c.id === customerId)?.credit_limit ?? null);
  const overLimit =
    creditLimit != null && position.amountDue > 0 && position.debtAfter > Number(creditLimit);

  // What actually gets sold -- excludes lines the user has cleared to 0
  // while editing but hasn't removed or refilled yet.
  const sellableCart = useMemo(() => cart.filter((c) => c.quantity > 0), [cart]);
  // A Warehouse posting keeps the figure typed and is refused while it is
  // more than the stock, never quietly cut down to it (user, 2026-12-15).
  const fromWarehouse = !repMode && !retailMode;
  const short = fromWarehouse
    ? shortLines(
        sellableCart,
        cart.map((c) => ({
          id: c.product_id,
          name: products.data?.find((p) => p.id === c.product_id)?.name ?? c.name,
          unit: c.unit,
        })),
        (id) => cart.find((c) => c.product_id === id)?.stock ?? 0,
      )
    : [];

  // Every new sale (shop, Warehouse posting, van) says what happens to a
  // dispenser's jug: water only (empty in), water + jug, or return later
  // (2026-11-03: one Dispenser Water product, the jug charged at the sale).
  // A Permanent line is priced from the jug type (the server prices it too).
  // An older sale being edited keeps its lines as they were.
  const jugChoice = !editingSale;
  const jugProducts = useQuery({
    queryKey: ["jug-products", factoryId],
    enabled: !!factoryId && jugChoice,
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "jug_products" as never,
        { p_factory: factoryId } as never,
      );
      if (error) return [] as JugProduct[];
      return (data ?? []) as JugProduct[];
    },
  });
  const jugOf = (productId: string) =>
    jugChoice ? jugProducts.data?.find((j) => j.product_id === productId) : undefined;
  // Permanent: jug + water. Swap / Return later: the water only -- jug +
  // water less the jug (the product's own price is jug + water).
  const jarPrice = (productId: string, mode: JarMode, base: number) => {
    const jug = jugOf(productId);
    const withJar = jug?.with_jar_price != null ? Number(jug.with_jar_price) : null;
    const jar = jug?.jar_price != null ? Number(jug.jar_price) : null;
    const per = Number(jug?.per_unit ?? 1);
    if (withJar == null) return base;
    if (mode === "permanent") return withJar * per;
    return jar != null ? (withJar - jar) * per : base;
  };
  const setJarMode = (key: string, mode: JarMode) => {
    setCart((prev) =>
      prev.map((c) => {
        if (lineKey(c) !== key) return c;
        const base = c.base_price ?? c.unit_price;
        return {
          ...c,
          jar_mode: mode,
          base_price: base,
          unit_price: jarPrice(c.product_id, mode, base),
        };
      }),
    );
  };

  // Ticking PR clears anything that implies money changed hands, so the form
  // can't show a half-billed, half-free sale.
  useEffect(() => {
    if (isPr) {
      setPayments([{ amount: 0, method: "cash" }]);
      setApplyVat(false);
    }
  }, [isPr]);

  const [addingProduct, setAddingProduct] = useState(false);
  const addProduct = (value: string) => {
    if (value === ADD_NEW_ITEM) {
      setAddingProduct(true);
      return;
    }
    const [id, presetMode] = value.split("::") as [string, JarMode | undefined];
    const key = presetMode ? value : id;
    const p = products.data?.find((x) => x.id === id);
    if (!p) return;
    const avail = effStock(p);
    setCart((prev) => {
      const existing = prev.find((c) => lineKey(c) === key);
      if (existing) {
        if (existing.quantity + 1 > avail) {
          toast.error(
            `Only ${avail} ${p.unit} ${retailMode ? "in the shop" : repMode ? "on the van" : "in stock"}`,
          );
          return prev;
        }
        return prev.map((c) => (lineKey(c) === key ? { ...c, quantity: c.quantity + 1 } : c));
      }
      if (avail < 1) {
        toast.error(retailMode ? "Not in the shop" : repMode ? "Not on the van" : "Out of stock");
        return prev;
      }
      return [
        ...prev,
        {
          product_id: p.id,
          // Named as in the product list (user, 2026-11-04).
          name:
            presetMode === "permanent"
              ? JUG_PLUS_WATER
              : presetMode === "swap"
                ? "Dispenser Water"
                : p.name,
          unit: p.unit,
          // Starts empty: the user types the quantity straight in. A line
          // left empty is not sold (sellableCart).
          quantity: 0,
          unit_price: presetMode
            ? jarPrice(p.id, presetMode, Number(p.unit_price))
            : Number(p.unit_price),
          stock: avail,
          ...(presetMode ? { key, jar_mode: presetMode, base_price: Number(p.unit_price) } : {}),
        },
      ];
    });
    setPickerId("");
  };

  // Doesn't drop lines at quantity 0 -- the quantity box goes through 0
  // while the user clears it to type a new figure, and removing the row
  // out from under them mid-edit would yank the input away. Zero-qty lines
  // are excluded where it actually matters (submit, previews, invoice) via
  // sellableCart below; an explicit trash button removes a row outright.
  const updateQty = (key: string, qty: number) => {
    setCart((prev) =>
      prev.map((c) => {
        if (lineKey(c) !== key) return c;
        const others = prev
          .filter((x) => x.product_id === c.product_id && lineKey(x) !== key)
          .reduce((t, x) => t + x.quantity, 0);
        const q = Math.max(0, fromWarehouse ? qty : Math.min(qty, c.stock - others));
        return { ...c, quantity: q };
      }),
    );
  };
  const updatePrice = (key: string, price: number) => {
    setCart((prev) =>
      prev.map((c) => (lineKey(c) === key ? { ...c, unit_price: Math.max(0, price) } : c)),
    );
  };

  const submit = useMutation({
    mutationFn: async () => {
      if (sellableCart.length === 0) throw new Error("Cart is empty");
      if (!isPr && moneyMode)
        payments.filter((p) => p.amount > 0).forEach((p) => requireMethod(p.method));
      if (splitPay) {
        const left = leftToPay(totals.grand, payments);
        if (left > 0) throw new Error(`Enter how the remaining ${money(left)} was paid`);
        if (left < 0) throw new Error(`The payments are ${money(-left)} more than the total`);
      }
      const noJarChoice = sellableCart.find((c) => jugOf(c.product_id) && !c.jar_mode);
      if (noJarChoice)
        throw new Error(`Choose Jug + Water or Dispenser Water for ${noJarChoice.name}`);
      const finalCustomer = customerId === "walkin" ? null : customerId;
      let displayName = customerName;
      if (finalCustomer) {
        const c = customers.data?.find((x) => x.id === finalCustomer);
        displayName = c?.name ?? displayName;
      }
      const payload = {
        factory_id: factoryId,
        sale_date: saleDate,
        customer_id: finalCustomer,
        customer_name: displayName || null,
        customer_phone: customerPhone || null,
        customer_address: customerAddress || null,
        discount: totals.discount,
        vat: totals.vat,
        payments: isPr || !moneyMode ? [] : payments.filter((p) => p.amount > 0),
        sales_person: salesPerson || null,
        sales_rep_id: repMode ? salesRepId : null,
        is_pr: isPr,
        // What was taken off / added per pack, for Accounts (2026-11-04).
        remarks:
          [
            remarks,
            ...sellableCart
              .filter((c) => (c.discount ?? 0) > 0 || (c.surcharge ?? 0) > 0)
              .map(
                (c) =>
                  `${c.name}: ${(c.discount ?? 0) > 0 ? `discount ${money(c.discount!)}` : ""}${
                    (c.discount ?? 0) > 0 && (c.surcharge ?? 0) > 0 ? ", " : ""
                  }${(c.surcharge ?? 0) > 0 ? `surcharge ${money(c.surcharge!)}` : ""} per pack`,
              ),
          ]
            .filter(Boolean)
            .join(" · ") || null,
        items: sellableCart.map((c) => ({
          product_id: c.product_id,
          quantity: c.quantity,
          unit_price: netPrice(c),
          ...(c.jar_mode ? { jar_mode: c.jar_mode } : {}),
        })),
      };
      if (editingSale) {
        const { data, error } = await supabase.rpc("edit_sale", {
          p_id: editingSale.id,
          payload: payload as any,
        });
        if (error) throw error;
        return data as any;
      }
      const { data, error } = await supabase.rpc("create_sale", {
        payload: { ...payload, client_ref: clientRef } as any,
      });
      if (error) throw error;
      return data as any;
    },
    onSuccess: (res) => {
      if (res.duplicate) {
        toast.info(`${res.invoice_number} was already recorded — not posted again`);
        onDone();
        return;
      }
      toast.success(
        editingSale
          ? `${res.invoice_number} updated — awaiting manager approval`
          : res.status === "posted"
            ? warehousePosting
              ? `${res.invoice_number} posted — taken out of stock; Accounts confirms the payment`
              : `${res.invoice_number} recorded`
            : warehousePosting
              ? `${res.invoice_number} sent to Accounts for confirmation`
              : `${res.invoice_number} submitted — awaiting manager approval`,
      );
      logAudit({
        action: editingSale ? "edit" : "sale",
        entity: "sales",
        entityId: res.sale_id,
        factoryId,
        newValue: {
          invoice_number: res.invoice_number,
          grand_total: res.grand_total,
          balance: res.balance,
        },
      });
      // A shop sale prints its two slips at once: the sales rep's and the
      // customer's -- each its own cut slip (printShopSaleSlips).
      if (retailMode && !editingSale && res.sale_id)
        void printShopSaleSlips(res.sale_id, settings.data, 1, true);
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const previewInvoice = async () => {
    if (sellableCart.length === 0) {
      toast.error("Add at least one item to preview");
      return;
    }
    await generateInvoicePdf(
      {
        company: {
          name: INVOICE_COMPANY_NAME,
          address: settings.data?.address,
          phone: settings.data?.phone,
          email: settings.data?.email,
          logo_url: settings.data?.logo_url,
        },
        invoice_number: editingSale?.invoice_number ?? "PREVIEW",
        sale_date: saleDate,
        customer: {
          name: customerName || customers.data?.find((c) => c.id === customerId)?.name,
          phone: customerPhone,
          address: customerAddress,
        },
        items: sellableCart.map((c) => ({
          name: c.name,
          quantity: c.quantity,
          unit: c.unit,
          unit_price: netPrice(c),
          line_total: c.quantity * netPrice(c),
        })),
        subtotal: totals.subtotal,
        discount: totals.discount,
        vat: totals.vat,
        grand_total: totals.grand,
        amount_paid: amountPaid,
        balance: totals.balance,
        currency: settings.data?.currency ?? "NGN",
        remarks,
        sales_person: salesPerson,
        is_pr: isPr,
      },
      "preview",
      warehousePosting ? "roll" : "a4",
    );
  };

  return (
    <DialogContent className="flex max-h-[92vh] w-[95vw] max-w-6xl flex-col gap-0 overflow-hidden p-0">
      <DialogHeader className="shrink-0 border-b px-6 py-4">
        <DialogTitle>
          {editingSale ? `Edit Sale — ${editingSale.invoice_number}` : "New Sale"}
        </DialogTitle>
      </DialogHeader>
      <div className="grid flex-1 gap-6 overflow-y-auto px-6 py-4 md:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
        <div className="min-w-0 space-y-3">
          <div className="grid grid-cols-[1fr_auto] gap-2">
            <div className="grid gap-1.5">
              <Label className="text-xs">Add product</Label>
              <Select value={pickerId} onValueChange={addProduct}>
                <SelectTrigger>
                  <SelectValue placeholder="Select a product to add…" />
                </SelectTrigger>
                <SelectContent>
                  {visibleProducts.flatMap((p) => {
                    const where = retailMode ? "shop" : repMode ? "van" : "stock";
                    // At the shop a dispenser is offered as Water + Jug and as
                    // Water only (the customer hands an empty in).
                    if (jugOf(p.id)) {
                      const base = Number(p.unit_price);
                      return (
                        [
                          // Named as the shop asks (user, 2026-11-04), priced as on
                          // Costing > Product Prices.
                          ["permanent", JUG_PLUS_WATER],
                          ["swap", "Dispenser Water"],
                        ] as [JarMode, string][]
                      ).map(([mode, label]) => (
                        <SelectItem
                          key={`${p.id}::${mode}`}
                          value={`${p.id}::${mode}`}
                          disabled={effStock(p) <= 0}
                        >
                          {label} · {money(jarPrice(p.id, mode, base))} · {where} {num(effStock(p))}{" "}
                          {p.unit}
                        </SelectItem>
                      ));
                    }
                    return [
                      <SelectItem key={p.id} value={p.id} disabled={effStock(p) <= 0}>
                        {p.name} · {money(Number(p.unit_price))} · {where} {num(effStock(p))}{" "}
                        {p.unit}
                      </SelectItem>,
                    ];
                  })}
                  {visibleProducts.length === 0 && (
                    <div className="px-2 py-4 text-center text-sm text-muted-foreground">
                      No products in this category.
                    </div>
                  )}
                  <SelectItem value={ADD_NEW_ITEM} className="font-medium text-primary">
                    + Add new product…
                  </SelectItem>
                </SelectContent>
              </Select>
              <QuickAddProductDialog
                open={addingProduct}
                onOpenChange={setAddingProduct}
                factoryId={factoryId}
                onCreated={() => setCategoryFilter("all")}
              />
            </div>
            <div className="grid gap-1.5">
              <Label className="text-xs">Category</Label>
              <Select value={categoryFilter} onValueChange={setCategoryFilter}>
                <SelectTrigger className="w-[150px]">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="all">All categories</SelectItem>
                  {(categories.data ?? []).map((c) => (
                    <SelectItem key={c.id} value={c.id}>
                      {c.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          </div>

          <div className="rounded-lg border">
            <Table containerClassName="max-h-[40vh]">
              <TableHeader>
                <TableRow>
                  <TableHead className="min-w-[220px]">Item</TableHead>
                  <TableHead className="w-28">Qty</TableHead>
                  <TableHead className="w-36">Price</TableHead>
                  <TableHead className="text-right">Total</TableHead>
                  <TableHead className="w-10"></TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {cart.map((c) => (
                  <TableRow key={lineKey(c)}>
                    <TableCell>
                      <div className="font-medium">{c.name}</div>
                      <div className="text-xs text-muted-foreground">
                        stock {num(c.stock)} {c.unit}
                      </div>
                      {jugOf(c.product_id) && (
                        <Select
                          value={c.jar_mode ?? ""}
                          onValueChange={(v) => setJarMode(lineKey(c), v as JarMode)}
                        >
                          <SelectTrigger
                            className={`mt-1 h-8 text-xs ${c.jar_mode ? "" : "border-destructive"}`}
                          >
                            <SelectValue placeholder="Jar: choose…" />
                          </SelectTrigger>
                          <SelectContent>
                            {(Object.keys(JAR_MODE_LABEL) as JarMode[]).map((m) => (
                              <SelectItem
                                key={m}
                                value={m}
                                disabled={
                                  m === "permanent" && jugOf(c.product_id)?.with_jar_price == null
                                }
                              >
                                {JAR_MODE_LABEL[m]}
                                {m === "permanent" && jugOf(c.product_id)?.with_jar_price != null
                                  ? ` (${money(Number(jugOf(c.product_id)!.with_jar_price))})`
                                  : ""}
                              </SelectItem>
                            ))}
                          </SelectContent>
                        </Select>
                      )}
                      {c.jar_mode === "return_later" && c.quantity > 0 && (
                        <div className="mt-1 text-xs text-amber-600">
                          {num(c.quantity)} empty jar{c.quantity === 1 ? "" : "s"} to come back
                        </div>
                      )}
                    </TableCell>
                    <TableCell>
                      <MoneyInput
                        min={0}
                        max={fromWarehouse ? undefined : c.stock}
                        value={c.quantity}
                        onChange={(v) => updateQty(lineKey(c), v)}
                        className="h-8"
                      />
                    </TableCell>
                    <TableCell>
                      <MoneyInput
                        value={c.unit_price}
                        onChange={(v) => updatePrice(lineKey(c), v)}
                        className="h-8"
                        // At the shop the price is Costing's, never typed over
                        // (2026-11-03); price changes go through Accounts'
                        // discount / surcharge on the sale.
                        disabled={c.jar_mode === "permanent" || retailMode}
                      />
                      {c.jar_mode === "permanent" && jugOf(c.product_id)?.jar_price != null && (
                        <div className="mt-1 text-xs text-muted-foreground">
                          incl. jar {money(Number(jugOf(c.product_id)!.jar_price))}
                        </div>
                      )}
                    </TableCell>
                    <TableCell className="text-right">{money(c.quantity * netPrice(c))}</TableCell>
                    <TableCell>
                      <Button
                        variant="ghost"
                        size="icon"
                        onClick={() =>
                          setCart((prev) => prev.filter((x) => lineKey(x) !== lineKey(c)))
                        }
                      >
                        <Trash2 className="h-4 w-4" />
                      </Button>
                    </TableCell>
                  </TableRow>
                ))}
                {cart.length === 0 && (
                  <TableRow>
                    <TableCell colSpan={5} className="text-center text-muted-foreground py-6">
                      No items yet.
                    </TableCell>
                  </TableRow>
                )}
              </TableBody>
            </Table>
          </div>
        </div>

        <div className="min-w-0 space-y-2.5">
          <div className="grid grid-cols-2 gap-2">
            <div>
              <Label className="text-xs">Sales date</Label>
              <Input type="date" value={saleDate} onChange={(e) => setSaleDate(e.target.value)} />
            </div>
            <div>
              <Label className="text-xs">Customer</Label>
              <Select
                value={customerId}
                onValueChange={(v) => {
                  setCustomerId(v);
                  if (v === "walkin") {
                    setCustomerName("");
                    setCustomerPhone("");
                    setCustomerAddress("");
                  } else {
                    const c = customers.data?.find((x) => x.id === v);
                    setCustomerName(c?.name ?? "");
                    setCustomerPhone(c?.phone ?? "");
                    setCustomerAddress(c?.address ?? "");
                  }
                }}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="walkin">Walk-in</SelectItem>
                  {(customers.data ?? []).map((c) => (
                    <SelectItem key={c.id} value={c.id}>
                      {c.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          </div>
          {moneyMode && (
            <CustomerAccountPanel
              customerId={customerId}
              customerName={
                (customers.data ?? []).find((c) => c.id === customerId)?.name ?? "This customer"
              }
            />
          )}
          {customerId === "walkin" && (
            <>
              <div className="grid grid-cols-2 gap-2">
                <div>
                  <Label className="text-xs">Customer name</Label>
                  <Input value={customerName} onChange={(e) => setCustomerName(e.target.value)} />
                </div>
                <div>
                  <Label className="text-xs">Phone</Label>
                  <Input value={customerPhone} onChange={(e) => setCustomerPhone(e.target.value)} />
                </div>
              </div>
              <div>
                <Label className="text-xs">Address</Label>
                <Input
                  value={customerAddress}
                  onChange={(e) => setCustomerAddress(e.target.value)}
                />
              </div>
            </>
          )}
          {/* Per product, kept out of the product rows so they stay uncluttered. */}
          {warehousePosting && !retailMode && cart.length > 0 && (
            <div className="space-y-1.5">
              <div className="grid grid-cols-[minmax(0,1fr)_5.5rem_5.5rem] gap-1.5 text-xs font-medium">
                <span>Per product</span>
                <span>Discount/pack</span>
                <span>Surcharge/pack</span>
              </div>
              {cart.map((c) => (
                <div
                  key={lineKey(c)}
                  className="grid grid-cols-[minmax(0,1fr)_5.5rem_5.5rem] items-center gap-1.5"
                >
                  <div className="min-w-0 text-xs">
                    <div className="truncate" title={c.name}>
                      {c.name}
                    </div>
                    {c.jar_mode && (
                      <div
                        className="truncate text-muted-foreground"
                        title={JAR_MODE_LABEL[c.jar_mode]}
                      >
                        {JAR_MODE_LABEL[c.jar_mode]}
                      </div>
                    )}
                  </div>
                  {(["discount", "surcharge"] as const).map((k) => (
                    <MoneyInput
                      key={k}
                      min={0}
                      aria-label={`${c.name} ${k} per pack`}
                      value={c[k] ?? 0}
                      onChange={(v) =>
                        setCart((prev) =>
                          prev.map((x) =>
                            lineKey(x) === lineKey(c) ? { ...x, [k]: Math.max(0, v) } : x,
                          ),
                        )
                      }
                      className="h-8 text-xs"
                    />
                  ))}
                </div>
              ))}
            </div>
          )}
          <div>
            <Label className="text-xs">Discount</Label>
            <div className="flex gap-1.5">
              {discountType === "percent" ? (
                <MoneyInput
                  min={0}
                  max={100}
                  step="0.01"
                  value={discountInput}
                  onChange={setDiscountInput}
                />
              ) : (
                <MoneyInput value={discountInput} onChange={setDiscountInput} />
              )}
              <Select
                value={discountType}
                onValueChange={(v) => setDiscountType(v as typeof discountType)}
              >
                <SelectTrigger className="w-24 shrink-0">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="amount">₦ total</SelectItem>
                  <SelectItem value="per_pack">₦ / pack</SelectItem>
                  <SelectItem value="percent">%</SelectItem>
                </SelectContent>
              </Select>
            </div>
            {discountType === "per_pack" && (
              <p className="mt-1 text-xs text-muted-foreground">
                {money(discountInput)} × {num(totals.packs)} pack{totals.packs === 1 ? "" : "s"} ={" "}
                {money(totals.discount)} off
              </p>
            )}
          </div>
          {!retailMode && !warehousePosting && (
            <>
              <label className="flex items-center gap-2 text-sm">
                <Checkbox
                  checked={applyVat}
                  disabled={isPr}
                  onCheckedChange={(v) => setApplyVat(!!v)}
                />
                VAT
              </label>
              <label className="flex items-center gap-2 text-sm">
                <Checkbox checked={isPr} onCheckedChange={(v) => setIsPr(!!v)} />
                PR
              </label>
            </>
          )}
          {!isPr && moneyMode && (
            <div>
              <Label className="text-xs">
                Paid — {payments.length > 1 ? "payments" : "payment"}
              </Label>
              {splitPay ? (
                <PaymentSplitBoxes
                  total={totals.grand}
                  payments={payments}
                  onChange={setPayments}
                />
              ) : autoPay ? (
                <div className="flex items-center gap-2">
                  <div className="flex h-9 flex-1 items-center rounded-md border bg-muted/40 px-3 text-sm font-medium">
                    {money(totals.grand)}
                    <span className="ml-2 text-xs font-normal text-muted-foreground">
                      total of the products sold
                    </span>
                  </div>
                  <Select
                    value={autoPayMethod}
                    onValueChange={(v) =>
                      setPayments([{ amount: totals.grand, method: v as PaymentMethod }])
                    }
                  >
                    <SelectTrigger className="w-32 shrink-0">
                      <SelectValue placeholder="Choose…" />
                    </SelectTrigger>
                    <SelectContent>
                      {PAY_DIALOG_METHODS.map((m) => (
                        <SelectItem key={m} value={m} className="capitalize">
                          {m}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
              ) : (
                <PaymentLinesEditor
                  payments={payments}
                  onChange={setPayments}
                  methods={PAY_DIALOG_METHODS}
                />
              )}
            </div>
          )}
          {!retailMode && (
            <div>
              <Label className="text-xs">Sell from</Label>
              <Select
                value={salesRepId}
                onValueChange={(v) => {
                  setSalesRepId(v);
                  if (cart.length > 0) {
                    setCart([]);
                    toast.info("Cart cleared — stock source changed");
                  }
                }}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="none">Warehouse (direct sale)</SelectItem>
                  {(reps.data ?? [])
                    .filter((r) => r.kind === "outlet")
                    .map((r) => (
                      <SelectItem key={r.id} value={r.id}>
                        {r.full_name} — outlet stock
                      </SelectItem>
                    ))}
                  {(reps.data ?? [])
                    .filter((r) => r.kind !== "outlet")
                    .map((r) => (
                      <SelectItem key={r.id} value={r.id}>
                        {r.full_name} — rep van stock
                      </SelectItem>
                    ))}
                </SelectContent>
              </Select>
            </div>
          )}
          <div className="grid grid-cols-2 gap-2">
            <div>
              <Label className="text-xs">Sales person</Label>
              <Input value={salesPerson} onChange={(e) => setSalesPerson(e.target.value)} />
            </div>
            <div>
              <Label className="text-xs">Remarks</Label>
              <Input value={remarks} onChange={(e) => setRemarks(e.target.value)} />
            </div>
          </div>

          <div className="rounded-lg border p-3 text-sm space-y-1 bg-muted/30">
            {isPr && (
              <div className="mb-1 rounded-md bg-warning/15 px-2 py-1 text-xs font-medium text-warning">
                PR — complimentary. Stock value below is for record only; nothing is billed.
              </div>
            )}
            <div className="flex justify-between">
              <span>{isPr ? "Value of goods issued" : "Subtotal"}</span>
              <span>{money(totals.subtotal)}</span>
            </div>
            {!isPr && (
              <>
                <div className="flex justify-between">
                  <span>
                    Discount
                    {discountType === "percent"
                      ? ` (${discountInput}%)`
                      : discountType === "per_pack"
                        ? ` (${money(discountInput)} × ${num(totals.packs)})`
                        : ""}
                  </span>
                  <span>-{money(totals.discount)}</span>
                </div>
                {/* VAT shows only when it is applied -- no "VAT (not applied) ₦0.00" line. */}
                {!warehousePosting && applyVat && (
                  <div className="flex justify-between">
                    <span>VAT ({vatRate}%)</span>
                    <span>{money(totals.vat)}</span>
                  </div>
                )}
              </>
            )}
            <div className="flex justify-between text-base font-semibold pt-1 border-t">
              <span>Total</span>
              <span>{money(totals.grand)}</span>
            </div>
            {moneyMode && (
              <div className="flex justify-between">
                <span>Paid</span>
                <span>{money(amountPaid)}</span>
              </div>
            )}
            {!moneyMode ? null : registeredCustomer && !isPr ? (
              <div className="mt-1 space-y-1 border-t pt-2">
                <div className="text-xs font-medium uppercase tracking-wide text-muted-foreground">
                  Current sale vs customer advance
                </div>
                <div className="flex justify-between">
                  <span>Advance available</span>
                  <span>{money(availableCredit)}</span>
                </div>
                <div className="flex justify-between">
                  <span>Advance applied</span>
                  <span className={position.advanceApplied > 0 ? "text-success" : ""}>
                    {money(position.advanceApplied)}
                  </span>
                </div>
                <div className="flex justify-between">
                  <span>Remaining advance</span>
                  <span>{money(position.remainingAdvance)}</span>
                </div>
                <div className="flex justify-between font-medium">
                  <span>Amount due</span>
                  <span className={position.amountDue > 0 ? "text-destructive" : ""}>
                    {money(position.amountDue)}
                  </span>
                </div>
                {totals.grand > 0 && position.advanceShort && (
                  <p className="rounded-md bg-destructive/10 px-2 py-1 text-xs font-medium text-destructive">
                    Advance exhausted. Customer owes {money(position.amountDue)}.
                  </p>
                )}
                {totals.grand > 0 && position.advanceExhausted && (
                  <p className="rounded-md bg-warning/15 px-2 py-1 text-xs font-medium text-warning">
                    This sale uses up the customer's advance — nothing is left afterwards.
                  </p>
                )}
                {totals.grand > 0 && position.advanceLow && (
                  <p className="rounded-md bg-warning/15 px-2 py-1 text-xs text-warning">
                    Advance almost exhausted — only {money(position.remainingAdvance)} left after
                    this sale.
                  </p>
                )}
                {totals.grand > 0 && availableCredit === 0 && position.amountDue > 0 && (
                  <p className="text-xs text-muted-foreground">
                    No advance on this account — the amount due becomes a debt unless it is paid
                    now.
                  </p>
                )}
                {totals.grand > 0 && overLimit && (
                  <p className="rounded-md bg-destructive/10 px-2 py-1 text-xs font-medium text-destructive">
                    Over credit limit: the customer would owe {money(position.debtAfter)} against a
                    limit of {money(Number(creditLimit))}. Collect more payment now, or only an
                    admin can approve this sale.
                  </p>
                )}
                {existingDebt > 0 && (
                  <div className="rounded-md bg-destructive/10 px-2 py-1 text-xs text-destructive">
                    Existing debt {money(existingDebt)} is not part of this sale and stays on the
                    account. Total owed after this sale:{" "}
                    <strong>{money(position.debtAfter)}</strong>.
                  </div>
                )}
              </div>
            ) : (
              <>
                {totals.creditApplied > 0 && (
                  <div className="flex justify-between">
                    <span>Credit applied</span>
                    <span>{money(totals.creditApplied)}</span>
                  </div>
                )}
                <div className="flex justify-between font-medium">
                  <span>Balance</span>
                  <span className={totals.balance > 0 ? "text-destructive" : ""}>
                    {money(totals.balance)}
                  </span>
                </div>
              </>
            )}
          </div>
        </div>
      </div>

      {short.length > 0 && (
        <div className="shrink-0 px-6 pb-3">
          <StockShortNotice short={short} />
        </div>
      )}
      <DialogFooter className="shrink-0 border-t px-6 py-4">
        <Button
          variant="outline"
          disabled={sellableCart.length === 0}
          onClick={previewInvoice}
          className="gap-2"
        >
          <Eye className="h-4 w-4" /> Preview
        </Button>
        <Button
          disabled={submit.isPending || sellableCart.length === 0 || short.length > 0}
          onClick={() => submit.mutate()}
          className="gap-2"
        >
          <ReceiptIcon className="h-4 w-4" />
          {submit.isPending ? "Processing…" : editingSale ? "Save Changes" : "Save Sale"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}
