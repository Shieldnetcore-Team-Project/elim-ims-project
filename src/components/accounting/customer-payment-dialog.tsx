import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { logAudit } from "@/lib/audit";
import { money } from "@/lib/format";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { MoneyInput } from "@/components/ui/money-input";
import { DialogContent, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Dialog } from "@/components/ui/dialog";
import { SaleAdjustDialog } from "./sale-adjust-dialog";
import { Loader2, Percent } from "lucide-react";
import { todayLagos } from "@/lib/dates";
import { requireMethod, useStartMethod } from "@/lib/payment-method-start";

const METHODS = ["cash", "transfer", "pos", "card", "cheque"] as const;

// A payment from a distributor (registered customer), entered by Accounting.
// With `sale` it pays that invoice; without, it settles the customer's oldest
// debts first and anything more is kept as their advance (record_payment).
// With a posted `sale`, "Discount / surcharge" adjusts its products first
// (adjust_sale_lines) and the amount follows the new balance.
export function CustomerPaymentDialog({
  factoryId,
  adjustable = true,
  customerId,
  customerName,
  owed,
  advance,
  sale,
  onDone,
}: {
  factoryId: string;
  customerId: string;
  customerName: string;
  owed: number;
  // The customer's advance held, when the caller has it; read here otherwise.
  advance?: number;
  sale?: { id: string; invoice_number: string };
  // The sale is posted, so its products can take a discount / surcharge.
  adjustable?: boolean;
  onDone: () => void;
}) {
  const qc = useQueryClient();
  const [owedNow, setOwedNow] = useState(owed);
  const [amount, setAmount] = useState(Math.max(owed, 0));
  const [adjusting, setAdjusting] = useState(false);
  const [method, setMethod] = useState<(typeof METHODS)[number]>(
    useStartMethod<(typeof METHODS)[number]>("cash"),
  );
  const [date, setDate] = useState(todayLagos());
  const [remarks, setRemarks] = useState("");
  // One key per dialog: a double-click replays the first result.
  const [idempotencyKey] = useState(() => crypto.randomUUID());

  // Money already with us (user, 2026-12-10): supplies are taken from it
  // automatically, so it must not be paid in again.
  const held = useQuery({
    queryKey: ["acct-customer-money", customerId],
    enabled: advance === undefined && !!customerId,
    queryFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { data, error } = await (supabase as any).rpc("customer_money", {
        p_customer: customerId,
      });
      if (error) return null;
      return data as { advance: number; owed: number } | null;
    },
  });
  const advanceHeld = advance ?? Number(held.data?.advance ?? 0);

  const save = useMutation({
    mutationFn: async () => {
      if (!(amount > 0)) throw new Error("Enter the amount received");
      requireMethod(method);
      const { data, error } = await supabase.rpc("record_payment", {
        payload: {
          factory_id: factoryId,
          customer_id: customerId,
          sale_id: sale?.id ?? null,
          amount,
          payment_method: method,
          payment_date: date,
          remarks: remarks.trim() || (sale ? `Payment for ${sale.invoice_number}` : null),
          idempotency_key: idempotencyKey,
        } as never,
      });
      if (error) throw error;
      return data as { payment_id?: string; receipt_number?: string; credit_added?: number };
    },
    onSuccess: (res) => {
      const extra = Number(res?.credit_added ?? 0);
      toast.success(
        `Receipt ${res?.receipt_number ?? ""} recorded${extra > 0 ? ` — ${money(extra)} kept as advance` : ""}`,
      );
      logAudit({
        action: "payment",
        entity: "payments_received",
        entityId: res?.payment_id,
        factoryId,
      });
      for (const key of [
        "acct-postings",
        "acct-distributors",
        "acct-distributor-invoices",
        "acct-distributor-payments",
        "acct-sales",
        "acct-payments",
        "credit-sales",
        "acct-customer-money",
        "acct-customer-sales",
      ])
        qc.invalidateQueries({ queryKey: [key] });
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent className="max-w-md">
      <DialogHeader>
        <DialogTitle>Payment from {customerName}</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <p className="text-sm text-muted-foreground">
          {sale
            ? `Against invoice ${sale.invoice_number}, which has ${money(owedNow)} unpaid.`
            : `${customerName} owes ${money(owed)} in total. The payment clears their oldest invoices first; anything more is kept as their advance.`}
        </p>
        {advanceHeld > 0 && (
          <p className="rounded-md border border-success/40 bg-success/10 p-2 text-sm">
            {customerName} already has <b>{money(advanceHeld)}</b> with us (advance). Every new
            supply is paid from it automatically -- record only money actually received now.
          </p>
        )}
        {sale && adjustable && (
          <Button
            type="button"
            variant="outline"
            size="sm"
            className="w-fit gap-2"
            onClick={() => setAdjusting(true)}
          >
            <Percent className="h-4 w-4" /> Discount / surcharge per product
          </Button>
        )}
        <div className="grid grid-cols-2 gap-3">
          <div>
            <Label>Amount</Label>
            <MoneyInput value={amount} onChange={setAmount} />
          </div>
          <div>
            <Label>Method</Label>
            <Select value={method} onValueChange={(v) => setMethod(v as typeof method)}>
              <SelectTrigger>
                <SelectValue placeholder="Choose…" />
              </SelectTrigger>
              <SelectContent>
                {METHODS.map((m) => (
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
          <Input value={remarks} onChange={(e) => setRemarks(e.target.value)} />
        </div>
      </div>
      <DialogFooter>
        <Button disabled={save.isPending || !(amount > 0) || !method} onClick={() => save.mutate()}>
          {save.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          Record payment
        </Button>
      </DialogFooter>
      {sale && (
        <Dialog open={adjusting} onOpenChange={setAdjusting}>
          {adjusting && (
            <SaleAdjustDialog
              sale={sale}
              currency="NGN"
              onDone={(balance) => {
                setAdjusting(false);
                if (balance != null) {
                  setOwedNow(balance);
                  setAmount(Math.max(balance, 0));
                }
              }}
            />
          )}
        </Dialog>
      )}
    </DialogContent>
  );
}
