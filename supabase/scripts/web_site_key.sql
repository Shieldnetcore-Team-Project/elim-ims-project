-- Lets the Elim website (local .env WEBSITE_API_KEY) send bookings to Elim-OS.
UPDATE public.web_settings SET api_key_hash = 'ed8c2cb46f460e7211d4d0b456b787a6f6a34b2368ee3548bf9dfc36d569db90';
SELECT api_key_hash IS NOT NULL AS key_saved FROM public.web_settings;

-- Sample account customers see after booking (replace with the real one).
UPDATE public.web_settings SET bank_name = 'Sample Bank (demo only)', account_name = 'Elim Table Water Ltd', account_number = '0123456789' WHERE account_number = '';
