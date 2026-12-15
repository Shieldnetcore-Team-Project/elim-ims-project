export type ShortLine = { id: string; name: string; unit: string; have: number; want: number };

// Products asked for beyond what is there (user, 2026-12-15). Lines of one
// product are added together: they share the one stock. A product that isn't
// in the list (hidden from this account, still loading) is left to the
// server's own check.
export function shortLines(
  lines: { product_id: string; quantity: number }[],
  products: { id: string; name: string; unit?: string | null }[],
  stockOf: (productId: string) => number,
): ShortLine[] {
  const want = new Map<string, number>();
  for (const l of lines)
    if (l.product_id && l.quantity > 0)
      want.set(l.product_id, (want.get(l.product_id) ?? 0) + l.quantity);
  return [...want].flatMap(([id, qty]) => {
    const p = products.find((x) => x.id === id);
    if (!p) return [];
    const have = stockOf(id);
    return qty - have > 0.0005 ? [{ id, name: p.name, unit: p.unit ?? "", have, want: qty }] : [];
  });
}
