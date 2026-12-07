import { useMemo, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { Check, ChevronsUpDown } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { fetchAll } from "@/lib/metrics";
import { money } from "@/lib/format";
import { todayLagos } from "@/lib/dates";
import { useStartMethod } from "@/lib/payment-method-start";
import { cn } from "@/lib/utils";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { MoneyInput } from "@/components/ui/money-input";
import { Textarea } from "@/components/ui/textarea";
import { DialogContent, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import {
  Command,
  CommandEmpty,
  CommandGroup,
  CommandInput,
  CommandItem,
  CommandList,
} from "@/components/ui/command";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";

// Record Payment (user, 2026-12-07): pick who is paying and see everything
// they owe, not one invoice. The payment clears their oldest credit first
// (balances brought forward included) and anything more is kept as their
// advance -- record_payment does both. One invoice can still be paid first.

export type PaymentMethod = "cash" | "transfer" | "pos" | "card" | "cheque" | "credit";
export type PaymentInput = {
  customer_id: string | null;
  debt_id: string | null;
  amount: number;
  method: PaymentMethod;
  remarks: string;
  date: string;
  customer_name: string;
  invoice_number: string;
  collected_by_rep: string | null;
};

type Customer = {
  id: string;
  name: string;
  phone: string | null;
  sales_rep_id: string | null;
  outstanding_balance: number | null;
  credit_balance: number | null;
};
type Debt = {
  id: string;
  customer_id: string | null;
  outstanding: number;
  created_at: string;
  sales: { invoice_number: string; sale_date: string; customer_name: string | null } | null;
};
// Someone who can pay: a customer, or a walk-in's single unpaid sale.
type Payer = {
  key: string;
  customerId: string | null;
  debtId: string | null;
  name: string;
  phone: string | null;
  repId: string | null;
  owes: number;
  advance: number;
};

const dateOf = (d: Debt) =>
  new Date(d.sales?.sale_date ?? d.created_at).toLocaleDateString("en-GB");
const invoiceOf = (d: Debt) => d.sales?.invoice_number ?? "Balance b/f or adjustment";

export function RecordPaymentDialog({
  factoryId,
  reps,
  onSubmit,
  saving,
}: {
  factoryId: string;
  reps: { id: string; full_name: string }[];
  onSubmit: (v: PaymentInput) => void;
  saving: boolean;
}) {
  const customers = useQuery({
    queryKey: ["payment-customers", factoryId],
    staleTime: 0,
    queryFn: () =>
      fetchAll<Customer>((from, to) =>
        supabase
          .from("customers")
          .select("id,name,phone,sales_rep_id,outstanding_balance,credit_balance")
          .eq("factory_id", factoryId)
          .is("removed_at", null)
          .order("name")
          .order("id")
          .range(from, to),
      ),
  });
  // Every open credit, oldest first -- the order a payment clears them in.
  const debts = useQuery({
    queryKey: ["payment-debts", factoryId],
    staleTime: 0,
    queryFn: () =>
      fetchAll<Debt>((from, to) =>
        supabase
          .from("debts")
          .select(
            "id,customer_id,outstanding,created_at,sales(invoice_number,sale_date,customer_name)",
          )
          .eq("factory_id", factoryId)
          .neq("status", "paid")
          .gt("outstanding", 0)
          .order("created_at")
          .order("id")
          .range(from, to),
      ),
  });

  const payers = useMemo<Payer[]>(() => {
    const known: Payer[] = (customers.data ?? []).map((c) => ({
      key: c.id,
      customerId: c.id,
      debtId: null,
      name: c.name,
      phone: c.phone,
      repId: c.sales_rep_id,
      owes: Number(c.outstanding_balance ?? 0),
      advance: Number(c.credit_balance ?? 0),
    }));
    const walkIns: Payer[] = (debts.data ?? [])
      .filter((d) => !d.customer_id)
      .map((d) => ({
        key: d.id,
        customerId: null,
        debtId: d.id,
        name: `${d.sales?.customer_name || "Walk-in"} (${invoiceOf(d)})`,
        phone: null,
        repId: null,
        owes: Number(d.outstanding),
        advance: 0,
      }));
    // Who owes most first, then everyone else by name (for an advance).
    return [...known, ...walkIns].sort((a, b) => b.owes - a.owes || a.name.localeCompare(b.name));
  }, [customers.data, debts.data]);

  const [payerKey, setPayerKey] = useState("");
  const [debtId, setDebtId] = useState("all");
  const [repId, setRepId] = useState("none");
  const [amount, setAmount] = useState(0);
  const [method, setMethod] = useState<PaymentMethod>(useStartMethod<PaymentMethod>("cash"));
  const [remarks, setRemarks] = useState("");
  const [date, setDate] = useState(todayLagos());

  const payer = payers.find((p) => p.key === payerKey);
  const open = (debts.data ?? []).filter(
    (d) => payer?.customerId && d.customer_id === payer.customerId,
  );
  const target = open.find((d) => d.id === debtId);
  const owes = payer?.owes ?? 0;
  const left = Math.max(owes - amount, 0);
  const advance = Math.max(amount - owes, 0);
  // A walk-in has no account to hold an advance.
  const tooMuch = !!payer && !payer.customerId && advance > 0;

  const pick = (p: Payer) => {
    setPayerKey(p.key);
    setDebtId("all");
    setAmount(0);
    setRepId(reps.some((r) => r.id === p.repId) ? p.repId! : "none");
  };

  return (
    <DialogContent className="max-h-[90vh] overflow-y-auto">
      <DialogHeader>
        <DialogTitle>Record Payment</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <div>
          <Label>Customer / office delivery</Label>
          <PayerPicker
            payers={payers}
            payer={payer}
            onPick={pick}
            status={
              customers.isError || debts.isError
                ? ((customers.error ?? debts.error) as { message?: string }).message ||
                  "Could not load the customers."
                : customers.isLoading || debts.isLoading
                  ? "Loading…"
                  : "No customer found."
            }
          />
        </div>

        {payer && (
          <div className="space-y-2 rounded-lg border bg-muted/40 p-3">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div>
                <div className="text-xs text-muted-foreground">Total owing</div>
                <div className={cn("text-xl font-semibold", owes > 0 && "text-destructive")}>
                  {money(owes)}
                </div>
              </div>
              {payer.advance > 0 && (
                <div className="text-right">
                  <div className="text-xs text-muted-foreground">Advance held</div>
                  <div className="font-semibold text-success">{money(payer.advance)}</div>
                </div>
              )}
              {owes > 0 && (
                <Button
                  type="button"
                  size="sm"
                  variant="outline"
                  onClick={() => {
                    setDebtId("all");
                    setAmount(owes);
                  }}
                >
                  Pay all
                </Button>
              )}
            </div>
            {open.length > 0 && (
              <div className="max-h-32 overflow-y-auto border-t pt-2 text-xs">
                {open.map((d) => (
                  <div key={d.id} className="flex justify-between gap-2 py-0.5">
                    <span>
                      {dateOf(d)} · {invoiceOf(d)}
                    </span>
                    <span className="whitespace-nowrap">{money(Number(d.outstanding))}</span>
                  </div>
                ))}
              </div>
            )}
          </div>
        )}

        {open.length > 1 && (
          <div>
            <Label>Pay towards</Label>
            <Select
              value={debtId}
              onValueChange={(v) => {
                setDebtId(v);
                const d = open.find((x) => x.id === v);
                if (d) setAmount(Number(d.outstanding));
              }}
            >
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="all">All they owe, oldest first</SelectItem>
                {open.map((d) => (
                  <SelectItem key={d.id} value={d.id}>
                    {dateOf(d)} · {invoiceOf(d)} · {money(Number(d.outstanding))}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
        )}

        <div className="grid grid-cols-2 gap-3">
          <div>
            <Label>Amount paid</Label>
            <MoneyInput value={amount} onChange={setAmount} />
          </div>
          <div>
            <Label>Date</Label>
            <Input type="date" value={date} onChange={(e) => setDate(e.target.value)} />
          </div>
        </div>
        {payer && amount > 0 && (
          <p className={cn("text-sm", tooMuch ? "text-destructive" : "text-muted-foreground")}>
            {tooMuch
              ? `A walk-in cannot pay more than the ${money(owes)} owed. Register them as a customer to hold an advance.`
              : advance > 0
                ? owes > 0
                  ? `Clears all ${money(owes)} owed; ${money(advance)} is kept as advance.`
                  : `${money(advance)} is kept as advance for their next supply.`
                : left > 0
                  ? `Still owing after this payment: ${money(left)}.`
                  : "Clears everything owed."}
          </p>
        )}

        <div>
          <Label>Method</Label>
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
        {reps.length > 0 && (
          <div>
            <Label>Collected by marketer</Label>
            <Select value={repId} onValueChange={setRepId}>
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="none">— Paid at the office —</SelectItem>
                {reps.map((r) => (
                  <SelectItem key={r.id} value={r.id}>
                    {r.full_name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            {repId !== "none" && (
              <p className="mt-1 text-xs text-muted-foreground">
                Shows on the marketer&apos;s account; don&apos;t also record it as a remittance.
              </p>
            )}
          </div>
        )}
        <div>
          <Label>Remarks</Label>
          <Textarea rows={2} value={remarks} onChange={(e) => setRemarks(e.target.value)} />
        </div>
      </div>
      <DialogFooter>
        <Button
          disabled={saving || !payer || amount <= 0 || !method || !date || tooMuch}
          onClick={() =>
            payer &&
            onSubmit({
              customer_id: payer.customerId,
              debt_id: payer.debtId ?? target?.id ?? null,
              customer_name: payer.name,
              invoice_number: target?.sales?.invoice_number ?? "",
              amount,
              method,
              remarks,
              date,
              collected_by_rep: repId === "none" ? null : repId,
            })
          }
        >
          {saving ? "Saving…" : "Record & Print Receipt"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

function PayerPicker({
  payers,
  payer,
  onPick,
  status,
}: {
  payers: Payer[];
  payer: Payer | undefined;
  onPick: (p: Payer) => void;
  status: string;
}) {
  const [open, setOpen] = useState(false);
  const [search, setSearch] = useState("");
  const q = search.trim().toLowerCase();
  const shown = q
    ? payers.filter((p) => p.name.toLowerCase().includes(q) || (p.phone ?? "").includes(q))
    : payers;
  const owing = (p: Payer) =>
    p.owes > 0 ? (
      <span className="whitespace-nowrap font-medium text-destructive">owes {money(p.owes)}</span>
    ) : p.advance > 0 ? (
      <span className="whitespace-nowrap text-success">advance {money(p.advance)}</span>
    ) : (
      <span className="whitespace-nowrap text-muted-foreground">owes nothing</span>
    );
  return (
    // modal: so the list scrolls with the wheel inside the dialog.
    <Popover
      modal
      open={open}
      onOpenChange={(v) => {
        setOpen(v);
        if (!v) setSearch("");
      }}
    >
      <PopoverTrigger asChild>
        <Button
          type="button"
          variant="outline"
          role="combobox"
          aria-expanded={open}
          className="w-full justify-between gap-2 font-normal"
        >
          <span className="truncate">{payer ? payer.name : "Choose who is paying…"}</span>
          <ChevronsUpDown className="h-4 w-4 shrink-0 opacity-50" />
        </Button>
      </PopoverTrigger>
      <PopoverContent className="w-(--radix-popover-trigger-width) p-0" align="start">
        <Command shouldFilter={false}>
          <CommandInput
            placeholder="Search name or phone…"
            value={search}
            onValueChange={setSearch}
          />
          <CommandList>
            {shown.length === 0 && <CommandEmpty>{status}</CommandEmpty>}
            <CommandGroup>
              {shown.map((p) => (
                <CommandItem
                  key={p.key}
                  value={p.key}
                  onSelect={() => {
                    onPick(p);
                    setSearch("");
                    setOpen(false);
                  }}
                >
                  <Check
                    className={cn("h-4 w-4", payer?.key === p.key ? "opacity-100" : "opacity-0")}
                  />
                  <span className="flex-1 truncate">{p.name}</span>
                  {owing(p)}
                </CommandItem>
              ))}
            </CommandGroup>
          </CommandList>
        </Command>
      </PopoverContent>
    </Popover>
  );
}
