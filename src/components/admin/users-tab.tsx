import { supabase } from "@/integrations/supabase/client";
import { useState } from "react";
import {
  OPERATING_FACTORY_CODES,
  useAccountsAdmin,
  useAdminFactories,
  type Account,
} from "@/lib/use-accounts-admin";
import { useAllRoles, usePermissions, type Role } from "@/lib/permissions";
import { adminUpdateUser } from "@/lib/admin-users";
import { useMutation } from "@tanstack/react-query";
import { CreateUserDialog } from "@/components/admin/create-user-dialog";
import { Card, CardContent } from "@/components/ui/card";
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
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Badge } from "@/components/ui/badge";
import { Avatar, AvatarFallback, AvatarImage } from "@/components/ui/avatar";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import { toast } from "sonner";
import { Eye, EyeOff, RefreshCw, Copy, KeyRound, Trash2, Pencil, ShieldCheck } from "lucide-react";

const statusVariant = (status: string): "default" | "secondary" | "outline" | "destructive" => {
  if (status === "active") return "secondary";
  return "destructive";
};

// The operating factories (Kubwa "water", Lugbe, Jos), Kubwa first.
type FactoryOption = { id: string; code: string; name: string };
const sortFactories = (list: FactoryOption[]) =>
  list
    .filter((f) => OPERATING_FACTORY_CODES.includes(f.code))
    .sort(
      (a, b) => OPERATING_FACTORY_CODES.indexOf(a.code) - OPERATING_FACTORY_CODES.indexOf(b.code),
    );

const PASSWORD_ALPHABET = "abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789!@#$%";
function generatePassword(length = 14): string {
  const bytes = new Uint32Array(length);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (b) => PASSWORD_ALPHABET[b % PASSWORD_ALPHABET.length]).join("");
}

export function UsersTab() {
  const { accounts, lastLogins, rolesFor, registeredFor, remove, resetPassword, factories } =
    useAccountsAdmin();
  const allRoles = useAllRoles();
  const { canWrite, canEdit, canDelete } = usePermissions();
  const canRemove =
    canWrite("account-approvals") || canEdit("account-approvals") || canDelete("account-approvals");
  const [editTarget, setEditTarget] = useState<Account | null>(null);

  const roleLabel = (slug: string | null) =>
    slug ? (allRoles.data?.find((r) => r.slug === slug)?.label ?? slug) : "—";

  // Every role the user holds -- factory-wide and per-factory alike.
  const userRoles = (userId: string) => [...new Set(rolesFor(userId).map((r) => r.role))];

  const lastLoginLabel = (id: string) => {
    const v = lastLogins.data?.get(id);
    return v ? new Date(v).toLocaleString() : "Never";
  };

  // Users are kept per factory (user, 2026-11-30): the list shows the
  // accounts whose home factory is the one picked here. The Chairman/Admin
  // can pick any factory; anyone else only the factories they may open.
  const { list: myFactories, selected, setSelected, homeOf } = useAdminFactories(factories.data);
  const all = (accounts.data ?? []).filter((a) => a.status !== "pending");
  const rows = all.filter((a) => homeOf(a) === selected);
  const countIn = (id: string) => all.filter((a) => homeOf(a) === id).length;

  const factoryLabel = (a: Account) =>
    (factories.data ?? []).find((f) => f.id === homeOf(a))?.name ?? "Kubwa Factory";

  return (
    <div className="space-y-4">
      {myFactories.length > 1 && (
        <div className="flex gap-1 overflow-x-auto border-b">
          {myFactories.map((f) => (
            <button
              key={f.id}
              type="button"
              onClick={() => setSelected(f.id)}
              className={`-mb-px whitespace-nowrap border-b-2 px-3 py-2 text-sm font-medium transition-colors ${
                f.id === selected
                  ? "border-primary text-foreground"
                  : "border-transparent text-muted-foreground hover:text-foreground"
              }`}
            >
              {f.name} ({countIn(f.id)})
            </button>
          ))}
        </div>
      )}
      <div className="flex items-center justify-between gap-2">
        <p className="text-sm text-muted-foreground">
          {rows.length} user{rows.length === 1 ? "" : "s"} in{" "}
          {myFactories.find((f) => f.id === selected)?.name ?? "this factory"}
        </p>
        <CreateUserDialog defaultFactoryId={selected} factories={myFactories} />
      </div>

      <Card className="rounded-2xl">
        <CardContent className="overflow-x-auto p-0">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead></TableHead>
                <TableHead>User</TableHead>
                <TableHead>Role</TableHead>
                <TableHead>Department</TableHead>
                <TableHead>Factory</TableHead>
                <TableHead>Status</TableHead>
                <TableHead>Last Login</TableHead>
                <TableHead></TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {rows.map((a) => (
                <TableRow key={a.id}>
                  <TableCell>
                    <Avatar className="h-8 w-8">
                      {a.avatar_url && <AvatarImage src={a.avatar_url} alt={a.full_name ?? ""} />}
                      <AvatarFallback>
                        {(a.full_name || a.email || "?").slice(0, 2).toUpperCase()}
                      </AvatarFallback>
                    </Avatar>
                  </TableCell>
                  <TableCell>
                    <button
                      type="button"
                      onClick={() => setEditTarget(a)}
                      className="group text-left"
                      title="Edit user"
                    >
                      <div className="flex items-center gap-1.5 font-medium group-hover:text-primary group-hover:underline">
                        {a.full_name ?? "—"}
                        <Pencil className="h-3 w-3 opacity-0 group-hover:opacity-100" />
                      </div>
                      <div className="text-xs text-muted-foreground">{a.email ?? "—"}</div>
                    </button>
                  </TableCell>
                  <TableCell>
                    <div className="flex flex-wrap gap-1">
                      {userRoles(a.id).length === 0 ? (
                        // No role granted: the role asked for at registration.
                        registeredFor(a.id)?.role_requested || a.role_requested ? (
                          <Badge
                            variant="outline"
                            className="gap-1 whitespace-nowrap border-dashed"
                            title="Requested at registration; no role granted yet"
                          >
                            {roleLabel(registeredFor(a.id)?.role_requested ?? a.role_requested)}{" "}
                            (requested)
                          </Badge>
                        ) : (
                          <span className="text-xs text-muted-foreground">No role</span>
                        )
                      ) : (
                        userRoles(a.id).map((r) => (
                          <Badge key={r} variant="outline" className="gap-1 whitespace-nowrap">
                            <ShieldCheck className="h-3 w-3" /> {roleLabel(r)}
                          </Badge>
                        ))
                      )}
                    </div>
                  </TableCell>
                  <TableCell className="text-sm">
                    {a.department?.trim() || registeredFor(a.id)?.department || (
                      <span className="text-xs text-muted-foreground">Not set</span>
                    )}
                  </TableCell>
                  <TableCell className="text-sm">{factoryLabel(a)}</TableCell>
                  <TableCell>
                    <Badge variant={statusVariant(a.status)} className="capitalize">
                      {a.status}
                    </Badge>
                  </TableCell>
                  <TableCell className="text-xs whitespace-nowrap">
                    {lastLoginLabel(a.id)}
                  </TableCell>
                  <TableCell>
                    <div className="flex justify-end gap-1">
                      <Button
                        variant="ghost"
                        size="icon"
                        title="Reset password"
                        onClick={() => resetPassword(a.email)}
                      >
                        <KeyRound className="h-4 w-4" />
                      </Button>
                      <Button
                        variant="ghost"
                        size="icon"
                        title="Edit user"
                        onClick={() => setEditTarget(a)}
                      >
                        <Pencil className="h-4 w-4" />
                      </Button>
                      {canRemove && (
                        <AlertDialog>
                          <AlertDialogTrigger asChild>
                            <Button variant="ghost" size="icon" title="Delete user permanently">
                              <Trash2 className="h-4 w-4 text-destructive" />
                            </Button>
                          </AlertDialogTrigger>
                          <AlertDialogContent>
                            <AlertDialogHeader>
                              <AlertDialogTitle>
                                Permanently delete {a.full_name ?? a.email}?
                              </AlertDialogTitle>
                              <AlertDialogDescription>
                                This removes their profile, roles, and login credential entirely —
                                including from Supabase Auth. They could sign up again from scratch
                                afterward. This cannot be undone.
                              </AlertDialogDescription>
                            </AlertDialogHeader>
                            <AlertDialogFooter>
                              <AlertDialogCancel>Cancel</AlertDialogCancel>
                              <AlertDialogAction onClick={() => remove.mutate(a.id)}>
                                Delete permanently
                              </AlertDialogAction>
                            </AlertDialogFooter>
                          </AlertDialogContent>
                        </AlertDialog>
                      )}
                    </div>
                  </TableCell>
                </TableRow>
              ))}
              {rows.length === 0 && (
                <TableRow>
                  <TableCell colSpan={8} className="py-8 text-center text-muted-foreground">
                    No users yet.
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <Dialog open={!!editTarget} onOpenChange={(v) => !v && setEditTarget(null)}>
        {editTarget && <EditUserDialog account={editTarget} onDone={() => setEditTarget(null)} />}
      </Dialog>
    </div>
  );
}

function EditUserDialog({ account, onDone }: { account: Account; onDone: () => void }) {
  const { rolesFor, registeredFor, setFactory, setRole, setStatus, factories } = useAccountsAdmin();
  const { list: allowedFactories } = useAdminFactories(factories.data);
  const factoryList = sortFactories(allowedFactories);
  const currentFactory =
    account.active_factory_id ?? factoryList.find((f) => f.code === "water")?.id ?? "";
  const allRoles = useAllRoles();
  // The factory-wide role, else the first per-factory one (e.g. a role given
  // for one factory only).
  const currentRole =
    rolesFor(account.id).find((r) => !r.factory_id)?.role ?? rolesFor(account.id)[0]?.role ?? "";

  const [fullName, setFullName] = useState(account.full_name ?? "");
  const [email, setEmail] = useState(account.email ?? "");
  const [phone, setPhone] = useState(account.phone ?? "");
  const [department, setDepartment] = useState(
    account.department?.trim() || registeredFor(account.id)?.department || "",
  );
  const [role, setRoleValue] = useState<Role>(currentRole);
  const [factoryId, setFactoryId] = useState<string>(currentFactory);
  const [status, setStatusValue] = useState(account.status);
  const [password, setPassword] = useState("");
  const [showPassword, setShowPassword] = useState(false);
  const [savedPassword, setSavedPassword] = useState<string | null>(null);

  const save = useMutation({
    mutationFn: async () => {
      const result = await adminUpdateUser({
        data: {
          target_id: account.id,
          full_name: fullName.trim(),
          phone: phone.trim() || undefined,
          email: email.trim() !== (account.email ?? "") ? email.trim() : undefined,
          password: password || undefined,
        },
      });
      if (!result.ok) throw new Error(result.error);

      if (role && role !== currentRole) {
        await setRole.mutateAsync({ userId: account.id, role });
      }
      if (department.trim() !== (account.department ?? "").trim()) {
        const { error } = await supabase.rpc("set_user_department", {
          target_id: account.id,
          new_department: department.trim(),
        });
        if (error) throw error;
      }
      if (factoryId && factoryId !== currentFactory) {
        await setFactory.mutateAsync({ userId: account.id, factoryId });
      }
      if (
        status !== account.status &&
        (status === "active" || status === "suspended" || status === "deactivated")
      ) {
        await setStatus.mutateAsync({ id: account.id, status });
      }
    },
    onSuccess: () => {
      toast.success("User updated");
      if (password) {
        setSavedPassword(password);
        setPassword("");
        return;
      }
      onDone();
    },
    onError: (e: Error) => toast.error(e.message),
  });

  const copyPassword = async () => {
    if (!savedPassword) return;
    await navigator.clipboard.writeText(savedPassword);
    toast.success("Password copied");
  };

  const missing = !fullName.trim() || !/^\S+@\S+\.\S+$/.test(email.trim());

  return (
    <DialogContent className="max-h-[90vh] overflow-y-auto sm:max-w-lg">
      <DialogHeader>
        <DialogTitle>Edit User</DialogTitle>
      </DialogHeader>

      {savedPassword ? (
        <div className="space-y-4">
          <div className="rounded-xl border border-primary/30 bg-primary/5 p-3 text-sm">
            <div className="font-medium">Password changed — share the new one now</div>
            <div className="mt-1 font-mono text-xs break-all">{savedPassword}</div>
            <p className="mt-2 text-xs text-muted-foreground">
              This won't be shown again. The user should sign in with it right away.
            </p>
            <Button size="sm" variant="outline" className="mt-2 gap-1" onClick={copyPassword}>
              <Copy className="h-3.5 w-3.5" /> Copy
            </Button>
          </div>
          <DialogFooter>
            <Button onClick={onDone}>Done</Button>
          </DialogFooter>
        </div>
      ) : (
        <div className="grid gap-4">
          <div className="grid gap-4 sm:grid-cols-2">
            <div className="space-y-1.5">
              <Label>Full Name *</Label>
              <Input value={fullName} onChange={(e) => setFullName(e.target.value)} />
            </div>
            <div className="space-y-1.5">
              <Label>Email Address *</Label>
              <Input type="email" value={email} onChange={(e) => setEmail(e.target.value)} />
            </div>
            <div className="space-y-1.5 sm:col-span-2">
              <Label>Password</Label>
              <div className="flex gap-2">
                <Input
                  type={showPassword ? "text" : "password"}
                  autoComplete="new-password"
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                  placeholder="Leave blank to keep the current password"
                />
                <Button
                  type="button"
                  variant="outline"
                  size="icon"
                  onClick={() => setShowPassword((v) => !v)}
                >
                  {showPassword ? <EyeOff className="h-4 w-4" /> : <Eye className="h-4 w-4" />}
                </Button>
                <Button
                  type="button"
                  variant="outline"
                  className="gap-1 whitespace-nowrap"
                  onClick={() => {
                    setPassword(generatePassword());
                    setShowPassword(true);
                  }}
                >
                  <RefreshCw className="h-4 w-4" /> Generate
                </Button>
              </div>
              {password && password.length < 8 && (
                <p className="text-[11px] text-destructive">
                  Password must be at least 8 characters.
                </p>
              )}
            </div>
            <div className="space-y-1.5">
              <Label>Phone Number</Label>
              <Input value={phone} onChange={(e) => setPhone(e.target.value)} />
            </div>
            <div className="space-y-1.5">
              <Label>Role</Label>
              <Select value={role} onValueChange={(v) => setRoleValue(v)}>
                <SelectTrigger>
                  <SelectValue placeholder="Select a role" />
                </SelectTrigger>
                <SelectContent>
                  {(allRoles.data ?? []).map((r) => (
                    <SelectItem key={r.slug} value={r.slug}>
                      {r.label}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label>Department</Label>
              <Input
                value={department}
                onChange={(e) => setDepartment(e.target.value)}
                placeholder="e.g. Warehouse, Store, Production"
              />
            </div>
            <div className="space-y-1.5">
              <Label>Factory</Label>
              <Select value={factoryId} onValueChange={setFactoryId}>
                <SelectTrigger>
                  <SelectValue placeholder="Kubwa Factory" />
                </SelectTrigger>
                <SelectContent>
                  {factoryList.map((f) => (
                    <SelectItem key={f.id} value={f.id}>
                      {f.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label>Status</Label>
              <Select value={status} onValueChange={setStatusValue}>
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="active">Active</SelectItem>
                  <SelectItem value="suspended">Suspended</SelectItem>
                  <SelectItem value="deactivated">Deactivated</SelectItem>
                </SelectContent>
              </Select>
            </div>
          </div>

          <DialogFooter className="flex-col items-stretch gap-2 sm:flex-row sm:items-center sm:justify-between">
            <span className="text-xs text-muted-foreground">
              {missing ? "Name and a valid email are required." : ""}
            </span>
            <Button disabled={missing || save.isPending} onClick={() => save.mutate()}>
              {save.isPending ? "Saving…" : "Save Changes"}
            </Button>
          </DialogFooter>
        </div>
      )}
    </DialogContent>
  );
}
