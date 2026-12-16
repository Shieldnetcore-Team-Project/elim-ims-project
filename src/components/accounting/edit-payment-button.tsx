import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { Loader2, Pencil, Trash2 } from "lucide-react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { todayLagos } from "@/lib/dates";
import { money } from "@/lib/format";
import { usePermissions } from "@/lib/permissions";
import { MoneyInput } from "@/components/ui/money-input";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";

const METHODS = ["cash", "transfer", "pos", "card", "cheque"];

export type EditablePayment = {
  id: string;
  // Receipt or remittance number.
  number: string;
  amount: number;
  method: string | null | undefined;
  date: string;
  status?: string | null;
};

// The pencil beside a payment already recorded (user, 2026-12-16: 55,000
// entered for 5,500). "payment": a customer's / distributor's, correct_payment;
// "remittance": cash a marketer handed in, correct_rep_remittance. Shows only
// to whoever may record that kind of payment, and not on a reversed one.
export function EditPaymentButton({
  kind,
  payment,
  party,
}: {
  kind: "payment" | "remittance";
  payment: EditablePayment;
  party?: string | null;
}) {
  const perms = usePermissions();
  const [open, setOpen] = useState(false);
  const allowed =
    kind === "payment"
      ? perms.canWrite("payments") || perms.canWrite("debts")
      : perms.canPost("distribution");
  if (!allowed || ["reversed", "rejected", "cancelled"].includes(payment.status ?? "")) return null;
  return (
    // Clicks in the dialog must not reach the table row it sits in.
    <span onClick={(e) => e.stopPropagation()}>
      <Button
        variant="ghost"
        size="icon"
        title="Wrong amount, method or date? Correct it"
        aria-label={`Correct ${payment.number}`}
        onClick={() => setOpen(true)}
      >
        <Pencil className="h-4 w-4" />
      </Button>
      <Dialog open={open} onOpenChange={setOpen}>
        {open && (
          <EditPaymentDialog
            kind={kind}
            payment={payment}
            party={party}
            onDone={() => setOpen(false)}
          />
        )}
      </Dialog>
    </span>
  );
}

function EditPaymentDialog({
  kind,
  payment,
  party,
  onDone,
}: {
  kind: "payment" | "remittance";
  payment: EditablePayment;
  party?: string | null;
  onDone: () => void;
}) {
  const qc = useQueryClient();
  const was = {
    amount: Number(payment.amount),
    method: payment.method ?? "cash",
    date: payment.date.slice(0, 10),
  };
  const [amount, setAmount] = useState(was.amount);
  const [method, setMethod] = useState(was.method);
  const [date, setDate] = useState(was.date);
  const [reason, setReason] = useState("");
  const [removing, setRemoving] = useState(false);
  const same = amount === was.amount && method === was.method && date === was.date;

  const save = useMutation({
    mutationFn: async (remove: boolean) => {
      const args = {
        p_amount: remove ? 0 : amount,
        p_method: remove || method === was.method ? null : method,
        p_date: remove || date === was.date ? null : date,
        p_reason: reason.trim() || null,
      };
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPCs newer than the generated types
      const { data, error } = await (supabase as any).rpc(
        kind === "payment" ? "correct_payment" : "correct_rep_remittance",
        kind === "payment" ? { p_payment: payment.id, ...args } : { p_id: payment.id, ...args },
      );
      if (error) throw error;
      return data as { advance?: number | null; owed?: number | null };
    },
    onSuccess: (res, remove) => {
      const now =
        res?.owed == null
          ? ""
          : Number(res.owed) > 0
            ? ` — now owes ${money(Number(res.owed))}`
            : Number(res.advance) > 0
              ? ` — advance now ${money(Number(res.advance))}`
              : " — nothing owed";
      toast.success(
        remove ? `${payment.number} removed${now}` : `${payment.number} corrected${now}`,
      );
      // Balances, invoices, statements, commission: all read it.
      void qc.invalidateQueries();
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent className="max-w-md">
      <DialogHeader>
        <DialogTitle>Correct {payment.number}</DialogTitle>
        <DialogDescription>
          {party ? `${party} · ` : ""}recorded as {money(was.amount)},{" "}
          {was.method === "pos" ? "POS" : was.method.replace(/_/g, " ")}. The account is worked out
          again with the right figure; the old one stays in the audit trail.
        </DialogDescription>
      </DialogHeader>
      <div className="grid gap-3">
        <div>
          <Label>Correct amount</Label>
          <MoneyInput value={amount} onChange={setAmount} />
        </div>
        <div className="grid grid-cols-2 gap-3">
          <div>
            <Label>Method</Label>
            <Select value={method} onValueChange={setMethod}>
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {METHODS.map((m) => (
                  <SelectItem key={m} value={m} className="capitalize">
                    {m === "pos" ? "POS" : m}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div>
            <Label>Date paid</Label>
            <Input
              type="date"
              value={date}
              max={todayLagos()}
              onChange={(e) => setDate(e.target.value)}
            />
          </div>
        </div>
        <div>
          <Label>Reason (optional)</Label>
          <Input
            value={reason}
            onChange={(e) => setReason(e.target.value)}
            placeholder="e.g. one zero too many"
          />
        </div>
        {removing && (
          <p className="rounded-md border border-destructive/40 bg-destructive/10 p-2 text-sm text-destructive">
            Take {payment.number} ({money(was.amount)}) off the account altogether? Use this when it
            was entered twice or for the wrong person.
          </p>
        )}
      </div>
      <DialogFooter className="gap-2 sm:justify-between">
        {removing ? (
          <>
            <Button variant="outline" disabled={save.isPending} onClick={() => setRemoving(false)}>
              Keep it
            </Button>
            <Button
              variant="destructive"
              disabled={save.isPending}
              onClick={() => save.mutate(true)}
            >
              {save.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
              Yes, remove it
            </Button>
          </>
        ) : (
          <>
            <Button
              variant="ghost"
              className="gap-2 text-destructive"
              disabled={save.isPending}
              onClick={() => setRemoving(true)}
            >
              <Trash2 className="h-4 w-4" /> Remove payment
            </Button>
            <Button
              disabled={save.isPending || same || amount <= 0 || !date}
              onClick={() => save.mutate(false)}
            >
              {save.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
              Save correction
            </Button>
          </>
        )}
      </DialogFooter>
    </DialogContent>
  );
}
