import { createFileRoute } from "@tanstack/react-router";
import { useState } from "react";
import { toast } from "sonner";
import { RequireAccess } from "@/components/layout/require-access";
import { OrderActions } from "@/components/web-orders/order-actions";
import { OrderSummary } from "@/components/web-orders/order-summary";
import { writeVoucher } from "@/components/web-orders/print-voucher";
import { usePermissions } from "@/lib/permissions";
import { useActiveFactoryCode } from "@/lib/factory-store";
import { db, STATUS_LABEL, useWebAction, useWebOrders, type WebOrder } from "@/lib/web-orders";
import { money } from "@/lib/format";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { Tabs, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Dialog, DialogContent, DialogHeader, DialogTitle } from "@/components/ui/dialog";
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

export const Route = createFileRoute("/_app/delivery-vouchers")({
  head: () => ({
    meta: [
      { title: "Delivery Vouchers — Elim Table Water" },
      { name: "robots", content: "noindex" },
    ],
  }),
  component: () => (
    <RequireAccess module="web-vouchers">
      <DeliveryVouchersPage />
    </RequireAccess>
  ),
});

const VIEWS: { id: string; label: string; match: (o: WebOrder) => boolean }[] = [
  { id: "new", label: "New bookings", match: (o) => o.status === "NEW" },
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
  {
    id: "voucher",
    label: "Paid: voucher",
    match: (o) => o.payment_status === "APPROVED" && o.status !== "DELIVERED",
  },
  { id: "done", label: "Delivered", match: (o) => o.status === "DELIVERED" },
  { id: "all", label: "All", match: () => true },
];

function DeliveryVouchersPage() {
  const factory = useActiveFactoryCode();
  const orders = useWebOrders();
  const [openId, setOpenId] = useState<string | null>(null);
  const [view, setView] = useState("new");
  const all = orders.data ?? [];
  const current = VIEWS.find((v) => v.id === view) ?? VIEWS[0];
  const list = all.filter(current.match);
  const open = all.find((o) => o.id === openId);

  if (factory !== "water")
    return (
      <p className="text-sm text-muted-foreground">
        Delivery Vouchers are handled in the Kubwa Factory. Switch to Kubwa to open them.
      </p>
    );

  return (
    <div className="space-y-4">
      <div>
        <h1 className="text-2xl font-semibold">Delivery Vouchers</h1>
        <p className="text-sm text-muted-foreground">
          Website bookings land here: confirm the order, check the payment, then give the driver a voucher.
        </p>
      </div>
      <Tabs value={view} onValueChange={setView}>
        <TabsList className="h-auto flex-wrap">
          {VIEWS.map((v) => (
            <TabsTrigger key={v.id} value={v.id}>
              {v.label} ({all.filter(v.match).length})
            </TabsTrigger>
          ))}
        </TabsList>
      </Tabs>
      <Card>
        <CardContent className="overflow-x-auto p-0">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Order</TableHead>
                <TableHead>Voucher</TableHead>
                <TableHead>Customer</TableHead>
                <TableHead className="text-right">Total</TableHead>
                <TableHead>Status</TableHead>
                <TableHead />
              </TableRow>
            </TableHeader>
            <TableBody>
              {list.map((o) => (
                <TableRow key={o.id}>
                  <TableCell className="font-mono">{o.order_reference}</TableCell>
                  <TableCell className="font-mono">{o.voucher_number ?? "—"}</TableCell>
                  <TableCell>{o.customer.fullName}</TableCell>
                  <TableCell className="text-right">{money(o.total_amount)}</TableCell>
                  <TableCell>
                    <Badge variant="secondary">{STATUS_LABEL[o.status] ?? o.status}</Badge>
                  </TableCell>
                  <TableCell className="text-right">
                    <Button size="sm" variant="outline" onClick={() => setOpenId(o.id)}>
                      Open
                    </Button>
                  </TableCell>
                </TableRow>
              ))}
              {list.length === 0 && (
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
      <Dialog open={!!open} onOpenChange={(v) => !v && setOpenId(null)}>
        <DialogContent className="max-h-[90vh] max-w-2xl overflow-y-auto">
          {open &&
            (open.payment_status === "APPROVED" ? (
              <Voucher key={open.id} order={open} />
            ) : (
              <OrderActions key={open.id} order={open} />
            ))}
        </DialogContent>
      </Dialog>
    </div>
  );
}

function Voucher({ order }: { order: WebOrder }) {
  const act = useWebAction();
  const { can } = usePermissions();
  const [driver, setDriver] = useState(order.driver_name ?? "");
  const [phone, setPhone] = useState(order.driver_phone ?? "");
  const [vehicle, setVehicle] = useState(order.vehicle_plate ?? "");

  const print = async () => {
    // Opened before the save, so the browser still treats it as a click.
    const win = window.open("", "_blank");
    if (!win) return toast.error("Allow pop-ups to print the voucher.");
    const number = await act(
      "web_issue_voucher",
      { p_id: order.id, p_driver: driver, p_driver_phone: phone, p_vehicle: vehicle },
      "Voucher ready",
    );
    if (!number) return win.close();
    // Read it back, so the paper shows what was saved.
    const { data, error } = await db.from("web_orders").select("*").eq("id", order.id).single();
    if (error) {
      win.close();
      return toast.error(error.message);
    }
    writeVoucher(win, data as WebOrder);
  };

  return (
    <div className="space-y-4">
      <DialogHeader>
        <DialogTitle>
          {order.order_reference} · {STATUS_LABEL[order.status] ?? order.status}
        </DialogTitle>
      </DialogHeader>
      <OrderSummary order={order} />
      {can("web-vouchers", "print") && (
        <div className="space-y-2 rounded-lg border p-3">
          {(
            [
              ["driver", "Driver's name", driver, setDriver],
              ["driver-phone", "Driver's phone", phone, setPhone],
              ["vehicle", "Vehicle plate number", vehicle, setVehicle],
            ] as const
          ).map(([id, label, value, set]) => (
            <div key={id} className="space-y-1">
              <Label htmlFor={id}>{label}</Label>
              <Input
                id={id}
                value={value}
                disabled={order.status === "DELIVERED"}
                onChange={(e) => set(e.target.value)}
              />
            </div>
          ))}
          <Button onClick={print} disabled={!driver.trim()}>
            {order.voucher_number ? "Reprint voucher" : "Print voucher for driver"}
          </Button>
        </div>
      )}
      {order.status === "DISPATCHED" && can("web-vouchers", "edit") && (
        <Button
          variant="outline"
          onClick={() => act("web_mark_delivered", { p_id: order.id }, "Marked delivered")}
        >
          Mark delivered
        </Button>
      )}
    </div>
  );
}
