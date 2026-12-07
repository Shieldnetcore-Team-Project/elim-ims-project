import { lagosDay } from "./dates";

// The customer ledger is kept in the order things were typed in. A statement
// reads by when they happened (user, 2026-12-07): a payment stands on the day
// the money was paid, however late it was entered, and a sale on its invoice
// date, so a payment never stands before the invoice it cleared just because
// the invoice was back-dated too. Everything else (reversals, adjustments,
// opening balances) stays on the day it was posted. The running balances are
// worked out again in that order; the last one is always the account's own.
// customer_statement does the same in the database (_customer_ledger_by_date).

type Entry = {
  seq: number;
  txn_type: string;
  reference_type: string | null;
  sale_id: string | null;
  payment_id: string | null;
  credit_delta: number;
  debt_delta: number;
  credit_after: number;
  debt_after: number;
  created_at: string;
};

export function byEventDate<T extends Entry>(
  ledger: T[],
  paymentDate: Map<string, string>,
  saleDate: Map<string, string>,
): (T & { on: string })[] {
  const dayOf = (r: T) => {
    const paid =
      r.payment_id &&
      ["DEBT_SETTLEMENT", "CUSTOMER_PAYMENT", "ADVANCE_PAYMENT"].includes(r.txn_type)
        ? paymentDate.get(r.payment_id)
        : undefined;
    const sold =
      r.sale_id &&
      r.reference_type === "sale" &&
      ["SALE", "ADVANCE_APPLIED", "ADVANCE_PAYMENT"].includes(r.txn_type)
        ? saleDate.get(r.sale_id)
        : undefined;
    return (paid ?? sold)?.slice(0, 10) ?? lagosDay(new Date(r.created_at));
  };
  const r2 = (v: number) => Math.round(v * 100) / 100;
  const last = ledger.reduce<T | null>((a, r) => (!a || r.seq > a.seq ? r : a), null);
  if (!last) return [];
  let credit = last.credit_after - ledger.reduce((t, r) => t + r.credit_delta, 0);
  let debt = last.debt_after - ledger.reduce((t, r) => t + r.debt_delta, 0);
  return ledger
    .map((r) => ({ ...r, on: dayOf(r) }))
    .sort((a, b) => a.on.localeCompare(b.on) || a.seq - b.seq)
    .map((r) => {
      credit = r2(credit + r.credit_delta);
      debt = r2(debt + r.debt_delta);
      // Paid before the debt stood: held as advance until then (and the reverse).
      return {
        ...r,
        credit_after: r2(Math.max(credit, 0) + Math.max(-debt, 0)),
        debt_after: r2(Math.max(debt, 0) + Math.max(-credit, 0)),
      };
    });
}
