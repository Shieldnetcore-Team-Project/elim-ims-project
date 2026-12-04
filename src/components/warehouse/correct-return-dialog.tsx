import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Loader2, Pencil } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { num } from "@/lib/format";
import {
  CorrectionReasonField,
  CorrectReturnDateButton,
  ReturnDateField,
} from "@/components/shared/return-date";
import type { DayReturn } from "@/lib/day-returns";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { useMyProductMatcher } from "@/lib/product-rules";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";

// The Warehouse edits a marketer's / the shop's return in place
// (correct_rep_return, supabase/migrations/20261103120000_edit_rep_return_in_place.sql):
// the same return takes the new figures at once, stock and jugs move by the
// difference, and the audit log keeps the old figures and the reason -- no
// second record (user, 2026-11-03; reason required since 2026-11-09). Every
// line at 0 removes the return. A wrong product (user, 2026-12-04: "correct
// returns of products in cases where they make an error of returning wrong
// products"): set it to 0 and add the right one from what the party holds --
// "Add the right product" -- on the same return; correct_rep_return moves the
// wrong one back to them and the right one into the Warehouse.

export type CorrectableReturn = {
  id: string;
  return_number: string;
  return_date: string;
  party: string;
  lines: { product_id: string; name: string; unit: string; quantity: number }[];
};

export function CorrectReturnDialog({
  ret,
  onClose,
}: {
  ret: CorrectableReturn;
  onClose: () => void;
}) {
  const qc = useQueryClient();
  // Two lines of one product are one figure here.
  const entered = Object.values(
    ret.lines.reduce<Record<string, CorrectableReturn["lines"][number]>>((m, l) => {
      m[l.product_id] = m[l.product_id]
        ? { ...m[l.product_id], quantity: m[l.product_id].quantity + l.quantity }
        : { ...l };
      return m;
    }, {}),
  );
  const [qty, setQty] = useState<Record<string, number>>(
    Object.fromEntries(entered.map((l) => [l.product_id, l.quantity])),
  );
  // Products the party still holds, for the right product.
  const mine = useMyProductMatcher();
  const held = useQuery({
    queryKey: ["correct-return-held", ret.id],
    queryFn: async () => {
      const { data: r, error: e1 } = await supabase
        .from("rep_returns")
        .select("sales_rep_id")
        .eq("id", ret.id)
        .maybeSingle();
      if (e1) throw e1;
      if (!r?.sales_rep_id) return [];
      const { data, error } = await supabase
        .from("rep_stock")
        .select("quantity,product_id,products(name,unit)")
        .eq("sales_rep_id", r.sales_rep_id)
        .gt("quantity", 0);
      if (error) throw error;
      return (
        (data ?? []) as unknown as {
          quantity: number;
          product_id: string;
          products: { name: string; unit: string } | null;
        }[]
      ).map((h) => ({
        product_id: h.product_id,
        name: h.products?.name ?? "Product",
        unit: h.products?.unit ?? "",
        holding: Number(h.quantity),
      }));
    },
  });
  const [added, setAdded] = useState<CorrectableReturn["lines"]>([]);
  const lines = [...entered, ...added];
  const addable = (held.data ?? []).filter(
    (h) => !lines.some((l) => l.product_id === h.product_id) && mine(h.name),
  );
  const [date, setDate] = useState(ret.return_date.slice(0, 10));
  const [reason, setReason] = useState("");
  const total = Object.values(qty).reduce((t, v) => t + v, 0);
  const changed =
    date !== ret.return_date.slice(0, 10) ||
    lines.some((l) => (qty[l.product_id] ?? 0) !== l.quantity);
  const holdingOf = (id: string) => held.data?.find((h) => h.product_id === id)?.holding;

  const save = useMutation({
    mutationFn: async () => {
      if (!reason.trim()) throw new Error("Enter the reason for the correction");
      const { data, error } = await supabase.rpc(
        "correct_rep_return" as never,
        {
          p_id: ret.id,
          payload: {
            return_date: date,
            reason: reason.trim(),
            items: lines
              .map((l) => ({ product_id: l.product_id, quantity_returned: qty[l.product_id] ?? 0 }))
              .filter((i) => i.quantity_returned > 0),
          },
        } as never,
      );
      if (error) throw error;
      return data as unknown as { return_number: string; removed: boolean };
    },
    onSuccess: (r) => {
      toast.success(
        r.removed
          ? `${r.return_number} removed — the goods are back with ${ret.party}`
          : `${r.return_number} updated`,
      );
      for (const key of [
        "dist-returns",
        "dispatch-open-returns",
        "warehouse-party",
        "warehouse-party-holding",
        "warehouse-party-van",
        "warehouse-transactions",
        "dist-rep-activity",
        "finished-goods",
      ])
        qc.invalidateQueries({ queryKey: [key] });
      onClose();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="max-h-[90vh] max-w-lg overflow-y-auto">
        <DialogHeader>
          <DialogTitle>
            Correct return {ret.return_number} — {ret.party}
          </DialogTitle>
          <DialogDescription>
            Enter what really came back. The return is updated at once and stock and jugs follow.
            All lines at 0 removes the return.
          </DialogDescription>
        </DialogHeader>
        <ReturnDateField value={date} onChange={setDate} />
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Product</TableHead>
              <TableHead className="text-right">Entered</TableHead>
              <TableHead className="w-28 text-right">Correct figure</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {lines.map((l) => (
              <TableRow key={l.product_id}>
                <TableCell>
                  {l.name}
                  {added.some((a) => a.product_id === l.product_id) && (
                    <div className="text-xs text-muted-foreground">
                      added · holding {num(holdingOf(l.product_id) ?? 0)} {l.unit}
                    </div>
                  )}
                </TableCell>
                <TableCell className="text-right text-muted-foreground">
                  {added.some((a) => a.product_id === l.product_id)
                    ? "—"
                    : `${num(l.quantity)} ${l.unit}`}
                </TableCell>
                <TableCell className="text-right">
                  <Input
                    type="number"
                    min={0}
                    className="ml-auto w-24 text-right"
                    value={qty[l.product_id] ?? 0}
                    onChange={(e) =>
                      setQty((q) => ({
                        ...q,
                        [l.product_id]: Math.max(0, Number(e.target.value) || 0),
                      }))
                    }
                  />
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
        {addable.length > 0 && (
          <div className="space-y-1">
            <Select
              value=""
              onValueChange={(id) => {
                const h = addable.find((x) => x.product_id === id);
                if (!h) return;
                setAdded((a) => [
                  ...a,
                  { product_id: h.product_id, name: h.name, unit: h.unit, quantity: 0 },
                ]);
                setQty((q) => ({ ...q, [h.product_id]: 0 }));
              }}
            >
              <SelectTrigger className="h-9">
                <SelectValue placeholder="+ Add the right product (wrong product returned)" />
              </SelectTrigger>
              <SelectContent>
                {addable.map((h) => (
                  <SelectItem key={h.product_id} value={h.product_id}>
                    {h.name} — holding {num(h.holding)} {h.unit}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            <p className="text-xs text-muted-foreground">
              Wrong product? Set it to 0 above, add the right one here with what really came back,
              and save — the same return is re-posted.
            </p>
          </div>
        )}
        <CorrectionReasonField
          value={reason}
          onChange={setReason}
          placeholder="e.g. 50cl came back, 75cl was picked by mistake"
        />
        <DialogFooter>
          <Button variant="outline" onClick={onClose}>
            Cancel
          </Button>
          <Button
            variant={total === 0 ? "destructive" : "default"}
            disabled={!changed || !reason.trim() || save.isPending}
            onClick={() => save.mutate()}
          >
            {save.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
            {total === 0 ? "Remove return" : "Save"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

// The returns already entered for a marketer / the shop on the chosen day,
// inside the Return box: each can be corrected (figures, or removed) or moved
// to its right day from here (user, 2026-11-03). Pick a day on the box's
// calendar to see that day's returns.
export function DayReturnsPanel({
  party,
  date,
  earlier,
  canCorrect,
}: {
  party: string;
  date: string;
  earlier: {
    rows: DayReturn[];
    isLoading: boolean;
    error: Error | null;
  };
  canCorrect: boolean;
}) {
  const [correcting, setCorrecting] = useState<DayReturn | null>(null);
  const day = new Date(`${date}T00:00:00`).toLocaleDateString(undefined, {
    day: "numeric",
    month: "short",
    year: "numeric",
  });
  if (earlier.error)
    return (
      <p className="text-xs text-destructive">
        Couldn&apos;t load the returns already entered: {earlier.error.message}
      </p>
    );
  if (earlier.isLoading) return null;
  if (earlier.rows.length === 0)
    return (
      <p className="text-xs text-muted-foreground">
        Nothing returned by {party} on {day} yet. To correct an earlier return, pick its day on the
        calendar above.
      </p>
    );
  return (
    <div className="space-y-2 rounded-md border border-warning/40 bg-warning/5 p-2 text-xs">
      <div className="font-medium">
        Already entered for {day} — what you enter below adds to it (Total column).
        {canCorrect && " Use ✎ to correct a wrong figure or remove it, or the calendar to move it."}
      </div>
      {earlier.rows.map((r) => {
        const inPosting = r.carried && r.carried.status !== "reversed";
        return (
          <div
            key={r.id}
            className="flex flex-wrap items-center gap-2 rounded border bg-background p-1.5"
          >
            <span className="font-mono">{r.return_number}</span>
            {r.received_at && (
              <span className="text-muted-foreground">
                {new Date(r.received_at).toLocaleTimeString([], {
                  hour: "2-digit",
                  minute: "2-digit",
                })}
              </span>
            )}
            <span className="flex-1">
              {(r.rep_return_items ?? [])
                .map(
                  (i) => `${i.products?.name ?? "Product"} × ${num(Number(i.quantity_returned))}`,
                )
                .join(", ")}
            </span>
            {inPosting ? (
              <span className="text-muted-foreground">
                Added to {r.carried!.dispatch_number} — correct that posting
              </span>
            ) : (
              canCorrect &&
              r.status === "completed" && (
                <span className="flex">
                  <Button
                    variant="ghost"
                    size="icon"
                    className="h-7 w-7"
                    title="Correct this return (wrong figure, or entered by mistake)"
                    onClick={() => setCorrecting(r)}
                  >
                    <Pencil className="h-4 w-4" />
                  </Button>
                  <CorrectReturnDateButton
                    kind="rep"
                    reference={r.return_number}
                    date={r.return_date}
                  />
                </span>
              )
            )}
          </div>
        );
      })}
      {correcting && (
        <CorrectReturnDialog
          ret={{
            id: correcting.id,
            return_number: correcting.return_number,
            return_date: correcting.return_date,
            party,
            lines: (correcting.rep_return_items ?? []).map((i) => ({
              product_id: i.product_id,
              name: i.products?.name ?? "Product",
              unit: i.products?.unit ?? "",
              quantity: Number(i.quantity_returned),
            })),
          }}
          onClose={() => setCorrecting(null)}
        />
      )}
    </div>
  );
}
