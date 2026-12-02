-- ============================================================================
-- Lugbe factory: its own address and phone on invoices, receipts and
-- statements of account (2026-12-02)
-- ----------------------------------------------------------------------------
-- Every print reads the active factory's settings row; with no address there
-- the letterhead fell back to the Kubwa address. Lugbe only -- Kubwa's row is
-- not touched.
-- ============================================================================

INSERT INTO public.settings (factory_id, address, phone)
SELECT f.id,
       'Plot CP4, Directly Behind AMAC Market, Lugbe FHA, Abuja - FCT',
       '08166399794'
  FROM public.factories f
 WHERE f.code = 'lugbe'
ON CONFLICT (factory_id) DO UPDATE
   SET address = EXCLUDED.address,
       phone = EXCLUDED.phone,
       updated_at = now();

-- Check: one row, the Lugbe address and phone.
SELECT f.code, s.address, s.phone
  FROM public.settings s JOIN public.factories f ON f.id = s.factory_id
 WHERE f.code = 'lugbe';
