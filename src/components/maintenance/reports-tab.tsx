// Maintenance › Reports (user, 2026-12-06): every maintenance report
// printed from one place -- the month's whole maintenance report in the
// sheet's layout or any one section of it, and the spare parts store report.
import { useMemo, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import jsPDF from "jspdf";
import autoTable from "jspdf-autotable";
import { Printer } from "lucide-react";
import { money, num } from "@/lib/format";
import { localDay } from "@/lib/production-shift";
import { useFactorySettings } from "@/lib/use-factory";
import { useActiveFactoryCode } from "@/lib/factory-store";
import { useCurrentUserName } from "@/lib/use-current-user";
import {
  drawLetterhead,
  finishPdf,
  letterheadPrintedBy,
  letterheadTable,
  type CompanyLike,
} from "@/lib/pdf";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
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
import { db } from "./shared";
import { useMonthEntries, usePetrolLedger, useStockSheet } from "./fuel-sheet";
import {
  buildReport,
  monthLabel,
  monthRange,
  printReport,
  REPORT_PARTS,
  type ReportPart,
  type ReportVehicle,
} from "./maintenance-report";

// The month's report, worked out from what Maintenance recorded.
export function useMonthReport(
  factoryId: string | null | undefined,
  month: string,
  vehicles: ReportVehicle[],
) {
  const { from, to } = monthRange(month);
  const sheet = useStockSheet(factoryId, from, to);
  const entries = useMonthEntries(factoryId, from, to);
  const petrol = usePetrolLedger(factoryId, from, to);
  const factoryCode = useActiveFactoryCode();
  const report = useMemo(
    () =>
      buildReport({
        month,
        items: sheet.data?.items ?? [],
        moves: sheet.data?.moves ?? [],
        entries: entries.data ?? [],
        petrol: petrol.data,
        vehicles,
        factoryCode,
      }),
    [month, sheet.data, entries.data, petrol.data, vehicles, factoryCode],
  );
  return {
    report,
    entries: entries.data ?? [],
    loading: sheet.isLoading || entries.isLoading || petrol.isLoading,
  };
}

export function ReportsTab({
  factoryId,
  vehicles,
}: {
  factoryId: string | null | undefined;
  vehicles: ReportVehicle[];
}) {
  const [month, setMonth] = useState(localDay().slice(0, 7));
  const { report: r, loading } = useMonthReport(factoryId, month, vehicles);
  const settings = useFactorySettings(factoryId ?? undefined);
  const me = useCurrentUserName();
  const qc = useQueryClient();

  const print = (parts: ReportPart[], title?: string) =>
    printReport({
      company: settings.data,
      month,
      printedBy: me.data,
      r,
      parts,
      title,
    });

  const printParts = async () => {
    const { from, to } = monthRange(month);
    try {
      const rows = await qc.fetchQuery({
        queryKey: ["maintenance-parts-sheet", factoryId, from, to],
        queryFn: async () => {
          const { data, error } = await db.rpc("maintenance_parts_sheet", {
            p_factory: factoryId,
            p_from: from,
            p_to: to,
          });
          if (error) throw error;
          return (data ?? []) as PartsRow[];
        },
      });
      await printPartsSheet(settings.data, month, rows, me.data);
    } catch (e) {
      toast.error((e as Error).message);
    }
  };

  return (
    <div className="space-y-4">
      <div className="space-y-1">
        <Label className="text-xs">Month</Label>
        <Input
          type="month"
          className="w-44"
          value={month}
          onChange={(e) => e.target.value && setMonth(e.target.value)}
        />
      </div>

      <Card className="rounded-2xl">
        <CardHeader>
          <CardTitle className="text-base">Maintenance report — {monthLabel(month)}</CardTitle>
        </CardHeader>
        <CardContent className="flex flex-wrap gap-2">
          <Button disabled={loading} onClick={() => print(REPORT_PARTS.map((p) => p.key))}>
            <Printer className="mr-2 h-4 w-4" /> Print the whole report
          </Button>
          {REPORT_PARTS.map((p) => (
            <Button
              key={p.key}
              variant="outline"
              disabled={loading}
              onClick={() =>
                print([p.key], `${p.label.replace(/^[A-F] — /, "")} — ${monthLabel(month)}`)
              }
            >
              <Printer className="mr-2 h-4 w-4" /> {p.label}
            </Button>
          ))}
          <Button variant="outline" onClick={printParts}>
            <Printer className="mr-2 h-4 w-4" /> Spare parts store report
          </Button>
        </CardContent>
      </Card>

      <Card className="rounded-2xl">
        <CardHeader>
          <CardTitle className="text-base">
            Summarised maintenance report — {monthLabel(month)}
          </CardTitle>
        </CardHeader>
        <CardContent className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>S/N</TableHead>
                <TableHead>Plate no</TableHead>
                <TableHead>Driver</TableHead>
                <TableHead className="text-right">Fueling</TableHead>
                <TableHead className="text-right">Engine oil</TableHead>
                <TableHead className="text-right">Repairs</TableHead>
                <TableHead className="text-right">Total</TableHead>
                <TableHead>Remarks</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {r.summary.map((s, i) => (
                <TableRow key={s.label}>
                  <TableCell>{i + 1}</TableCell>
                  <TableCell className="font-medium">{s.label}</TableCell>
                  <TableCell>{s.person}</TableCell>
                  <TableCell className="text-right">{num(s.fuel)}</TableCell>
                  <TableCell className="text-right">{num(s.oil)}</TableCell>
                  <TableCell className="text-right">{num(s.repairs)}</TableCell>
                  <TableCell className="text-right font-semibold">{num(s.total)}</TableCell>
                  <TableCell>{s.remarks}</TableCell>
                </TableRow>
              ))}
              <TableRow>
                <TableCell colSpan={3} className="font-semibold">
                  TOTAL
                </TableCell>
                <TableCell className="text-right font-semibold">{num(r.totals.fuel)}</TableCell>
                <TableCell className="text-right font-semibold">{num(r.totals.oil)}</TableCell>
                <TableCell className="text-right font-semibold">{num(r.totals.repairs)}</TableCell>
                <TableCell className="text-right font-semibold">{money(r.totals.total)}</TableCell>
                <TableCell />
              </TableRow>
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <div className="grid gap-4 lg:grid-cols-2">
        <Card className="rounded-2xl">
          <CardHeader>
            <CardTitle className="text-base">Approved expenses by section</CardTitle>
          </CardHeader>
          <CardContent>
            <Table>
              <TableBody>
                {r.sections.map((s, i) => (
                  <TableRow key={s.area.key}>
                    <TableCell className="w-12">D{i + 1}</TableCell>
                    <TableCell>{s.area.label}</TableCell>
                    <TableCell className="text-right">{s.lines.length}</TableCell>
                    <TableCell className="text-right">{money(s.total)}</TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          </CardContent>
        </Card>
        <Card className="rounded-2xl">
          <CardHeader>
            <CardTitle className="text-base">Diesel, petrol &amp; engine oil</CardTitle>
          </CardHeader>
          <CardContent>
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Item</TableHead>
                  <TableHead className="text-right">Opening</TableHead>
                  <TableHead className="text-right">New</TableHead>
                  <TableHead className="text-right">Used</TableHead>
                  <TableHead className="text-right">Closing</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {[...r.dieselClosing, ...r.oilClosing].map((c) => (
                  <TableRow key={c.item.id}>
                    <TableCell>{c.item.name}</TableCell>
                    <TableCell className="text-right">{num(c.opening)}</TableCell>
                    <TableCell className="text-right">{num(c.newStock)}</TableCell>
                    <TableCell className="text-right">{num(c.used)}</TableCell>
                    <TableCell className="text-right font-semibold">
                      {num(c.closing)} {c.item.unit}
                    </TableCell>
                  </TableRow>
                ))}
                <TableRow>
                  <TableCell>Petrol deposit (₦)</TableCell>
                  <TableCell className="text-right">{num(r.petrol.opening)}</TableCell>
                  <TableCell className="text-right">{num(r.petrol.depositTotal)}</TableCell>
                  <TableCell className="text-right">{num(r.petrol.fillTotal)}</TableCell>
                  <TableCell className="text-right font-semibold">
                    {num(r.petrol.closing)}
                  </TableCell>
                </TableRow>
              </TableBody>
            </Table>
          </CardContent>
        </Card>
      </div>
    </div>
  );
}

type PartsRow = {
  part_number: string | null;
  name: string;
  opening: number;
  new_stock: number;
  total_stock: number;
  qty_out: number;
  received_by: string | null;
  closing: number;
};

async function printPartsSheet(
  company: CompanyLike,
  month: string,
  rows: PartsRow[],
  printedBy: string | null | undefined,
) {
  const doc = new jsPDF({ unit: "pt", format: "a4", orientation: "portrait" });
  const y = await drawLetterhead(
    doc,
    company,
    `Monthly report for spare parts store — ${monthLabel(month)}`,
  );
  const n = (v: number) => (Number(v) ? Number(v).toLocaleString("en-US") : "");
  const sum = (k: keyof PartsRow) => rows.reduce((t, r) => t + Number(r[k] ?? 0), 0);
  autoTable(doc, {
    ...letterheadTable(8),
    startY: y + 6,
    head: [
      [
        "S/N",
        "Description",
        "Opening stock",
        "New stock",
        "Total stock",
        "Qty out",
        "Received by",
        "Closing stock",
      ],
    ],
    body: rows.map((r, i) => [
      String(i + 1),
      r.name,
      String(Number(r.opening)),
      n(r.new_stock),
      String(Number(r.total_stock)),
      n(r.qty_out),
      r.received_by ?? "",
      String(Number(r.closing)),
    ]),
    foot: [
      [
        "",
        "TOTAL",
        String(sum("opening")),
        String(sum("new_stock")),
        String(sum("total_stock")),
        String(sum("qty_out")),
        "",
        String(sum("closing")),
      ],
    ],
    showFoot: "lastPage",
  });
  letterheadPrintedBy(doc, printedBy);
  finishPdf(doc, `spare-parts-${month}`, "print");
}
