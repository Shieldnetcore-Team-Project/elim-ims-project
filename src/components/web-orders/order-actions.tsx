import { useEffect, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { OrderSummary } from "@/components/web-orders/order-summary";
import { VoucherPanel } from "@/components/web-orders/voucher-panel";
import { usePermissions } from "@/lib/permissions";
import { db, STATUS_LABEL, useWebAction, type WebOrder } from "@/lib/web-orders";
import { money } from "@/lib/format";
import { Button } from "@/components/ui/button";
import { DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { MoneyInput } from "@/components/ui/money-input";
import { Label } from "@/components/ui/label";

// Confirm / reject a booking, look at its receipts, approve the payment.
// Used on Sales Manager.
export function OrderActions({ order }: { order: WebOrder }) {
  const act = useWebAction();
  const perms = usePermissions();
  // Accounts holds the same rights under web-vouchers.
  const can = (m: "web-orders", a: "confirm" | "approve" | "edit") =>
    perms.can(m, a) || perms.can("web-vouchers", a);
  const [amount, setAmount] = useState<number>(Number(order.total_amount));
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
          Payment confirmed: {money(order.amount_paid ?? 0)}.
        </p>
      )}
      {order.payment_status === "APPROVED" && <VoucherPanel order={order} />}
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
          <MoneyInput id="amount" value={amount} onChange={setAmount} />
          <div className="flex flex-wrap gap-2">
            <Button
              disabled={busy || order.status !== "ACCEPTED"}
              onClick={() =>
                run(
                  "web_review_payment",
                  { p_id, p_approve: true, p_amount: amount, p_note: null },
                  "Payment approved",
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

