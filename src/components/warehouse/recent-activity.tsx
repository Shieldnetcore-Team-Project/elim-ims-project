import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { Eye, Pencil } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { useRealtimeInvalidate } from "@/lib/realtime";
import { useFactorySettings } from "@/lib/use-factory";
import { PrintCopiesButton } from "@/components/shared/print-copies-button";
import { WAREHOUSE_SLIP_COPIES } from "@/lib/invoice";
import {
  type Activity,
  hasSlip,
  KIND,
  printWarehouseActivity,
  scopeToMyProducts,
} from "@/components/warehouse/activity";
import { useMyProductMatcher } from "@/lib/product-rules";
import {
  CorrectDispatchPostingDialog,
  CorrectDistributorPostingDialog,
} from "@/components/warehouse/correct-posting";
import { CorrectGiftDialog } from "@/components/warehouse/correct-gift";
import { usePermissions } from "@/lib/permissions";
import { CancelPostingButton, useCanCancelPosting } from "@/components/warehouse/cancel-posting";
import { EditSupplyButton, useCanEditSupply } from "@/components/warehouse/edit-supply";
import { type Party, WarehousePartyDialog } from "@/components/warehouse/party-dialog";
import { Button } from "@/components/ui/button";
import { Dialog } from "@/components/ui/dialog";
import { Badge } from "@/components/ui/badge";
import { Input } from "@/components/ui/input";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";

// All Warehouse transactions, newest first. Each supply, return and receipt
// has its own row; clicking a party opens their complete account history.

export function WarehouseRecentActivity({ factoryId }: { factoryId: string }) {
  useRealtimeInvalidate(
    [
      "production_releases",
      "stock_dispatches",
      "sales",
      "rep_returns",
      "sales_returns",
      "jug_returns",
      "chairmans_gifts",
    ],
    [["warehouse-transactions"], ["warehouse-party"]],
  );
  const activity = useQuery({
    queryKey: ["warehouse-transactions", factoryId],
    staleTime: 60_000,
    retry: false,
    queryFn: async () => {
      const { data, error } = await supabase.rpc(
        "warehouse_transactions" as never,
        { p_factory: factoryId, p_limit: 200 } as never,
      );
      if (error) throw error;
      return (data ?? []) as unknown as Activity[];
    },
  });
  const [q, setQ] = useState("");
  const [open, setOpen] = useState<Party | null>(null);
  const term = q.trim().toLowerCase();
  // Only the products this Warehouse officer handles (2026-11-02).
  const mine = useMyProductMatcher();
  const rows = scopeToMyProducts(activity.data ?? [], mine).filter(
    (a) =>
      !term || [a.party, a.reference, a.items].some((f) => (f ?? "").toLowerCase().includes(term)),
  );
  const partyOf = (a: Activity): Party | null =>
    a.party_id &&
    (a.party_type === "marketer" || a.party_type === "retail" || a.party_type === "distributor")
      ? { type: a.party_type, id: a.party_id, name: a.party ?? "—" }
      : null;
  const settings = useFactorySettings(factoryId);
  // Correct and repost a posting: to a distributor (correct_warehouse_posting,
  // sales write) or to a marketer / the Retail Shop (correct_stock_dispatch,
  // distribution create).
  const perms = usePermissions();
  const canCorrect = (a: Activity) =>
    (a.status === "posted" || a.status === "corrected") &&
    (a.kind === "distributor"
      ? perms.canWrite("sales")
      : (a.kind === "marketer" || a.kind === "retail" || a.kind === "gift") &&
        perms.can("distribution", "create"));
  const [correcting, setCorrecting] = useState<Activity | null>(null);
  const canCancel = useCanCancelPosting();
  const canEditSupply = useCanEditSupply();
  const print = (a: Activity, copies: number) =>
    printWarehouseActivity(a, factoryId, settings.data, copies);

  return (
    <Card className="rounded-2xl">
      <CardHeader className="flex flex-row flex-wrap items-start justify-between gap-3 space-y-0">
        <div>
          <CardTitle>All transactions</CardTitle>
          <p className="text-sm text-muted-foreground">
            Every supply, return and receipt is listed separately. Showing the latest 200; click a
            party name to see their full history and return products or empty jugs.
          </p>
        </div>
        <Input
          className="w-full sm:w-64"
          placeholder="Search name, number, product…"
          value={q}
          onChange={(e) => setQ(e.target.value)}
        />
      </CardHeader>
      <CardContent className="overflow-x-auto">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>When</TableHead>
              <TableHead>Activity</TableHead>
              <TableHead>Reference</TableHead>
              <TableHead>To / from</TableHead>
              <TableHead>Products</TableHead>
              <TableHead>Status</TableHead>
              <TableHead></TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {rows.map((a) => {
              const k = KIND[a.kind] ?? { label: a.kind, variant: "outline" as const };
              return (
                <TableRow key={`${a.kind}-${a.reference}-${a.at}-${a.party_id ?? ""}`}>
                  <TableCell className="whitespace-nowrap text-xs">
                    {new Date(a.at).toLocaleString()}
                  </TableCell>
                  <TableCell>
                    <Badge variant={k.variant}>{k.label}</Badge>
                  </TableCell>
                  <TableCell className="font-mono text-xs">{a.reference}</TableCell>
                  <TableCell className="font-medium">
                    {partyOf(a) ? (
                      <button
                        type="button"
                        className="text-left text-primary hover:underline"
                        onClick={() => setOpen(partyOf(a))}
                      >
                        {a.party ?? "—"}
                      </button>
                    ) : (
                      (a.party ?? "—")
                    )}
                  </TableCell>
                  <TableCell className="text-xs">{a.items ?? "—"}</TableCell>
                  <TableCell>
                    <Badge variant="outline" className="capitalize">
                      {a.status.replace(/_/g, " ")}
                    </Badge>
                  </TableCell>
                  <TableCell className="whitespace-nowrap text-right">
                    {partyOf(a) && (
                      <Button
                        variant="ghost"
                        size="icon"
                        title={`Open ${a.party ?? ""}`}
                        onClick={() => setOpen(partyOf(a))}
                      >
                        <Eye className="h-4 w-4" />
                      </Button>
                    )}
                    {hasSlip(a) && (
                      <PrintCopiesButton
                        defaultCopies={WAREHOUSE_SLIP_COPIES}
                        onPrint={(copies) => print(a, copies)}
                      />
                    )}
                    {canCorrect(a) && (
                      <Button
                        variant="ghost"
                        size="icon"
                        title="Correct and repost"
                        aria-label="Correct and repost"
                        onClick={() => setCorrecting(a)}
                      >
                        <Pencil className="h-4 w-4" />
                      </Button>
                    )}
                    {canEditSupply(a) && (
                      <EditSupplyButton
                        kind={a.kind === "distributor" ? "sale" : "dispatch"}
                        reference={a.reference}
                      />
                    )}
                    {canCancel(a) && <CancelPostingButton factoryId={factoryId} activity={a} />}
                  </TableCell>
                </TableRow>
              );
            })}
            {rows.length === 0 && (
              <TableRow>
                <TableCell colSpan={7} className="py-8 text-center text-muted-foreground">
                  {activity.isLoading
                    ? "Loading…"
                    : activity.isError
                      ? `Couldn't load transactions: ${(activity.error as Error).message}`
                      : "Nothing yet. Received releases and postings will show here."}
                </TableCell>
              </TableRow>
            )}
          </TableBody>
        </Table>
      </CardContent>
      <Dialog open={!!correcting} onOpenChange={(v) => !v && setCorrecting(null)}>
        {correcting?.kind === "distributor" && (
          <CorrectDistributorPostingDialog
            factoryId={factoryId}
            invoiceNumber={correcting.reference}
            onDone={() => setCorrecting(null)}
          />
        )}
        {(correcting?.kind === "marketer" || correcting?.kind === "retail") && (
          <CorrectDispatchPostingDialog
            factoryId={factoryId}
            dispatchNumber={correcting.reference}
            onDone={() => setCorrecting(null)}
          />
        )}
        {correcting?.kind === "gift" && (
          <CorrectGiftDialog
            factoryId={factoryId}
            giftNumber={correcting.reference}
            onDone={() => setCorrecting(null)}
          />
        )}
      </Dialog>
      {open && (
        <WarehousePartyDialog factoryId={factoryId} party={open} onClose={() => setOpen(null)} />
      )}
    </Card>
  );
}
