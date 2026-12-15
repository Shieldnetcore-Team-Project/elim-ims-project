import { useQuery } from "@tanstack/react-query";
import { AlertTriangle } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { num } from "@/lib/format";
import type { ShortLine } from "@/lib/stock-short";

// Over a Warehouse posting's button: what the Warehouse doesn't have enough
// of. The button stays off until it is put right (user, 2026-12-15).
export function StockShortNotice({ short }: { short: ShortLine[] }) {
  if (short.length === 0) return null;
  return (
    <div
      role="alert"
      className="rounded-md border border-destructive/50 bg-destructive/10 p-3 text-sm"
    >
      <p className="flex items-center gap-2 font-medium text-destructive">
        <AlertTriangle className="h-4 w-4 shrink-0" />
        Not enough in the Warehouse — this can&apos;t be posted
      </p>
      <ul className="mt-1 grid gap-0.5">
        {short.map((s) => (
          <li key={s.id}>
            <span className="font-medium">{s.name}</span>: {num(s.have)} {s.unit} in stock, you want
            to post {num(s.want)} — short by {num(s.want - s.have)}.
          </li>
        ))}
      </ul>
      <p className="mt-1 text-xs text-muted-foreground">
        Reduce the quantity, or receive the products into the Warehouse first.
      </p>
    </div>
  );
}

const MOVE: Record<string, string> = {
  dispatch_in: "Posted to them",
  sold: "Sold to a customer",
  returned_out: "Returned to the Warehouse",
  damaged_out: "Damaged",
  reversal: "Reversed / cancelled",
  adjustment: "Adjusted",
};

// A marketer bringing back more than the system says they hold: what brought
// the figure down, so the wrong entry can be found (user, 2026-12-15: 550
// posted to Abiodun, 55 left, 350 refused).
export function ReturnTooMuchNotice({
  holderId,
  holderName,
  short,
}: {
  holderId: string;
  holderName: string;
  short: ShortLine[];
}) {
  if (short.length === 0) return null;
  return (
    <div
      role="alert"
      className="space-y-2 rounded-md border border-destructive/50 bg-destructive/10 p-3 text-sm"
    >
      <p className="flex items-center gap-2 font-medium text-destructive">
        <AlertTriangle className="h-4 w-4 shrink-0" />
        More than {holderName} holds
      </p>
      {short.map((s) => (
        <div key={s.id}>
          <p>
            <span className="font-medium">{s.name}</span>: {num(s.have)} {s.unit} with them, you are
            returning {num(s.want)}. Their latest entries:
          </p>
          <HolderMoves holderId={holderId} productId={s.id} />
        </div>
      ))}
      <p className="text-xs text-muted-foreground">
        If one of these is wrong, have it corrected first (a customer sale: Accounts; a posting or
        return: Warehouse), then log the return.
      </p>
    </div>
  );
}

function HolderMoves({ holderId, productId }: { holderId: string; productId: string }) {
  const q = useQuery({
    queryKey: ["dist-rep-stock", holderId, "moves", productId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("rep_stock_movements")
        .select("id,movement_type,quantity,reference,created_at")
        .eq("sales_rep_id", holderId)
        .eq("product_id", productId)
        .order("created_at", { ascending: false })
        .limit(12);
      if (error) throw error;
      return data ?? [];
    },
  });
  if (q.isPending) return <p className="text-xs text-muted-foreground">Loading…</p>;
  if (q.isError) return <p className="text-xs text-destructive">{(q.error as Error).message}</p>;
  if (q.data.length === 0)
    return <p className="text-xs text-muted-foreground">No entries for this product.</p>;
  return (
    <ul className="mt-1 max-h-40 overflow-y-auto text-xs">
      {q.data.map((m) => (
        <li key={m.id} className="flex justify-between gap-2 border-t py-1">
          <span>
            {new Date(m.created_at).toLocaleDateString()} ·{" "}
            {MOVE[m.movement_type] ?? m.movement_type}
            {m.reference && <span className="text-muted-foreground"> · {m.reference}</span>}
          </span>
          <span className="shrink-0 font-medium">
            {Number(m.quantity) > 0 ? "+" : ""}
            {num(Number(m.quantity))}
          </span>
        </li>
      ))}
    </ul>
  );
}
