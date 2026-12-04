import { useActiveFactoryCode } from "@/lib/factory-store";

// Lugbe (user, 2026-12-04): "record all mode of payment to their channel of
// payment cards in finance overview and other financial page". The payment
// forms used to open with Cash already picked, so POS (and transfer, card)
// money left on the default landed on the Cash card. In Lugbe a form now
// opens with no method picked and won't save until one is chosen; Kubwa keeps
// Cash pre-picked as before (Lugbe changes stay Lugbe's).
export function useStartMethod<T extends string>(fallback: T): T {
  const code = useActiveFactoryCode();
  return (code === "lugbe" ? "" : fallback) as T;
}

export const PICK_METHOD_MESSAGE = "Choose how it was paid (Cash, Transfer, POS, Card...)";

// Call before saving: refuses a payment with no method chosen.
export function requireMethod(method: string | null | undefined) {
  if (!method) throw new Error(PICK_METHOD_MESSAGE);
}
