// Which people a jug report lists (user, 2026-12-10): everyone, just the
// marketers, or just the distributors / office deliveries. The Retail Shop
// and walk-ins show under All.
export type Who = "all" | "rep" | "customer";
export const WHO_OPTIONS: [Who, string][] = [
  ["all", "All"],
  ["rep", "Marketers"],
  ["customer", "Distributors / Office Delivery"],
];
export const whoShows = (who: Who, kind: string) => who === "all" || kind === who;
export const WHO_TITLE: Record<Who, string> = {
  all: "",
  rep: " (Marketers)",
  customer: " (Distributors / Office Delivery)",
};

// Everyone who can hold jugs (jug_party_list, 20261210140000), 0 where
// nothing moved.
export type JugParty = {
  holder_type: string;
  holder_id: string;
  holder_name: string;
  holder_code: string | null;
  holder_kind: "rep" | "outlet" | "customer";
  opening: number;
  given: number;
  returned: number;
  held: number;
};
