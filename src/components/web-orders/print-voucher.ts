import { money } from "@/lib/format";
import type { WebOrder } from "@/lib/web-orders";

// Customers type these values on the public website: escape every one.
const esc = (v: unknown) =>
  String(v ?? "").replace(
    /[&<>"']/g,
    (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!,
  );

export function writeVoucher(win: Window, o: WebOrder) {
  const c = o.customer;
  const where =
    c.deliveryMethod === "DELIVERY"
      ? `${c.deliveryAddress}, ${c.cityArea}, ${c.state}`
      : "Factory collection";
  const rows = o.items
    .map(
      (i) =>
        `<tr><td>${esc(i.productName)} (${esc(i.variantName)})</td><td class="r">${esc(i.quantity)}</td><td class="r">${esc(money(i.totalPrice))}</td></tr>`,
    )
    .join("");
  const line = (k: string, v: unknown) => `<p><b>${k}:</b> ${esc(v)}</p>`;
  const sign = (who: string) => `<div>${who}<br><br>Name, signature &amp; date</div>`;

  win.document.open();
  win.document.write(`<!doctype html><title>${esc(o.voucher_number)}</title>
<style>
  body{font-family:Arial,sans-serif;margin:24px;font-size:13px}
  table{width:100%;border-collapse:collapse;margin:12px 0}
  td,th{border:1px solid #444;padding:6px;text-align:left} .r{text-align:right}
  .signs{display:flex;gap:24px;margin-top:48px} .signs div{flex:1;border-top:1px solid #000;padding-top:6px}
</style>
<h2>Elim Table Water — Delivery Voucher</h2>
${line("Voucher", o.voucher_number)}
${line("Order", o.order_reference)}
${line("Date printed", new Date().toLocaleString())}
${line("Customer", c.businessName ? `${c.fullName} (${c.businessName})` : c.fullName)}
${line("Phone", c.phoneNumber)}
${line("Deliver to", where)}
${line("Wanted", `${c.preferredDeliveryDate} ${c.preferredDeliveryWindow ?? ""}`)}
${c.specialInstructions ? line("Note", c.specialInstructions) : ""}
<table><tr><th>Item</th><th class="r">Quantity</th><th class="r">Amount</th></tr>${rows}
<tr><td colspan="2" class="r">Delivery fee</td><td class="r">${esc(money(o.delivery_fee))}</td></tr>
<tr><td colspan="2" class="r"><b>Total</b></td><td class="r"><b>${esc(money(o.total_amount))}</b></td></tr>
<tr><td colspan="2" class="r">Amount paid (confirmed)</td><td class="r">${esc(money(o.amount_paid ?? 0))}</td></tr></table>
${line("Driver", `${o.driver_name ?? ""} ${o.driver_phone ?? ""}`)}
${line("Vehicle", o.vehicle_plate)}
<div class="signs">${sign("Issued by (Accounts)")}${sign("Driver")}${sign("Received by (Customer)")}</div>`);
  win.document.close();
  win.focus();
  win.print();
}
