import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Check, Loader2, PackagePlus, Plus, Undo2 } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { num } from "@/lib/format";
import { useRealtimeInvalidate } from "@/lib/realtime";
import { CountInput } from "@/components/preform/shared";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Dialog,
  DialogContent,
  DialogDescription,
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

// Lugbe (user, 2026-12-17): QC records new jugs and issues them to the Store;
// the Store accepts them and they join its stock (the jug material), ready to
// issue on to Production or the Kubwa Store. 20261217100000_lugbe_qc_new_jugs_to_store.sql.
// One card for both ends: mode "qc" issues / cancels, mode "store" accepts / sends back.
type Row = {
  id: string;
  material: string;
  unit: string;
  quantity: number;
  reference: string;
  note: string | null;
  issued_at: string;
  issued_by: string | null;
  status: "pending" | "accepted" | "rejected" | "cancelled";
  responded_by: string | null;
  responded_at: string | null;
  response_note: string | null;
};
// QC's new-jug stock: blown here + stocked by hand - issued (20261218100000).
export type NewJugStock = {
  id: string;
  name: string;
  unit: string;
  blown: number;
  stocked: number;
  issued: number;
  balance: number;
};

export function useNewJugStock(factoryId: string | undefined) {
  return useQuery({
    queryKey: ["qc-new-jug-stock", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "qc_new_jug_stock" as never,
        { p_factory: factoryId } as never,
      );
      if (error) throw error;
      return (data ?? []) as unknown as NewJugStock[];
    },
  });
}

const when = (ts: string) =>
  new Date(ts).toLocaleString(undefined, {
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  });

const STATUS: Record<Row["status"], string> = {
  pending: "Waiting for the Store",
  accepted: "Accepted",
  rejected: "Sent back",
  cancelled: "Cancelled",
};

export function QcJugStoreIssues({
  factoryId,
  mode,
  canAct,
}: {
  factoryId: string;
  mode: "qc" | "store";
  canAct: boolean;
}) {
  const qc = useQueryClient();
  useRealtimeInvalidate(
    ["qc_jug_store_issues", "qc_new_jug_stock_ins"],
    [["qc-jug-store-issues"], ["qc-new-jug-stock"]],
  );
  const stock = useNewJugStock(mode === "qc" ? factoryId : undefined);
  const [stocking, setStocking] = useState(false);
  const rows = useQuery({
    queryKey: ["qc-jug-store-issues", factoryId],
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "qc_jug_store_issues" as never,
        { p_factory: factoryId } as never,
      );
      if (error) throw error;
      return (data ?? []) as unknown as Row[];
    },
  });
  const [issuing, setIssuing] = useState(false);
  const [rejecting, setRejecting] = useState<Row | null>(null);
  const [reason, setReason] = useState("");
  const refresh = () => {
    for (const k of ["qc-jug-store-issues", "qc-new-jug-stock", "raw-materials-list"])
      void qc.invalidateQueries({ queryKey: [k] });
  };
  const call = (fn: string, args: Record<string, unknown>) => async () => {
    const { error } = await supabase.rpc(fn as never, args as never);
    if (error) throw error;
  };
  const accept = useMutation({
    mutationFn: async (r: Row) => {
      await call("accept_qc_jug_issue", { p_id: r.id })();
      return r;
    },
    onSuccess: (r) => {
      toast.success(`${num(r.quantity)} ${r.material} accepted into the Store`);
      refresh();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  const cancel = useMutation({
    mutationFn: (r: Row) => call("cancel_qc_jug_issue", { p_id: r.id })(),
    onSuccess: () => {
      toast.success("Issue cancelled");
      refresh();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  const reject = useMutation({
    mutationFn: () => call("reject_qc_jug_issue", { p_id: rejecting?.id, p_reason: reason })(),
    onSuccess: () => {
      toast.success("Sent back to Quality Control");
      setRejecting(null);
      setReason("");
      refresh();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const list = rows.data ?? [];
  const waiting = list.filter((r) => r.status === "pending").length;

  return (
    <Card className={`rounded-2xl ${mode === "store" && waiting > 0 ? "border-primary/50" : ""}`}>
      <CardHeader className="flex flex-row flex-wrap items-center justify-between gap-2 space-y-0">
        <div>
          <CardTitle className="flex items-center gap-2 text-base">
            {mode === "qc" ? "New jugs" : "New jugs from Quality Control"}
            {mode === "store" && waiting > 0 && <Badge>{waiting} to accept</Badge>}
          </CardTitle>
          <p className="text-xs text-muted-foreground">
            {mode === "qc"
              ? "Jugs you blow go into this stock (or stock them in here). Issue them to the Store; they join the Store's stock when it accepts."
              : "Accept puts the jugs into the Store's stock, ready to issue to Production or the Kubwa Store. Send back returns them to QC."}{" "}
            Last 60 days.
          </p>
        </div>
        {mode === "qc" && canAct && (
          <div className="flex flex-wrap gap-2">
            <Button variant="outline" className="gap-2" onClick={() => setStocking(true)}>
              <Plus className="h-4 w-4" /> Stock new jugs
            </Button>
            <Button className="gap-2" onClick={() => setIssuing(true)}>
              <PackagePlus className="h-4 w-4" /> Issue new jugs to Store
            </Button>
          </div>
        )}
      </CardHeader>
      <CardContent className="space-y-3 overflow-x-auto">
        {mode === "qc" &&
          (stock.error ? (
            <p className="text-sm text-destructive">
              Can&apos;t load the new-jug stock — the database update
              (20261218100000_lugbe_qc_blows_new_jugs.sql) has not been run: {stock.error.message}
            </p>
          ) : (
            <div className="flex flex-wrap gap-2">
              {(stock.data ?? []).map((s) => (
                <div key={s.id} className="rounded-md bg-muted/40 px-3 py-2">
                  <div className="text-xs text-muted-foreground">{s.name} in QC stock</div>
                  <div className="text-lg font-semibold">
                    {num(s.balance)} {s.unit}
                  </div>
                  <div className="text-[11px] text-muted-foreground">
                    Blown {num(s.blown)} · Stocked {num(s.stocked)} · Issued {num(s.issued)}
                  </div>
                </div>
              ))}
            </div>
          ))}
        {rows.error ? (
          <p className="text-sm text-destructive">
            Can&apos;t load the jug issues yet — the database update
            (20261217100000_lugbe_qc_new_jugs_to_store.sql) has not been run: {rows.error.message}
          </p>
        ) : (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Issued</TableHead>
                <TableHead>Reference</TableHead>
                <TableHead>Jug</TableHead>
                <TableHead className="text-right">Quantity</TableHead>
                <TableHead>Issued by</TableHead>
                <TableHead>Status</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {list.map((r) => (
                <TableRow key={r.id}>
                  <TableCell className="whitespace-nowrap text-xs">{when(r.issued_at)}</TableCell>
                  <TableCell className="font-mono text-xs">
                    {r.reference}
                    {r.note && <div className="font-sans text-muted-foreground">{r.note}</div>}
                  </TableCell>
                  <TableCell className="font-medium">{r.material}</TableCell>
                  <TableCell className="whitespace-nowrap text-right">
                    {num(r.quantity)} {r.unit}
                  </TableCell>
                  <TableCell className="text-xs">{r.issued_by ?? "—"}</TableCell>
                  <TableCell className="text-xs">
                    {r.status === "pending" && canAct ? (
                      mode === "store" ? (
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
                        <div className="flex items-center gap-2">
                          <Badge variant="outline">{STATUS.pending}</Badge>
                          <Button
                            size="sm"
                            variant="ghost"
                            className="h-7"
                            disabled={cancel.isPending}
                            onClick={() => cancel.mutate(r)}
                          >
                            Cancel
                          </Button>
                        </div>
                      )
                    ) : (
                      <div>
                        <Badge
                          variant={
                            r.status === "accepted"
                              ? "default"
                              : r.status === "rejected"
                                ? "destructive"
                                : "outline"
                          }
                        >
                          {STATUS[r.status]}
                        </Badge>
                        {r.status !== "pending" && (
                          <div className="mt-0.5 text-muted-foreground">
                            {r.responded_by}
                            {r.responded_at ? ` · ${when(r.responded_at)}` : ""}
                          </div>
                        )}
                        {r.response_note && (
                          <div className="text-muted-foreground">{r.response_note}</div>
                        )}
                      </div>
                    )}
                  </TableCell>
                </TableRow>
              ))}
              {list.length === 0 && (
                <TableRow>
                  <TableCell colSpan={6} className="py-6 text-center text-muted-foreground">
                    {rows.isLoading ? "Loading…" : "No new jugs issued in the last 60 days."}
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        )}
      </CardContent>

      {(issuing || stocking) && (
        <JugDialog
          factoryId={factoryId}
          action={issuing ? "issue" : "stock"}
          onClose={() => {
            setIssuing(false);
            setStocking(false);
          }}
          onDone={() => {
            setIssuing(false);
            setStocking(false);
            refresh();
          }}
        />
      )}
      <Dialog open={!!rejecting} onOpenChange={(o) => !o && setRejecting(null)}>
        <DialogContent className="max-w-md">
          <DialogHeader>
            <DialogTitle>Send back to Quality Control</DialogTitle>
            <DialogDescription>
              {rejecting && `${num(rejecting.quantity)} ${rejecting.material}`} are not added to the
              Store.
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

function JugDialog({
  factoryId,
  action,
  onClose,
  onDone,
}: {
  factoryId: string;
  action: "stock" | "issue";
  onClose: () => void;
  onDone: () => void;
}) {
  const issue = action === "issue";
  const mats = useNewJugStock(factoryId);
  const [material, setMaterial] = useState("");
  const [qty, setQty] = useState<number | null>(null);
  const [note, setNote] = useState("");
  const [clientRef] = useState(() => crypto.randomUUID());
  const list = mats.data ?? [];
  // A single jug material needs no picking.
  const chosen = material || (list.length === 1 ? list[0].id : "");
  const held = list.find((m) => m.id === chosen)?.balance ?? 0;
  const tooMany = issue && !!chosen && (qty ?? 0) > held;
  const send = useMutation({
    mutationFn: async () => {
      const { data, error } = await supabase.rpc(
        (issue ? "qc_issue_new_jugs_to_store" : "qc_stock_new_jugs") as never,
        {
          payload: {
            factory_id: factoryId,
            material_id: chosen,
            quantity: qty,
            note,
            client_ref: clientRef,
          },
        } as never,
      );
      if (error) throw error;
      return data as unknown as { reference?: string };
    },
    onSuccess: (r) => {
      toast.success(
        issue
          ? `${r?.reference ?? ""} ${num(qty ?? 0)} new jugs issued to the Store`.trim()
          : `${num(qty ?? 0)} new jugs added to QC stock`,
      );
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="max-w-md">
        <DialogHeader>
          <DialogTitle>{issue ? "Issue new jugs to the Store" : "Stock new jugs"}</DialogTitle>
          <DialogDescription>
            {issue
              ? "The Store counts them in and accepts. They are added to the Store's stock then."
              : "For new jugs you did not blow here — blown jugs are stocked when you record the blowing."}
          </DialogDescription>
        </DialogHeader>
        <div className="grid gap-3">
          <div className="grid grid-cols-2 gap-3">
            <div className="space-y-1.5">
              <Label>Jug</Label>
              <Select value={chosen} onValueChange={setMaterial}>
                <SelectTrigger>
                  <SelectValue placeholder={mats.isLoading ? "Loading…" : "Pick the jug"} />
                </SelectTrigger>
                <SelectContent>
                  {list.map((m) => (
                    <SelectItem key={m.id} value={m.id}>
                      {m.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label>Quantity</Label>
              <CountInput value={qty} onChange={setQty} placeholder="0" />
            </div>
          </div>
          {issue && chosen && (
            <p className={`text-xs ${tooMany ? "text-destructive" : "text-muted-foreground"}`}>
              {num(held)} in QC stock
            </p>
          )}
          <div className="space-y-1.5">
            <Label>Note (optional)</Label>
            <Input value={note} onChange={(e) => setNote(e.target.value)} />
          </div>
        </div>
        <DialogFooter>
          <Button variant="outline" onClick={onClose}>
            Cancel
          </Button>
          <Button
            disabled={!qty || !chosen || tooMany || send.isPending}
            onClick={() => send.mutate()}
          >
            {send.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
            {issue ? "Issue to Store" : "Add to stock"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
