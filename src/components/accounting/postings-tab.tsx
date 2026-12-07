import { useMemo, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { usePermissions } from "@/lib/permissions";
import { useRealtimeInvalidate } from "@/lib/realtime";
import { logAudit } from "@/lib/audit";
import { money } from "@/lib/format";
import { useFactorySettings } from "@/lib/use-factory";
import { printSaleInvoice } from "@/lib/invoice";
import { printDispatchSlip } from "@/lib/dispatch-slip";
import { Link } from "@tanstack/react-router";
import { RemittanceDialog, type Rep } from "@/routes/_app.distribution";
import { CustomerPaymentDialog } from "./customer-payment-dialog";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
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
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { CheckCircle2, HandCoins, Loader2, Printer, Search, X } from "lucide-react";
import { lagosDay } from "@/lib/dates";

export type Posting = {
  kind: "marketer" | "retail" | "distributor" | "chairmans_gift";
  posting_kind: "dispatch" | "sale" | "gift";
  posting_id: string;
  reference: string;
  at: string;
  party_id: string;
  party: string;
  items: string | null;
  value: number;
  paid: number | null;
  balance: number | null;
  status: string;
  assessed_at: string | null;
  assessed_by: string | null;
  assessment_remarks: string | null;
};

const KIND: Record<Posting["kind"], string> = {
  marketer: "Marketer",
  retail: "Retail shop",
  distributor: "Distributor/Office Delivery",
  chairmans_gift: "Chairman's gift",
};

const statusVariant = (s: string): "default" | "secondary" | "outline" | "destructive" => {
  if (s === "posted") return "default";
  if (["rejected", "cancelled", "reversed"].includes(s)) return "destructive";
  return "secondary";
};

// Every Warehouse posting, for Accounts to print the invoice and enter payment
// against (accounting_postings_between). Nothing waits for Accounts to confirm
// any more (user, 2026-12-07): a posting is final when the Warehouse saves it,
// and printing its invoice is all Accounts does with it. Payments stay exactly
// what is recorded -- a receipt on a distributor's invoice, a remittance on a
// marketer's account. Postings to the Company Retail Shop are settled on Retail
// cash-up; a chairman's gift is listed for the record.
// The one exception: a distributor sale saved before 29 Oct 2026 may still be
// pending_approval, with its goods not yet out of stock. Confirm posts it
// (confirm_warehouse_posting), Reject sends it back.

// The list opens on everything since the system went live (stock migrated
// 30 Oct 2026), at most a year back -- accounting_postings_between's limit.
// It used to read only the newest 500 postings, so in a busy factory (Kubwa)
// older postings fell off the list (2026-12-02).
const defaultFrom = () => {
  const yearAgo = lagosDay(new Date(Date.now() - 365 * 86_400_000));
  return yearAgo > "2026-10-01" ? yearAgo : "2026-10-01";
};

export function PostingsTab({ factoryId, currency }: { factoryId: string; currency: string }) {
  const qc = useQueryClient();
  const perms = usePermissions();
  const canPayInvoice = perms.canWrite("payments") || perms.canWrite("debts");
  const canRemit = perms.canPost("distribution");
  // confirm_warehouse_posting / reject_warehouse_posting: finance + payments
  // or debts write.
  const canConfirmSale = canPayInvoice;
  const settings = useFactorySettings(factoryId);
  const printReceipt = (p: Posting) =>
    p.posting_kind === "sale"
      ? printSaleInvoice(p.posting_id, settings.data, "print")
      : printDispatchSlip({ id: p.posting_id }, settings.data, "print");

  const [kind, setKind] = useState<"all" | Posting["kind"]>("all");
  const [q, setQ] = useState("");
  const [from, setFrom] = useState(defaultFrom);
  const [to, setTo] = useState(() => lagosDay(new Date()));
  const rangeOk =
    !!from &&
    !!to &&
    from <= to &&
    (new Date(to).getTime() - new Date(from).getTime()) / 86_400_000 <= 366;
  const [confirming, setConfirming] = useState<Posting | null>(null);
  const [paying, setPaying] = useState<Posting | null>(null);

  useRealtimeInvalidate(
    ["stock_dispatches", "sales", "payments_received", "rep_remittances", "chairmans_gifts"],
    [["acct-postings"], ["pending-attention"]],
  );

  const postings = useQuery({
    queryKey: ["acct-postings", factoryId, from, to],
    enabled: rangeOk,
    queryFn: async () => {
      // Every posting on the days picked, no limit.
      const { data, error } = await supabase.rpc(
        "accounting_postings_between" as never,
        { p_factory: factoryId, p_from: from, p_to: to } as never,
      );
      if (error) throw error;
      return (data ?? []) as unknown as Posting[];
    },
    // Realtime refreshes this the moment something changes; this only catches
    // an event the browser missed -- every 5 minutes (Disk IO, 2026-11-03).
    refetchInterval: 5 * 60_000,
  });

  // Marketers and the shop, for the remittance dialog's picker. Readable with
  // distribution view, which whoever can record a remittance holds.
  const reps = useQuery({
    queryKey: ["dist-reps", factoryId],
    enabled: canRemit,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("sales_reps")
        .select("id,code,full_name,phone,status,employee_id,remarks,kind,commission_tier")
        .eq("factory_id", factoryId)
        .order("full_name");
      if (error) throw error;
      return (data ?? []) as Rep[];
    },
  });

  const all = useMemo(() => postings.data ?? [], [postings.data]);
  // Not posted yet (see above): the goods are still in stock.
  const pending = (p: Posting) => p.posting_kind === "sale" && p.status === "pending_approval";
  const notPosted = all.filter(pending);
  const shown = useMemo(() => {
    const key = q.trim().toLowerCase();
    return all.filter(
      (p) =>
        (kind === "all" || p.kind === kind) &&
        (!key ||
          p.reference.toLowerCase().includes(key) ||
          p.party.toLowerCase().includes(key) ||
          (p.items ?? "").toLowerCase().includes(key)),
    );
  }, [all, kind, q]);

  const payable = (p: Posting) =>
    p.posting_kind === "gift" || p.kind === "retail"
      ? false
      : p.posting_kind === "sale"
        ? canPayInvoice && p.status === "posted" && Number(p.balance ?? 0) > 0
        : canRemit && p.status === "posted";
  const payHint = (p: Posting) => {
    if (p.posting_kind === "gift") return "Chairman's gift — nothing to pay, record only";
    if (p.kind === "retail") return "Retail Shop posting — settled on Retail cash-up";
    if (p.posting_kind === "sale" && p.status === "pending_approval")
      return "Confirm the sale first";
    if (p.posting_kind === "sale" && p.status !== "posted")
      return `Sale ${p.status.replace(/_/g, " ")}`;
    if (p.posting_kind === "sale" && Number(p.balance ?? 0) <= 0) return "Fully paid";
    if (p.status === "reversed") return "Dispatch reversed";
    return "You don't have the right to record this payment";
  };

  return (
    <div className="space-y-4">
      <div className="grid gap-3 sm:grid-cols-3">
        <Stat
          label={notPosted.length ? `Postings (${notPosted.length} not posted yet)` : "Postings"}
          value={String(shown.length)}
          warn={notPosted.length > 0}
        />
        <Stat
          label="Value of postings"
          value={money(
            shown
              .filter((p) => !["rejected", "cancelled", "reversed"].includes(p.status))
              .reduce((t, p) => t + Number(p.value), 0),
            currency,
          )}
        />
        <Stat
          label="Unpaid on distributor invoices"
          value={money(
            all
              .filter((p) => p.posting_kind === "sale" && p.status === "posted")
              .reduce((t, p) => t + Math.max(0, Number(p.balance ?? 0)), 0),
            currency,
          )}
        />
      </div>

      <Card className="rounded-2xl">
        <CardHeader className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
          <div>
            <CardTitle>Postings from the Warehouse</CardTitle>
            <p className="text-sm text-muted-foreground">
              Goods posted to marketers and distributors. Print the invoice and enter the payment
              against it; nothing needs confirming. Chairman's gifts are listed for the record.
              Postings to the Company Retail Shop are listed for the record; they are settled on{" "}
              <Link to="/accountant" search={{ tab: "retail-daily" }} className="underline">
                Retail cash-up
              </Link>
              .
            </p>
          </div>
          <div className="flex flex-wrap items-center gap-2">
            <Input
              type="date"
              className="w-40"
              title="From"
              value={from}
              max={to || undefined}
              onChange={(e) => setFrom(e.target.value)}
            />
            <span className="text-sm text-muted-foreground">to</span>
            <Input
              type="date"
              className="w-40"
              title="To"
              value={to}
              min={from || undefined}
              onChange={(e) => setTo(e.target.value)}
            />
            <Select value={kind} onValueChange={(v) => setKind(v as typeof kind)}>
              <SelectTrigger className="w-36">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="all">All postings</SelectItem>
                <SelectItem value="marketer">Marketers</SelectItem>
                <SelectItem value="distributor">Distributor/Office Delivery</SelectItem>
                <SelectItem value="retail">Retail shop</SelectItem>
                <SelectItem value="chairmans_gift">Chairman's gifts</SelectItem>
              </SelectContent>
            </Select>
            <div className="relative w-full sm:w-56">
              <Search className="absolute left-2.5 top-2.5 h-4 w-4 text-muted-foreground" />
              <Input
                className="pl-8"
                placeholder="Reference, name…"
                value={q}
                onChange={(e) => setQ(e.target.value)}
              />
            </div>
          </div>
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Date</TableHead>
                <TableHead>To</TableHead>
                <TableHead>Reference</TableHead>
                <TableHead>Name</TableHead>
                <TableHead>Products</TableHead>
                <TableHead className="text-right">Value</TableHead>
                <TableHead className="text-right">Paid</TableHead>
                <TableHead className="text-right">Balance</TableHead>
                <TableHead>Status</TableHead>
                <TableHead></TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {shown.map((p) => (
                <TableRow key={`${p.posting_kind}-${p.posting_id}`}>
                  <TableCell className="whitespace-nowrap text-xs">
                    {new Date(p.at).toLocaleDateString()}
                  </TableCell>
                  <TableCell>
                    <Badge variant="outline">{KIND[p.kind] ?? p.kind}</Badge>
                  </TableCell>
                  <TableCell className="font-mono text-xs">{p.reference}</TableCell>
                  <TableCell className="font-medium">{p.party}</TableCell>
                  <TableCell className="max-w-64 text-xs">{p.items ?? "—"}</TableCell>
                  <TableCell className="text-right">{money(Number(p.value), currency)}</TableCell>
                  <TableCell className="text-right">
                    {p.paid == null ? "—" : money(Number(p.paid), currency)}
                  </TableCell>
                  <TableCell className="text-right font-medium">
                    {p.balance == null ? "—" : money(Number(p.balance), currency)}
                  </TableCell>
                  <TableCell>
                    <Badge variant={statusVariant(p.status)} className="capitalize">
                      {p.status.replace(/_/g, " ")}
                    </Badge>
                  </TableCell>
                  <TableCell>
                    <div className="flex justify-end gap-1">
                      {pending(p) && canPayInvoice && (
                        <Button size="sm" variant="outline" onClick={() => setConfirming(p)}>
                          Confirm
                        </Button>
                      )}
                      {p.posting_kind !== "gift" && (
                        <Button
                          size="icon"
                          variant="ghost"
                          title="Print invoice"
                          aria-label="Print invoice"
                          onClick={() => void printReceipt(p)}
                        >
                          <Printer className="h-4 w-4" />
                        </Button>
                      )}
                      <Button
                        size="sm"
                        className="gap-1"
                        disabled={!payable(p)}
                        title={payable(p) ? "Enter payment" : payHint(p)}
                        onClick={() => setPaying(p)}
                      >
                        <HandCoins className="h-4 w-4" /> Payment
                      </Button>
                    </div>
                  </TableCell>
                </TableRow>
              ))}
              {shown.length === 0 && (
                <TableRow>
                  <TableCell colSpan={10} className="py-8 text-center text-muted-foreground">
                    {postings.isLoading
                      ? "Loading…"
                      : postings.isError
                        ? "Postings aren't available yet."
                        : "No postings."}
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Dialog open={!!confirming} onOpenChange={(v) => !v && setConfirming(null)}>
        {confirming && (
          <ConfirmDialog
            posting={confirming}
            currency={currency}
            factoryId={factoryId}
            onDone={(payNext) => {
              // A confirmed sale is posted now, so it can take payment.
              const next = { ...confirming, status: "posted" };
              setConfirming(null);
              if (payNext && payable(next)) setPaying(next);
            }}
            onPrint={() => printReceipt(confirming)}
            canPay={canPayInvoice && Number(confirming.value) > Number(confirming.paid ?? 0)}
          />
        )}
      </Dialog>

      <Dialog open={!!paying} onOpenChange={(v) => !v && setPaying(null)}>
        {paying?.posting_kind === "sale" && (
          <CustomerPaymentDialog
            factoryId={factoryId}
            customerId={paying.party_id}
            customerName={paying.party}
            owed={Number(paying.balance ?? 0)}
            sale={{ id: paying.posting_id, invoice_number: paying.reference }}
            adjustable={paying.status === "posted"}
            onDone={() => setPaying(null)}
          />
        )}
        {paying?.posting_kind === "dispatch" && (
          <RemittanceDialog
            factoryId={factoryId}
            reps={(reps.data ?? []).filter(
              (r) => r.status === "active" || r.id === paying.party_id,
            )}
            presetRepId={paying.party_id}
            presetRemarks={`For dispatch ${paying.reference}`}
            onDone={() => {
              setPaying(null);
              for (const key of ["acct-postings", "dist-remittances", "dist-account"])
                qc.invalidateQueries({ queryKey: [key] });
            }}
          />
        )}
      </Dialog>
    </div>
  );
}

// An old distributor sale still pending: post it (confirm_warehouse_posting) or
// reject it with a reason. The receipt can print straight after.
function ConfirmDialog({
  posting: p,
  currency,
  factoryId,
  canPay,
  onPrint,
  onDone,
}: {
  posting: Posting;
  currency: string;
  factoryId: string;
  canPay: boolean;
  onPrint: () => void;
  onDone: (payNext: boolean) => void;
}) {
  const qc = useQueryClient();
  const [remarks, setRemarks] = useState("");
  const [print, setPrint] = useState(true);

  const refresh = () => {
    for (const key of ["acct-postings", "pending-attention", "sales-list", "acct-sales"])
      qc.invalidateQueries({ queryKey: [key] });
  };

  const confirm = useMutation({
    mutationFn: async (payNext: boolean) => {
      const { error } = await supabase.rpc(
        "confirm_warehouse_posting" as never,
        { p_id: p.posting_id, p_comment: remarks || null } as never,
      );
      if (error) throw error;
      return payNext;
    },
    onSuccess: (payNext) => {
      toast.success(`${p.reference} confirmed and posted`);
      logAudit({ action: "approve", entity: "sales", entityId: p.posting_id, factoryId });
      refresh();
      if (print) onPrint();
      onDone(payNext);
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const reject = useMutation({
    mutationFn: async () => {
      if (!remarks.trim()) throw new Error("Write the reason for rejecting it in Remarks");
      const { error } = await supabase.rpc(
        "reject_warehouse_posting" as never,
        { p_id: p.posting_id, p_reason: remarks.trim() } as never,
      );
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(`${p.reference} rejected — sent back to the Warehouse`);
      logAudit({ action: "reject", entity: "sales", entityId: p.posting_id, factoryId });
      refresh();
      onDone(false);
    },
    onError: (e: Error) => toast.error(e.message),
  });
  const busy = confirm.isPending || reject.isPending;

  return (
    <DialogContent className="max-w-md">
      <DialogHeader>
        <DialogTitle>Confirm {p.reference}</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3 text-sm">
        <dl className="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1">
          <dt className="text-muted-foreground">Posted to</dt>
          <dd>
            {KIND[p.kind]} — <span className="font-medium">{p.party}</span>
          </dd>
          <dt className="text-muted-foreground">Date</dt>
          <dd>{new Date(p.at).toLocaleString()}</dd>
          <dt className="text-muted-foreground">Products</dt>
          <dd>{p.items ?? "—"}</dd>
          <dt className="text-muted-foreground">Value</dt>
          <dd className="font-medium">{money(Number(p.value), currency)}</dd>
          {p.balance != null && (
            <>
              <dt className="text-muted-foreground">Paid / balance</dt>
              <dd>
                {money(Number(p.paid ?? 0), currency)} / {money(Number(p.balance), currency)}
              </dd>
            </>
          )}
          <dt className="text-muted-foreground">Status</dt>
          <dd className="capitalize">{p.status.replace(/_/g, " ")}</dd>
        </dl>
        <p className="rounded-md border bg-muted/40 p-2 text-xs text-muted-foreground">
          Confirming posts the sale: the goods leave Warehouse stock and the invoice goes on the
          distributor's account.
        </p>
        <div>
          <Label>Remarks (required to reject)</Label>
          <Textarea value={remarks} onChange={(e) => setRemarks(e.target.value)} />
        </div>
        <label className="flex items-center gap-2 text-sm">
          <input type="checkbox" checked={print} onChange={(e) => setPrint(e.target.checked)} />
          Print the receipt after confirming
        </label>
      </div>
      <DialogFooter className="gap-2">
        <Button
          variant="outline"
          className="gap-1 text-destructive"
          disabled={busy}
          onClick={() => reject.mutate()}
        >
          <X className="h-4 w-4" /> Reject
        </Button>
        <Button variant="outline" disabled={busy} onClick={() => confirm.mutate(false)}>
          Confirm
        </Button>
        {canPay && (
          <Button disabled={busy} onClick={() => confirm.mutate(true)}>
            {confirm.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
            Confirm &amp; enter payment
          </Button>
        )}
      </DialogFooter>
    </DialogContent>
  );
}

function Stat({ label, value, warn }: { label: string; value: string; warn?: boolean }) {
  return (
    <Card className="rounded-2xl">
      <CardContent className="pt-6">
        <div className="text-xs text-muted-foreground">{label}</div>
        <div className={`text-xl font-semibold ${warn ? "text-amber-600" : ""}`}>{value}</div>
      </CardContent>
    </Card>
  );
}
