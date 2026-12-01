import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useMyFactories } from "@/lib/factory-store";
import { useFactoryId } from "@/lib/use-factory";
import { supabase } from "@/integrations/supabase/client";
import { adminDeleteUser } from "@/lib/admin-users";
import { applyDefaultPageAccess } from "@/lib/page-access";
import type { ProductionScope, Role } from "@/lib/permissions";
import { toast } from "sonner";

// Shared data/mutations behind the Admin Panel's Users and Pending tabs --
// both are views over the same profiles/user_roles rows, split by
// `status`, so the queries and every mutation that changes a row live here
// once instead of twice.

export type Account = {
  id: string;
  full_name: string | null;
  username: string | null;
  email: string | null;
  phone: string | null;
  department: string | null;
  role_requested: Role | null;
  requested_factory_id: string | null;
  // Home factory (Kubwa or Lugbe): the factory the account works in.
  active_factory_id: string | null;
  production_scope: ProductionScope;
  status: string;
  created_at: string;
  avatar_url: string | null;
  approved_by: string | null;
  approved_at: string | null;
  rejected_by: string | null;
  rejected_reason: string | null;
  rejected_at: string | null;
  created_by: string | null;
};

export type Factory = { id: string; name: string };

// The factories users are created and listed under (Kubwa = "water").
export const OPERATING_FACTORY_CODES = ["water", "lugbe", "jos"];

type FactoryRow = Factory & { code: string };

// Users are kept apart per factory (user, 2026-11-30/12-01). Each factory's
// Admin Panel shows only that factory's accounts: `selected` is always the
// factory the app is working in (switch factory to see another factory's
// users). `list` is the factories this admin may create or move accounts
// into: every operating factory for the Chairman/Admin, otherwise only those
// the account itself may open (my_factories).
export function useAdminFactories(all: FactoryRow[] | undefined) {
  const mine = useMyFactories();
  const { data: activeId } = useFactoryId();
  const allowedIds = new Set((mine.data ?? []).map((f) => f.id));
  const list = (all ?? [])
    .filter((f) => OPERATING_FACTORY_CODES.includes(f.code) && allowedIds.has(f.id))
    .sort(
      (a, b) => OPERATING_FACTORY_CODES.indexOf(a.code) - OPERATING_FACTORY_CODES.indexOf(b.code),
    );
  const selected = activeId ?? "";
  const kubwaId = (all ?? []).find((f) => f.code === "water")?.id ?? "";
  // An account's home factory; none recorded = Kubwa.
  const homeOf = (a: { active_factory_id: string | null }) => a.active_factory_id ?? kubwaId;
  return { list, selected, homeOf };
}
export type UserRoleRow = { user_id: string; role: Role; factory_id: string | null };
type DirectoryRow = {
  user_id: string;
  roles: { role: Role; factory_id: string | null }[] | null;
  role_requested: string | null;
  department: string | null;
};

export function useAccountsAdmin() {
  const qc = useQueryClient();

  // Every account (Auth Users needs them all to spot a login with no profile).
  const allAccounts = useQuery({
    queryKey: ["all-accounts"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("profiles")
        .select("*")
        .order("created_at", { ascending: false });
      if (error) throw error;
      return (data ?? []) as unknown as Account[];
    },
  });

  const lastLogins = useQuery({
    queryKey: ["users-last-login"],
    queryFn: async () => {
      const { data, error } = await supabase.rpc("get_all_users_last_login");
      if (error) throw error;
      const map = new Map<string, string | null>();
      for (const row of data ?? []) map.set(row.id, row.last_sign_in_at);
      return map;
    },
  });

  const factories = useQuery({
    queryKey: ["factories-all"],
    queryFn: async () => {
      const { data, error } = await supabase.from("factories").select("id,code,name");
      if (error) throw error;
      return (data ?? []) as (Factory & { code: string })[];
    },
  });

  // Every account's roles plus the role and department it registered with
  // (admin_user_directory, 20261130110000). user_roles RLS lets a user read
  // only their own rows, so a direct read showed "No role" for everyone else.
  // Until that function is live, fall back to the direct read.
  const directory = useQuery({
    queryKey: ["all-user-roles"],
    queryFn: async () => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC added in 20261130110000
      const dir = await (supabase.rpc as any)("admin_user_directory");
      if (!dir.error) {
        const rows = (dir.data ?? []) as DirectoryRow[];
        return {
          roles: rows.flatMap((r) =>
            (r.roles ?? []).map((x) => ({
              user_id: r.user_id,
              role: x.role,
              factory_id: x.factory_id,
            })),
          ) as UserRoleRow[],
          extra: new Map(rows.map((r) => [r.user_id, r])),
        };
      }
      const { data, error } = await supabase.from("user_roles").select("user_id,role,factory_id");
      if (error) throw error;
      return { roles: (data ?? []) as UserRoleRow[], extra: new Map<string, DirectoryRow>() };
    },
  });
  const userRoles = { ...directory, data: directory.data?.roles };

  const rolesFor = (userId: string) => (userRoles.data ?? []).filter((r) => r.user_id === userId);
  // The role asked for at registration and the department (profile, else what
  // was entered when registering).
  const registeredFor = (userId: string) => directory.data?.extra.get(userId);

  const invalidateAll = () => {
    qc.invalidateQueries({ queryKey: ["all-accounts"] });
    qc.invalidateQueries({ queryKey: ["all-user-roles"] });
    qc.invalidateQueries({ queryKey: ["admin-panel"] });
  };

  const approve = useMutation({
    mutationFn: async ({
      account,
      role,
      department,
    }: {
      account: Account;
      role: Role;
      department: string;
    }) => {
      const { error } = await supabase.rpc("approve_user", {
        target_id: account.id,
        granted_role: role,
        p_department: department || undefined,
      });
      if (error) throw error;
      // A newly approved account starts with only its department's page(s).
      await applyDefaultPageAccess(supabase, account.id, department || account.department, role);
    },
    onSuccess: () => {
      toast.success("Account approved");
      invalidateAll();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const reject = useMutation({
    mutationFn: async ({ account, reason }: { account: Account; reason: string }) => {
      const { error } = await supabase.rpc("reject_user", { target_id: account.id, reason });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success("Account rejected");
      invalidateAll();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const setStatus = useMutation({
    mutationFn: async ({
      id,
      status,
    }: {
      id: string;
      status: "suspended" | "deactivated" | "active";
    }) => {
      const { error } = await supabase.rpc("set_user_status", {
        target_id: id,
        new_status: status,
      });
      if (error) throw error;
    },
    onSuccess: (_r, vars) => {
      toast.success(`Account ${vars.status}`);
      invalidateAll();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  // Moves an account to another factory (20261123100000).
  const setFactory = useMutation({
    mutationFn: async ({ userId, factoryId }: { userId: string; factoryId: string }) => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any -- RPC added in 20261123100000, not in generated types yet
      const { error } = await (supabase.rpc as any)("set_user_factory", {
        _user_id: userId,
        _factory_id: factoryId,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      invalidateAll();
      qc.invalidateQueries({ queryKey: ["my-factories"] });
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const setProductionScope = useMutation({
    mutationFn: async ({ userId, scope }: { userId: string; scope: ProductionScope }) => {
      const { error } = await supabase.rpc("set_production_scope", {
        p_user_id: userId,
        p_scope: scope,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      invalidateAll();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  // Bypasses the request/approve/post maker-checker chain on purpose -- see
  // supabase/migrations/20260915090000_admin_direct_role_assign.sql. Only a
  // super_admin can call this; the RPC itself enforces that.
  const setRole = useMutation({
    mutationFn: async ({ userId, role }: { userId: string; role: Role }) => {
      const { error } = await supabase.rpc("admin_set_user_role", {
        target_user_id: userId,
        new_role: role,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      invalidateAll();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const remove = useMutation({
    mutationFn: async (id: string) => {
      const result = await adminDeleteUser({ data: { target_id: id } });
      if (!result.ok) throw new Error(result.error);
    },
    onSuccess: () => {
      toast.success("Account permanently deleted");
      invalidateAll();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const resetPassword = async (email: string | null) => {
    if (!email) return toast.error("This account has no email on file");
    const { error } = await supabase.auth.resetPasswordForEmail(email, {
      redirectTo: `${window.location.origin}/reset-password`,
    });
    if (error) return toast.error(error.message);
    toast.success(`Password reset email sent to ${email}`);
  };

  // The accounts of the factory the app is working in -- what every Admin
  // Panel tab lists (2026-12-01). Home factory; none recorded = Kubwa.
  const { data: activeFactoryId } = useFactoryId();
  const kubwaId = (factories.data ?? []).find((f) => f.code === "water")?.id;
  const accounts = {
    ...allAccounts,
    data:
      allAccounts.data && activeFactoryId && kubwaId
        ? allAccounts.data.filter((a) => (a.active_factory_id ?? kubwaId) === activeFactoryId)
        : undefined,
  };

  return {
    accounts,
    allAccounts,
    lastLogins,
    factories,
    userRoles,
    rolesFor,
    registeredFor,
    approve,
    reject,
    setStatus,
    setProductionScope,
    setFactory,
    setRole,
    remove,
    resetPassword,
    invalidateAll,
  };
}
