// Run: npx tsx --test src/lib/ledger-dates.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { byEventDate } from "./ledger-dates";

const row = (seq: number, txn_type: string, day: string, debt: number, credit: number, x = {}) => ({
  seq,
  txn_type,
  reference_type: txn_type === "SALE" ? "sale" : "payment",
  sale_id: null as string | null,
  payment_id: null as string | null,
  debt_delta: debt,
  credit_delta: credit,
  debt_after: 0,
  credit_after: 0,
  created_at: `${day}T10:00:00Z`,
  ...x,
});
const view = (rows: { seq: number; on: string; debt_after: number; credit_after: number }[]) =>
  rows.map((r) => [r.seq, r.on, r.debt_after, r.credit_after]);

test("a back-dated payment stands on the day it was paid, balances follow", () => {
  const out = byEventDate(
    [
      row(1, "SALE", "2026-12-01", 1000, 0, { sale_id: "s1", debt_after: 1000 }),
      row(2, "SALE", "2026-12-05", 500, 0, { sale_id: "s2", debt_after: 1500 }),
      row(3, "DEBT_SETTLEMENT", "2026-12-07", -1000, 0, { payment_id: "p", debt_after: 500 }),
    ],
    new Map([["p", "2026-12-03"]]),
    new Map(),
  );
  assert.deepEqual(view(out), [
    [1, "2026-12-01", 1000, 0],
    [3, "2026-12-03", 0, 0],
    [2, "2026-12-05", 500, 0],
  ]);
});

test("paid before the invoice: shown as advance until the invoice", () => {
  const out = byEventDate(
    [
      row(1, "SALE", "2026-12-05", 800, 0, { sale_id: "s", debt_after: 800 }),
      row(2, "DEBT_SETTLEMENT", "2026-12-07", -800, 0, { payment_id: "p", debt_after: 0 }),
    ],
    new Map([["p", "2026-12-02"]]),
    new Map(),
  );
  assert.deepEqual(view(out), [
    [2, "2026-12-02", 0, 800],
    [1, "2026-12-05", 0, 0],
  ]);
});

test("a reversal stays on its own day; a sale uses its invoice date", () => {
  const out = byEventDate(
    [
      row(1, "SALE", "2026-12-05", 800, 0, { sale_id: "s", debt_after: 800 }),
      row(2, "DEBT_SETTLEMENT", "2026-12-06", -800, 0, { payment_id: "p", debt_after: 0 }),
      row(3, "REVERSAL", "2026-12-07", 800, 0, { payment_id: "p", debt_after: 800 }),
    ],
    new Map([["p", "2026-12-02"]]),
    new Map([["s", "2026-12-01"]]),
  );
  assert.deepEqual(view(out), [
    [1, "2026-12-01", 800, 0],
    [2, "2026-12-02", 0, 0],
    [3, "2026-12-07", 800, 0],
  ]);
});
