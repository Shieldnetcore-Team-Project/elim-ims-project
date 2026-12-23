import { createFileRoute } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { RequireAccess } from "@/components/layout/require-access";
import { OrderSummary } from "@/components/web-orders/order-summary";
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
          Online bookings from the website: confirm, check payment, prepare for supply.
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

function OrderActions({ order }: { order: WebOrder }) {
  const act = useWebAction();
  const { can } = usePermissions();
  const [amount, setAmount] = useState(String(order.total_amount));
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const run = async (fn: string, args: Record<string, unknown>, done: string) => {
    setBusy(true);
    await act(fn, args, done);
    setBusy(false);
  };
  const p_id = order.id;

  return (
    <div className="space-y-4">
      <DialogHeader>
        <DialogTitle>
          {order.order_reference} · {STATUS_LABEL[order.status] ?? order.status}
        </DialogTitle>
      </DialogHeader>
      <OrderSummary order={order} />
      <Receipts orderId={order.id} />

      {order.payment_status === "APPROVED" && (
        <p className="text-sm font-medium">
          Payment confirmed: {money(order.amount_paid ?? 0)}. Accounting can now print the voucher.
        </p>
      )}
      {order.rejection_reason && <p className="text-sm">Rejected: {order.rejection_reason}</p>}

      {order.status === "NEW" && can("web-orders", "confirm") && (
        <Button
          disabled={busy}
          onClick={() => run("web_confirm_order", { p_id }, "Order confirmed")}
        >
          Confirm order
        </Button>
      )}

      {order.payment_status === "SUBMITTED" && can("web-orders", "approve") && (
        <div className="space-y-2 rounded-lg border p-3">
          <p className="text-sm font-medium">
            Check the money has reached the bank before approving.
          </p>
          <Label htmlFor="amount">Amount received</Label>
          <Input
            id="amount"
            type="number"
            value={amount}
            onChange={(e) => setAmount(e.target.value)}
          />
          <div className="flex flex-wrap gap-2">
            <Button
              disabled={busy || order.status !== "ACCEPTED"}
              onClick={() =>
                run(
                  "web_review_payment",
                  { p_id, p_approve: true, p_amount: Number(amount), p_note: null },
                  "Payment approved and sent to Accounting",
                )
              }
            >
              Approve payment
            </Button>
            <Button
              variant="outline"
              disabled={busy || !reason.trim()}
              onClick={() =>
                run(
                  "web_review_payment",
                  { p_id, p_approve: false, p_amount: null, p_note: reason },
                  "Customer will be asked for another receipt",
                )
              }
            >
              Refuse receipt
            </Button>
          </div>
          {order.status === "NEW" && (
            <p className="text-xs text-muted-foreground">Confirm the order first.</p>
          )}
        </div>
      )}

      {order.status === "PROCESSING" && can("web-orders", "edit") && (
        <Button
          disabled={busy}
          onClick={() => run("web_mark_ready", { p_id }, "Marked ready for dispatch")}
        >
          Ready for dispatch
        </Button>
      )}

      {((["NEW", "ACCEPTED"].includes(order.status) && can("web-orders", "confirm")) ||
        order.payment_status === "SUBMITTED") && (
        <div className="space-y-2">
          <Label htmlFor="reason">Reason (the customer sees this)</Label>
          <Input id="reason" value={reason} onChange={(e) => setReason(e.target.value)} />
          {["NEW", "ACCEPTED"].includes(order.status) && can("web-orders", "confirm") && (
            <Button
              variant="destructive"
              disabled={busy || !reason.trim()}
              onClick={() => run("web_reject_order", { p_id, p_reason: reason }, "Order rejected")}
            >
              Reject order
            </Button>
          )}
        </div>
      )}
    </div>
  );
}

type Receipt = {
  id: string;
  file_name: string;
  mime_type: string;
  content_base64: string;
  uploaded_at: string;
};

function Receipts({ orderId }: { orderId: string }) {
  const { data } = useQuery({
    queryKey: ["web-orders", "receipts", orderId],
    queryFn: async (): Promise<Receipt[]> => {
      const { data, error } = await db
        .from("web_receipts")
        .select("*")
        .eq("order_id", orderId)
        .order("uploaded_at", { ascending: false });
      if (error) throw error;
      return data;
    },
  });
  if (!data?.length) return <p className="text-sm text-muted-foreground">No receipt yet.</p>;
  return (
    <div className="space-y-2">
      <p className="text-sm font-medium">Payment receipts (newest first)</p>
      {data.map((r) => (
        <ReceiptFile key={r.id} receipt={r} />
      ))}
    </div>
  );
}

// Shown from a blob: address made here; the database only lets through JPG,
// PNG and PDF types.
function ReceiptFile({ receipt }: { receipt: Receipt }) {
  const [url, setUrl] = useState("");
  useEffect(() => {
    const bytes = Uint8Array.from(atob(receipt.content_base64), (c) => c.charCodeAt(0));
    const next = URL.createObjectURL(new Blob([bytes], { type: receipt.mime_type }));
    setUrl(next);
    return () => URL.revokeObjectURL(next);
  }, [receipt]);
  return (
    <div className="space-y-1 rounded-lg border p-2 text-sm">
      <a
        className="underline"
        href={url}
        target="_blank"
        rel="noreferrer"
        download={receipt.file_name}
      >
        {receipt.file_name}
      </a>
      <span className="text-muted-foreground">
        {" "}
        · {new Date(receipt.uploaded_at).toLocaleString()}
      </span>
      {receipt.mime_type !== "application/pdf" && url && (
        <img src={url} alt="Payment receipt" className="max-h-96 w-full object-contain" />
      )}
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
