import { useMemo, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { money, num } from "@/lib/format";
import { shortLines } from "@/lib/stock-short";
import { StockShortNotice } from "@/components/warehouse/stock-short";
import { todayLagos } from "@/lib/dates";
import { useMyProductMatcher } from "@/lib/product-rules";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { Badge } from "@/components/ui/badge";
import {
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
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Loader2, Plus, Trash2, Undo2 } from "lucide-react";

type Product = {
  id: string;
  name: string;
  unit: string;
  unit_price: number;
  current_stock: number;
};
type Line = { product_id: string; quantity: number };
export type Partner = { id: string; code: string; name: string };
type TransferRow = {
  id: string;
  transfer_number: string;
  direction: "in" | "out";
  other_factory: string;
  transfer_date: string;
  items: string | null;
  quantity: number;
  total_value: number;
  status: string;
  posted_by: string | null;
  received_by: string | null;
  notes: string | null;
  moved_by?: string | null;
};
type Mover = { id: string; name: string; factory: string };

// The other factory this Warehouse posts to (Kubwa <-> Lugbe), or none.
export function useTransferPartner(factoryId: string | undefined) {
  return useQuery({
    queryKey: ["factory-transfer-partner", factoryId],
    enabled: !!factoryId,
    staleTime: 10 * 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "factory_transfer_partner" as never,
        { p_factory: factoryId } as never,
      );
      if (error) throw error;
      return ((data ?? []) as unknown as Partner[])[0] ?? null;
    },
  });
}

// Warehouse → Post → Kubwa / Lugbe Factory (user, 2026-12-04). The goods leave
// this Warehouse and land in the other factory's Warehouse at once -- no
// accepting. In Kubwa bottles go to Kemi, sachet and dispensers to Gideon; in
// Lugbe everything goes to Prudence (post_factory_transfer). The officer sees
// only the products they handle. The Transfers tab lists both directions;
// the sending Warehouse can cancel its own posting while the goods are there.
export function FactoryTransferDialog({
  factoryId,
  partner,
  onDone,
}: {
  factoryId: string;
  partner: Partner;
  onDone: () => void;
}) {
  const qc = useQueryClient();
  const mine = useMyProductMatcher();
  const products = useQuery({
    queryKey: ["factory-transfer-products", factoryId],
    refetchOnMount: "always",
    queryFn: async () => {
      const { data, error } = await supabase
        .from("products")
        .select("id,name,unit,unit_price,current_stock")
        .eq("factory_id", factoryId)
        .eq("active", true)
        .eq("product_type", "finished")
        .order("name");
      if (error) throw error;
      return (data ?? []) as Product[];
    },
  });
  const myProducts = useMemo(
    () => (products.data ?? []).filter((p) => mine(p.name)),
    [products.data, mine],
  );
  const byId = useMemo(() => new Map(myProducts.map((p) => [p.id, p])), [myProducts]);

  const [tab, setTab] = useState("post");
  const [date, setDate] = useState(todayLagos());
  const [notes, setNotes] = useState("");
  // The marketer taking the goods across (user, 2026-12-10), either factory.
  const [movedBy, setMovedBy] = useState("none");
  const movers = useQuery({
    queryKey: ["factory-transfer-movers", factoryId],
    staleTime: 5 * 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "factory_transfer_movers" as never,
        { p_factory: factoryId } as never,
      );
      if (!error && (data as unknown as Mover[] | null)?.length) return data as unknown as Mover[];
      // Before 20261210130000 is run (or if it fails): the marketers this
      // account can read directly -- at least this factory's own.
      const { data: reps } = await supabase
        .from("sales_reps")
        .select("id,full_name,factory_id")
        .eq("kind", "rep")
        .eq("status", "active")
        .in("factory_id", [factoryId, partner.id])
        .order("full_name");
      return (reps ?? []).map((r) => ({
        id: r.id,
        name: r.full_name,
        factory:
          r.factory_id === factoryId
            ? partner.code === "water"
              ? "Lugbe"
              : "Kubwa"
            : partner.name.replace(/ Factory$/, ""),
      }));
    },
  });
  const [lines, setLines] = useState<Line[]>([{ product_id: "", quantity: 0 }]);
  const [clientRef, setClientRef] = useState(() => crypto.randomUUID());
  const update = (i: number, patch: Partial<Line>) =>
    setLines(lines.map((l, idx) => (idx === i ? { ...l, ...patch } : l)));
  const total = lines.reduce((t, l) => {
    const p = byId.get(l.product_id);
    return t + (p ? Number(p.unit_price) * (l.quantity || 0) : 0);
  }, 0);

  const [from, setFrom] = useState(() => todayLagos().slice(0, 8) + "01");
  const [to, setTo] = useState(todayLagos());
  const list = useQuery({
    queryKey: ["factory-transfers", factoryId, from, to],
    enabled: tab === "list" && !!from && !!to && from <= to,
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "factory_transfers_list" as never,
        { p_factory: factoryId, p_from: from, p_to: to } as never,
      );
      if (error) throw error;
      return (data ?? []) as unknown as TransferRow[];
    },
  });

  const refresh = () => {
    for (const key of [
      "finished-goods",
      "products-active",
      "inventory-overview-products",
      "factory-transfer-products",
      "factory-transfers",
      "warehouse-transactions",
      "warehouse-activity-log",
    ])
      void qc.invalidateQueries({ queryKey: [key] });
  };

  const short = shortLines(lines, myProducts, (id) => Number(byId.get(id)?.current_stock ?? 0));

  const submit = useMutation({
    mutationFn: async () => {
      const clean = lines.filter((l) => l.product_id && l.quantity > 0);
      if (clean.length === 0) throw new Error("Add at least one product and quantity");
      for (const l of clean) {
        const p = byId.get(l.product_id);
        if (p && l.quantity > Number(p.current_stock))
          throw new Error(`Only ${num(Number(p.current_stock))} ${p.unit} of ${p.name} in stock`);
      }
      const { data, error } = await supabase.rpc(
        "post_factory_transfer" as never,
        {
          payload: {
            factory_id: factoryId,
            to_factory_id: partner.id,
            transfer_date: date,
            notes: notes || null,
            ...(movedBy !== "none" ? { moved_by_rep_id: movedBy } : {}),
            client_ref: clientRef,
            items: clean,
          },
        } as never,
      );
      if (error) throw error;
      return data as unknown as { transfer_number: string };
    },
    onSuccess: (data) => {
      toast.success(`${data.transfer_number} posted — now in ${partner.name}'s Warehouse`);
      refresh();
      setLines([{ product_id: "", quantity: 0 }]);
      setNotes("");
      setMovedBy("none");
      setClientRef(crypto.randomUUID());
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const cancel = useMutation({
    mutationFn: async (row: TransferRow) => {
      const reason = window.prompt(`Cancel ${row.transfer_number}? Reason (optional):`, "");
      if (reason === null) return null;
      const { error } = await supabase.rpc(
        "cancel_factory_transfer" as never,
        { p_id: row.id, p_reason: reason || null } as never,
      );
      if (error) throw error;
      return row;
    },
    onSuccess: (row) => {
      if (!row) return;
      toast.success(`${row.transfer_number} cancelled — the goods are back in your Warehouse`);
      refresh();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent className="max-h-[90vh] max-w-3xl overflow-y-auto">
      <DialogHeader>
        <DialogTitle>Post to {partner.name}</DialogTitle>
        <DialogDescription>
          The products leave this Warehouse and go straight into {partner.name}&apos;s Warehouse
          stock.
          {partner.code === "water"
            ? " In Kubwa, bottles go to Kemi; sachet and dispensers go to Gideon."
            : " In Lugbe, everything goes to Prudence."}
        </DialogDescription>
      </DialogHeader>
      <Tabs value={tab} onValueChange={setTab}>
        <TabsList>
          <TabsTrigger value="post">Post</TabsTrigger>
          <TabsTrigger value="list">Transfers</TabsTrigger>
        </TabsList>

        <TabsContent value="post" className="grid gap-3">
          <div className="grid gap-3 sm:grid-cols-2">
            <div>
              <Label>Date</Label>
              <Input type="date" value={date} onChange={(e) => setDate(e.target.value)} />
            </div>
            <div>
              <Label>Marketer moving the goods</Label>
              <Select value={movedBy} onValueChange={setMovedBy}>
                <SelectTrigger>
                  <SelectValue placeholder="Select…" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="none">— Not a marketer —</SelectItem>
                  {(movers.data ?? []).map((m) => (
                    <SelectItem key={m.id} value={m.id}>
                      {m.name} · {m.factory}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          </div>
          <div className="space-y-2">
            <div className="hidden grid-cols-[1fr_6rem_7rem_2rem] gap-2 text-xs text-muted-foreground sm:grid">
              <span>Product</span>
              <span>Qty</span>
              <span className="text-right">Value</span>
              <span />
            </div>
            {lines.map((l, i) => {
              const p = byId.get(l.product_id);
              return (
                <div
                  key={i}
                  className="grid grid-cols-[1fr_5rem_2rem] items-center gap-2 sm:grid-cols-[1fr_6rem_7rem_2rem]"
                >
                  <Select value={l.product_id} onValueChange={(v) => update(i, { product_id: v })}>
                    <SelectTrigger>
                      <SelectValue placeholder={products.isLoading ? "Loading…" : "Select…"} />
                    </SelectTrigger>
                    <SelectContent>
                      {myProducts.map((x) => (
                        <SelectItem key={x.id} value={x.id} disabled={Number(x.current_stock) <= 0}>
                          {x.name} · {num(Number(x.current_stock))} {x.unit}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                  <Input
                    type="number"
                    min={0}
                    value={l.quantity || ""}
                    onChange={(e) => update(i, { quantity: Number(e.target.value) })}
                  />
                  <div className="hidden text-right text-sm text-muted-foreground sm:block">
                    {p ? money(Number(p.unit_price) * (l.quantity || 0)) : "—"}
                  </div>
                  <Button
                    size="icon"
                    variant="ghost"
                    className="h-8 w-8"
                    disabled={lines.length === 1}
                    onClick={() => setLines(lines.filter((_, idx) => idx !== i))}
                  >
                    <Trash2 className="h-4 w-4" />
                  </Button>
                </div>
              );
            })}
            <Button
              variant="outline"
              size="sm"
              className="gap-1"
              onClick={() => setLines([...lines, { product_id: "", quantity: 0 }])}
            >
              <Plus className="h-4 w-4" /> Add product
            </Button>
          </div>
          <div>
            <Label>Notes (optional)</Label>
            <Textarea value={notes} onChange={(e) => setNotes(e.target.value)} />
          </div>
          <div className="flex justify-between border-t pt-2 text-sm font-medium">
            <span>Worth at selling price (not a sale — nothing is billed)</span>
            <span>{money(total)}</span>
          </div>
          <StockShortNotice short={short} />
          <DialogFooter>
            <Button onClick={() => submit.mutate()} disabled={submit.isPending || short.length > 0}>
              {submit.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
              Post to {partner.name}
            </Button>
          </DialogFooter>
        </TabsContent>

        <TabsContent value="list" className="space-y-3">
          <div className="flex flex-wrap items-end gap-2">
            <div>
              <Label className="text-xs">From</Label>
              <Input type="date" value={from} onChange={(e) => setFrom(e.target.value)} />
            </div>
            <div>
              <Label className="text-xs">To</Label>
              <Input type="date" value={to} onChange={(e) => setTo(e.target.value)} />
            </div>
          </div>
          <div className="overflow-x-auto">
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Date</TableHead>
                  <TableHead>Number</TableHead>
                  <TableHead>Direction</TableHead>
                  <TableHead>Products</TableHead>
                  <TableHead>Posted by / to</TableHead>
                  <TableHead>Status</TableHead>
                  <TableHead />
                </TableRow>
              </TableHeader>
              <TableBody>
                {list.isLoading && (
                  <TableRow>
                    <TableCell colSpan={7} className="text-center text-muted-foreground">
                      Loading…
                    </TableCell>
                  </TableRow>
                )}
                {!list.isLoading && (list.data ?? []).length === 0 && (
                  <TableRow>
                    <TableCell colSpan={7} className="text-center text-muted-foreground">
                      No transfers in these dates.
                    </TableCell>
                  </TableRow>
                )}
                {(list.data ?? []).map((r) => (
                  <TableRow key={r.id}>
                    <TableCell className="whitespace-nowrap">{r.transfer_date}</TableCell>
                    <TableCell className="font-mono text-xs">{r.transfer_number}</TableCell>
                    <TableCell className="whitespace-nowrap">
                      {r.direction === "out" ? `To ${r.other_factory}` : `From ${r.other_factory}`}
                    </TableCell>
                    <TableCell className="min-w-48">{r.items}</TableCell>
                    <TableCell className="text-xs">
                      {r.posted_by ?? "—"}
                      {r.received_by ? ` → ${r.received_by}` : ""}
                      {r.moved_by && (
                        <div className="text-muted-foreground">
                          Moved by {r.moved_by} (marketer)
                        </div>
                      )}
                    </TableCell>
                    <TableCell>
                      <Badge variant={r.status === "cancelled" ? "destructive" : "secondary"}>
                        {r.status}
                      </Badge>
                    </TableCell>
                    <TableCell>
                      {r.direction === "out" && r.status === "posted" && (
                        <Button
                          size="sm"
                          variant="ghost"
                          className="gap-1"
                          disabled={cancel.isPending}
                          onClick={() => cancel.mutate(r)}
                        >
                          <Undo2 className="h-4 w-4" /> Cancel
                        </Button>
                      )}
                    </TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          </div>
        </TabsContent>
      </Tabs>
    </DialogContent>
  );
}
