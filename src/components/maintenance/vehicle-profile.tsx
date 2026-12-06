// Lugbe Maintenance › Vehicle/Drivers: a vehicle's driver profile (user,
// 2026-12-06) -- driver, marketer, vehicle, remarks, and the month's records
// as on the sheet's section E: fuel, engine oil and every repair / expense,
// with the total; printable on the letterhead.
import { useState } from "react";
import { Printer } from "lucide-react";
import { money, num } from "@/lib/format";
import { localDay } from "@/lib/production-shift";
import { useFactorySettings } from "@/lib/use-factory";
import { useCurrentUserName } from "@/lib/use-current-user";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Badge } from "@/components/ui/badge";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Dialog, DialogContent, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { ddmmyyyy, monthLabel, printReport, type ReportVehicle } from "./maintenance-report";
import { useMonthReport } from "./reports-tab";

export function VehicleProfileDialog({
  factoryId,
  vehicle,
  vehicles,
  onClose,
}: {
  factoryId: string | null | undefined;
  vehicle: (ReportVehicle & { vehicle_type?: string | null }) | null;
  vehicles: ReportVehicle[];
  onClose: () => void;
}) {
  const [month, setMonth] = useState(localDay().slice(0, 7));
  const { report, entries, loading } = useMonthReport(factoryId, month, vehicles);
  const settings = useFactorySettings(factoryId ?? undefined);
  const me = useCurrentUserName();
  const v = vehicle;
  const mine = v ? entries.filter((e) => e.vehicle_id === v.id) : [];
  const fuel = mine.filter((e) => e.line_kind === "petrol" || e.line_kind === "fuel");
  const oil = mine.filter((e) => e.line_kind === "oil");
  const sec = report.vehicleSections.find((s) => s.vehicle.id === v?.id);
  const sum = (xs: { amount: number }[]) => xs.reduce((t, e) => t + Number(e.amount), 0);

  return (
    <Dialog open={!!v} onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="max-h-[90vh] max-w-4xl overflow-y-auto">
        <DialogHeader>
          <DialogTitle>
            {v?.plate_number}
            {v?.vehicle_name ? ` — ${v.vehicle_name}` : ""}
          </DialogTitle>
        </DialogHeader>
        {v && (
          <div className="space-y-4">
            <div className="grid gap-3 text-sm sm:grid-cols-4">
              <div>
                <div className="text-xs text-muted-foreground">Driver</div>
                <div className="font-medium">{v.driver_name || "—"}</div>
              </div>
              <div>
                <div className="text-xs text-muted-foreground">Marketer / assistant</div>
                <div className="font-medium">{v.marketer_name || "—"}</div>
              </div>
              <div>
                <div className="text-xs text-muted-foreground">Status</div>
                <Badge variant="outline" className="capitalize">
                  {v.status ?? "active"}
                </Badge>
              </div>
              <div>
                <div className="text-xs text-muted-foreground">Remarks</div>
                <div className="font-medium">{v.remarks || "—"}</div>
              </div>
            </div>

            <div className="flex flex-wrap items-end justify-between gap-2">
              <div className="space-y-1">
                <Label className="text-xs">Month</Label>
                <Input
                  type="month"
                  className="w-44"
                  value={month}
                  onChange={(e) => e.target.value && setMonth(e.target.value)}
                />
              </div>
              <Button
                disabled={loading || !sec}
                onClick={() =>
                  printReport({
                    company: settings.data,
                    month,
                    printedBy: me.data,
                    r: report,
                    parts: ["E"],
                    vehicleId: v.id,
                    title: `Vehicle maintenance — ${v.plate_number}${v.driver_name ? ` (${v.driver_name})` : ""} — ${monthLabel(month)}`,
                  })
                }
              >
                <Printer className="mr-2 h-4 w-4" /> Print
              </Button>
            </div>

            <div className="grid gap-3 sm:grid-cols-4">
              {(
                [
                  ["Fueling", sec?.fuel ?? 0],
                  ["Engine oil", sec?.oil ?? 0],
                  ["Repairs & expenses", sec?.repairs ?? 0],
                  ["Total", sec?.total ?? 0],
                ] as const
              ).map(([label, x]) => (
                <div key={label} className="rounded-xl border p-3">
                  <div className="text-xs text-muted-foreground">{label}</div>
                  <div className="text-lg font-semibold">{money(x)}</div>
                </div>
              ))}
            </div>

            <div>
              <h4 className="mb-1 text-sm font-semibold">Fuel</h4>
              <Table>
                <TableHeader>
                  <TableRow>
                    <TableHead>Date</TableHead>
                    <TableHead>Driver</TableHead>
                    <TableHead className="text-right">Litres</TableHead>
                    <TableHead className="text-right">Total</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {fuel.map((e) => (
                    <TableRow key={e.id}>
                      <TableCell>{ddmmyyyy(e.expense_date)}</TableCell>
                      <TableCell>{e.driver_name ?? "—"}</TableCell>
                      <TableCell className="text-right">
                        {e.quantity ? num(Number(e.quantity)) : "—"}
                      </TableCell>
                      <TableCell className="text-right">{money(Number(e.amount))}</TableCell>
                    </TableRow>
                  ))}
                  <TotalRow
                    cols={3}
                    label={fuel.length ? "TOTAL" : "No fuel this month"}
                    amount={sum(fuel)}
                  />
                </TableBody>
              </Table>
            </div>

            <div>
              <h4 className="mb-1 text-sm font-semibold">Engine oil</h4>
              <Table>
                <TableHeader>
                  <TableRow>
                    <TableHead>Date</TableHead>
                    <TableHead>Purpose</TableHead>
                    <TableHead className="text-right">Litres</TableHead>
                    <TableHead className="text-right">Total</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {oil.map((e) => (
                    <TableRow key={e.id}>
                      <TableCell>{ddmmyyyy(e.expense_date)}</TableCell>
                      <TableCell>{e.description ?? "—"}</TableCell>
                      <TableCell className="text-right">{num(Number(e.quantity ?? 0))}</TableCell>
                      <TableCell className="text-right">{money(Number(e.amount))}</TableCell>
                    </TableRow>
                  ))}
                  <TotalRow
                    cols={3}
                    label={oil.length ? "TOTAL" : "No engine oil this month"}
                    amount={sum(oil)}
                  />
                </TableBody>
              </Table>
            </div>

            <div>
              <h4 className="mb-1 text-sm font-semibold">Maintenance work done</h4>
              <Table>
                <TableHeader>
                  <TableRow>
                    <TableHead>S/N</TableHead>
                    <TableHead>Date</TableHead>
                    <TableHead>Description</TableHead>
                    <TableHead className="text-right">Amount</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {(sec?.lines ?? []).map((e, i) => (
                    <TableRow key={e.id}>
                      <TableCell>{i + 1}</TableCell>
                      <TableCell>{ddmmyyyy(e.expense_date)}</TableCell>
                      <TableCell>{e.description}</TableCell>
                      <TableCell className="text-right">{money(Number(e.amount))}</TableCell>
                    </TableRow>
                  ))}
                  <TotalRow
                    cols={3}
                    label={sec?.lines.length ? "TOTAL" : "No repairs this month"}
                    amount={sec?.repairs ?? 0}
                  />
                </TableBody>
              </Table>
            </div>
            <p className="text-xs text-muted-foreground">
              Fuel is logged on Fuel &amp; Oil; repairs and other expenses on Bills &amp; Repairs
              (section: Vehicles).
            </p>
          </div>
        )}
      </DialogContent>
    </Dialog>
  );
}

function TotalRow({ cols, label, amount }: { cols: number; label: string; amount: number }) {
  return (
    <TableRow>
      <TableCell colSpan={cols} className="font-semibold">
        {label}
      </TableCell>
      <TableCell className="text-right font-semibold">{amount ? money(amount) : ""}</TableCell>
    </TableRow>
  );
}
