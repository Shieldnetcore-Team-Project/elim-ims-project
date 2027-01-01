// The factory's monthly maintenance report, worked out from what Maintenance
// records, in the sheet's own layout (user, 2026-12-06, with the November
// 2026 report): A diesel, B petrol (a money deposit at the station), C
// engine oil, D approved expenses by section, E maintenance per vehicle /
// driver, F coding solvent, and the summarised report.
// Server: 20261206110000 (Store items, uses) and 20261206140000 (sections,
// petrol deposit, vehicles' drivers).
import jsPDF from "jspdf";
import autoTable from "jspdf-autotable";
import {
  drawLetterhead,
  finishPdf,
  letterheadPrintedBy,
  letterheadSection,
  letterheadTable,
  type CompanyLike,
} from "@/lib/pdf";

export type StockItem = {
  id: string;
  name: string;
  unit: string | null;
  kind: "fuel" | "oil" | "solvent";
  stock: number;
  unit_cost: number | null;
  opening: number;
  closing: number;
};
export type StockMove = {
  id: string;
  material_id: string;
  type: string;
  quantity: number;
  unit_cost: number | null;
  reference: string | null;
  reason: string | null;
  at: string;
  before: number | null;
  after: number | null;
  by: string | null;
};
export type Entry = {
  id: string;
  expense_number: string;
  expense_date: string;
  category: string;
  description: string | null;
  amount: number;
  vehicle_id: string | null;
  asset_name: string | null;
  driver_name: string | null;
  line_kind: string | null;
  area: string | null;
  quantity: number | null;
  unit_price: number | null;
  material_id: string | null;
  movement_id: string | null;
  approved_by_text: string | null;
  paid_by_text: string | null;
  payment_method: string | null;
  details: Record<string, number | string | null> | null;
  approval_status: "pending_review" | "approved" | "rejected";
  vehicles?: { plate_number: string } | null;
};
export type PetrolMoney = {
  id: string;
  entry_date: string;
  kind: "bf" | "deposit";
  amount: number;
  reference: string | null;
  notes: string | null;
  by: string | null;
};
export type PetrolLedger = { opening: number; money: PetrolMoney[] };
export type ReportVehicle = {
  id: string;
  plate_number: string;
  vehicle_name?: string | null;
  driver_name?: string | null;
  marketer_name?: string | null;
  remarks?: string | null;
  status?: string | null;
};

// "Approved expenses on ..." sections (D1-D12), as on the sheet.
export const AREAS = [
  { key: "vehicles", label: "Vehicles", summary: "", officer: "" },
  { key: "blowing", label: "Blowing section", summary: "BLOWING", officer: "BOSAN" },
  { key: "bottle_line", label: "Bottle line", summary: "BOTTLE LINES", officer: "TECHNICIANS" },
  { key: "jug_line", label: "Jug", summary: "JUG LINE", officer: "MURPHY" },
  { key: "sachet_line", label: "Sachet line", summary: "SACHET LINE", officer: "MIKE" },
  { key: "power", label: "Power supply", summary: "POWER", officer: "M.O" },
  { key: "site_work", label: "Site work", summary: "SITE WORK", officer: "M.O" },
  { key: "gen_600kva", label: "600KVA generator", summary: "600 KVA GEN", officer: "M.O" },
  { key: "gen_55kva", label: "55KVA generator", summary: "55KVA GEN", officer: "M.O" },
  { key: "compressor", label: "Compressor", summary: "COMPRESSOR", officer: "M.O" },
  { key: "general", label: "General factory work / needs", summary: "FACTORY EXP", officer: "M.O" },
  { key: "transport", label: "Transport", summary: "TRANSPORT", officer: "M.O" },
] as const;
export type AreaKey = (typeof AREAS)[number]["key"];
export const AREA_LABEL = Object.fromEntries(AREAS.map((a) => [a.key, a.label])) as Record<
  string,
  string
>;

// The sections above are Lugbe's. Kubwa keeps the same keys (they are what is
// saved) with its own generator names and no named officers (user, 2027-01-01).
const KUBWA_NAMES: Record<string, { label: string; summary: string }> = {
  gen_600kva: { label: "Generator 1", summary: "GENERATOR 1" },
  gen_55kva: { label: "Generator 2", summary: "GENERATOR 2" },
};
const CODING = ["ROTWELL CODER", "BIZACODE CODER"];

export function siteFor(factoryCode: string | null | undefined) {
  const kubwa = factoryCode === "kubwa";
  const areas: { key: string; label: string; summary: string; officer: string }[] = AREAS.map(
    (a) => (kubwa ? { ...a, ...KUBWA_NAMES[a.key], officer: "" } : a),
  );
  const gens = kubwa
    ? [
        { key: "gen_600kva", group: "GENERATOR 1", match: /GEN(ERATOR)?1/ },
        { key: "gen_55kva", group: "GENERATOR 2", match: /GEN(ERATOR)?2/ },
      ]
    : [
        { key: "gen_600kva", group: "600 KVA GEN", match: /600KVA/ },
        { key: "gen_55kva", group: "55KVA GEN", match: /55KVA/ },
      ];
  return {
    areas,
    areaLabel: Object.fromEntries(areas.map((a) => [a.key, a.label])) as Record<string, string>,
    gens,
    officer: kubwa ? "" : "M.O",
    // Suggestions for "what it was for" when it is not a vehicle.
    assets: kubwa
      ? ["GENERATOR 1", "GENERATOR 2", "COMPRESSOR", "TOP UP", ...CODING, "FACTORY"]
      : ["600KVA GEN", "55KVA GEN", "650KVA OLD GEN", "COMPRESSOR", "TOP UP", ...CODING, "FACTORY"],
  };
}
export type Site = ReturnType<typeof siteFor>;

export const monthRange = (month: string) => {
  const [y, m] = month.split("-").map(Number);
  const last = new Date(y, m, 0).getDate();
  return { from: `${month}-01`, to: `${month}-${String(last).padStart(2, "0")}` };
};
export const monthLabel = (month: string) =>
  new Date(`${month}-01T12:00:00`).toLocaleDateString("en-GB", { month: "long", year: "numeric" });
export const dayOf = (iso: string) =>
  new Date(iso).toLocaleDateString("en-CA", { timeZone: "Africa/Lagos" });
export const ddmmyyyy = (d: string) => d.split("-").reverse().join("/");

const EXPENSE_KINDS = ["purchase", "repair", "electricity"];
export const areaOf = (e: Entry): string =>
  e.area ?? (e.line_kind === "electricity" ? "power" : e.vehicle_id ? "vehicles" : "general");
const isExpense = (e: Entry) => EXPENSE_KINDS.includes(e.line_kind ?? "");
// generator / other a fuel or oil line was for
const groupOf = (site: Site, name: string | null) => {
  const n = (name ?? "").toUpperCase().replace(/\s+/g, "");
  const gen = site.gens.find((g) => g.match.test(n));
  if (gen) return gen.group;
  if (/COMPRESSOR|COMPR/.test(n)) return "COMPRESSOR";
  return (name ?? "—").toUpperCase();
};

export type LedgerRow = {
  date: string;
  opening: number;
  newStock: number;
  total: number;
  usedQty: number;
  usedAmount: number;
  closing: number;
  forWhat: string;
};
export type Week = {
  n: number;
  from: number;
  to: number;
  bcf: number;
  deposits: number;
  rows: Entry[];
  total: number;
};
export type VehicleSection = {
  vehicle: ReportVehicle;
  fuel: number;
  oil: number;
  lines: Entry[];
  repairs: number;
  total: number;
};
export type SummaryRow = {
  label: string;
  person: string;
  fuel: number;
  oil: number;
  repairs: number;
  total: number;
  remarks: string;
};
export type DLine = {
  date: string;
  description: string;
  amount: number;
  approved: string;
  paid: string;
};

export function buildReport(input: {
  month: string;
  items: StockItem[];
  moves: StockMove[];
  entries: Entry[];
  petrol: PetrolLedger | undefined;
  vehicles: ReportVehicle[];
  factoryCode?: string | null;
}) {
  const { items, moves, entries, vehicles } = input;
  const site = siteFor(input.factoryCode);
  const assetGroup = (name: string | null) => groupOf(site, name);
  const { from, to } = monthRange(input.month);
  const byItem = new Map(items.map((i) => [i.id, i]));
  const byMove = new Map(entries.filter((e) => e.movement_id).map((e) => [e.movement_id!, e]));
  const vById = new Map(vehicles.map((v) => [v.id, v]));
  const sum = (xs: { amount: number }[]) => xs.reduce((t, e) => t + Number(e.amount), 0);
  const isDiesel = (id: string) => /diesel/i.test(byItem.get(id)?.name ?? "");

  // ---- A: diesel
  const dieselItems = items.filter((i) => i.kind === "fuel" && /diesel/i.test(i.name));
  const dieselBought = moves.filter((m) => m.type === "received" && isDiesel(m.material_id));
  const dieselLedgers = dieselItems.map((item) => {
    const ms = moves.filter((m) => m.material_id === item.id);
    const rows: LedgerRow[] = [];
    for (let i = 0; i < ms.length; i++) {
      const m = ms[i];
      const before = Number(m.before ?? 0);
      const delta = Number(m.after ?? 0) - before;
      if (m.type === "opening_balance") {
        const after = Number(m.after ?? 0);
        rows.push({
          date: dayOf(m.at),
          opening: after,
          newStock: 0,
          total: after,
          usedQty: 0,
          usedAmount: 0,
          closing: after,
          forWhat: "BALANCE B/F",
        });
        continue;
      }
      if (delta >= 0) {
        // a receipt joins the use that follows it on the same day, as on the sheet
        const next = ms[i + 1];
        if (next && dayOf(next.at) === dayOf(m.at) && Number(next.after) < Number(next.before)) {
          const e = byMove.get(next.id);
          rows.push({
            date: dayOf(m.at),
            opening: before,
            newStock: delta,
            total: before + delta,
            usedQty: Number(next.before) - Number(next.after),
            usedAmount: Number(e?.amount ?? 0),
            closing: Number(next.after),
            forWhat: e ? assetGroup(e.asset_name ?? e.vehicles?.plate_number ?? null) : "",
          });
          i++;
          continue;
        }
        rows.push({
          date: dayOf(m.at),
          opening: before,
          newStock: delta,
          total: before + delta,
          usedQty: 0,
          usedAmount: 0,
          closing: Number(m.after ?? 0),
          forWhat: "",
        });
      } else {
        const e = byMove.get(m.id);
        rows.push({
          date: dayOf(m.at),
          opening: before,
          newStock: 0,
          total: before,
          usedQty: -delta,
          usedAmount: Number(e?.amount ?? 0),
          closing: Number(m.after ?? 0),
          forWhat: e ? assetGroup(e.asset_name ?? e.vehicles?.plate_number ?? null) : "",
        });
      }
    }
    return { item, rows };
  });
  const closingOf = (item: StockItem) => {
    const ms = moves.filter((m) => m.material_id === item.id);
    // a b/f posted inside the period counts as opening stock, not new stock
    let open = Number(item.opening);
    let qin = 0;
    let out = 0;
    for (const m of ms) {
      const d = Number(m.after ?? 0) - Number(m.before ?? 0);
      if (m.type === "opening_balance") open += d;
      else if (d >= 0) qin += d;
      else out += -d;
    }
    const amount = sum(entries.filter((e) => e.material_id === item.id));
    const forWhat = [
      ...new Set(
        entries
          .filter((e) => e.material_id === item.id)
          .map((e) => e.vehicles?.plate_number ?? assetGroup(e.asset_name)),
      ),
    ].join(", ");
    return {
      item,
      opening: open,
      newStock: qin,
      total: open + qin,
      used: out,
      amount,
      closing: item.closing,
      forWhat,
    };
  };

  // ---- B: petrol
  const fills = entries.filter((e) => e.line_kind === "petrol");
  const money = input.petrol?.money ?? [];
  const deposits = money.filter((m) => m.kind === "deposit");
  const petrolOpening = Number(input.petrol?.opening ?? 0);
  const lastDay = Number(to.slice(8));
  const weekBounds = [
    [1, 7],
    [8, 14],
    [15, 21],
    [22, lastDay],
  ];
  const dayNum = (d: string) => Number(d.slice(8));
  // the balance just before a day: opening, deposits and fills before it,
  // a later b/f resets it
  const balanceBefore = (day: number) => {
    let bal = petrolOpening;
    const events = [
      ...money.map((m) => ({ d: dayNum(m.entry_date), k: m.kind, a: Number(m.amount) })),
      ...fills.map((f) => ({ d: dayNum(f.expense_date), k: "fill" as const, a: Number(f.amount) })),
    ]
      .filter((x) => x.d < day)
      .sort((a, b) => a.d - b.d || (a.k === "bf" ? -1 : b.k === "bf" ? 1 : 0));
    for (const x of events) {
      if (x.k === "bf") {
        if (x.d > dayNum(from)) bal = x.a;
      } else if (x.k === "deposit") bal += x.a;
      else bal -= x.a;
    }
    return bal;
  };
  const weeks: Week[] = weekBounds.map(([a, b], i) => {
    const rows = fills.filter((f) => dayNum(f.expense_date) >= a && dayNum(f.expense_date) <= b);
    return {
      n: i + 1,
      from: a,
      to: b,
      bcf: balanceBefore(a),
      deposits: sum(deposits.filter((d) => dayNum(d.entry_date) >= a && dayNum(d.entry_date) <= b)),
      rows,
      total: sum(rows),
    };
  });
  const petrolClosing = balanceBefore(lastDay + 1);
  const petrol = {
    opening: petrolOpening,
    deposits,
    depositTotal: sum(deposits),
    fills,
    fillTotal: sum(fills),
    weeks,
    closing: petrolClosing,
  };

  // ---- C: engine oil
  const oilUses = entries.filter((e) => e.line_kind === "oil");
  const oilOnAssets = oilUses.filter((e) => !e.vehicle_id);
  const oilOnVehicles = oilUses.filter((e) => e.vehicle_id);
  const oilItems = items.filter((i) => i.kind === "oil");
  const solventItems = items.filter((i) => i.kind === "solvent");

  // ---- D: approved expenses by section
  const expenses = entries.filter(isExpense);
  const dieselUsesFor = (group: string) =>
    entries.filter(
      (e) => e.material_id && isDiesel(e.material_id) && assetGroup(e.asset_name) === group,
    );
  const oilFor = (group: string) => oilOnAssets.filter((e) => assetGroup(e.asset_name) === group);
  const line = (e: Entry): DLine => ({
    date: e.expense_date,
    description: (e.description ?? "").toUpperCase(),
    amount: Number(e.amount),
    approved: e.approved_by_text ?? "",
    paid: e.paid_by_text ?? "",
  });
  const sections = site.areas.map((a) => {
    const own = expenses.filter((e) => areaOf(e) === a.key);
    const lines: DLine[] = [];
    if (a.key === "vehicles") {
      for (const e of own)
        lines.push({
          ...line(e),
          description: `${(e.description ?? "").toUpperCase()}${e.vehicles?.plate_number ? ` — ${e.vehicles.plate_number}` : ""}`,
        });
    } else lines.push(...own.map(line));
    const group = site.gens.find((g) => g.key === a.key)?.group;
    if (group) {
      const d = sum(dieselUsesFor(group));
      const o = sum(oilFor(group));
      if (d)
        lines.unshift({
          date: "",
          description: "DIESEL CONSUMPTION",
          amount: d,
          approved: "",
          paid: "",
        });
      if (o)
        lines.splice(d ? 1 : 0, 0, {
          date: "",
          description: "ENGINE OIL CONSUMED",
          amount: o,
          approved: "",
          paid: "",
        });
    }
    if (a.key === "general") {
      for (const dep of deposits)
        lines.push({
          date: dep.entry_date,
          description: "FUEL DEPOSIT",
          amount: Number(dep.amount),
          approved: "",
          paid: "",
        });
      for (const m of dieselBought)
        lines.push({
          date: dayOf(m.at),
          description: `DIESEL PURCHASE (${Number(m.quantity).toLocaleString()} L)`,
          amount: Math.round(Number(m.quantity) * Number(m.unit_cost ?? 0) * 100) / 100,
          approved: "",
          paid: "",
        });
      lines.sort((x, y) => (x.date || "").localeCompare(y.date || ""));
    }
    return { area: a, lines, total: lines.reduce((t, l) => t + l.amount, 0) };
  });

  // ---- E: per vehicle / driver
  const vehicleSections: VehicleSection[] = [];
  const touched = new Set(entries.filter((e) => e.vehicle_id).map((e) => e.vehicle_id!));
  for (const v of vehicles) {
    if (!touched.has(v.id)) continue;
    const mine = entries.filter((e) => e.vehicle_id === v.id);
    const fuel = sum(mine.filter((e) => e.line_kind === "petrol" || e.line_kind === "fuel"));
    const oil = sum(mine.filter((e) => e.line_kind === "oil"));
    const lines = mine.filter((e) => isExpense(e) || e.line_kind === "part" || !e.line_kind);
    const repairs = sum(lines);
    vehicleSections.push({ vehicle: v, fuel, oil, lines, repairs, total: fuel + oil + repairs });
  }
  // fuel for something that is not a vehicle or a generator (e.g. AKORO (PAINTING))
  const otherFuel = new Map<string, number>();
  for (const e of fills.filter((f) => !f.vehicle_id))
    otherFuel.set(
      assetGroup(e.asset_name),
      (otherFuel.get(assetGroup(e.asset_name)) ?? 0) + Number(e.amount),
    );

  // ---- summary
  const summary: SummaryRow[] = [];
  for (const s of vehicleSections)
    summary.push({
      label: s.vehicle.plate_number,
      person: s.vehicle.driver_name ?? "",
      fuel: s.fuel,
      oil: s.oil,
      repairs: s.repairs,
      total: s.total,
      remarks: s.vehicle.remarks ?? "",
    });
  for (const [label, amount] of otherFuel)
    summary.push({
      label,
      person: "",
      fuel: amount,
      oil: 0,
      repairs: 0,
      total: amount,
      remarks: "",
    });
  const oilGroups = new Set(oilOnAssets.map((e) => assetGroup(e.asset_name)));
  for (const { group: g, key } of [...site.gens].reverse()) {
    const own = sum(expenses.filter((e) => areaOf(e) === key));
    const fuel = sum(dieselUsesFor(g));
    const oil = sum(oilFor(g));
    summary.push({
      label: g,
      person: site.officer,
      fuel,
      oil,
      repairs: own,
      total: fuel + oil + own,
      remarks: "",
    });
    oilGroups.delete(g);
  }
  // other generators / machines with oil (650KVA OLD GEN ...)
  for (const g of [...oilGroups].filter((x) => x !== "COMPRESSOR")) {
    const oil = sum(oilFor(g));
    summary.push({
      label: g,
      person: site.officer,
      fuel: 0,
      oil,
      repairs: 0,
      total: oil,
      remarks: "",
    });
  }
  for (const a of site.areas.filter(
    (x) => !["vehicles", "gen_600kva", "gen_55kva"].includes(x.key),
  )) {
    const sec = sections.find((s) => s.area.key === a.key)!;
    const oil = a.key === "compressor" ? sum(oilFor("COMPRESSOR")) : 0;
    summary.push({
      label: a.summary,
      person: a.officer,
      fuel: 0,
      oil,
      repairs: 0,
      total: sec.total + oil,
      remarks: a.key === "power" && sec.total ? "NEPA BILL" : "",
    });
  }
  const totals = summary.reduce(
    (t, r) => ({
      fuel: t.fuel + r.fuel,
      oil: t.oil + r.oil,
      repairs: t.repairs + r.repairs,
      total: t.total + r.total,
    }),
    { fuel: 0, oil: 0, repairs: 0, total: 0 },
  );

  return {
    from,
    to,
    byItem,
    dieselBought,
    dieselLedgers,
    dieselClosing: dieselItems.map(closingOf),
    petrol,
    oilOnAssets,
    oilOnVehicles,
    oilClosing: oilItems.map(closingOf),
    solventClosing: solventItems.map(closingOf),
    sections,
    vehicleSections,
    summary,
    totals,
  };
}
export type Report = ReturnType<typeof buildReport>;

// ------------------------------------------------------------ printing
export const REPORT_PARTS = [
  { key: "A", label: "A — Diesel purchase, consumption and closing stock" },
  { key: "B", label: "B — Petrol deposit and consumption (weekly)" },
  { key: "C", label: "C — Engine oil on generators and vehicles" },
  { key: "D", label: "D — Approved expenses by section" },
  { key: "E", label: "E — Maintenance per vehicle / driver" },
  { key: "F", label: "F — Coding solvent" },
  { key: "S", label: "Summarised maintenance report" },
] as const;
export type ReportPart = (typeof REPORT_PARTS)[number]["key"];

const n = (v: number) => v.toLocaleString("en-US", { maximumFractionDigits: 2 });
const blank = (v: number) => (v ? n(v) : "");

export async function printReport(opts: {
  company: CompanyLike;
  month: string;
  printedBy?: string | null;
  r: Report;
  parts: ReportPart[];
  title?: string;
  vehicleId?: string;
}) {
  const { r } = opts;
  const parts = new Set(opts.parts);
  const doc = new jsPDF({ unit: "pt", format: "a4", orientation: "portrait" });
  const H = doc.internal.pageSize.getHeight();
  let y = await drawLetterhead(
    doc,
    opts.company,
    opts.title ?? `Maintenance report for ${monthLabel(opts.month)}`,
  );
  const lastY = () =>
    (doc as unknown as { lastAutoTable?: { finalY: number } }).lastAutoTable?.finalY ?? y;
  const section = (
    title: string,
    head: string[],
    body: (string | number)[][],
    foot?: (string | number)[],
  ) => {
    if (y > H - 120) {
      doc.addPage();
      y = 50;
    }
    y = letterheadSection(doc, title, y + 8);
    autoTable(doc, {
      ...letterheadTable(8),
      startY: y + 4,
      head: [head],
      body: body.length
        ? body.map((row) => row.map(String))
        : [[{ content: "Nothing this month", colSpan: head.length }] as never],
      foot: foot ? [foot.map(String)] : undefined,
      showFoot: "lastPage",
    });
    y = lastY() + 10;
  };
  const M = monthLabel(opts.month).toUpperCase();

  if (parts.has("A")) {
    section(
      `SECTION A1 — DIESEL PURCHASE REPORT FOR ${M}`,
      [
        "Date",
        "Item",
        "Qty in ltr",
        "Price per ltr (N)",
        "Total price (N)",
        "Receipt no. / supplier",
      ],
      r.dieselBought.map((m) => [
        ddmmyyyy(dayOf(m.at)),
        r.byItem.get(m.material_id)?.name ?? "",
        n(Number(m.quantity)),
        n(Number(m.unit_cost ?? 0)),
        n(Number(m.quantity) * Number(m.unit_cost ?? 0)),
        (m.reason ?? "")
          .replace(/^Bought \(Maintenance\)\s*(--\s*)?/, "")
          .replace(/\s*--\s*N[\d.]+$/, ""),
      ]),
      [
        "TOTAL",
        "",
        n(r.dieselBought.reduce((t, m) => t + Number(m.quantity), 0)),
        "",
        n(r.dieselBought.reduce((t, m) => t + Number(m.quantity) * Number(m.unit_cost ?? 0), 0)),
        "",
      ],
    );
    r.dieselLedgers.forEach((l, i) =>
      section(
        `SECTION A${i + 2} — DIESEL CONSUMPTION: ${l.item.name}`,
        [
          "Date",
          "Opening stock",
          "New stock",
          "Total stock",
          "Consumption (L)",
          "Consumption (N)",
          "Closing stock",
          "Gen number",
        ],
        l.rows.map((x) => [
          ddmmyyyy(x.date),
          n(x.opening),
          blank(x.newStock),
          n(x.total),
          blank(x.usedQty),
          blank(x.usedAmount),
          n(x.closing),
          x.forWhat,
        ]),
        [
          "TOTAL",
          "",
          n(l.rows.reduce((t, x) => t + x.newStock, 0)),
          "",
          n(l.rows.reduce((t, x) => t + x.usedQty, 0)),
          n(l.rows.reduce((t, x) => t + x.usedAmount, 0)),
          "",
          "",
        ],
      ),
    );
    section(
      `SECTION A${r.dieselLedgers.length + 2} — CLOSING STOCK ON DIESEL CONSUMED ${M}`,
      [
        "Tank",
        "Opening qty (L)",
        "New stock (L)",
        "Total stock (L)",
        "Cons (L)",
        "Cons (N)",
        "Closing qty (L)",
        "Remarks",
      ],
      r.dieselClosing.map((c) => [
        c.item.name,
        n(c.opening),
        n(c.newStock),
        n(c.total),
        n(c.used),
        n(c.amount),
        n(c.closing),
        c.forWhat,
      ]),
      [
        "TOTAL",
        n(r.dieselClosing.reduce((t, c) => t + c.opening, 0)),
        n(r.dieselClosing.reduce((t, c) => t + c.newStock, 0)),
        n(r.dieselClosing.reduce((t, c) => t + c.total, 0)),
        n(r.dieselClosing.reduce((t, c) => t + c.used, 0)),
        n(r.dieselClosing.reduce((t, c) => t + c.amount, 0)),
        n(r.dieselClosing.reduce((t, c) => t + c.closing, 0)),
        "",
      ],
    );
  }

  if (parts.has("B")) {
    const p = r.petrol;
    section(
      `SECTION B1 — PETROL PURCHASE (DEPOSIT) REPORT FOR ${M}`,
      ["Date", "Total (N)", "Remarks"],
      p.deposits.map((d) => [
        ddmmyyyy(d.entry_date),
        n(Number(d.amount)),
        d.notes ?? d.reference ?? "",
      ]),
      ["TOTAL", n(p.depositTotal), ""],
    );
    for (const w of p.weeks)
      section(
        `SECTION B2 — PETROL CONSUMPTION, WEEK ${w.n} (${w.from}–${w.to}) — BCF N${n(w.bcf)}${w.deposits ? ` + DEPOSIT N${n(w.deposits)}` : ""}`,
        ["Driver", "Plate no", "Date", "Qty (L)", "Total (N)", "Purpose"],
        w.rows.map((e) => [
          e.driver_name ?? "",
          e.vehicles?.plate_number ?? e.asset_name ?? "",
          ddmmyyyy(e.expense_date),
          e.quantity ? n(Number(e.quantity)) : "",
          n(Number(e.amount)),
          e.description && e.description !== "PETROL" ? e.description : "",
        ]),
        [
          "TOTAL",
          "",
          "",
          n(w.rows.reduce((t, e) => t + Number(e.quantity ?? 0), 0)),
          n(w.total),
          "",
        ],
      );
    section(
      `SECTION B3 — CLOSING STOCK ON PETROL CONSUMPTION ${M}`,
      [
        "Opening balance",
        "New stock (deposits)",
        "Total stock",
        "Consumption",
        "BCF to next month",
      ],
      [
        [
          n(p.opening),
          n(p.depositTotal),
          n(p.opening + p.depositTotal),
          n(p.fillTotal),
          n(p.closing),
        ],
      ],
    );
  }

  if (parts.has("C")) {
    const oilRow = (e: Entry) => [
      ddmmyyyy(e.expense_date),
      e.vehicles?.plate_number ?? e.asset_name ?? "",
      e.driver_name ?? "",
      n(Number(e.quantity ?? 0)),
      e.unit_price ? n(Number(e.unit_price)) : "",
      blank(Number(e.amount)),
      r.byItem.get(e.material_id ?? "")?.name ?? "",
      e.description ?? "",
    ];
    const head = [
      "Date",
      "Gen / plate no",
      "Officer / driver",
      "Qty (L)",
      "Rate",
      "Total",
      "Type",
      "Purpose",
    ];
    const foot = (es: Entry[]) => [
      "TOTAL",
      "",
      "",
      n(es.reduce((t, e) => t + Number(e.quantity ?? 0), 0)),
      "",
      n(es.reduce((t, e) => t + Number(e.amount), 0)),
      "",
      "",
    ];
    section(
      `SECTION C2 — ENGINE OIL ON GENERATORS ${M}`,
      head,
      r.oilOnAssets.map(oilRow),
      foot(r.oilOnAssets),
    );
    section(
      `SECTION C3 — ENGINE OIL ON VEHICLES ${M}`,
      head,
      r.oilOnVehicles.map(oilRow),
      foot(r.oilOnVehicles),
    );
    section(
      `SECTION C4 — CLOSING STOCK ON ENGINE OIL ${M}`,
      ["Oil", "Opening stock", "New stock", "Total stock", "Consumption", "Balance"],
      r.oilClosing.map((c) => [
        c.item.name,
        n(c.opening),
        n(c.newStock),
        n(c.total),
        n(c.used),
        n(c.closing),
      ]),
    );
  }

  if (parts.has("D"))
    r.sections.forEach((s, i) =>
      section(
        `SECTION D${i + 1} — APPROVED EXPENSES ON ${s.area.label.toUpperCase()} ${M}`,
        ["S/N", "Date", "Description", "Amount", "Approved by", "Paid by"],
        s.lines.map((l, j) => [
          j + 1,
          l.date ? ddmmyyyy(l.date) : "",
          l.description,
          n(l.amount),
          l.approved,
          l.paid,
        ]),
        ["", "TOTAL", "", n(s.total), "", ""],
      ),
    );

  if (parts.has("E"))
    r.vehicleSections
      .filter((s) => !opts.vehicleId || s.vehicle.id === opts.vehicleId)
      .forEach((s, i) => {
        const v = s.vehicle;
        const who = [v.driver_name, v.marketer_name].filter(Boolean).join(" AND ");
        const body: (string | number)[][] = [];
        let k = 0;
        if (s.fuel) body.push([++k, "", "MONTHLY FUEL CONSUMPTION", n(s.fuel)]);
        if (s.oil) body.push([++k, "", "MONTHLY ENGINE OIL CONSUMPTION", n(s.oil)]);
        for (const e of s.lines)
          body.push([
            ++k,
            ddmmyyyy(e.expense_date),
            (e.description ?? "").toUpperCase(),
            n(Number(e.amount)),
          ]);
        section(
          `SECTION E${i + 1} — DRIVER/MKTER: ${who || "—"} — MAINTENANCE WORK DONE ON ${v.plate_number}${v.vehicle_name ? ` (${v.vehicle_name})` : ""}`,
          ["S/N", "Date", "Description", "Amount"],
          body,
          ["", "TOTAL", "", n(s.total)],
        );
      });

  if (parts.has("F"))
    section(
      `SECTION F — SOLVENT ON ROTWELL AND BIZACODE CODING MACHINES ${M}`,
      ["Solvent", "Opening qty", "New stock", "Qty used", "Closing stock"],
      r.solventClosing.map((c) => [
        c.item.name,
        n(c.opening),
        n(c.newStock),
        n(c.used),
        n(c.closing),
      ]),
    );

  if (parts.has("S"))
    section(
      `SUMMARISED MAINTENANCE REPORT ${M}`,
      ["S/N", "Plate no", "Driver", "Fueling", "Engine oil", "Repairs", "Total", "Remarks"],
      r.summary.map((s, i) => [
        i + 1,
        s.label,
        s.person,
        n(s.fuel),
        n(s.oil),
        n(s.repairs),
        n(s.total),
        s.remarks,
      ]),
      [
        "",
        "TOTAL",
        "",
        n(r.totals.fuel),
        n(r.totals.oil),
        n(r.totals.repairs),
        n(r.totals.total),
        "",
      ],
    );

  letterheadPrintedBy(doc, opts.printedBy);
  finishPdf(doc, `maintenance-report-${opts.month}`, "print");
}
