import { createFileRoute } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { RequireAccess } from "@/components/layout/require-access";
import { OrderActions } from "@/components/web-orders/order-actions";
import { usePermissions } from "@/lib/permissions";
import { db, STATUS_LABEL, useWebAction, useWebOrders, type WebOrder } from "@/lib/web-orders";
import { money } from "@/lib/format";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { Dialog, DialogContent, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";

export const Route = createFileRoute("/_app/sales-manager")({
  head: () => ({
    meta: [{ title: "Sales Manager — Elim Table Water" }, { name: "robots", content: "noindex" }],
  }),
  component: () => (
    <RequireAccess module="web-orders">
      <SalesManagerPage />
    </RequireAccess>
  ),
});

const VIEWS: { id: string; label: string; match: (o: WebOrder) => boolean }[] = [
  { id: "new", label: "To confirm", match: (o) => o.status === "NEW" },
  {
    id: "receipts",
    label: "Receipts to check",
    match: (o) => o.payment_status === "SUBMITTED" && o.status !== "REJECTED",
  },
  {
    id: "unpaid",
    label: "Awaiting payment",
    match: (o) => o.status === "ACCEPTED" && o.payment_status !== "SUBMITTED",
  },
  { id: "supply", label: "To prepare", match: (o) => o.status === "PROCESSING" },
  {
    id: "delivery",
    label: "Out for delivery",
    match: (o) => o.status === "READY_FOR_DISPATCH" || o.status === "DISPATCHED",
  },
  { id: "done", label: "Delivered", match: (o) => o.status === "DELIVERED" },
  { id: "all", label: "All orders", match: () => true },
];

function SalesManagerPage() {
  const orders = useWebOrders();
  const [view, setView] = useState("new");
  const [openId, setOpenId] = useState<string | null>(null);
  const list = orders.data ?? [];
  const current = VIEWS.find((v) => v.id === view);
  const shown = current ? list.filter(current.match) : [];
  const open = list.find((o) => o.id === openId);

  return (
    <div className="space-y-4">
      <div>
        <h1 className="text-2xl font-semibold">Sales Manager</h1>
        <p className="text-sm text-muted-foreground">
          Online bookings from the website: confirm, check payment, prepare, print the
          driver's voucher and mark delivered.
        </p>
      </div>

      <Tabs value={view} onValueChange={setView}>
        <TabsList className="h-auto flex-wrap">
          {VIEWS.map((v) => (
            <TabsTrigger key={v.id} value={v.id}>
              {v.label} ({list.filter(v.match).length})
            </TabsTrigger>
          ))}
          <TabsTrigger value="enquiries">Enquiries</TabsTrigger>
          <TabsTrigger value="bank">Bank account</TabsTrigger>
        </TabsList>

        {current && (
          <TabsContent value={view}>
            <Card>
              <CardContent className="overflow-x-auto p-0">
                <Table>
                  <TableHeader>
                    <TableRow>
                      <TableHead>Reference</TableHead>
                      <TableHead>Booked</TableHead>
                      <TableHead>Customer</TableHead>
                      <TableHead className="text-right">Total</TableHead>
                      <TableHead>Status</TableHead>
                      <TableHead />
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {shown.map((o) => (
                      <TableRow key={o.id}>
                        <TableCell className="font-mono">{o.order_reference}</TableCell>
                        <TableCell>{new Date(o.created_at).toLocaleString()}</TableCell>
                        <TableCell>
                          {o.customer.fullName}
                          <div className="text-xs text-muted-foreground">
                            {o.customer.phoneNumber}
                          </div>
                        </TableCell>
                        <TableCell className="text-right">{money(o.total_amount)}</TableCell>
                        <TableCell className="space-x-1">
                          <Badge variant="secondary">{STATUS_LABEL[o.status] ?? o.status}</Badge>
                          {o.payment_status === "SUBMITTED" && <Badge>Receipt uploaded</Badge>}
                        </TableCell>
                        <TableCell className="text-right">
                          <Button size="sm" variant="outline" onClick={() => setOpenId(o.id)}>
                            Open
                          </Button>
                        </TableCell>
                      </TableRow>
                    ))}
                    {shown.length === 0 && (
                      <TableRow>
                        <TableCell colSpan={6} className="text-center text-muted-foreground">
                          {orders.isLoading
                            ? "Loading..."
                            : orders.error
                              ? "Couldn't load the orders."
                              : "Nothing here."}
                        </TableCell>
                      </TableRow>
                    )}
                  </TableBody>
                </Table>
              </CardContent>
            </Card>
          </TabsContent>
        )}
        <TabsContent value="enquiries">
          <Enquiries />
        </TabsContent>
        <TabsContent value="bank">
          <BankAccount />
        </TabsContent>
      </Tabs>

      <Dialog open={!!open} onOpenChange={(v) => !v && setOpenId(null)}>
        <DialogContent className="max-h-[90vh] max-w-2xl overflow-y-auto">
          {open && <OrderActions key={open.id} order={open} />}
        </DialogContent>
      </Dialog>
    </div>
  );
}

function Enquiries() {
  const { data } = useQuery({
    queryKey: ["web-inquiries"],
    queryFn: async () => {
      const { data, error } = await db
        .from("web_inquiries")
        .select("*")
        .order("created_at", { ascending: false })
        .limit(200);
      if (error) throw error;
      return data as {
        id: string;
        reference: string;
        created_at: string;
        details: Record<string, string>;
      }[];
    },
  });
  if (!data?.length) return <p className="text-sm text-muted-foreground">No enquiries yet.</p>;
  return (
    <div className="space-y-2">
      {data.map((q) => (
        <Card key={q.id}>
          <CardContent className="p-4 text-sm">
            <p className="font-medium">
              {q.details.fullName} · {q.details.phoneNumber}
            </p>
            <p className="text-muted-foreground">
              {q.reference} · {q.details.type?.replace(/_/g, " ")} ·{" "}
              {new Date(q.created_at).toLocaleString()}
            </p>
            <p className="whitespace-pre-wrap">{q.details.message}</p>
          </CardContent>
        </Card>
      ))}
    </div>
  );
}

function BankAccount() {
  const qc = useQueryClient();
  const { can } = usePermissions();
  const { data } = useQuery({
    queryKey: ["web-bank-account"],
    queryFn: async () => {
      const { data, error } = await db
        .from("web_settings")
        .select("bank_name,account_name,account_number")
        .single();
      if (error) throw error;
      return data as { bank_name: string; account_name: string; account_number: string };
    },
  });
  const [form, setForm] = useState({ bank: "", name: "", number: "" });
  useEffect(() => {
    if (data)
      setForm({ bank: data.bank_name, name: data.account_name, number: data.account_number });
  }, [data]);

  const save = async () => {
    const { error } = await db.rpc("web_set_bank_account", {
      p_bank: form.bank,
      p_name: form.name,
      p_number: form.number,
    });
    if (error) return toast.error(error.message);
    toast.success("Bank account saved");
    qc.invalidateQueries({ queryKey: ["web-bank-account"] });
  };

  return (
    <Card className="max-w-md">
      <CardContent className="space-y-3 p-4">
        <p className="text-sm text-muted-foreground">
          Customers see this account on the website when they pay.
        </p>
        {(
          [
            ["bank", "Bank name"],
            ["name", "Account name"],
            ["number", "Account number"],
          ] as const
        ).map(([key, label]) => (
          <div key={key} className="space-y-1">
            <Label htmlFor={key}>{label}</Label>
            <Input
              id={key}
              value={form[key]}
              disabled={!can("web-orders", "approve")}
              onChange={(e) => setForm({ ...form, [key]: e.target.value })}
            />
          </div>
        ))}
        {can("web-orders", "approve") && <Button onClick={save}>Save</Button>}
      </CardContent>
    </Card>
  );
}
