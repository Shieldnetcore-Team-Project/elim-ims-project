// Run: npx tsx --test src/lib/dates.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { lagosDay, monthStartLagos, todayLagos } from "./dates";

test("00:30 in Lagos is still that day, though UTC is the day before", () => {
  assert.equal(lagosDay(new Date("2026-12-02T23:30:00Z")), "2026-12-03");
  assert.equal(new Date("2026-12-02T23:30:00Z").toISOString().slice(0, 10), "2026-12-02");
});

test("midnight on the 1st in Lagos is the 1st", () => {
  assert.equal(lagosDay(new Date("2026-12-01T00:00:00+01:00")), "2026-12-01");
});

test("month start is the 1st of today's month", () => {
  assert.equal(monthStartLagos(), `${todayLagos().slice(0, 7)}-01`);
  assert.match(todayLagos(), /^\d{4}-\d{2}-\d{2}$/);
});
