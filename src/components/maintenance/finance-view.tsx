import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { Badge } from "@/components/ui/badge";
import { Card, CardContent } from "@/components/ui/card";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { CashRequisitionsTab } from "./cash-requisition";
import { MaintenanceExpenseReviewTab } from "./expense-review";
import { MaintenanceLogTab } from "./maintenance-log";
import { VehicleExpensesTab } from "./vehicle-expenses";

// Account/Finance › Maintenance (user, 2026-12-03): "make all logs from
// maintenance officer, his maintenance log, request, vehicles logs, expenses
// and vehicle expenses to be seen by the finance department to process".
// Accounts accept/reject cash requisitions and review expenses here; the log,
// vehicles and vehicle expense sheets are read-only (Maintenance records them).

// eslint-disable-next-line @typescript-eslint/no-explicit-any -- maintenance tables are newer than the generated types
const db = supabase as any;

type VehicleRow = {
  id: string;
  plate_number: string;
  brand: string | null;
  model: string | null;
  vehicle_type: string | null;
  year: number | null;
  capacity: string | null;
  status: string;
};
type RequestRow = { id: string; request_number: string; title: string; status: string };

export function FinanceMaintenanceTab({
  factoryId,
  canReview,
}: {
  factoryId: string | null | undefined;
  canReview: boolean;
}) {
  const [tab, setTab] = useState("requests");

  const vehicles = useQuery({
    queryKey: ["logistics-vehicles", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("vehicles")
        .select("*")
        .eq("factory_id", factoryId!)
        .order("plate_number");
      if (error) throw error;
      return (data ?? []) as unknown as VehicleRow[];
    },
  });
  const requests = useQuery({
    queryKey: ["maintenance-requests", factoryId],
    enabled: !!factoryId,
    queryFn: async () => {
      const { data, error } = await db
        .from("maintenance_requests")
        .select("id,request_number,title,status")
        .eq("factory_id", factoryId)
        .order("created_at", { ascending: false })
        .limit(500);
      if (error) throw error;
      return (data ?? []) as RequestRow[];
    },
  });
  const waiting = (requests.data ?? []).filter((r) => r.status === "pending_approval").length;

  return (
    <Tabs value={tab} onValueChange={setTab} className="space-y-4">
      <TabsList className="h-auto flex-wrap">
        <TabsTrigger value="requests">
          Requests
          {waiting > 0 && (
            <Badge variant="destructive" className="ml-1.5 px-1.5 py-0 text-[10px]">
              {waiting}
            </Badge>
          )}
        </TabsTrigger>
        <TabsTrigger value="expenses">Expenses review</TabsTrigger>
        <TabsTrigger value="vehicle-expenses">Vehicle expenses</TabsTrigger>
        <TabsTrigger value="log">Maintenance log</TabsTrigger>
        <TabsTrigger value="vehicles">Vehicles</TabsTrigger>
      </TabsList>

      <TabsContent value="requests">
        <CashRequisitionsTab factoryId={factoryId} />
      </TabsContent>

      <TabsContent value="expenses">
        <MaintenanceExpenseReviewTab factoryId={factoryId} canReview={canReview} />
      </TabsContent>

      <TabsContent value="vehicle-expenses">
        <VehicleExpensesTab
          factoryId={factoryId}
          vehicles={vehicles.data ?? []}
          canCreate={false}
          canEdit={false}
          canDelete={false}
        />
      </TabsContent>

      <TabsContent value="log">
        <MaintenanceLogTab
          factoryId={factoryId}
          write={false}
          vehicles={vehicles.data ?? []}
          requests={requests.data ?? []}
        />
      </TabsContent>

      <TabsContent value="vehicles">
        <Card className="rounded-2xl">
          <CardContent className="overflow-x-auto pt-6">
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Plate</TableHead>
                  <TableHead>Brand / Model</TableHead>
                  <TableHead>Type</TableHead>
                  <TableHead>Year</TableHead>
                  <TableHead>Capacity</TableHead>
                  <TableHead>Status</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {(vehicles.data ?? []).map((v) => (
                  <TableRow key={v.id}>
                    <TableCell className="font-medium">{v.plate_number}</TableCell>
                    <TableCell>{[v.brand, v.model].filter(Boolean).join(" ") || "—"}</TableCell>
                    <TableCell className="capitalize">{v.vehicle_type ?? "—"}</TableCell>
                    <TableCell>{v.year ?? "—"}</TableCell>
                    <TableCell>{v.capacity ?? "—"}</TableCell>
                    <TableCell>
                      <Badge variant="outline" className="capitalize">
                        {v.status}
                      </Badge>
                    </TableCell>
                  </TableRow>
                ))}
                {(vehicles.data ?? []).length === 0 && (
                  <TableRow>
                    <TableCell colSpan={6} className="py-6 text-center text-muted-foreground">
                      {vehicles.isLoading
                        ? "Loading…"
                        : vehicles.isError
                          ? (vehicles.error as Error).message
                          : "No vehicles recorded."}
                    </TableCell>
                  </TableRow>
                )}
              </TableBody>
            </Table>
          </CardContent>
        </Card>
      </TabsContent>
    </Tabs>
  );
}
