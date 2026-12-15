import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Loader2, Plus, Trash2 } from "lucide-react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { num } from "@/lib/format";
import { shortLines } from "@/lib/stock-short";
import { StockShortNotice } from "@/components/warehouse/stock-short";
import { useMyProductMatcher } from "@/lib/product-rules";
import {
  CorrectionDateReason,
  type Product,
  useFinishedProducts,
} from "@/components/warehouse/correct-posting";
import { Button } from "@/components/ui/button";
import {
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { MoneyInput } from "@/components/ui/money-input";
import { Textarea } from "@/components/ui/textarea";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";

type Gift = {
  id: string;
  gift_number: string;
  gift_date: string;
  recipient: string | null;
  notes: string | null;
  chairmans_gift_items: { product_id: string; quantity: number }[];
};

// Correct and repost a Chairman's gift (user, 2026-12-07), like a posting to a
// marketer or office delivery: who it was for, the date, the products
// (correct_chairmans_gift, 20261207120000). It keeps its number and its day;
// stock moves only by the difference.
export function CorrectGiftDialog({
  factoryId,
  giftNumber,
  onDone,
}: {
  factoryId: string;
  giftNumber: string;
  onDone: () => void;
}) {
  const qc = useQueryClient();
  const gift = useQuery({
    queryKey: ["correct-gift", factoryId, giftNumber],
    // Always the gift as it stands now, never an earlier correction's copy.
    gcTime: 0,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("chairmans_gifts" as never)
        .select(
          "id,gift_number,gift_date,recipient,notes,chairmans_gift_items(product_id,quantity)",
        )
        .eq("factory_id", factoryId)
        .eq("gift_number", giftNumber)
        .maybeSingle();
      if (error) throw error;
      if (!data) throw new Error(`${giftNumber} not found`);
      return data as unknown as Gift;
    },
  });
  const products = useFinishedProducts(factoryId);
  const error = (gift.error ?? products.error) as Error | null;

  if (!gift.data || !products.data)
    return (
      <DialogContent className="max-w-2xl">
        <DialogHeader>
          <DialogTitle>Correct {giftNumber}</DialogTitle>
        </DialogHeader>
        <p
          className={`py-6 text-center text-sm ${error ? "text-destructive" : "text-muted-foreground"}`}
        >
          {error ? error.message : "Loading…"}
        </p>
      </DialogContent>
    );
  return (
    <CorrectGiftForm
      gift={gift.data}
      products={products.data}
      onDone={() => {
        void qc.invalidateQueries();
        onDone();
      }}
    />
  );
}

function CorrectGiftForm({
  gift,
  products,
  onDone,
}: {
  gift: Gift;
  products: Product[];
  onDone: () => void;
}) {
  const mine = useMyProductMatcher();
  const [original] = useState(() =>
    gift.chairmans_gift_items.map((it, i) => ({
      key: i + 1,
      product_id: it.product_id,
      quantity: Number(it.quantity),
    })),
  );
  const [lines, setLines] = useState(original);
  const [nextKey, setNextKey] = useState(original.length + 1);
  const [recipient, setRecipient] = useState(gift.recipient ?? "");
  const [notes, setNotes] = useState(gift.notes ?? "");
  const [date, setDate] = useState(gift.gift_date.slice(0, 10));
  const [reason, setReason] = useState("");

  const onGift = (pid: string) =>
    original.filter((l) => l.product_id === pid).reduce((s, l) => s + l.quantity, 0);
  // Warehouse stock plus what this gift already took.
  const stockOf = (pid: string) =>
    Number(products.find((p) => p.id === pid)?.current_stock ?? 0) + onGift(pid);
  // The officer's own products, and whatever is already on the gift.
  const choices = products.filter((p) => mine(p.name) || onGift(p.id) > 0);
  const locked = (pid: string) => {
    const p = products.find((x) => x.id === pid);
    return !!pid && (!p || !mine(p.name));
  };
  const update = (key: number, patch: { product_id?: string; quantity?: number }) =>
    setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...patch } : l)));

  const short = shortLines(
    lines.filter((l) => !locked(l.product_id)),
    products,
    stockOf,
  );

  const run = useMutation({
    mutationFn: async () => {
      const clean = lines.filter((l) => l.product_id && l.quantity > 0);
      if (clean.length === 0) throw new Error("Add at least one product and quantity");
      const { error } = await supabase.rpc(
        "correct_chairmans_gift" as never,
        {
          p_id: gift.id,
          payload: {
            recipient: recipient.trim() || null,
            notes: notes.trim() || null,
            gift_date: date,
            reason: reason.trim(),
            items: clean.map((l) => ({ product_id: l.product_id, quantity: l.quantity })),
          },
        } as never,
      );
      if (error) {
        if (/could not find the function/i.test(error.message))
          throw new Error(
            "The gift correction is not in the database yet — run SQL 20261207120000 in the Supabase SQL Editor.",
          );
        throw error;
      }
    },
    onSuccess: () => {
      toast.success(`${gift.gift_number} corrected and reposted`);
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent className="max-h-[90vh] max-w-2xl overflow-y-auto">
      <DialogHeader>
        <DialogTitle>Correct {gift.gift_number}</DialogTitle>
        <DialogDescription>
          Change who or what the gift was for, the date or the products, then repost. It keeps its
          number, and Warehouse stock moves only by what you change.
        </DialogDescription>
      </DialogHeader>
      <div className="grid gap-3">
        <div>
          <Label htmlFor="gift-recipient">Given to / purpose</Label>
          <Input
            id="gift-recipient"
            value={recipient}
            onChange={(e) => setRecipient(e.target.value)}
            placeholder="e.g. Christmas gift"
          />
        </div>
        <CorrectionDateReason
          date={date}
          setDate={setDate}
          original={gift.gift_date.slice(0, 10)}
          reason={reason}
          setReason={setReason}
          placeholder="e.g. posted as Home Use, it was a Christmas gift"
        />
        {lines.map((l) => (
          <div key={l.key} className="grid grid-cols-[1fr_7rem_auto] items-end gap-2">
            <div>
              <Label className="text-xs">Product</Label>
              <Select
                value={l.product_id}
                disabled={locked(l.product_id)}
                onValueChange={(v) => update(l.key, { product_id: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Choose" />
                </SelectTrigger>
                <SelectContent>
                  {choices.map((p) => (
                    <SelectItem key={p.id} value={p.id}>
                      {p.name} ({num(stockOf(p.id))} {p.unit})
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div>
              <Label className="text-xs">Qty</Label>
              <MoneyInput
                min={0}
                value={l.quantity}
                disabled={locked(l.product_id)}
                onChange={(v) => update(l.key, { quantity: v })}
              />
            </div>
            <Button
              variant="ghost"
              size="icon"
              title="Remove"
              aria-label="Remove product"
              disabled={locked(l.product_id)}
              onClick={() => setLines((ls) => ls.filter((x) => x.key !== l.key))}
            >
              <Trash2 className="h-4 w-4 text-destructive" />
            </Button>
            {!!l.product_id && !locked(l.product_id) && l.quantity > stockOf(l.product_id) && (
              <p className="col-span-3 text-xs text-destructive">
                Only {num(stockOf(l.product_id))} available.
              </p>
            )}
          </div>
        ))}
        <div>
          <Button
            variant="outline"
            size="sm"
            className="gap-2"
            onClick={() => {
              setLines((ls) => [...ls, { key: nextKey, product_id: "", quantity: 0 }]);
              setNextKey((k) => k + 1);
            }}
          >
            <Plus className="h-4 w-4" /> Add product
          </Button>
        </div>
        <div>
          <Label htmlFor="gift-notes">Notes</Label>
          <Textarea
            id="gift-notes"
            rows={2}
            value={notes}
            onChange={(e) => setNotes(e.target.value)}
          />
        </div>
        <StockShortNotice short={short} />
      </div>
      <DialogFooter>
        <Button
          onClick={() => run.mutate()}
          disabled={run.isPending || !reason.trim() || short.length > 0}
        >
          {run.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          Repost corrected
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}
