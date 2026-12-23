import { useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";

// Online orders from the public website
// (supabase/migrations/20261224091000_web_orders.sql).

export type WebOrder = {
  id: string;
  order_reference: string;
  created_at: string;
  status: string;
  payment_status: "UNPAID" | "SUBMITTED" | "APPROVED" | "REJECTED";
  customer: {
    fullName: string;
    phoneNumber: string;
    email?: string;
    businessName?: string;
    deliveryAddress: string;
    cityArea: string;
    state: string;
    preferredDeliveryDate: string;
    preferredDeliveryWindow?: string;
    deliveryMethod: "DELIVERY" | "FACTORY_COLLECTION";
    specialInstructions?: string;
  };
  items: {
    productName: string;
    variantName: string;
    quantity: number;
    unitPrice: number;
    totalPrice: number;
  }[];
  subtotal: number;
  delivery_fee: number;
  total_amount: number;
  amount_paid: number | null;
  paid_at: string | null;
  payment_note: string | null;
  rejection_reason: string | null;
  voucher_number: string | null;
  driver_name: string | null;
  driver_phone: string | null;
  vehicle_plate: string | null;
};

export const STATUS_LABEL: Record<string, string> = {
  NEW: "New",
  ACCEPTED: "Confirmed, awaiting payment",
  PROCESSING: "Preparing for supply",
  READY_FOR_DISPATCH: "Ready for dispatch",
  DISPATCHED: "With driver",
  DELIVERED: "Delivered",
  REJECTED: "Rejected",
};

// The generated database types don't know these tables and functions yet.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
export const db = supabase as any;

export function useWebOrders(filter?: { paidOnly: boolean }) {
  return useQuery({
    queryKey: ["web-orders", filter?.paidOnly ?? false],
    queryFn: async (): Promise<WebOrder[]> => {
      let q = db
        .from("web_orders")
        .select("*")
        .order("created_at", { ascending: false })
        .limit(500);
      if (filter?.paidOnly) q = q.eq("payment_status", "APPROVED");
      const { data, error } = await q;
      if (error) throw error;
      return data;
    },
    // Website bookings arrive on their own, so look again regularly.
    refetchInterval: 60_000,
  });
}

// Runs one of the web_* database functions; they check the user's permission.
export function useWebAction() {
  const qc = useQueryClient();
  return async (fn: string, args: Record<string, unknown>, done: string) => {
    const { data, error } = await db.rpc(fn, args);
    if (error) {
      toast.error(error.message);
      return null;
    }
    toast.success(done);
    await qc.invalidateQueries({ queryKey: ["web-orders"] });
    return data ?? true;
  };
}
