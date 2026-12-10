import "@/lib/pdf-font";
import jsPDF from "jspdf";
import { drawCentredCompany, resolveLogo, type PdfAction } from "./pdf";

// The A4 invoice for marketer and distributor sales, drawn to match the
// company's own printed invoice:
//   company name, address and Tel/Email/Website down the left
//   logo with "INVOICE" under it on the right, then Invoice No / Date/Time
//   BILLED TO box (blue title bar)
//   Marketer/Distributor ID and Delivery Method rows
//   item grid: blue header, column lines only (no row lines), a tall body,
//     and a blank "Remarks on return" column filled in by hand
//   Subtotal / VAT / Total / Paid / Balance under the grid on the right
// Walk-in and retail-shop sales keep the plain receipt (generateInvoicePdf).

export type DistributorInvoiceData = {
  company: {
    name: string;
    address?: string | null;
    phone?: string | null;
    email?: string | null;
    website?: string | null;
    logo_url?: string | null;
  };
  invoice_number: string;
  issued_at: string; // date or timestamp
  customer: { name?: string | null; address?: string | null; phone?: string | null };
  party_id: string | null; // marketer / distributor ID
  party_label?: string | null; // e.g. the marketer's name
  delivery_method: string;
  items: { name: string; quantity: number; unit_price: number; line_total: number }[];
  subtotal: number;
  discount: number;
  vat: number;
  vat_rate?: number | null;
  grand_total: number;
  amount_paid: number;
  balance: number;
  // Paid from the customer's advance on this invoice, and the advance they
  // still have with us (user, 2026-12-10). Shown when there is any.
  advance_used?: number;
  advance_balance?: number | null;
  remarks?: string | null;
  is_pr?: boolean;
  document_title?: string;
  document_number_title?: string;
  customer_box_title?: string;
  party_id_title?: string;
  delivery_method_title?: string;
  extra_info_rows?: [string, string][];
  expense_receipt?: boolean;
};

type RGB = [number, number, number];
const BLUE: RGB = [52, 140, 230];
const HEAD_TEXT: RGB = [215, 235, 255];
const INK: RGB = [25, 28, 36];
const LINE: RGB = [70, 78, 92];

// Figures as on the printed form -- no forced decimals -- but with thousands
// commas. jsPDF's built-in fonts have no ₦ glyph, so money prints as "N256,800".
const fig = (n: number) => new Intl.NumberFormat("en-US", { maximumFractionDigits: 2 }).format(n);

function fmtIssued(s: string): string {
  // A plain date prints as the date; a timestamp prints as YYYY-MM-DD HH:MM:SS.
  if (/^\d{4}-\d{2}-\d{2}$/.test(s)) return s;
  const d = new Date(s);
  if (Number.isNaN(d.getTime())) return s;
  const p = (x: number) => String(x).padStart(2, "0");
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(
    d.getMinutes(),
  )}:${p(d.getSeconds())}`;
}

export async function generateDistributorInvoicePdf(
  data: DistributorInvoiceData,
  action: PdfAction = "print",
) {
  const doc = new jsPDF({ unit: "pt", format: "a4" });
  const W = doc.internal.pageSize.getWidth();
  const H = doc.internal.pageSize.getHeight();
  const M = 40;
  const right = W - M;
  const contentW = right - M;
  const logo = await resolveLogo(data.company.logo_url);

  doc.setTextColor(...INK);
  doc.setDrawColor(...LINE);
  doc.setLineWidth(0.8);
  doc.setFont("times", "bold");

  // ------------------------------------------------------------ letterhead
  // Name and address centred across the top (2026-12-02); contact stays left.
  let y = M + 26;
  y = drawCentredCompany(
    doc,
    (data.company.name || "Company").toUpperCase(),
    data.company.address,
    y,
    28,
    11,
  );
  doc.setFontSize(11);
  y += 8;
  const contactTop = y;
  for (const ln of [
    data.company.phone && `Tel: ${data.company.phone}`,
    data.company.email && `Email: ${data.company.email}`,
    data.company.website && `Website: ${data.company.website}`,
  ].filter(Boolean) as string[]) {
    doc.text(ln, M, y);
    y += 15;
  }
  const leftBottom = y;

  // ------------------------------------------ logo + INVOICE (right column)
  const colCenter = right - 85;
  let ry = contactTop - 12;
  if (logo) {
    const maxW = 130,
      maxH = 60;
    const r = Math.min(maxW / logo.width, maxH / logo.height, 1);
    const w = logo.width * r,
      h = logo.height * r;
    doc.addImage(logo.dataUrl, "PNG", colCenter - w / 2, ry, w, h);
    ry += h + 32;
  } else {
    ry += 30;
  }
  doc.setFontSize(data.expense_receipt ? 20 : data.is_pr ? 18 : 30);
  doc.text(data.document_title ?? (data.is_pr ? "PR / COMPLIMENTARY" : "INVOICE"), colCenter, ry, {
    align: "center",
  });

  // ------------------------------------------------------------ BILLED TO
  const boxTop = Math.max(leftBottom + 18, ry - 12);
  const boxW = contentW * 0.56;
  const barH = 17;
  doc.setFontSize(11.5);
  // Just the phone number and the address from the account, no labels; a
  // line stays blank until they are entered (user, 2026-11-09).
  const billed = [
    (data.customer.name || "Walk-in customer").toUpperCase(),
    data.customer.phone?.trim() ?? "",
    data.customer.address?.trim() ?? "",
  ].flatMap((l) => doc.splitTextToSize(l, boxW - 10) as string[]);
  const boxH = barH + 8 + Math.max(3, billed.length) * 14;
  doc.setFillColor(...BLUE);
  doc.rect(M, boxTop, boxW, barH, "F");
  doc.setTextColor(255, 255, 255);
  doc.text(data.customer_box_title ?? "BILLED TO", M + 4, boxTop + 12.5);
  doc.setTextColor(...INK);
  doc.rect(M, boxTop, boxW, boxH);
  let by = boxTop + barH + 12;
  for (const ln of billed) {
    doc.text(ln, M + 4, by);
    by += 14;
  }

  // Invoice No / Date, right-aligned level with the bottom of the box.
  doc.setFontSize(10.5);
  const metaY = Math.max(boxTop + boxH - 20, ry + 30);
  doc.text(`${data.document_number_title ?? "Invoice No"}: ${data.invoice_number}`, right, metaY, {
    align: "right",
  });
  doc.text(`Date/Time: ${fmtIssued(data.issued_at)}`, right, metaY + 14, { align: "right" });

  // --------------------------------------- ID + delivery method (two rows)
  y = Math.max(boxTop + boxH, metaY + 14) + 12;
  const rowH = 17;
  const splitX = M + contentW * 0.69;
  doc.setFontSize(11);
  const infoRows: [string, string][] = [
    [
      data.party_id_title ?? "Marketer/Distributor ID",
      [data.party_id, data.party_label].filter(Boolean).join(" — ") || "",
    ],
    [data.delivery_method_title ?? "Delivery Method", data.delivery_method],
    ...(data.extra_info_rows ?? []),
  ];
  let infoY = y;
  infoRows.forEach(([label, value]) => {
    const labelLines = doc.splitTextToSize(label, splitX - M - 8) as string[];
    const valueLines = doc.splitTextToSize(value, right - splitX - 8) as string[];
    const lineCount = Math.max(labelLines.length, valueLines.length);
    const height = Math.max(rowH, rowH + (lineCount - 1) * 12);
    doc.rect(M, infoY, contentW, height);
    labelLines.forEach((line, i) => doc.text(line, M + 4, infoY + 12.5 + i * 12));
    valueLines.forEach((line, i) => doc.text(line, splitX + 4, infoY + 12.5 + i * 12));
    infoY += height;
  });
  doc.line(splitX, y, splitX, infoY);
  y = infoY + 6;

  // ------------------------------------------------------------ item grid
  const cols = data.expense_receipt
    ? [
        { title: "S/N", w: 0.06 },
        { title: "EXPENSE DESCRIPTION", w: 0.5 },
        { title: "QUANTITY", w: 0.14 },
        { title: "UNIT COST(N)", w: 0.15 },
        { title: "AMOUNT(N)", w: 0.15 },
      ]
    : [
        { title: "S/N", w: 0.054 },
        { title: "PRODUCT DESCRIPTION", w: 0.277 },
        { title: "QUANTITY", w: 0.159 },
        { title: "UNIT COST(N)", w: 0.149 },
        { title: "AMOUNT(N)", w: 0.167 },
        { title: "REMARKS ON RETURN", w: 0.194 },
      ];
  const xs: number[] = [M];
  cols.forEach((c) => xs.push(xs[xs.length - 1] + c.w * contentW));
  xs[xs.length - 1] = right;

  const headH = 18;
  doc.setFillColor(...BLUE);
  doc.rect(M, y, contentW, headH, "F");
  doc.setTextColor(...HEAD_TEXT);
  cols.forEach((c, i) => {
    // Shrink a heading that would not fit its column.
    let size = 10;
    doc.setFontSize(size);
    while (size > 7 && doc.getTextWidth(c.title) > xs[i + 1] - xs[i] - 6)
      doc.setFontSize((size -= 0.5));
    doc.text(c.title, xs[i] + 3, y + 12.5);
  });
  doc.setTextColor(...INK);

  const bodyTop = y + headH;
  const lineH = 16;
  doc.setFont("times", "normal");
  doc.setFontSize(11);
  let iy = bodyTop + 15;
  data.items.forEach((it, i) => {
    const nameLines = doc.splitTextToSize(it.name, xs[2] - xs[1] - 8) as string[];
    doc.text(String(i + 1), xs[0] + 4, iy);
    nameLines.forEach((ln, k) => doc.text(ln, xs[1] + 8, iy + k * 12));
    doc.text(fig(it.quantity), xs[2] + 8, iy);
    doc.text(fig(it.unit_price), xs[3] + 8, iy);
    doc.text(fig(it.line_total), xs[4] + 8, iy);
    iy += lineH + (nameLines.length - 1) * 12;
  });
  // A tall body like the printed form; grows for a long list.
  const bodyBottom = Math.max(bodyTop + 300, iy + 6);
  doc.rect(M, y, contentW, bodyBottom - y);
  xs.slice(1, -1).forEach((x) => doc.line(x, y, x, bodyBottom));
  y = bodyBottom;

  // --------------------------------------------------------------- totals
  doc.setFont("times", "bold");
  const tLeft = xs[3] + 20;
  const tSplit = xs[data.expense_receipt ? 4 : 5] + 2;
  const tRow = 16;
  // No VAT line on any printout (user, 2026-11-03); the total still includes it.
  const totals: [string, string][] = data.expense_receipt
    ? [
        ["Expense Total", `N${fig(data.grand_total)}`],
        ["Amount Paid", `N${fig(data.amount_paid)}`],
        ["Balance Due", `N${fig(data.balance)}`],
      ]
    : data.is_pr
      ? [
          ["Value of goods issued", `N${fig(data.subtotal)}`],
          ["Not billed - no payment due", "N0"],
        ]
      : [
          ["Subtotal", `N${fig(data.subtotal)}`],
          ...(data.discount > 0
            ? ([["Discount", `-N${fig(data.discount)}`]] as [string, string][])
            : []),
          ["Total", `N${fig(data.grand_total)}`],
          ["Amount Paid", `N${fig(data.amount_paid)}`],
          ...((data.advance_used ?? 0) > 0
            ? ([["Paid from Advance", `N${fig(data.advance_used ?? 0)}`]] as [string, string][])
            : []),
          ["Balance Due", `N${fig(data.balance)}`],
          ...((data.advance_balance ?? 0) > 0
            ? ([["Advance with Us", `N${fig(data.advance_balance ?? 0)}`]] as [string, string][])
            : []),
        ];
  if (y + totals.length * tRow + 70 > H) {
    doc.addPage();
    y = M;
  }
  doc.setFontSize(10.5);
  totals.forEach(([label, value], i) => {
    const top = y + i * tRow;
    doc.rect(tLeft, top, right - tLeft, tRow);
    doc.text(label, tLeft + 4, top + 12);
    doc.text(value, right - 4, top + 12, { align: "right" });
  });
  doc.line(tSplit, y, tSplit, y + totals.length * tRow);

  let remarksLines: string[] = [];
  if (data.remarks) {
    doc.setFont("times", "normal");
    doc.setFontSize(10);
    remarksLines = doc.splitTextToSize(`Remarks: ${data.remarks}`, tLeft - M - 12) as string[];
    remarksLines.forEach((ln, i) => doc.text(ln, M, y + 12 + i * 12));
  }

  let signatureY = Math.max(y + totals.length * tRow + 24, y + 12 + remarksLines.length * 12 + 12);
  if (signatureY + 28 > H) {
    doc.addPage();
    signatureY = M + 20;
  }
  doc.setFont("times", "normal");
  doc.setFontSize(10);
  doc.line(M, signatureY, M + 170, signatureY);
  doc.text("Authorized Signature", M, signatureY + 14);

  if (action === "download") {
    doc.save(`${data.invoice_number.replace(/[\\/]/g, "-")}.pdf`);
  } else {
    if (action === "print") doc.autoPrint();
    window.open(doc.output("bloburl"), "_blank");
  }
}

export type MaintenanceExpenseReceiptData = {
  company: DistributorInvoiceData["company"];
  expense_number: string;
  expense_date: string;
  paid_to: string | null;
  category: string;
  description: string;
  payment_method: string;
  amount: number;
  receipt_ref?: string | null;
  recorded_by?: string | null;
  approval_status?: string | null;
  reviewer?: string | null;
  reviewed_at?: string | null;
  review_note?: string | null;
  printed_by?: string | null;
};

export function generateMaintenanceExpenseReceiptPdf(
  expense: MaintenanceExpenseReceiptData,
  action: PdfAction = "print",
) {
  const amount = Number(expense.amount);
  const status = (expense.approval_status ?? "pending review").replace(/_/g, " ").toUpperCase();
  const remarks = [
    expense.receipt_ref && `Receipt reference: ${expense.receipt_ref}`,
    expense.review_note && `Review note: ${expense.review_note}`,
  ]
    .filter(Boolean)
    .join(" · ");

  return generateDistributorInvoicePdf(
    {
      company: expense.company,
      invoice_number: expense.expense_number,
      issued_at: expense.expense_date,
      customer: { name: expense.paid_to || "—" },
      party_id: null,
      party_label: expense.category,
      delivery_method: expense.payment_method,
      items: [
        {
          name: expense.description || expense.category,
          quantity: 1,
          unit_price: amount,
          line_total: amount,
        },
      ],
      subtotal: amount,
      discount: 0,
      vat: 0,
      grand_total: amount,
      amount_paid: amount,
      balance: 0,
      remarks,
      document_title: "EXPENSE RECEIPT",
      document_number_title: "Expense No",
      customer_box_title: "PAID TO",
      party_id_title: "EXPENSE CATEGORY",
      delivery_method_title: "PAYMENT METHOD",
      extra_info_rows: [
        ["Recorded by", expense.recorded_by || "—"],
        ["Review status", status],
        ...(expense.reviewer ? [["Reviewed by", expense.reviewer] as [string, string]] : []),
        ...(expense.reviewed_at
          ? [["Reviewed on", expense.reviewed_at.slice(0, 10)] as [string, string]]
          : []),
        ...(expense.printed_by ? [["Printed by", expense.printed_by] as [string, string]] : []),
      ],
      expense_receipt: true,
    },
    action,
  );
}
