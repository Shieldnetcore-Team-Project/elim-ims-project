import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Plus } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { usePermissions } from "@/lib/permissions";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";

// Add a Distributor/Office Delivery account (user, 2026-12-03): a registered
// customer with no marketer -- what the Distributor/Office Delivery accounts
// list, invoices and the QC jug box treat as a distributor. Customers rights.
export function AddDistributorButton({ factoryId }: { factoryId: string }) {
  const qc = useQueryClient();
  const canAdd = usePermissions().canWrite("customers");
  const [open, setOpen] = useState(false);
  const [name, setName] = useState("");
  const [phone, setPhone] = useState("");
  const [email, setEmail] = useState("");
  const [address, setAddress] = useState("");

  const save = useMutation({
    mutationFn: async () => {
      if (!name.trim()) throw new Error("Enter the distributor's name");
      const { error } = await supabase.from("customers").insert({
        factory_id: factoryId,
        name: name.trim(),
        phone: phone.trim() || null,
        email: email.trim() || null,
        address: address.trim() || null,
        sales_rep_id: null,
        registered: true,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(`${name.trim()} added as Distributor/Office Delivery`);
      setOpen(false);
      setName("");
      setPhone("");
      setEmail("");
      setAddress("");
      void qc.invalidateQueries({ queryKey: ["acct-distributors"] });
      void qc.invalidateQueries({ queryKey: ["customers"] });
      void qc.invalidateQueries({ queryKey: ["container-holder-customers"] });
    },
    onError: (e: Error) => toast.error(e.message),
  });

  if (!canAdd) return null;
  return (
    <>
      <Button size="sm" className="gap-2" onClick={() => setOpen(true)}>
        <Plus className="h-4 w-4" /> Add Distributor
      </Button>
      <Dialog open={open} onOpenChange={setOpen}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Add Distributor/Office Delivery</DialogTitle>
          </DialogHeader>
          <div className="grid gap-3">
            <div>
              <Label>Name *</Label>
              <Input value={name} onChange={(e) => setName(e.target.value)} />
            </div>
            <div className="grid grid-cols-2 gap-3">
              <div>
                <Label>Phone</Label>
                <Input value={phone} onChange={(e) => setPhone(e.target.value)} />
              </div>
              <div>
                <Label>Email</Label>
                <Input type="email" value={email} onChange={(e) => setEmail(e.target.value)} />
              </div>
            </div>
            <div>
              <Label>Address</Label>
              <Input value={address} onChange={(e) => setAddress(e.target.value)} />
            </div>
          </div>
          <DialogFooter>
            <Button disabled={save.isPending || !name.trim()} onClick={() => save.mutate()}>
              {save.isPending ? "Saving…" : "Add Distributor"}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </>
  );
}
