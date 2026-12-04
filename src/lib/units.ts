import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";

// Fallback list used only if the units_of_measure table can't be reached —
// the real, admin-configurable list (Settings > Units of Measure) is what
// useUnitsOfMeasure() below returns. Every Select using either also offers a
// free-text "Other…" escape hatch.
export const UNIT_OPTIONS = [
  "kg",
  "g",
  "litres",
  "ml",
  "pieces",
  "units",
  "bags",
  "cartons",
  "pallets",
  "tons",
  "meters",
  "rolls",
  "sacks",
  "drums",
  "boxes",
];

// The pack unit as spelled in the configured list ("Pack" / "Packs"). Bottle
// Water is posted and stocked in packs.
export const packUnitOf = (units: string[]) =>
  units.find((u) => /^packs?$/i.test(u.trim())) ?? "Pack";
export const isBottleWater = (name: string) => /bottle water$/i.test(name.trim());
// The unit a product is counted in by default when recording or posting it:
// packs for Bottle Water, otherwise the product's own unit (Sachet Water in
// bags, Dispenser/Jug Water in bottles).
export const defaultUnitFor = (product: { name: string; unit: string }, packUnit: string) =>
  isBottleWater(product.name) ? packUnit : product.unit || packUnit;
// Sachet Water and Empty Jug (sold as a finished product, user 2026-11-09) are
// restocked straight into the Warehouse. Bottle Water and Dispenser Water come
// from Production (releases), returned dispensers from marketers, and the
// jugs to be refilled are Store raw material posted to QC. warehouse_restock
// refuses everything else too.
export const isRestockable = (name: string) =>
  /sachet|satchet/i.test(name) || /^\s*empty jug\s*$/i.test(name);

// Packaging categories that only ever come in these units (jugs: bottles). Matched
// against the admin-defined `material_categories.name` (case-insensitive),
// not a fixed category enum — factories can still add other categories,
// which keep the full unit list.
const CATEGORY_UNIT_OVERRIDES: Record<string, string[]> = {
  bottle: ["kilogram", "piece"],
  sachet: ["kilogram", "piece"],
  dispenser: ["bottle", "kilogram", "piece"],
  // Bottle caps are kept in cartons (user, 2026-12-04; DB trigger
  // trg_raw_material_caps_in_cartons, 20261204300000).
  cap: ["carton"],
  caps: ["carton"],
  "bottle cap": ["carton"],
  "bottle caps": ["carton"],
};

export function getUnitOptionsForCategory(
  categoryName: string | null | undefined,
  allUnits: string[],
): string[] {
  const override = categoryName
    ? CATEGORY_UNIT_OVERRIDES[categoryName.trim().toLowerCase()]
    : undefined;
  if (!override) return allUnits;
  const matched = allUnits.filter((u) => override.some((o) => u.toLowerCase().startsWith(o)));
  return matched.length > 0 ? matched : override.map((o) => o[0].toUpperCase() + o.slice(1));
}

export function useUnitsOfMeasure() {
  return useQuery({
    queryKey: ["units-of-measure"],
    queryFn: async (): Promise<string[]> => {
      const { data, error } = await supabase
        .from("units_of_measure")
        .select("name")
        .eq("active", true)
        .order("name");
      if (error) throw error;
      return (data ?? []).map((u) => u.name);
    },
    staleTime: 60_000,
  });
}
