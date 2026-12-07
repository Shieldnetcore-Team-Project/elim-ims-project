// Marketer commission statuses (user, 2026-12-03; 20261203180000): monthly
// target and the commission at 100% of it. Same in every factory; the database
// holds the same figures (_commission_tier_target / _amount). Nobody is
// assigned a status (user, 2026-12-07): the month's total cash remitted decides
// it (_commission_status, 20261207100000).
export type MarketerTier = "A" | "B" | "C";

export const MARKETER_TIERS: { tier: MarketerTier; target: number; commission: number }[] = [
  { tier: "A", target: 22_000_000, commission: 200_000 },
  { tier: "B", target: 11_000_000, commission: 100_000 },
  { tier: "C", target: 5_500_000, commission: 45_000 },
];

export const COMMISSION_RULE =
  "No marketer is assigned a target: commission starts once total cash remitted reaches 50% of Status C (N2,750,000), moves to Status B from N5,500,000 and to Status A from N11,000,000.";
