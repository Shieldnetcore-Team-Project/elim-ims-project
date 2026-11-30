import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { useResolvedFactoryCode } from "@/lib/factory-store";
import { getFactoryIdByCode } from "@/lib/factories";

// Jos Factory workspace (2026-11-29). Its records live in the jos_* tables
// (20261129100000_jos_factory_module.sql): every row carries factory_id, RLS
// lets a user read only Jos rows of the departments they were granted, and
// every write goes through a jos_* database function that checks access,
// stock and writes the audit log. Nothing here writes a table directly.

export type JosDept = "store" | "production" | "sales" | "accounting";
export const JOS_DEPTS: JosDept[] = ["store", "production", "sales", "accounting"];
export const DEPT_LABEL: Record<JosDept, string> = {
  store: "Store Management",
  production: "Production Management",
  sales: "Sales Management",
  accounting: "Accounting Management",
};

// The jos_* tables and functions aren't in the generated Supabase types.
type Loose = {
  // eslint-disable-next-line @typescript-eslint/no-explicit-any -- jos_* tables not in generated types
  from: (t: string) => any;
  // eslint-disable-next-line @typescript-eslint/no-explicit-any -- jos_* functions not in generated types
  rpc: (fn: string, args?: Record<string, unknown>) => any;
};
export const josDb = supabase as unknown as Loose;

export const useIsJos = () => useResolvedFactoryCode().code === "jos";

// The Jos factory id -- only while Jos is the active factory, so a Jos page
// never runs against Kubwa or Lugbe.
export function useJosFactoryId() {
  const { code, ready } = useResolvedFactoryCode();
  return useQuery({
    queryKey: ["factory-id", "jos"],
    enabled: ready && code === "jos",
    queryFn: () => getFactoryIdByCode("jos"),
    staleTime: Infinity,
  });
}

export type JosAccess = {
  loading: boolean;
  isAdmin: boolean;
  depts: Partial<Record<JosDept, { write: boolean }>>;
  can: (d: JosDept, write?: boolean) => boolean;
  any: boolean;
};

// What the signed-in user may do in Jos (jos_my_access + Chairman/Admin).
export function useJosAccess(): JosAccess {
  const q = useQuery({
    queryKey: ["jos-my-access"],
    queryFn: async () => {
      const [acc, sw] = await Promise.all([
        josDb.rpc("jos_my_access"),
        josDb.rpc("is_factory_switcher", {
          _user_id: (await supabase.auth.getUser()).data.user?.id,
        }),
      ]);
      if (acc.error) throw acc.error;
      return {
        rows: (acc.data ?? []) as { department: JosDept; can_write: boolean }[],
        isAdmin: sw.data === true,
      };
    },
    staleTime: 60_000,
  });
  const depts: JosAccess["depts"] = {};
  for (const r of q.data?.rows ?? []) depts[r.department] = { write: r.can_write };
  return {
    loading: q.isLoading,
    isAdmin: !!q.data?.isAdmin,
    depts,
    can: (d, write = false) => !!depts[d] && (!write || depts[d]!.write),
    any: Object.keys(depts).length > 0,
  };
}

// Read a Jos table for the active factory.
export function useJosTable<T = Record<string, unknown>>(
  table: string,
  opts: {
    select?: string;
    order?: string;
    ascending?: boolean;
    filter?: (q: ReturnType<Loose["from"]>) => ReturnType<Loose["from"]>;
    key?: unknown[];
    limit?: number;
    enabled?: boolean;
  } = {},
) {
  const { data: factoryId } = useJosFactoryId();
  return useQuery({
    queryKey: ["jos", table, factoryId, ...(opts.key ?? [])],
    enabled: !!factoryId && opts.enabled !== false,
    queryFn: async (): Promise<T[]> => {
      let q = josDb
        .from(table)
        .select(opts.select ?? "*")
        .eq("factory_id", factoryId);
      if (opts.filter) q = opts.filter(q);
      if (opts.order) q = q.order(opts.order, { ascending: opts.ascending ?? false });
      q = q.limit(opts.limit ?? 2000);
      const { data, error } = await q;
      if (error) throw error;
      return (data ?? []) as T[];
    },
  });
}

export function useJosRpc<T>(fn: string, args: Record<string, unknown>, key: unknown[] = []) {
  const { data: factoryId } = useJosFactoryId();
  return useQuery({
    queryKey: ["jos", fn, factoryId, ...key],
    enabled: !!factoryId,
    queryFn: async (): Promise<T> => {
      const { data, error } = await josDb.rpc(fn, { _factory: factoryId, ...args });
      if (error) throw error;
      return data as T;
    },
  });
}

// Run a posting function; on success refresh every Jos query.
export function useJosAction<A extends Record<string, unknown>>(
  fn: string,
  success: string,
  onDone?: (data: unknown) => void,
) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (args: A) => {
      const { data, error } = await josDb.rpc(fn, args);
      if (error) throw error;
      return data;
    },
    onSuccess: (data) => {
      toast.success(success);
      qc.invalidateQueries({ queryKey: ["jos"] });
      onDone?.(data);
    },
    onError: (e: Error) => toast.error(e.message),
  });
}

export type JosItem = {
  item_id: string;
  kind: "raw" | "packaging" | "finished";
  name: string;
  unit: string;
  unit_cost: number;
  selling_price: number;
  reorder_level: number;
  active: boolean;
  store_qty: number;
  production_qty: number;
};

export function useJosStock() {
  return useJosRpc<JosItem[]>("jos_stock_balances", {}, ["stock"]);
}

export type JosCustomerBalance = {
  customer_id: string;
  code: string;
  name: string;
  kind: string;
  phone: string | null;
  opening_balance: number;
  credit_limit: number;
  sales: number;
  payments: number;
  returns_credit: number;
  balance: number;
  last_sale: string | null;
  last_payment: string | null;
};

export function useJosCustomerBalances() {
  return useJosRpc<JosCustomerBalance[]>("jos_customer_balances", {}, ["balances"]);
}

// id -> person name for "by" columns.
export function useJosNames() {
  const q = useJosRpc<{ id: string; name: string }[]>("jos_user_names", {}, ["names"]);
  const map = new Map((q.data ?? []).map((r) => [r.id, r.name]));
  return (id: string | null | undefined) => (id ? (map.get(id) ?? "—") : "—");
}

export const today = () => new Date().toISOString().slice(0, 10);
export const daysAgo = (n: number) => {
  const d = new Date();
  d.setDate(d.getDate() - n);
  return d.toISOString().slice(0, 10);
};
export const monthStart = () => today().slice(0, 8) + "01";
export const newClientRef = () =>
  typeof crypto !== "undefined" && "randomUUID" in crypto
    ? crypto.randomUUID()
    : `${Date.now()}-${Math.random().toString(36).slice(2)}`;
