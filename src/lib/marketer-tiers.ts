// Marketer commission statuses (user, 2026-12-03; 20261203180000): monthly
// target and the commission paid once it is reached. Same in every factory;
// the database holds the same figures (_commission_tier_target / _amount).
export type MarketerTier = "A" | "B" | "C";

export const MARKETER_TIERS: { tier: MarketerTier; target: number; commission: number }[] = [
  { tier: "A", target: 22_000_000, commission: 200_000 },
  { tier: "B", target: 11_000_000, commission: 100_000 },
  { tier: "C", target: 5_500_000, commission: 45_000 },
];

const naira = (n: number) => `₦${n.toLocaleString("en-NG")}`;

export const tierText = (t: (typeof MARKETER_TIERS)[number]) =>
  `Status ${t.tier} — ${naira(t.target)} target · ${naira(t.commission)} commission`;

export const tiersSummary = () =>
  MARKETER_TIERS.map((t) => `Status ${t.tier} ${naira(t.target)}`).join(", ");
