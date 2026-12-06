import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { format } from "date-fns";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  Dialog,
  DialogContent,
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
import { ArrowRightLeft, Check, MinusCircle, Search, Send, X } from "lucide-react";
import { BagQty, PackOrPiecesInput } from "@/components/shared/bag-quantity";
import { brandDetail } from "@/components/shared/brand-picker";
import { ReportActions } from "@/components/shared/report-actions";
import { detectPack, formatBags, packWord, splitBags } from "@/lib/preform-units";
import { num } from "@/lib/format";
import { usePermissions } from "@/lib/permissions";
import { useRealtimeInvalidate } from "@/lib/realtime";
import { useMyUserId } from "@/components/preform/api";

// Quality Control → Received from Store: QC's own small store
// (20261023160000_qc_store.sql). What the Store issues to Quality Control
// waits here until QC confirms receiving it; only then is it QC's stock.
// QC records what it uses (out). Available = confirmed received - out, per
// material. Quantities are kept in pieces and shown with their bags.
//
// Preforms belong in QC's blowing stock (Preforms → Process preforms), not
// here. Any preform still here -- awaiting confirmation or confirmed and
// unused -- has a "Move to Preforms" button on its stock row
// (qc_move_preforms_to_blowing, 20261026100000) so QC can blow it.

type MaterialInfo = {
  name: string;
  unit: string;
  pieces_per_bag: number | null;
  is_preform: boolean | null;
  brands: { name: string; category: string; grammage: string | null } | null;
};
type ReceiptRow = {
  id: string;
  material_id: string;
  quantity: number;
  status: "pending" | "confirmed" | "rejected" | "moved";
  reject_reason: string | null;
  rejected_by: string | null;
  rejected_at: string | null;
  issued_to_user: string | null;
  issued_by: string | null;
  issued_at: string;
  confirmed_by: string | null;
  confirmed_at: string | null;
  raw_materials: MaterialInfo | null;
  raw_material_movements: { reference: string | null; reason: string | null } | null;
  // Another factory's issue to this person by name (shown, not counted here).
  factory_id?: string;
  factories?: { name: string } | null;
  // A preform issue (preform_issues, issue_preforms): accepted here it goes
  // into the person's blowing stock (Preforms), not QC's general store.
  kind?: "preform";
};
// preform_issues as read for this page.
type PreformIssueRow = {
  id: string;
  factory_id: string;
  reference: string;
  material_id: string;
  operator_id: string;
  pieces: number;
  notes: string | null;
  status: "issued" | "accepted" | "rejected" | "cancelled" | "reversed";
  issued_by: string | null;
  issued_at: string;
  responded_by: string | null;
  responded_at: string | null;
  response_note: string | null;
  raw_materials: MaterialInfo | null;
  factories: { name: string } | null;
};
type UsageRow = {
  id: string;
  material_id: string;
  quantity: number;
  reason: string;
  used_by: string | null;
  used_at: string;
  issued_to_department: string | null;
  issued_to_user: string | null;
  raw_materials: MaterialInfo | null;
};
type Balance = {
  material_id: string;
  info: MaterialInfo | null;
  pending: number;
  // Awaiting confirmation in QC's general store (not preform issues).
  storePending: number;
  received: number;
  out: number;
  available: number;
};

const MATERIAL_SELECT =
  "raw_materials(name,unit,pieces_per_bag,is_preform,brands(name,category,grammage))";
const isPreformInfo = (m: MaterialInfo | null) =>
  !!m && (!!m.is_preform || /preform/i.test(m.name) || /preform/i.test(m.brands?.name ?? ""));
const packOf = (m: MaterialInfo | null) =>
  detectPack(m?.brands?.category) ?? packWord(m?.name, m?.unit);
const when = (iso: string) => format(new Date(iso), "dd-MM-yyyy HH:mm:ss");

export function ReceivedFromStorePanel({ factoryId }: { factoryId: string }) {
  const qc = useQueryClient();
  const { canSubmit, can } = usePermissions();
  const canAct = canSubmit("goods-receiving");
  // Whoever records blowing may move stuck preforms into her blowing stock.
  const canMove = can("preform-production", "submit");
  // Accepting a preform issue: the receiving person (respond_preform_issue).
  const canAcceptPreforms = canMove;
  const [moveFor, setMoveFor] = useState<Balance | null>(null);
  const [day, setDay] = useState("");
  const [q, setQ] = useState("");
  const [useFor, setUseFor] = useState<Balance | null>(null);
  // Issue to Production: the material whose row icon was clicked.
  const [issueFor, setIssueFor] = useState<Balance | null>(null);
  // Reject a Store issue (with a reason): it goes back to the Store.
  const [rejecting, setRejecting] = useState<ReceiptRow | null>(null);
  useRealtimeInvalidate(["qc_store_receipts", "qc_store_usage", "preform_issues"], [["qc-store"]]);
  const me = useMyUserId();
  const myId = me.data ?? null;
  // Everything issued to me by name shows here, whichever factory's Store
  // issued it (user, 2026-12-02: Stella picked "QC — Liman" and Liman must
  // see all of it on his page to accept).
  const scope = myId ? `factory_id.eq.${factoryId},issued_to_user.eq.${myId}` : null;

  const receipts = useQuery({
    queryKey: ["qc-store", "receipts", factoryId, myId],
    enabled: !me.isLoading,
    queryFn: async () => {
      let qry = supabase
        .from("qc_store_receipts")
        .select(
          `id,factory_id,material_id,quantity,status,issued_to_user,issued_by,issued_at,confirmed_by,confirmed_at,reject_reason,rejected_by,rejected_at,${MATERIAL_SELECT},raw_material_movements(reference,reason),factories(name)`,
        );
      qry = scope ? qry.or(scope) : qry.eq("factory_id", factoryId);
      const { data, error } = await qry
        // Test data cleared on 2026-10-26 (20261026120000) is not shown.
        .eq("test_cleared" as never, false as never) // column newer than the generated types
        .order("issued_at", { ascending: false })
        .limit(1000);
      if (error) throw error;
      return (data ?? []) as unknown as ReceiptRow[];
    },
  });
  const usage = useQuery({
    queryKey: ["qc-store", "usage", factoryId],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("qc_store_usage")
        .select(
          `id,material_id,quantity,reason,used_by,used_at,issued_to_department,issued_to_user,${MATERIAL_SELECT}`,
        )
        .eq("factory_id", factoryId)
        .eq("test_cleared" as never, false as never) // column newer than the generated types
        .order("used_at", { ascending: false })
        .limit(1000);
      if (error) throw error;
      return (data ?? []) as unknown as UsageRow[];
    },
  });

  // Preforms the Store issued to QC people (issue_preforms): listed with the
  // rest so QC accepts everything in one place (user, 2026-12-02).
  const preforms = useQuery({
    queryKey: ["qc-store", "preform-issues", factoryId, myId],
    enabled: !me.isLoading,
    queryFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- table newer than the generated types
      let qry = (supabase as any)
        .from("preform_issues")
        .select(
          `id,factory_id,reference,material_id,operator_id,pieces,notes,status,issued_by,issued_at,responded_by,responded_at,response_note,${MATERIAL_SELECT},factories(name)`,
        )
        .eq("test_cleared", false)
        .in("status", ["issued", "accepted", "rejected"]);
      qry = myId
        ? qry.or(`factory_id.eq.${factoryId},operator_id.eq.${myId}`)
        : qry.eq("factory_id", factoryId);
      const { data, error } = await qry.order("issued_at", { ascending: false }).limit(1000);
      if (error) throw error;
      return (data ?? []) as PreformIssueRow[];
    },
  });
  const preformReceipts: ReceiptRow[] = (preforms.data ?? []).map((i) => ({
    id: i.id,
    kind: "preform",
    factory_id: i.factory_id,
    factories: i.factories,
    material_id: i.material_id,
    quantity: Number(i.pieces),
    status: i.status === "issued" ? "pending" : i.status === "accepted" ? "confirmed" : "rejected",
    reject_reason: i.status === "rejected" ? i.response_note : null,
    rejected_by: i.status === "rejected" ? i.responded_by : null,
    rejected_at: i.status === "rejected" ? i.responded_at : null,
    issued_to_user: i.operator_id,
    issued_by: i.issued_by,
    issued_at: i.issued_at,
    confirmed_by: i.status === "accepted" ? i.responded_by : null,
    confirmed_at: i.status === "accepted" ? i.responded_at : null,
    raw_materials: i.raw_materials,
    raw_material_movements: { reference: i.reference, reason: i.notes },
  }));
  const allReceipts = [...(receipts.data ?? []), ...preformReceipts].sort((a, b) =>
    b.issued_at.localeCompare(a.issued_at),
  );
  // Only this factory's issues count in its QC stock.
  const here = (r: { factory_id?: string }) => !r.factory_id || r.factory_id === factoryId;
  // An accepted preform issue went on into the blowing stock: out of here.
  const preformOut: UsageRow[] = preformReceipts
    .filter((r) => r.status === "confirmed" && here(r))
    .map((r) => ({
      id: r.id,
      material_id: r.material_id,
      quantity: r.quantity,
      reason: `Moved to Quality Control → Preforms — accepted ${r.raw_material_movements?.reference ?? ""}`,
      used_by: r.confirmed_by,
      used_at: r.confirmed_at ?? r.issued_at,
      issued_to_department: null,
      issued_to_user: null,
      raw_materials: r.raw_materials,
    }));
  const allUsage = [...(usage.data ?? []), ...preformOut].sort((a, b) =>
    b.used_at.localeCompare(a.used_at),
  );

  // Names of who collected, issued, confirmed and used.
  const peopleIds = [
    ...new Set(
      [
        ...allReceipts.flatMap((r) => [
          r.issued_to_user,
          r.issued_by,
          r.confirmed_by,
          r.rejected_by,
        ]),
        ...allUsage.flatMap((u) => [u.used_by, u.issued_to_user]),
      ].filter(Boolean) as string[],
    ),
  ];
  const people = useQuery({
    queryKey: ["qc-store", "people", peopleIds],
    enabled: peopleIds.length > 0,
    queryFn: async () => {
      const { data } = await supabase.from("profiles").select("id,full_name").in("id", peopleIds);
      return new Map((data ?? []).map((p) => [p.id, p.full_name ?? ""]));
    },
  });
  const nameOf = (id: string | null) => (id ? people.data?.get(id) || "—" : null);

  const confirm = useMutation({
    mutationFn: async (r: ReceiptRow) => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { error } = await (supabase as any).rpc(
        r.kind === "preform" ? "respond_preform_issue" : "qc_confirm_store_receipt",
        r.kind === "preform" ? { p_id: r.id, p_accept: true, p_note: null } : { p_id: r.id },
      );
      if (error) throw error;
      return r;
    },
    onSuccess: (r) => {
      toast.success(
        r.kind === "preform"
          ? "Accepted — the preforms are in your blowing stock (Preforms)"
          : "Confirmed — added to Quality Control's stock",
      );
      qc.invalidateQueries({ queryKey: ["qc-store"] });
      qc.invalidateQueries({ queryKey: ["pf"] });
    },
    onError: (e: Error) => toast.error(e.message),
  });

  // Balances per material.
  const balances = new Map<string, Balance>();
  const balanceOf = (id: string, info: MaterialInfo | null) => {
    let b = balances.get(id);
    if (!b) {
      b = { material_id: id, info, pending: 0, storePending: 0, received: 0, out: 0, available: 0 };
      balances.set(id, b);
    }
    return b;
  };
  for (const r of allReceipts.filter(here)) {
    const b = balanceOf(r.material_id, r.raw_materials);
    // A rejected issue went back to the Store: never QC's stock.
    if (r.status === "confirmed") b.received += Number(r.quantity);
    else if (r.status === "pending") {
      b.pending += Number(r.quantity);
      if (r.kind !== "preform") b.storePending += Number(r.quantity);
    }
  }
  for (const u of allUsage) balanceOf(u.material_id, u.raw_materials).out += Number(u.quantity);
  for (const b of balances.values()) b.available = b.received - b.out;
  const stock = [...balances.values()].sort((a, b) =>
    (a.info?.name ?? "").localeCompare(b.info?.name ?? ""),
  );
  const totals = stock.reduce(
    (t, b) => ({
      pending: t.pending + b.pending,
      received: t.received + b.received,
      out: t.out + b.out,
      available: t.available + b.available,
    }),
    { pending: 0, received: 0, out: 0, available: 0 },
  );
  const pendingCount = allReceipts.filter((r) => r.status === "pending" && here(r)).length;
  // The unit the cards and print headers name: the materials' own unit when
  // they share one (jugs are counted in bottles, 2026-11-17), else pieces.
  const units = [...new Set(stock.map((b) => (b.info?.unit ?? "").trim().toLowerCase()))];
  const unitWord =
    units.length === 1 && units[0] && !/^(piece|pieces|pc|pcs)$/.test(units[0])
      ? units[0].endsWith("s")
        ? units[0]
        : `${units[0]}s`
      : "pieces";

  const term = q.trim().toLowerCase();
  const matches = (...values: (string | null | undefined)[]) =>
    !term || values.some((v) => (v ?? "").toLowerCase().includes(term));
  const onDay = (iso: string) => !day || format(new Date(iso), "yyyy-MM-dd") === day;

  const issueRows = allReceipts
    .filter((r) => onDay(r.issued_at))
    .map((r) => ({
      ...r,
      material:
        (r.raw_materials?.name ?? "—") +
        (here(r)
          ? ""
          : ` (${(r.factories?.name ?? "other factory").replace(" Factory", "")} Store)`),
      brand: brandDetail(r.raw_materials?.brands),
      collectedBy: nameOf(r.issued_to_user) ?? "Quality Control (department)",
      issuedBy: nameOf(r.issued_by) ?? "—",
      confirmedBy: nameOf(r.confirmed_by),
      rejectedBy: nameOf(r.rejected_by),
      note: [r.raw_material_movements?.reference, r.raw_material_movements?.reason]
        .filter(Boolean)
        .join(" — "),
    }))
    .filter((r) => matches(r.material, r.brand, r.collectedBy, r.issuedBy, r.note));
  const usageRows = allUsage
    .filter((u) => onDay(u.used_at))
    .map((u) => ({
      ...u,
      material: u.raw_materials?.name ?? "—",
      brand: brandDetail(u.raw_materials?.brands),
      usedBy: nameOf(u.used_by) ?? "—",
      wentTo:
        u.issued_to_department === "production"
          ? `Production${u.issued_to_user ? ` — ${nameOf(u.issued_to_user)}` : ""}`
          : u.reason.startsWith("Moved to Quality Control → Preforms")
            ? "Moved to Preforms"
            : "Used by QC",
    }))
    .filter((u) => matches(u.material, u.brand, u.usedBy, u.reason, u.wentTo));

  const qtyCell = (value: number, m: MaterialInfo | null) => (
    <BagQty value={value} unit={m?.unit} perBag={m?.pieces_per_bag} pack={packOf(m)} />
  );
  const packsText = (value: number, m: MaterialInfo | null) => {
    const s = splitBags(value, m?.pieces_per_bag);
    return s ? formatBags(s, packOf(m)) : "";
  };

  return (
    <div className="space-y-6">
      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <SummaryCard
          label="Awaiting confirmation"
          value={num(totals.pending)}
          hint={`${pendingCount} issue${pendingCount === 1 ? "" : "s"} to confirm`}
          tone={pendingCount > 0 ? "warning" : undefined}
        />
        <SummaryCard
          label="Qty received"
          value={num(totals.received)}
          hint={`confirmed, ${unitWord}`}
        />
        <SummaryCard
          label="Out"
          value={num(totals.out)}
          hint={`used by QC or issued to Production, ${unitWord}`}
        />
        <SummaryCard
          label="Quantity available"
          value={num(totals.available)}
          hint={`received − out, ${unitWord}`}
        />
      </div>

      <Card className="rounded-2xl">
        <CardHeader className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
          <div>
            <CardTitle>QC stock by material</CardTitle>
            <CardDescription>
              What Quality Control holds of each material. Only confirmed issues count as received.
            </CardDescription>
          </div>
          <ReportActions
            department="Quality Control Department"
            size="sm"
            title="Quality Control — stock by material"
            fileName="qc-stock"
            columns={[
              { key: "material", label: "Material" },
              { key: "brand", label: "Brand" },
              { key: "pending", label: `Awaiting confirmation (${unitWord})` },
              { key: "received", label: `Received (${unitWord})` },
              { key: "out", label: `Out (${unitWord})` },
              { key: "available", label: `Available (${unitWord})` },
              { key: "availablePacks", label: "Available in packs" },
            ]}
            rows={stock.map((b) => ({
              material: b.info?.name ?? "",
              brand: brandDetail(b.info?.brands) ?? "",
              pending: num(b.pending),
              received: num(b.received),
              out: num(b.out),
              available: num(b.available),
              availablePacks: packsText(b.available, b.info),
            }))}
          />
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Material</TableHead>
                <TableHead>Brand</TableHead>
                <TableHead className="text-right">Awaiting confirmation</TableHead>
                <TableHead className="text-right">Received</TableHead>
                <TableHead className="text-right">Out</TableHead>
                <TableHead className="text-right">Available</TableHead>
                {(canAct || canMove) && <TableHead />}
              </TableRow>
            </TableHeader>
            <TableBody>
              {stock.map((b) => (
                <TableRow key={b.material_id}>
                  <TableCell className="font-medium">{b.info?.name ?? "—"}</TableCell>
                  <TableCell>{brandDetail(b.info?.brands) ?? "—"}</TableCell>
                  <TableCell className="text-right text-muted-foreground">
                    {b.pending > 0 ? qtyCell(b.pending, b.info) : "—"}
                  </TableCell>
                  <TableCell className="text-right">{qtyCell(b.received, b.info)}</TableCell>
                  <TableCell className="text-right">{qtyCell(b.out, b.info)}</TableCell>
                  <TableCell className="text-right font-medium">
                    {qtyCell(b.available, b.info)}
                  </TableCell>
                  {(canAct || canMove) && (
                    <TableCell className="text-right">
                      <div className="flex justify-end gap-1">
                        {canMove &&
                          isPreformInfo(b.info) &&
                          b.storePending + Math.max(b.available, 0) > 0 && (
                            <Button
                              size="sm"
                              variant="outline"
                              className="gap-1"
                              title="Move into your blowing stock (Preforms → Process preforms)"
                              onClick={() => setMoveFor(b)}
                            >
                              <ArrowRightLeft className="h-3.5 w-3.5" /> Move to Preforms
                            </Button>
                          )}
                        {canAct && (
                          <>
                            <Button
                              variant="ghost"
                              size="icon"
                              title="Issue to a Production person"
                              aria-label="Issue to a Production person"
                              disabled={b.available <= 0}
                              onClick={() => setIssueFor(b)}
                            >
                              <Send className="h-4 w-4 text-primary" />
                            </Button>
                            <Button
                              variant="ghost"
                              size="icon"
                              title="Record use by QC"
                              aria-label="Record use by QC"
                              disabled={b.available <= 0}
                              onClick={() => setUseFor(b)}
                            >
                              <MinusCircle className="h-4 w-4 text-warning" />
                            </Button>
                          </>
                        )}
                      </div>
                    </TableCell>
                  )}
                </TableRow>
              ))}
              {stock.length === 0 && (
                <TableRow>
                  <TableCell colSpan={7} className="py-8 text-center text-muted-foreground">
                    {receipts.isLoading ? "Loading…" : "Nothing received from the Store yet."}
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Card className="rounded-2xl">
        <CardHeader className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
          <div>
            <CardTitle>Received from Store</CardTitle>
            <CardDescription>
              Everything the Store issued to Quality Control, newest first. Confirm each one when it
              reaches you.
            </CardDescription>
          </div>
          <div className="flex flex-wrap items-center gap-2">
            <ReportActions
              department="Quality Control Department"
              size="sm"
              title="Received from Store — Quality Control"
              fileName="qc-received-from-store"
              columns={[
                { key: "sn", label: "S/N" },
                { key: "when", label: "Issued" },
                { key: "material", label: "Material" },
                { key: "brand", label: "Brand" },
                { key: "quantity", label: `Quantity (${unitWord})` },
                { key: "packs", label: "In packs" },
                { key: "collectedBy", label: "Collected By" },
                { key: "issuedBy", label: "Issued By" },
                { key: "status", label: "Status" },
                { key: "note", label: "Reference / Reason" },
              ]}
              rows={issueRows.map((r, i) => ({
                sn: i + 1,
                when: when(r.issued_at),
                material: r.material,
                brand: r.brand ?? "",
                quantity: num(Number(r.quantity)),
                packs: packsText(Number(r.quantity), r.raw_materials),
                collectedBy: r.collectedBy,
                issuedBy: r.issuedBy,
                status:
                  r.status === "confirmed"
                    ? `Confirmed${r.confirmedBy ? ` by ${r.confirmedBy}` : ""}`
                    : r.status === "rejected"
                      ? `Rejected — back in store: ${r.reject_reason ?? ""}`
                      : r.status === "moved"
                        ? "Moved to Quality Control → Preforms"
                        : "Awaiting confirmation",
                note: r.note,
              }))}
              subtitle={[
                ...(day ? [`Date: ${day}`] : []),
                ...(term ? [`Search: ${q.trim()}`] : []),
              ]}
            />
            <div className="relative">
              <Search className="pointer-events-none absolute left-2.5 top-2.5 h-4 w-4 text-muted-foreground" />
              <Input
                placeholder="Search material, person…"
                className="h-9 w-52 pl-8"
                value={q}
                onChange={(e) => setQ(e.target.value)}
              />
            </div>
            <Label htmlFor="qc-received-day" className="sr-only">
              Filter by date
            </Label>
            <Input
              id="qc-received-day"
              type="date"
              className="h-9 w-40"
              value={day}
              onChange={(e) => setDay(e.target.value)}
            />
            {day && (
              <Button variant="ghost" size="sm" onClick={() => setDay("")}>
                Clear
              </Button>
            )}
          </div>
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead className="w-12">S/N</TableHead>
                <TableHead>Issued</TableHead>
                <TableHead>Material</TableHead>
                <TableHead>Brand</TableHead>
                <TableHead className="text-right">Quantity</TableHead>
                <TableHead>Collected By</TableHead>
                <TableHead>Issued By</TableHead>
                <TableHead>Reference / Reason</TableHead>
                <TableHead>Status</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {issueRows.map((r, i) => (
                <TableRow key={r.id}>
                  <TableCell className="text-muted-foreground">{i + 1}</TableCell>
                  <TableCell className="whitespace-nowrap">{when(r.issued_at)}</TableCell>
                  <TableCell className="font-medium">{r.material}</TableCell>
                  <TableCell>{r.brand ?? "—"}</TableCell>
                  <TableCell className="text-right">
                    {qtyCell(Number(r.quantity), r.raw_materials)}
                  </TableCell>
                  <TableCell>{r.collectedBy}</TableCell>
                  <TableCell>{r.issuedBy}</TableCell>
                  <TableCell className="max-w-64 text-muted-foreground">{r.note || "—"}</TableCell>
                  <TableCell>
                    {r.status === "confirmed" ? (
                      <div>
                        <Badge variant="secondary">Confirmed</Badge>
                        <div className="mt-1 text-[11px] text-muted-foreground">
                          {r.confirmedBy ?? "—"}
                          {r.confirmed_at ? ` · ${when(r.confirmed_at)}` : ""}
                        </div>
                      </div>
                    ) : r.status === "moved" ? (
                      <Badge variant="secondary">Moved to Preforms</Badge>
                    ) : r.status === "rejected" ? (
                      <div className="max-w-56">
                        <Badge variant="destructive">Rejected — back in store</Badge>
                        <div className="mt-1 text-[11px] text-muted-foreground">
                          {r.reject_reason ?? "—"}
                          {r.rejectedBy ? ` · ${r.rejectedBy}` : ""}
                          {r.rejected_at ? ` · ${when(r.rejected_at)}` : ""}
                        </div>
                      </div>
                    ) : (r.kind === "preform" ? canAcceptPreforms : canAct) ||
                      // Named to me by the Store: always mine to accept or reject
                      // (user, 2026-12-06: Joy couldn't see the buttons).
                      (!!myId && r.issued_to_user === myId && r.issued_by !== myId) ? (
                      <div className="flex gap-1">
                        <Button
                          variant="ghost"
                          size="icon"
                          title="Confirm received"
                          aria-label="Confirm received"
                          disabled={confirm.isPending}
                          onClick={() => confirm.mutate(r)}
                        >
                          <Check className="h-4 w-4 text-success" />
                        </Button>
                        <Button
                          variant="ghost"
                          size="icon"
                          title="Reject — back to the Store"
                          aria-label="Reject"
                          onClick={() => setRejecting(r)}
                        >
                          <X className="h-4 w-4 text-destructive" />
                        </Button>
                      </div>
                    ) : (
                      <Badge variant="outline">Awaiting confirmation</Badge>
                    )}
                  </TableCell>
                </TableRow>
              ))}
              {issueRows.length === 0 && (
                <TableRow>
                  <TableCell colSpan={9} className="py-8 text-center text-muted-foreground">
                    {receipts.isLoading
                      ? "Loading…"
                      : day || term
                        ? "Nothing received from the Store matches."
                        : "Nothing received from the Store yet."}
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Card className="rounded-2xl">
        <CardHeader className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
          <div>
            <CardTitle>Out — used or issued to Production</CardTitle>
            <CardDescription>
              What left Quality Control&rsquo;s stock, newest first.
            </CardDescription>
          </div>
          <ReportActions
            department="Quality Control Department"
            size="sm"
            title="Quality Control — out (used or issued to Production)"
            fileName="qc-out"
            columns={[
              { key: "when", label: "Date/Time" },
              { key: "material", label: "Material" },
              { key: "brand", label: "Brand" },
              { key: "quantity", label: `Quantity (${unitWord})` },
              { key: "packs", label: "In packs" },
              { key: "wentTo", label: "Went to" },
              { key: "reason", label: "Details" },
              { key: "usedBy", label: "Recorded By" },
            ]}
            rows={usageRows.map((u) => ({
              when: when(u.used_at),
              material: u.material,
              brand: u.brand ?? "",
              quantity: num(Number(u.quantity)),
              packs: packsText(Number(u.quantity), u.raw_materials),
              wentTo: u.wentTo,
              reason: u.reason,
              usedBy: u.usedBy,
            }))}
            subtitle={[...(day ? [`Date: ${day}`] : []), ...(term ? [`Search: ${q.trim()}`] : [])]}
          />
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Date/Time</TableHead>
                <TableHead>Material</TableHead>
                <TableHead>Brand</TableHead>
                <TableHead className="text-right">Quantity</TableHead>
                <TableHead>Went to</TableHead>
                <TableHead>Details</TableHead>
                <TableHead>Recorded By</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {usageRows.map((u) => (
                <TableRow key={u.id}>
                  <TableCell className="whitespace-nowrap">{when(u.used_at)}</TableCell>
                  <TableCell className="font-medium">{u.material}</TableCell>
                  <TableCell>{u.brand ?? "—"}</TableCell>
                  <TableCell className="text-right">
                    {qtyCell(Number(u.quantity), u.raw_materials)}
                  </TableCell>
                  <TableCell>
                    <Badge
                      variant={u.issued_to_department === "production" ? "secondary" : "outline"}
                    >
                      {u.wentTo}
                    </Badge>
                  </TableCell>
                  <TableCell className="max-w-64 text-muted-foreground">{u.reason}</TableCell>
                  <TableCell>{u.usedBy}</TableCell>
                </TableRow>
              ))}
              {usageRows.length === 0 && (
                <TableRow>
                  <TableCell colSpan={7} className="py-6 text-center text-muted-foreground">
                    Nothing used yet.
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Dialog open={!!useFor} onOpenChange={(o) => !o && setUseFor(null)}>
        {useFor && (
          <RecordUseDialog
            balance={useFor}
            onDone={() => {
              setUseFor(null);
              qc.invalidateQueries({ queryKey: ["qc-store"] });
            }}
          />
        )}
      </Dialog>

      <Dialog open={!!rejecting} onOpenChange={(o) => !o && setRejecting(null)}>
        {rejecting && (
          <RejectIssueDialog
            receipt={rejecting}
            onDone={() => {
              setRejecting(null);
              qc.invalidateQueries({ queryKey: ["qc-store"] });
              qc.invalidateQueries({ queryKey: ["pf"] });
            }}
          />
        )}
      </Dialog>

      <Dialog open={!!moveFor} onOpenChange={(o) => !o && setMoveFor(null)}>
        {moveFor && (
          <MoveToPreformsDialog
            balance={moveFor}
            onDone={() => {
              setMoveFor(null);
              qc.invalidateQueries({ queryKey: ["qc-store"] });
              qc.invalidateQueries({ queryKey: ["pf"] });
            }}
          />
        )}
      </Dialog>

      <Dialog open={!!issueFor} onOpenChange={(o) => !o && setIssueFor(null)}>
        {issueFor && (
          <IssueToProductionDialog
            factoryId={factoryId}
            balance={issueFor}
            onDone={() => {
              setIssueFor(null);
              qc.invalidateQueries({ queryKey: ["qc-store"] });
            }}
          />
        )}
      </Dialog>
    </div>
  );
}

// Everything of one preform still in this store -- awaiting confirmation or
// confirmed and unused -- into the QC person's blowing stock, where she
// records the blowing (qc_move_preforms_to_blowing, 20261026100000). A
// preform with no bag size takes one here the first time.
function MoveToPreformsDialog({ balance, onDone }: { balance: Balance; onDone: () => void }) {
  const m = balance.info;
  const available = Math.max(balance.available, 0);
  const total = balance.pending + available;
  const [perBag, setPerBag] = useState("");
  const ppb = m?.pieces_per_bag ?? (Number(perBag) > 0 ? Math.floor(Number(perBag)) : null);
  const qty = (v: number) => <BagQty value={v} unit={m?.unit} perBag={ppb} pack={packOf(m)} />;
  const save = useMutation({
    mutationFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { data, error } = await (supabase as any).rpc("qc_move_preforms_to_blowing", {
        p_material: balance.material_id,
        p_pieces_per_bag: m?.pieces_per_bag ? null : ppb,
      });
      if (error) throw error;
      return data as { reference: string; pieces: number };
    },
    onSuccess: (r) => {
      toast.success(
        `${r.reference}: ${num(Number(r.pieces))} pieces moved — blow them on Preforms → Process preforms`,
      );
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  return (
    <DialogContent>
      <DialogHeader>
        <DialogTitle>Move to Preforms — {m?.name ?? "preform"}</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3 text-sm">
        <p className="text-muted-foreground">
          These preforms go into your blowing stock so you can record their blowing on Preforms →
          Process preforms. The Store&rsquo;s stock is not changed — they already left it.
        </p>
        <dl className="grid grid-cols-[1fr_auto] gap-x-4 gap-y-1 rounded-md bg-muted/40 p-3">
          <dt className="text-muted-foreground">Awaiting confirmation</dt>
          <dd className="text-right">{qty(balance.pending)}</dd>
          <dt className="text-muted-foreground">Confirmed, not yet used</dt>
          <dd className="text-right">{qty(available)}</dd>
          <dt className="font-medium">Moves to Preforms</dt>
          <dd className="text-right font-semibold">{qty(total)}</dd>
        </dl>
        {!m?.pieces_per_bag && (
          <div>
            <Label htmlFor="qc-move-ppb">Pieces per bag *</Label>
            <Input
              id="qc-move-ppb"
              type="number"
              min={1}
              step={1}
              inputMode="numeric"
              value={perBag}
              placeholder="e.g. 1600"
              onChange={(e) => setPerBag(e.target.value)}
            />
            <p className="mt-1 text-[11px] text-muted-foreground">
              This preform has no bag size yet; it is saved with it.
            </p>
          </div>
        )}
      </div>
      <DialogFooter>
        <Button disabled={save.isPending || total <= 0 || !ppb} onClick={() => save.mutate()}>
          {save.isPending ? "Moving…" : `Move ${num(total)} to Preforms`}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

// Reject what the Store issued, with a reason: it never becomes QC's stock and
// goes back into the Store (qc_reject_store_receipt, 20261023210000).
function RejectIssueDialog({ receipt, onDone }: { receipt: ReceiptRow; onDone: () => void }) {
  const m = receipt.raw_materials;
  const [reason, setReason] = useState("");
  const save = useMutation({
    mutationFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { error } = await (supabase as any).rpc(
        receipt.kind === "preform" ? "respond_preform_issue" : "qc_reject_store_receipt",
        receipt.kind === "preform"
          ? { p_id: receipt.id, p_accept: false, p_note: reason.trim() }
          : { p_id: receipt.id, p_reason: reason.trim() },
      );
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Rejected — returned to the Store");
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });
  return (
    <DialogContent>
      <DialogHeader>
        <DialogTitle>Reject — {m?.name ?? "material"}</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <p className="text-sm text-muted-foreground">
          {m?.brands ? `${brandDetail(m.brands)} · ` : ""}Issued {when(receipt.issued_at)}:{" "}
          <BagQty
            value={Number(receipt.quantity)}
            unit={m?.unit}
            perBag={m?.pieces_per_bag}
            pack={packOf(m)}
          />
          . It goes back into the Store and never counts as Quality Control&rsquo;s stock.
        </p>
        <div>
          <Label>Reason for rejecting *</Label>
          <Textarea
            rows={3}
            value={reason}
            onChange={(e) => setReason(e.target.value)}
            placeholder="e.g. wrong size, damaged on arrival, not what was requested"
          />
        </div>
      </div>
      <DialogFooter>
        <Button
          variant="destructive"
          disabled={save.isPending || reason.trim().length < 3}
          onClick={() => save.mutate()}
        >
          {save.isPending ? "Rejecting…" : "Reject and return to Store"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

// Quality Control → Production: from QC's available stock of one material, to
// the Production person chosen (Production has several people, so who
// received it is always recorded). Counts as "out" for QC
// (qc_record_store_usage, 20261023170000).
function IssueToProductionDialog({
  factoryId,
  balance,
  onDone,
}: {
  factoryId: string;
  balance: Balance;
  onDone: () => void;
}) {
  const m = balance.info;
  const [toUser, setToUser] = useState("");
  const [quantity, setQuantity] = useState(0);
  const [note, setNote] = useState("");
  // One key per dialog: a double click issues once.
  const [clientRef] = useState(() => crypto.randomUUID());

  const recipients = useQuery({
    queryKey: ["issue-recipients", factoryId],
    queryFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { data, error } = await (supabase as any).rpc("issue_recipients", {
        p_factory: factoryId,
      });
      if (error) throw error;
      return (data ?? []) as { id: string; full_name: string; department: string }[];
    },
  });
  const production = (recipients.data ?? []).filter((r) => r.department === "production");

  const save = useMutation({
    mutationFn: async () => {
      if (!toUser) throw new Error("Choose who in Production receives it");
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { error } = await (supabase as any).rpc("qc_record_store_usage", {
        payload: {
          material_id: balance.material_id,
          quantity,
          issued_to_department: "production",
          issued_to_user: toUser,
          reason: note.trim(),
          client_ref: clientRef,
        },
      });
      if (error) throw error;
    },
    onSuccess: () => {
      const who = production.find((p) => p.id === toUser)?.full_name;
      toast.success(`Issued to ${who ?? "Production"}`);
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent>
      <DialogHeader>
        <DialogTitle>Issue to Production — {m?.name ?? "material"}</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <p className="text-sm text-muted-foreground">
          {m?.brands ? `${brandDetail(m.brands)} · ` : ""}Available in Quality Control:{" "}
          <BagQty
            value={balance.available}
            unit={m?.unit}
            perBag={m?.pieces_per_bag}
            pack={packOf(m)}
          />
        </p>
        <div>
          <Label>Issue to (Production) *</Label>
          <Select value={toUser} onValueChange={setToUser}>
            <SelectTrigger>
              <SelectValue
                placeholder={
                  recipients.isLoading ? "Loading…" : "Choose who in Production receives it"
                }
              />
            </SelectTrigger>
            <SelectContent>
              {production.map((p) => (
                <SelectItem key={p.id} value={p.id}>
                  {p.full_name}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
          {!recipients.isLoading && production.length === 0 && (
            <p className="mt-1 text-xs text-destructive">
              No one is set up in Production yet. Ask an admin to give the person the Production
              role.
            </p>
          )}
        </div>
        <PackOrPiecesInput
          label="Quantity issued"
          value={quantity}
          onChange={setQuantity}
          perBag={m?.pieces_per_bag}
          pack={packOf(m)}
          unit={m?.unit}
          max={balance.available}
        />
        <div>
          <Label>Note (optional)</Label>
          <Textarea
            rows={2}
            value={note}
            onChange={(e) => setNote(e.target.value)}
            placeholder="e.g. passed QC test, for line 2"
          />
        </div>
      </div>
      <DialogFooter>
        <Button
          disabled={save.isPending || !toUser || quantity <= 0 || quantity > balance.available}
          onClick={() => save.mutate()}
        >
          {save.isPending ? "Issuing…" : "Issue to Production"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

function SummaryCard({
  label,
  value,
  hint,
  tone,
}: {
  label: string;
  value: string;
  hint: string;
  tone?: "warning";
}) {
  return (
    <Card className="rounded-2xl">
      <CardHeader className="pb-2">
        <CardTitle className="text-sm font-medium text-muted-foreground">{label}</CardTitle>
      </CardHeader>
      <CardContent>
        <div className={`text-2xl font-semibold ${tone === "warning" ? "text-warning" : ""}`}>
          {value}
        </div>
        <p className="text-xs text-muted-foreground">{hint}</p>
      </CardContent>
    </Card>
  );
}

function RecordUseDialog({ balance, onDone }: { balance: Balance; onDone: () => void }) {
  const m = balance.info;
  const [quantity, setQuantity] = useState(0);
  const [reason, setReason] = useState("");
  const [purpose, setPurpose] = useState("Quality test");
  // One key per dialog: a double click records once.
  const [clientRef] = useState(() => crypto.randomUUID());
  const fullReason = [purpose, reason.trim()].filter(Boolean).join(": ");

  const save = useMutation({
    mutationFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC newer than the generated types
      const { error } = await (supabase as any).rpc("qc_record_store_usage", {
        payload: {
          material_id: balance.material_id,
          quantity,
          reason: fullReason,
          client_ref: clientRef,
        },
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Use recorded");
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  return (
    <DialogContent>
      <DialogHeader>
        <DialogTitle>Record use — {m?.name ?? "material"}</DialogTitle>
      </DialogHeader>
      <div className="grid gap-3">
        <p className="text-sm text-muted-foreground">
          Available in Quality Control:{" "}
          <BagQty
            value={balance.available}
            unit={m?.unit}
            perBag={m?.pieces_per_bag}
            pack={packOf(m)}
          />
        </p>
        <PackOrPiecesInput
          label="Quantity used"
          value={quantity}
          onChange={setQuantity}
          perBag={m?.pieces_per_bag}
          pack={packOf(m)}
          unit={m?.unit}
          max={balance.available}
        />
        <div>
          <Label>Used for</Label>
          <Select value={purpose} onValueChange={setPurpose}>
            <SelectTrigger>
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="Quality test">Quality test</SelectItem>
              <SelectItem value="Damaged / rejected">Damaged / rejected</SelectItem>
              <SelectItem value="Sample">Sample</SelectItem>
              <SelectItem value="Other">Other</SelectItem>
            </SelectContent>
          </Select>
        </div>
        <div>
          <Label>Details {purpose === "Other" ? "*" : "(optional)"}</Label>
          <Textarea rows={2} value={reason} onChange={(e) => setReason(e.target.value)} />
        </div>
      </div>
      <DialogFooter>
        <Button
          disabled={
            save.isPending ||
            quantity <= 0 ||
            quantity > balance.available ||
            (purpose === "Other" && !reason.trim())
          }
          onClick={() => save.mutate()}
        >
          {save.isPending ? "Saving…" : "Record use"}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}
