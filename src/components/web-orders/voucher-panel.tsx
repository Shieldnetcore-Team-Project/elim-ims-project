import { useState } from "react";
import { toast } from "sonner";
import { writeVoucher } from "@/components/web-orders/print-voucher";
import { usePermissions } from "@/lib/permissions";
import { db, useWebAction, type WebOrder } from "@/lib/web-orders";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";

// The driver's delivery voucher and the delivery itself, once payment is approved.
export function VoucherPanel({ order }: { order: WebOrder }) {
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
    <>
      {(can("web-orders", "edit") || can("web-vouchers", "print")) && (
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
      {order.status === "DISPATCHED" && (can("web-orders", "edit") || can("web-vouchers", "edit")) && (
        <Button
          variant="outline"
          onClick={() => act("web_mark_delivered", { p_id: order.id }, "Marked delivered")}
        >
          Mark delivered
        </Button>
      )}
    </>
  );
}
