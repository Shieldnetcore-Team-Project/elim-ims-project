import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Check, Loader2, Undo2 } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { num } from "@/lib/format";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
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
import { useRealtimeInvalidate } from "@/lib/realtime";

// Stock one factory's Store issues to the other factory's Store (Kubwa <->
// Lugbe). It waits here until the receiving Store accepts it (stock in) or
// sends it back (user, 2026-12-04: "kubwa store should see and accept stocks
// issued from lugbe store"; store_transfers / accept_store_transfer /
// reject_store_transfer, 20261204250000). Outgoing ones show their status.
type Row = {
  id: string;
  direction: "in" | "out";
  other_factory: string;
  material: string;
  unit: string;
  quantity: number;
  reference: string | null;
  note: string | null;
  issued_at: string;
  issued_by: string | null;
  issued_to: string | null;
  status: "pending" | "accepted" | "rejected";
  responded_by: string | null;
  responded_at: string | null;
  response_note: string | null;
};

const when = (ts: string) =>
  new Date(ts).toLocaleString(undefined, {
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  });

export function StoreTransfersCard({ factoryId, canAct }: { factoryId: string; canAct: boolean }) {
  const qc = useQueryClient();
  useRealtimeInvalidate(["store_transfer_receipts"], [["store-transfers"]]);
  const rows = useQuery({
    queryKey: ["store-transfers", factoryId],
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "store_transfers" as never,
        { p_factory: factoryId } as never,
      );
      if (error) throw error; // e.g. before the database update
      return (data ?? []) as unknown as Row[];
    },
  });
  const [rejecting, setRejecting] = useState<Row | null>(null);
  const [reason, setReason] = useState("");
  const refresh = () => {
    for (const k of ["store-transfers", "raw-materials-list"])
      qc.invalidateQueries({ queryKey: [k] });
  };
  const accept = useMutation({
    mutationFn: async (r: Row) => {
      const { error } = await supabase.rpc(
        "accept_store_transfer" as never,
        { p_id: r.id } as never,
      );
      if (error) throw error;
      return r;
    },
    onSuccess: (r) => {
      toast.success(`${num(r.quantity)} ${r.unit} ${r.material} accepted into this Store`);
      refresh();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  const reject = useMutation({
    mutationFn: async () => {
      if (!rejecting) return;
      const { error } = await supabase.rpc(
        "reject_store_transfer" as never,
        { p_id: rejecting.id, p_reason: reason } as never,
      );
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(`Sent back to ${rejecting?.other_factory} Store`);
      setRejecting(null);
      setReason("");
      refresh();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const list = rows.data ?? [];
  const waiting = list.filter((r) => r.direction === "in" && r.status === "pending").length;

  return (
    <Card className={`rounded-2xl ${waiting > 0 ? "border-primary/50" : ""}`}>
      <CardHeader>
        <CardTitle className="flex items-center gap-2 text-base">
          Between the factories' Stores
          {waiting > 0 && <Badge>{waiting} to accept</Badge>}
        </CardTitle>
        <p className="text-xs text-muted-foreground">
          Stock the other factory's Store issued to this Store waits here: Accept puts it in this
          Store's stock; Send back returns it to their Store.
        </p>
      </CardHeader>
      <CardContent className="overflow-x-auto">
        {rows.error ? (
          <p className="text-sm text-destructive">
            Can&apos;t load issues between the Stores yet — the database update
            (20261204250000_store_to_store_accept.sql) has not been run: {rows.error.message}
          </p>
        ) : rows.isLoading ? (
          <p className="text-sm text-muted-foreground">Loading…</p>
        ) : list.length === 0 ? (
          <p className="text-sm text-muted-foreground">
            Nothing issued between the Kubwa and Lugbe Stores in the last 60 days. When the other
            factory&apos;s Store issues to this Store, it waits here to be accepted.
          </p>
        ) : (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Issued</TableHead>
                <TableHead></TableHead>
                <TableHead>Material</TableHead>
                <TableHead className="text-right">Quantity</TableHead>
                <TableHead>Issued by / to</TableHead>
                <TableHead>Reference / note</TableHead>
                <TableHead>Status</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {list.map((r) => (
                <TableRow key={r.id}>
                  <TableCell className="whitespace-nowrap text-xs">{when(r.issued_at)}</TableCell>
                  <TableCell className="whitespace-nowrap text-xs">
                    {r.direction === "in"
                      ? `From ${r.other_factory} Store`
                      : `To ${r.other_factory} Store`}
                  </TableCell>
                  <TableCell className="font-medium">{r.material}</TableCell>
                  <TableCell className="text-right whitespace-nowrap">
                    {num(r.quantity)} {r.unit}
                  </TableCell>
                  <TableCell className="text-xs">
                    {r.issued_by ?? "—"}
                    {r.issued_to && <div className="text-muted-foreground">to {r.issued_to}</div>}
                  </TableCell>
                  <TableCell className="text-xs">
                    {[r.reference, r.note].filter(Boolean).join(" — ") || "—"}
                  </TableCell>
                  <TableCell className="text-xs">
                    {r.status === "pending" ? (
                      r.direction === "in" && canAct ? (
                        <div className="flex gap-1">
                          <Button
                            size="sm"
                            className="h-7 gap-1"
                            disabled={accept.isPending}
                            onClick={() => accept.mutate(r)}
                          >
                            {accept.isPending && accept.variables?.id === r.id ? (
                              <Loader2 className="h-3.5 w-3.5 animate-spin" />
                            ) : (
                              <Check className="h-3.5 w-3.5" />
                            )}
                            Accept
                          </Button>
                          <Button
                            size="sm"
                            variant="outline"
                            className="h-7 gap-1"
                            onClick={() => setRejecting(r)}
                          >
                            <Undo2 className="h-3.5 w-3.5" /> Send back
                          </Button>
                        </div>
                      ) : (
                        <Badge variant="outline">
                          {r.direction === "in"
                            ? "Waiting for the Store"
                            : `Waiting for ${r.other_factory}`}
                        </Badge>
                      )
                    ) : (
                      <div>
                        <Badge variant={r.status === "accepted" ? "default" : "destructive"}>
                          {r.status === "accepted" ? "Accepted" : "Sent back"}
                        </Badge>
                        <div className="mt-0.5 text-muted-foreground">
                          {r.responded_by}
                          {r.responded_at ? ` · ${when(r.responded_at)}` : ""}
                        </div>
                        {r.response_note && (
                          <div className="text-muted-foreground">{r.response_note}</div>
                        )}
                      </div>
                    )}
                  </TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
        )}
      </CardContent>
      <Dialog open={!!rejecting} onOpenChange={(o) => !o && setRejecting(null)}>
        <DialogContent className="max-w-md">
          <DialogHeader>
            <DialogTitle>Send back to {rejecting?.other_factory} Store</DialogTitle>
            <DialogDescription>
              {rejecting && `${num(rejecting.quantity)} ${rejecting.unit} ${rejecting.material}`} go
              back into their Store; nothing is added here.
            </DialogDescription>
          </DialogHeader>
          <Input
            placeholder="Why it is sent back"
            value={reason}
            onChange={(e) => setReason(e.target.value)}
          />
          <DialogFooter>
            <Button variant="outline" onClick={() => setRejecting(null)}>
              Cancel
            </Button>
            <Button
              variant="destructive"
              disabled={reason.trim().length < 3 || reject.isPending}
              onClick={() => reject.mutate()}
            >
              {reject.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
              Send back
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </Card>
  );
}
