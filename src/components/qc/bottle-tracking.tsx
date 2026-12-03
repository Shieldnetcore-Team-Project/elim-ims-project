import { useMemo, useState } from "react";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { useFactoryId } from "@/lib/use-factory";
import { usePermissions } from "@/lib/permissions";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Badge } from "@/components/ui/badge";
import { num } from "@/lib/format";
import { useRealtimeInvalidate } from "@/lib/realtime";
import { toast } from "sonner";
import { ArrowLeftRight, Plus, Search } from "lucide-react";
import { ReportActions } from "@/components/shared/report-actions";

// Returnable containers (bottles, crates, dispensers): where every one is.
// Sales, dispatches to marketers and returns move them automatically; this
// tab records the rest by hand -- empties brought back, containers issued,
// lost, damaged or bought in (20260928140000_container_tracking.sql). Shown
// on the Quality Control page (Dispenser tab, 2026-11-04; was Bottle tracking).

type HolderType =
  | "warehouse"
  | "customer"
  | "sales_rep"
  | "walk_in"
  | "external"
  // The jug route (20261104120000): Store -> QC -> Production -> Warehouse.
  | "store"
  | "qc"
  | "production";
type ContainerType = { id: string; name: string; active: boolean };
type Balance = {
  container_type_id: string;
  holder_type: HolderType;
  holder_id: string | null;
  balance: number;
};
type Movement = {
  id: string;
  created_at: string;
  container_type_id: string;
  from_type: HolderType;
  from_id: string | null;
  to_type: HolderType;
  to_id: string | null;
  quantity: number;
  source: string;
  reference: string | null;
  notes: string | null;
};
// The Old Dispenser Jug type: the only container in Record movement (2026-11-10).
const isOldJug = (t: { name: string }) => /jug|dispenser/i.test(t.name) && /old/i.test(t.name);
type Named = {
  id: string;
  name: string;
  kind?: string;
  rep?: string | null;
  // A registered customer = Distributor/Office Delivery (distributor_accounts).
  distributor?: boolean;
};

const SOURCE_LABELS: Record<string, string> = {
  dispatch: "Dispatch to marketer",
  dispatch_reversal: "Dispatch reversed",
  sale: "Sale",
  sale_reversal: "Sale deleted",
  rep_return: "Marketer returned stock",
  rep_return_cancelled: "Marketer return cancelled",
  sales_return: "Customer returned product",
  sales_return_cancelled: "Customer return cancelled",
  return: "Empties returned",
  issue: "Issued",
  lost: "Lost (written off)",
  purchase: "Bought in",
  damaged: "Damaged (written off)",
  qc_accept: "Taken in by QC",
  qc_damaged: "Damaged at QC (written off)",
  qc_to_production: "QC to Production (good jugs)",
  store_to_production: "Store issued to Production",
  production_release: "Filled dispensers to the Warehouse",
  production_release_reversal: "Release reversed",
  count: "Stock count correction",
};

export function BottleTrackingPanel() {
  const { data: factoryId } = useFactoryId();
  const { canCreate, canApprove } = usePermissions();
  const canRecord = canCreate("distribution");
  const canManage = canApprove("distribution");
  const [recordOpen, setRecordOpen] = useState(false);
  const [holderFilter, setHolderFilter] = useState<"all" | "customer" | "sales_rep">("all");
  const [q, setQ] = useState("");

  useRealtimeInvalidate(
    ["container_movements", "container_types", "product_containers"],
    [["container-balances"], ["container-movements"], ["container-types"], ["product-containers"]],
  );

  const types = useQuery({
    queryKey: ["container-types", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("container_types")
        .select("id,name,active")
        .eq("factory_id", factoryId!)
        .order("name");
      if (error) throw error;
      return (data ?? []) as ContainerType[];
    },
  });

  const balances = useQuery({
    queryKey: ["container-balances", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      // A view, so not in the generated types.
      const { data, error } = await (supabase as any)
        .from("container_balances")
        .select("container_type_id,holder_type,holder_id,balance")
        .eq("factory_id", factoryId!);
      if (error) throw error;
      return (data ?? []) as Balance[];
    },
  });

  const movements = useQuery({
    queryKey: ["container-movements", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("container_movements")
        .select(
          "id,created_at,container_type_id,from_type,from_id,to_type,to_id,quantity,source,reference,notes",
        )
        .eq("factory_id", factoryId!)
        .order("seq", { ascending: false })
        .limit(100);
      if (error) throw error;
      return (data ?? []) as Movement[];
    },
  });

  const customers = useQuery({
    queryKey: ["container-holder-customers", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      // container_holder_customers (20261203210000): QC staff without
      // Customers rights still get the names; before that SQL, the table.
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const viaRpc = await (supabase as any).rpc("container_holder_customers", {
        p_factory: factoryId,
      });
      const { data } = !viaRpc.error
        ? viaRpc
        : await supabase
            .from("customers")
            .select("id,name,sales_rep_id,registered")
            .eq("factory_id", factoryId!)
            .is("removed_at", null)
            .order("name");
      return ((data ?? []) as { id: string; name: string }[]).map((c) => {
        const x = c as { sales_rep_id?: string | null; registered?: boolean | null };
        return {
          id: c.id,
          name: c.name,
          rep: x.sales_rep_id ?? null,
          // Same as the Distributor/Office Delivery accounts: registered.
          distributor: !!x.registered,
        };
      }) as Named[];
    },
  });
  const reps = useQuery({
    queryKey: ["container-holder-reps", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data } = await supabase
        .from("sales_reps")
        .select("id,full_name,kind")
        .eq("factory_id", factoryId!)
        .order("full_name");
      return (data ?? []).map((r) => ({
        id: r.id,
        name: r.full_name,
        kind: (r as { kind?: string }).kind,
      })) as Named[];
    },
  });

  const typeList = types.data ?? [];
  const typeName = (id: string) => typeList.find((t) => t.id === id)?.name ?? "Container";
  const holderName = (type: HolderType, id: string | null) => {
    if (type === "warehouse") return "Warehouse";
    if (type === "store") return "Store";
    if (type === "qc") return "Quality Control";
    if (type === "production") return "Production";
    if (type === "walk_in") return "Walk-in sales";
    if (type === "external") return "Outside (bought / written off)";
    const list = type === "customer" ? customers.data : reps.data;
    return list?.find((x) => x.id === id)?.name ?? (type === "customer" ? "Customer" : "Marketer");
  };

  // Exact figures (jug_places_now, 20261104140000; user 2026-11-04): the
  // Warehouse from its dispenser stock, everyone else at 0 or above.
  const places = useQuery({
    queryKey: ["container-balances", "places", factoryId],
    enabled: !!factoryId,
    retry: false,
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "jug_places_now" as never,
        { p_factory: factoryId } as never,
      );
      if (error) throw error;
      return (data ?? []) as unknown as {
        container_type_id: string;
        store: number;
        qc: number;
        production: number;
        warehouse: number;
        customers: number;
        marketers: number;
        walk_in: number;
      }[];
    },
  });

  // Where each container type is: Store / QC / Production / Warehouse /
  // customers / marketers / walk-in. Before the update is in: the ledger.
  const summary = useMemo(() => {
    const out = new Map<string, Record<string, number>>();
    if (places.data) {
      for (const r of places.data)
        out.set(r.container_type_id, {
          store: Number(r.store),
          qc: Number(r.qc),
          production: Number(r.production),
          warehouse: Number(r.warehouse),
          customer: Number(r.customers),
          sales_rep: Number(r.marketers),
          walk_in: Number(r.walk_in),
        });
      return out;
    }
    for (const b of balances.data ?? []) {
      const row = out.get(b.container_type_id) ?? {};
      row[b.holder_type] = (row[b.holder_type] ?? 0) + Number(b.balance);
      out.set(b.container_type_id, row);
    }
    return out;
  }, [places.data, balances.data]);

  // Per customer / marketer, one column per container type.
  const holders = useMemo(() => {
    const map = new Map<string, { type: HolderType; id: string; counts: Record<string, number> }>();
    for (const b of balances.data ?? []) {
      if ((b.holder_type !== "customer" && b.holder_type !== "sales_rep") || !b.holder_id) continue;
      if (holderFilter !== "all" && b.holder_type !== holderFilter) continue;
      const key = `${b.holder_type}:${b.holder_id}`;
      const h = map.get(key) ?? { type: b.holder_type, id: b.holder_id, counts: {} };
      h.counts[b.container_type_id] = Number(b.balance);
      map.set(key, h);
    }
    const term = q.trim().toLowerCase();
    return [...map.values()]
      .map((h) => ({ ...h, name: holderName(h.type, h.id) }))
      .filter((h) => !term || h.name.toLowerCase().includes(term))
      .sort((a, b) => a.name.localeCompare(b.name));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [balances.data, holderFilter, q, customers.data, reps.data]);

  const activeTypes = typeList.filter((t) => t.active);
  // Old and New Jug are one thing to the factory: "Dispenser" (user,
  // 2026-11-04). Any other container type keeps its own line.
  const groups = useMemo(() => {
    const m = new Map<string, { key: string; name: string; ids: string[]; active: boolean }>();
    for (const t of types.data ?? []) {
      const name = /jug|dispenser/i.test(t.name) ? "Dispenser" : t.name;
      const g = m.get(name) ?? { key: name, name, ids: [], active: false };
      g.ids.push(t.id);
      g.active ||= t.active;
      m.set(name, g);
    }
    return [...m.values()];
  }, [types.data]);

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 className="text-lg font-semibold tracking-tight">Dispenser tracking</h2>
          <p className="text-sm text-muted-foreground">
            Where every dispenser is: the Store, QC, Production, the Warehouse and who is holding
            the rest. Postings, sales and returns move them automatically.
          </p>
        </div>
        {canRecord && factoryId && activeTypes.length > 0 && (
          <Dialog open={recordOpen} onOpenChange={setRecordOpen}>
            <DialogTrigger asChild>
              <Button className="gap-2">
                <ArrowLeftRight className="h-4 w-4" /> Record movement
              </Button>
            </DialogTrigger>
            {recordOpen && (
              <RecordMovementDialog
                factoryId={factoryId}
                types={activeTypes}
                customers={customers.data ?? []}
                reps={reps.data ?? []}
                canManage={canManage}
                onDone={() => setRecordOpen(false)}
              />
            )}
          </Dialog>
        )}
      </div>

      {typeList.length === 0 && !types.isLoading && (
        <Card className="rounded-2xl border-dashed">
          <CardContent className="py-8 text-center text-sm text-muted-foreground">
            No container types yet.{" "}
            {canManage
              ? "Add them under Setup below, then link each product to the containers it goes out in."
              : "Ask an admin to set up container types."}
          </CardContent>
        </Card>
      )}

      {typeList.length > 0 && (
        <Card className="rounded-2xl">
          <CardHeader>
            <CardTitle>Where the containers are</CardTitle>
          </CardHeader>
          <CardContent className="overflow-x-auto">
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Container</TableHead>
                  <TableHead className="text-right">In Store</TableHead>
                  <TableHead className="text-right">At QC</TableHead>
                  <TableHead className="text-right">In Production</TableHead>
                  <TableHead className="text-right">In warehouse</TableHead>
                  <TableHead className="text-right">With customers</TableHead>
                  <TableHead className="text-right">With marketers</TableHead>
                  <TableHead className="text-right">Walk-in sales</TableHead>
                  <TableHead className="text-right">Total in circulation</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {groups.map((t) => {
                  const sum = (k: string) =>
                    t.ids.reduce((x, id) => x + (summary.get(id)?.[k] ?? 0), 0);
                  const w = sum("warehouse");
                  const c = sum("customer");
                  const r = sum("sales_rep");
                  const wi = sum("walk_in");
                  const st = sum("store");
                  const qcN = sum("qc");
                  const pr = sum("production");
                  return (
                    <TableRow key={t.key}>
                      <TableCell className="font-medium">
                        {t.name}
                        {!t.active && (
                          <Badge variant="outline" className="ml-2 text-muted-foreground">
                            inactive
                          </Badge>
                        )}
                      </TableCell>
                      <TableCell className="text-right">{num(st)}</TableCell>
                      <TableCell className="text-right">{num(qcN)}</TableCell>
                      <TableCell className="text-right">{num(pr)}</TableCell>
                      <TableCell className="text-right">{num(w)}</TableCell>
                      <TableCell className="text-right">{num(c)}</TableCell>
                      <TableCell className="text-right">{num(r)}</TableCell>
                      <TableCell className="text-right">{num(wi)}</TableCell>
                      <TableCell className="text-right font-semibold">
                        {num(st + qcN + pr + w + c + r + wi)}
                      </TableCell>
                    </TableRow>
                  );
                })}
              </TableBody>
            </Table>
          </CardContent>
        </Card>
      )}

      {typeList.length > 0 && (
        <Card className="rounded-2xl">
          <CardHeader className="flex flex-row flex-wrap items-center justify-between gap-3">
            <div>
              <CardTitle>Who is holding dispensers</CardTitle>
              <p className="text-sm text-muted-foreground">
                Marketers, the shop and customers, with the dispensers each one holds.
              </p>
            </div>
            <div className="flex flex-wrap items-center gap-2">
              <div className="relative">
                <Search className="absolute left-2.5 top-2.5 h-4 w-4 text-muted-foreground" />
                <Input
                  className="w-48 pl-8"
                  placeholder="Search name…"
                  value={q}
                  onChange={(e) => setQ(e.target.value)}
                />
              </div>
              <Select
                value={holderFilter}
                onValueChange={(v) => setHolderFilter(v as typeof holderFilter)}
              >
                <SelectTrigger className="w-40">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="all">Everyone</SelectItem>
                  <SelectItem value="customer">Customers</SelectItem>
                  <SelectItem value="sales_rep">Marketers</SelectItem>
                </SelectContent>
              </Select>
            </div>
          </CardHeader>
          <CardContent className="overflow-x-auto">
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Name</TableHead>
                  <TableHead>Type</TableHead>
                  {groups.map((t) => (
                    <TableHead key={t.key} className="text-right">
                      {t.name}
                    </TableHead>
                  ))}
                </TableRow>
              </TableHeader>
              <TableBody>
                {holders.length === 0 && (
                  <TableRow>
                    <TableCell
                      colSpan={2 + groups.length}
                      className="py-8 text-center text-muted-foreground"
                    >
                      Nobody is holding containers.
                    </TableCell>
                  </TableRow>
                )}
                {holders.map((h) => (
                  <TableRow key={`${h.type}:${h.id}`}>
                    <TableCell className="font-medium">{h.name}</TableCell>
                    <TableCell>
                      <Badge variant="outline">
                        {h.type === "customer"
                          ? customers.data?.find((c) => c.id === h.id)?.distributor
                            ? "Distributor/Office Delivery"
                            : "Customer"
                          : "Marketer"}
                      </Badge>
                    </TableCell>
                    {groups.map((t) => {
                      const v = t.ids.reduce((x, id) => x + (h.counts[id] ?? 0), 0);
                      return (
                        <TableCell
                          key={t.key}
                          className={`text-right ${v < 0 ? "text-destructive" : ""}`}
                        >
                          {v === 0 ? "—" : num(v)}
                        </TableCell>
                      );
                    })}
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          </CardContent>
        </Card>
      )}

      {typeList.length > 0 && (
        <Card className="rounded-2xl">
          <CardHeader className="flex flex-row flex-wrap items-center justify-between gap-2 space-y-0">
            <CardTitle>Recent movements</CardTitle>
            <ReportActions
              department="Quality Control Department"
              size="sm"
              title="Container movements"
              fileName="container-movements"
              columns={[
                { key: "date", label: "Date" },
                { key: "what", label: "What" },
                { key: "container", label: "Container" },
                { key: "from", label: "From" },
                { key: "to", label: "To" },
                { key: "qty", label: "Qty" },
                { key: "ref", label: "Ref / notes" },
              ]}
              rows={(movements.data ?? []).map((m) => ({
                date: new Date(m.created_at).toLocaleString(),
                what: SOURCE_LABELS[m.source] ?? m.source,
                container: typeName(m.container_type_id),
                from: holderName(m.from_type, m.from_id),
                to: holderName(m.to_type, m.to_id),
                qty: num(Number(m.quantity)),
                ref: [m.reference, m.notes].filter(Boolean).join(" — "),
              }))}
            />
          </CardHeader>
          <CardContent className="overflow-x-auto">
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Date</TableHead>
                  <TableHead>What</TableHead>
                  <TableHead>Container</TableHead>
                  <TableHead>From</TableHead>
                  <TableHead>To</TableHead>
                  <TableHead className="text-right">Qty</TableHead>
                  <TableHead>Ref / notes</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {(movements.data ?? []).length === 0 && (
                  <TableRow>
                    <TableCell colSpan={7} className="py-8 text-center text-muted-foreground">
                      {movements.isLoading ? "Loading…" : "No movements yet."}
                    </TableCell>
                  </TableRow>
                )}
                {(movements.data ?? []).map((m) => (
                  <TableRow key={m.id}>
                    <TableCell className="whitespace-nowrap">
                      {new Date(m.created_at).toLocaleString()}
                    </TableCell>
                    <TableCell>{SOURCE_LABELS[m.source] ?? m.source}</TableCell>
                    <TableCell>{typeName(m.container_type_id)}</TableCell>
                    <TableCell>{holderName(m.from_type, m.from_id)}</TableCell>
                    <TableCell>{holderName(m.to_type, m.to_id)}</TableCell>
                    <TableCell className="text-right">{num(Number(m.quantity))}</TableCell>
                    <TableCell className="max-w-xs text-xs text-muted-foreground">
                      {[m.reference, m.notes].filter(Boolean).join(" — ")}
                    </TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          </CardContent>
        </Card>
      )}

      {canManage && factoryId && <SetupCard factoryId={factoryId} types={typeList} />}
    </div>
  );
}

const KINDS = [
  { value: "return", label: "Empties returned", needsHolder: true, admin: false },
  {
    value: "issue",
    label: "Issue containers (opening balance / loan)",
    needsHolder: true,
    admin: false,
  },
  { value: "lost", label: "Lost by holder (write off)", needsHolder: true, admin: true },
  { value: "damaged", label: "Damaged in warehouse (write off)", needsHolder: false, admin: true },
  { value: "purchase", label: "New containers bought in", needsHolder: false, admin: true },
] as const;

function RecordMovementDialog({
  factoryId,
  types,
  customers,
  reps,
  canManage,
  onDone,
}: {
  factoryId: string;
  types: ContainerType[];
  customers: Named[];
  reps: Named[];
  canManage: boolean;
  onDone: () => void;
}) {
  const qc = useQueryClient();
  const kinds = KINDS.filter((k) => canManage || !k.admin);
  // Old Jug only in the Container box (user, 2026-11-10): New Jugs come in
  // through the Store (received from Lugbe and issued to QC), never here.
  const choices = types.filter(isOldJug);
  const [kind, setKind] = useState<string>(kinds[0].value);
  const [typeId, setTypeId] = useState(() => types.find(isOldJug)?.id ?? "");
  // The Retail Shop (factory shop) is its own choice, apart from marketers
  // (user, 2026-11-10); on the ledger it is still a sales_rep of kind outlet.
  // Distributor/Office Delivery (user, 2026-12-03): registered customers with
  // no marketer, picked on their own; on the ledger they are customers.
  const [holderType, setHolderType] = useState<
    "customer" | "distributor" | "sales_rep" | "shop" | "walk_in"
  >("customer");
  const [holderId, setHolderId] = useState("");
  const [quantity, setQuantity] = useState("");
  const [notes, setNotes] = useState("");
  // Back-dating (user, 2026-11-04): jugs brought back on an earlier day are
  // recorded on that day (20261104160000).
  const today = new Date().toLocaleDateString("en-CA", { timeZone: "Africa/Lagos" });
  const [date, setDate] = useState(today);
  const spec = KINDS.find((k) => k.value === kind)!;
  const marketers = reps.filter((r) => r.kind !== "outlet");
  const shops = reps.filter((r) => r.kind === "outlet");
  // The Retail Shop returns on its own (2026-11-10): its customers are not in
  // the Customer list either.
  const shopIds = new Set(shops.map((x) => x.id));
  const people = customers.filter((c) => (!c.rep || !shopIds.has(c.rep)) && !c.distributor);
  const distributors = customers.filter((c) => c.distributor);
  const list =
    holderType === "customer"
      ? people
      : holderType === "distributor"
        ? distributors
        : holderType === "sales_rep"
          ? marketers
          : holderType === "shop"
            ? shops
            : [];

  const save = useMutation({
    mutationFn: async () => {
      const { error } = await supabase.rpc("record_container_movement", {
        payload: {
          factory_id: factoryId,
          container_type_id: typeId,
          kind,
          holder_type: spec.needsHolder
            ? holderType === "shop"
              ? "sales_rep"
              : holderType === "distributor"
                ? "customer"
                : holderType
            : null,
          holder_id: spec.needsHolder && holderType !== "walk_in" ? holderId : null,
          quantity: Number(quantity),
          notes: notes || null,
          movement_date: date,
        } as never,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(date === today ? "Movement recorded" : `Movement recorded on ${date}`);
      qc.invalidateQueries({ queryKey: ["container-balances"] });
      qc.invalidateQueries({ queryKey: ["container-movements"] });
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent>
      <DialogHeader>
        <DialogTitle>Record container movement</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <div>
          <Label>What happened</Label>
          <Select value={kind} onValueChange={setKind}>
            <SelectTrigger>
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              {kinds.map((k) => (
                <SelectItem key={k.value} value={k.value}>
                  {k.label}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
        <div>
          <Label>Date</Label>
          <Input
            type="date"
            className="w-44"
            value={date}
            max={today}
            onChange={(e) => e.target.value && setDate(e.target.value)}
          />
          {date !== today && (
            <p className="mt-1 text-xs text-muted-foreground">
              Recorded on {date} — the reports put it on that day.
            </p>
          )}
        </div>
        <div className="grid grid-cols-2 gap-3">
          <div>
            <Label>Container</Label>
            <Select value={typeId} onValueChange={setTypeId}>
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {choices.map((t) => (
                  <SelectItem key={t.id} value={t.id}>
                    Old Jug
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div>
            <Label>Quantity</Label>
            <Input
              type="number"
              min={1}
              value={quantity}
              onChange={(e) => setQuantity(e.target.value)}
            />
          </div>
        </div>
        {spec.needsHolder && (
          <div className="grid grid-cols-2 gap-3">
            <div>
              <Label>{kind === "issue" ? "Given to" : "From"}</Label>
              <Select
                value={holderType}
                onValueChange={(v) => {
                  setHolderType(v as typeof holderType);
                  // One shop: chosen at once.
                  setHolderId(v === "shop" && shops.length === 1 ? shops[0].id : "");
                }}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="customer">Customer</SelectItem>
                  {distributors.length > 0 && (
                    <SelectItem value="distributor">Distributor/Office Delivery</SelectItem>
                  )}
                  <SelectItem value="sales_rep">Marketer</SelectItem>
                  {shops.length > 0 && <SelectItem value="shop">Retail Shop</SelectItem>}
                  {kind !== "issue" && <SelectItem value="walk_in">Walk-in customer</SelectItem>}
                </SelectContent>
              </Select>
            </div>
            {holderType !== "walk_in" && (
              <div>
                <Label>
                  {holderType === "customer"
                    ? "Customer"
                    : holderType === "distributor"
                      ? "Distributor/Office Delivery"
                      : holderType === "shop"
                        ? "Retail Shop"
                        : "Marketer"}
                </Label>
                <Select value={holderId} onValueChange={setHolderId}>
                  <SelectTrigger>
                    <SelectValue placeholder="Choose…" />
                  </SelectTrigger>
                  <SelectContent>
                    {list.map((x) => (
                      <SelectItem key={x.id} value={x.id}>
                        {x.name}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
            )}
          </div>
        )}
        <div>
          <Label>
            {kind === "lost" || kind === "damaged" ? "What happened (required)" : "Notes"}
          </Label>
          <Input value={notes} onChange={(e) => setNotes(e.target.value)} />
        </div>
      </div>
      <DialogFooter>
        <Button
          disabled={
            save.isPending ||
            !typeId ||
            !(Number(quantity) > 0) ||
            (spec.needsHolder && holderType !== "walk_in" && !holderId)
          }
          onClick={() => save.mutate()}
        >
          {save.isPending ? "Saving…" : "Record"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

function SetupCard({ factoryId, types }: { factoryId: string; types: ContainerType[] }) {
  const qc = useQueryClient();
  const [newName, setNewName] = useState("");
  const [productId, setProductId] = useState("");
  const [linkType, setLinkType] = useState("");
  const [perUnit, setPerUnit] = useState("1");

  const products = useQuery({
    queryKey: ["products-brief-active", factoryId],
    queryFn: async () => {
      const { data } = await supabase
        .from("products")
        .select("id,name")
        .eq("factory_id", factoryId)
        .eq("active", true)
        .order("name");
      return (data ?? []) as Named[];
    },
  });
  const links = useQuery({
    queryKey: ["product-containers", factoryId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("product_containers")
        .select("product_id,container_type_id,quantity_per_unit");
      if (error) throw error;
      return data ?? [];
    },
  });
  const refresh = () => {
    qc.invalidateQueries({ queryKey: ["container-types"] });
    qc.invalidateQueries({ queryKey: ["product-containers"] });
  };

  const addType = useMutation({
    mutationFn: async (v: { id: string | null; name: string; active: boolean }) => {
      const { error } = await supabase.rpc("save_container_type", {
        p_factory: factoryId,
        p_id: v.id,
        p_name: v.name,
        p_active: v.active,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      setNewName("");
      refresh();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  const link = useMutation({
    mutationFn: async (v: { product: string; type: string; qty: number }) => {
      const { error } = await supabase.rpc("set_product_container", {
        p_product: v.product,
        p_container_type: v.type,
        p_quantity: v.qty,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Saved");
      refresh();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const productName = (id: string) => products.data?.find((p) => p.id === id)?.name ?? "Product";
  const typeIds = new Set(types.map((t) => t.id));
  const factoryLinks = (links.data ?? []).filter((l) => typeIds.has(l.container_type_id));

  return (
    <Card className="rounded-2xl">
      <CardHeader>
        <CardTitle>Setup</CardTitle>
        <p className="text-sm text-muted-foreground">
          Container types, and which containers go out with each product. Only linked products move
          containers.
        </p>
      </CardHeader>
      <CardContent className="grid gap-6 lg:grid-cols-2">
        <div className="space-y-3">
          <div className="text-sm font-medium">Container types</div>
          <div className="flex gap-2">
            <Input
              placeholder="e.g. 19L bottle, Crate, Dispenser"
              value={newName}
              onChange={(e) => setNewName(e.target.value)}
            />
            <Button
              className="gap-1"
              disabled={!newName.trim() || addType.isPending}
              onClick={() => addType.mutate({ id: null, name: newName, active: true })}
            >
              <Plus className="h-4 w-4" /> Add
            </Button>
          </div>
          {types.map((t) => (
            <div
              key={t.id}
              className="flex items-center justify-between rounded-md border px-3 py-2 text-sm"
            >
              <span className={t.active ? "" : "text-muted-foreground line-through"}>{t.name}</span>
              <Button
                size="sm"
                variant="ghost"
                onClick={() => addType.mutate({ id: t.id, name: t.name, active: !t.active })}
              >
                {t.active ? "Deactivate" : "Activate"}
              </Button>
            </div>
          ))}
        </div>
        <div className="space-y-3">
          <div className="text-sm font-medium">Product → containers</div>
          <div className="grid grid-cols-[1fr_1fr_5rem_auto] gap-2">
            <Select value={productId} onValueChange={setProductId}>
              <SelectTrigger>
                <SelectValue placeholder="Product" />
              </SelectTrigger>
              <SelectContent>
                {(products.data ?? []).map((p) => (
                  <SelectItem key={p.id} value={p.id}>
                    {p.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            <Select value={linkType} onValueChange={setLinkType}>
              <SelectTrigger>
                <SelectValue placeholder="Container" />
              </SelectTrigger>
              <SelectContent>
                {types
                  .filter((t) => t.active)
                  .map((t) => (
                    <SelectItem key={t.id} value={t.id}>
                      {t.name}
                    </SelectItem>
                  ))}
              </SelectContent>
            </Select>
            <Input
              type="number"
              min={0}
              step="1"
              title="Containers per unit"
              value={perUnit}
              onChange={(e) => setPerUnit(e.target.value)}
            />
            <Button
              disabled={!productId || !linkType || !(Number(perUnit) > 0) || link.isPending}
              onClick={() =>
                link.mutate({ product: productId, type: linkType, qty: Number(perUnit) })
              }
            >
              Link
            </Button>
          </div>
          {factoryLinks.length === 0 && (
            <p className="text-sm text-muted-foreground">No products linked yet.</p>
          )}
          {factoryLinks.map((l) => (
            <div
              key={`${l.product_id}:${l.container_type_id}`}
              className="flex items-center justify-between rounded-md border px-3 py-2 text-sm"
            >
              <span>
                {productName(l.product_id)} → {num(Number(l.quantity_per_unit))} ×{" "}
                {types.find((t) => t.id === l.container_type_id)?.name}
              </span>
              <Button
                size="sm"
                variant="ghost"
                onClick={() =>
                  link.mutate({ product: l.product_id, type: l.container_type_id, qty: 0 })
                }
              >
                Remove
              </Button>
            </div>
          ))}
        </div>
      </CardContent>
    </Card>
  );
}
