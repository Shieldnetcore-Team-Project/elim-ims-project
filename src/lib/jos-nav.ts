import {
  LayoutDashboard,
  Store,
  Factory,
  ShoppingCart,
  Landmark,
  Settings,
  ScrollText,
  LayoutGrid,
  type LucideIcon,
} from "lucide-react";
import type { JosDept } from "@/lib/jos";

// The Jos Factory sidebar (user spec, 2026-11-29). Every page is
// /jos/<dept>/<slug> and is rendered by src/components/jos/pages.tsx.
export type JosPageDef = { slug: string; title: string; hint: string };
export type JosGroup = { dept: JosDept; title: string; icon: LucideIcon; pages: JosPageDef[] };

export const JOS_GROUPS: JosGroup[] = [
  {
    dept: "store",
    title: "Store Management",
    icon: Store,
    pages: [
      {
        slug: "dashboard",
        title: "Store Dashboard",
        hint: "Stock on hand and work waiting for the Store.",
      },
      { slug: "raw-materials", title: "Raw Materials", hint: "Raw materials held in the Store." },
      {
        slug: "packaging",
        title: "Packaging Materials",
        hint: "Packaging materials held in the Store.",
      },
      {
        slug: "finished-goods",
        title: "Finished Goods",
        hint: "Finished products received from Production.",
      },
      { slug: "receiving", title: "Receiving", hint: "Materials received from suppliers." },
      {
        slug: "issuing",
        title: "Issuing",
        hint: "Issue approved material requests to Production.",
      },
      {
        slug: "requests",
        title: "Material Requests",
        hint: "Production's requests for materials: approve or reject.",
      },
      {
        slug: "returns",
        title: "Stock Returns",
        hint: "Unused materials returned from Production.",
      },
      {
        slug: "adjustments",
        title: "Stock Adjustments",
        hint: "Corrections and opening balances; Chairman/Admin approve.",
      },
      {
        slug: "transfers",
        title: "Stock Transfers",
        hint: "Goods sent out of the Jos Store to another site.",
      },
      {
        slug: "history",
        title: "Inventory History",
        hint: "Every stock movement with reference, date and user.",
      },
      {
        slug: "reports",
        title: "Inventory Reports",
        hint: "Opening, received, issued and closing stock for a period.",
      },
    ],
  },
  {
    dept: "production",
    title: "Production Management",
    icon: Factory,
    pages: [
      {
        slug: "dashboard",
        title: "Production Dashboard",
        hint: "Today's output, materials in the hall and pending records.",
      },
      { slug: "planning", title: "Production Planning", hint: "Targets per day and shift." },
      {
        slug: "entries",
        title: "Production Entries",
        hint: "Record a shift's output and materials consumed.",
      },
      {
        slug: "shifts",
        title: "Shift Records",
        hint: "Output by day and shift (morning / afternoon).",
      },
      {
        slug: "consumption",
        title: "Material Consumption",
        hint: "Materials used per production record.",
      },
      { slug: "output", title: "Production Output", hint: "Good output per product." },
      {
        slug: "damaged",
        title: "Damaged Products",
        hint: "Damaged products and production losses.",
      },
      {
        slug: "returns",
        title: "Production Returns",
        hint: "Return unused materials to the Store.",
      },
      {
        slug: "transfer",
        title: "Finished Goods Transfer",
        hint: "Move verified finished goods to the Store.",
      },
      { slug: "history", title: "Production History", hint: "Every production record." },
      {
        slug: "reports",
        title: "Production Reports",
        hint: "Output, damage and consumption over a period.",
      },
    ],
  },
  {
    dept: "sales",
    title: "Sales Management",
    icon: ShoppingCart,
    pages: [
      {
        slug: "dashboard",
        title: "Sales Dashboard",
        hint: "Today's sales, money received and stock to sell.",
      },
      {
        slug: "new",
        title: "New Sales",
        hint: "Sell finished goods from the Store's available stock.",
      },
      { slug: "transactions", title: "Sales Transactions", hint: "Sales for a period." },
      { slug: "customers", title: "Customers", hint: "Customers and distributors." },
      {
        slug: "accounts",
        title: "Customer Accounts",
        hint: "Balances and statement per customer.",
      },
      {
        slug: "dispatch",
        title: "Product Dispatch",
        hint: "Record goods leaving with a vehicle and driver.",
      },
      {
        slug: "returns",
        title: "Sales Returns",
        hint: "Goods returned by customers, back into the Store.",
      },
      {
        slug: "payments",
        title: "Payment Records",
        hint: "Payments received against sales and accounts.",
      },
      {
        slug: "closing",
        title: "Daily Sales Closing",
        hint: "Close a day: totals computed, cash counted.",
      },
      { slug: "reports", title: "Sales Reports", hint: "Daily, weekly and monthly sales." },
    ],
  },
  {
    dept: "accounting",
    title: "Accounting Management",
    icon: Landmark,
    pages: [
      {
        slug: "dashboard",
        title: "Accounting Dashboard",
        hint: "Revenue, money received, debts and expenses.",
      },
      { slug: "revenue", title: "Sales Revenue", hint: "Revenue from posted sales." },
      { slug: "payments", title: "Payments Received", hint: "Verify or reverse payments." },
      { slug: "debts", title: "Customer Debts", hint: "Customers who owe, oldest first." },
      {
        slug: "expenses",
        title: "Factory Expenses",
        hint: "Record and reverse operational expenses.",
      },
      {
        slug: "cash-bank",
        title: "Cash and Bank Transactions",
        hint: "The cash book: money in and out by account.",
      },
      {
        slug: "reconciliation",
        title: "Daily Reconciliation",
        hint: "Book balance against counted cash / bank statement.",
      },
      {
        slug: "reports",
        title: "Financial Reports",
        hint: "Income and expenditure, financial summary.",
      },
    ],
  },
];

export const JOS_TOP = {
  overview: { url: "/jos", title: "Dashboard", icon: LayoutDashboard },
  settings: { url: "/jos/settings", title: "Settings", icon: Settings },
  audit: { url: "/jos/audit", title: "Audit Logs", icon: ScrollText },
  // The one Admin Panel (/admin), opened for Jos (user, 2026-11-30).
  admin: { url: "/admin", title: "Admin Panel", icon: LayoutGrid },
};

export function josPage(dept: string, slug: string) {
  const g = JOS_GROUPS.find((x) => x.dept === dept);
  const p = g?.pages.find((x) => x.slug === slug);
  return g && p ? { group: g, page: p } : undefined;
}
