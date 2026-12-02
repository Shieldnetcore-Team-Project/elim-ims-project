-- ============================================================================
-- Posting lines keep their decimals (2026-12-02)
-- ----------------------------------------------------------------------------
-- _posting_item formatted with 'FM999G999G990D###'. '#' is not a to_char
-- digit in PostgreSQL 17, so no decimals were printed and a quantity of 2.5
-- read "3", a price of 3,000.50 "3,001". '9' with FM prints the decimals
-- needed and drops trailing zeros; the trailing '.' of a whole number is
-- trimmed as before (25 -> "25", 2.5 -> "2.5", 3000.5 -> "3,000.5").
-- ============================================================================

CREATE OR REPLACE FUNCTION public._posting_item(p_name text, p_quantity numeric, p_price numeric)
RETURNS text LANGUAGE sql IMMUTABLE AS $fn$
  SELECT p_name || ' × ' || rtrim(to_char(p_quantity, 'FM999G999G990D999'), '.')
      || ' @ ' || rtrim(to_char(COALESCE(p_price, 0), 'FM999G999G990D99'), '.');
$fn$;

-- Check: Sachet Water × 2.5 @ 3,000.5 | Sachet Water × 25 @ 450
SELECT public._posting_item('Sachet Water', 2.5, 3000.5) AS fractional,
       public._posting_item('Sachet Water', 25, 450) AS whole;
