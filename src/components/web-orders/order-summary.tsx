import { money } from "@/lib/format";
import type { WebOrder } from "@/lib/web-orders";

export function OrderSummary({ order }: { order: WebOrder }) {
  const c = order.customer;
  return (
    <div className="space-y-3 text-sm">
      <div>
        <p className="font-medium">
          {c.fullName}
          {c.businessName ? ` (${c.businessName})` : ""}
        </p>
        <p className="text-muted-foreground">
          {c.phoneNumber}
          {c.email ? ` · ${c.email}` : ""}
        </p>
        <p className="text-muted-foreground">
          {c.deliveryMethod === "DELIVERY"
            ? `${c.deliveryAddress}, ${c.cityArea}, ${c.state}`
            : "Factory collection"}
        </p>
        <p className="text-muted-foreground">
          Wanted: {c.preferredDeliveryDate} {c.preferredDeliveryWindow ?? ""}
        </p>
        {c.specialInstructions && <p>Note: {c.specialInstructions}</p>}
      </div>
      <table className="w-full">
        <tbody>
          {order.items.map((i, n) => (
            <tr key={n} className="border-b">
              <td className="py-1">
                {i.productName} ({i.variantName})
              </td>
              <td className="py-1 text-right">
                {i.quantity} × {money(i.unitPrice)}
              </td>
              <td className="py-1 text-right">{money(i.totalPrice)}</td>
            </tr>
          ))}
          <tr>
            <td colSpan={2} className="py-1 text-right">
              Delivery fee
            </td>
            <td className="py-1 text-right">{money(order.delivery_fee)}</td>
          </tr>
          <tr className="font-semibold">
            <td colSpan={2} className="text-right">
              Total
            </td>
            <td className="text-right">{money(order.total_amount)}</td>
          </tr>
        </tbody>
      </table>
    </div>
  );
}
