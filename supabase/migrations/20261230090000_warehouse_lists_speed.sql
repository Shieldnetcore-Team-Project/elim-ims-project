-- ============================================================================
-- Warehouse lists load fast again
-- ----------------------------------------------------------------------------
-- User (2026-12-30): Warehouse > All transactions stays on "Loading...".
--
-- warehouse_transactions and warehouse_activity look up the product lines of
-- every posting, sale and return. The line tables had no index on the parent
-- id, so each lookup read the whole table. Indexes only: no data or function
-- changes. Safe to run more than once.
-- ============================================================================

CREATE INDEX IF NOT EXISTS sale_items_sale_idx
  ON public.sale_items (sale_id);
CREATE INDEX IF NOT EXISTS stock_dispatch_items_dispatch_idx
  ON public.stock_dispatch_items (dispatch_id);
CREATE INDEX IF NOT EXISTS rep_return_items_return_idx
  ON public.rep_return_items (rep_return_id);

ANALYZE public.sale_items;
ANALYZE public.stock_dispatch_items;
ANALYZE public.rep_return_items;
