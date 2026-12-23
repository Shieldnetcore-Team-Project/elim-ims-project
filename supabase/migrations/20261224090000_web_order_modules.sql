-- Two permission modules for online (website) orders. On their own migration:
-- a new enum value cannot be used in the transaction that adds it.
ALTER TYPE public.module_key ADD VALUE IF NOT EXISTS 'web-orders';
ALTER TYPE public.module_key ADD VALUE IF NOT EXISTS 'web-vouchers';
