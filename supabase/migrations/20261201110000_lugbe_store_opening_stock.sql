-- ============================================================================
-- Lugbe Store: opening stock from the Store sheet (1 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-01): enter the Lugbe Store sheet's materials, with the sheet's
-- BALANCE column as their opening stock. Figures go in exactly as written on
-- the sheet (user: preforms are pieces; caps, labels, rolls and nylon as
-- written in their packs). Dated 1 Dec 2026.
--
-- Lugbe only (user: "any adjustment we do in Lugbe, let it be for just Lugbe,
-- as Kubwa is stable"): only Lugbe raw materials are read or written.
--   * Each sheet line is matched to Lugbe's existing material by name,
--     ignoring case, spaces and punctuation. If Lugbe has none, the material
--     is added to Lugbe under the sheet's name (unit as on the sheet).
--   * A material that already has stock or any Store movement is left alone
--     and reported -- its stock is never overwritten or counted twice.
--   * Otherwise the balance is posted as an "Opening balance" movement in the
--     Store ledger (raw_material_movements), and the material's opening and
--     current stock are set to it (valued at its unit cost, zero if none yet).
--     Lines with a zero balance only make sure the material exists.
-- Every line is reported in the output; one audit row records the lot.
-- Safe to run again: posted lines are skipped the second time.
-- ============================================================================

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_at constant timestamptz := '2026-12-01 07:00:00+01';
  v_ref constant text := 'LUG-OPENING-2026-12-01';
  l record;
  v_mat uuid;
  v_n int;
  v_cost numeric;
  v_posted int := 0;
  v_created int := 0;
  v_skipped int := 0;
  v_log jsonb := '[]'::jsonb;
BEGIN
  IF v_f IS NULL THEN
    RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed';
  END IF;

  FOR l IN
    SELECT * FROM (VALUES
      -- sheet name,                                   unit,     pcs/bag, preform, balance
      (1,  '35CL LABEL',                               'Piece',  NULL::numeric, false, 1041000),
      (2,  '50CL LABEL',                               'Piece',  NULL, false, 799000),
      (3,  '75CL LABEL',                               'Piece',  NULL, false, 96000),
      (4,  'PREFORM-13GM [PRIMA 29MM]',                'Piece',  1440, true,  694),
      (5,  'PREFORM-14GM [SENTRIC]',                   'Piece',  1438, true,  0),
      (6,  'PREFORM 14.8GM [SENTRIC 30MM]',            'Piece',  NULL, true,  13),
      (7,  'PREFORM 14GM [PRIMA 29MM/25MM]',           'Piece',  1440, true,  64),
      (8,  'PREFORM 16GM [SENTRIC]',                   'Piece',  NULL, true,  507),
      (9,  'PREFORM-16GM [SENTRIC 30MM]',              'Piece',  NULL, true,  4),
      (10, 'PREFORM-13GM PURPLE 29MM',                 'Piece',  1538, true,  500),
      (11, 'PREFORM-22GM [LOVELEEN 30MM]',             'Piece',  NULL, true,  95),
      (12, 'PREFORM-34GM [PRIMA WHITE]',               'Piece',  NULL, true,  0),
      (13, 'PREFORM-27GM [SENTRIC 29MM/25MM]',         'Piece',  NULL, true,  40),
      (14, 'PREFORM-34GM [LOVELEEN] VOLTIC BLUE 28MM', 'Piece',  353,  true,  26),
      (15, 'PREFORM-14GM VOLTIC BLUE',                 'Piece',  1428, true,  50),
      (16, 'JUG PREFORM',                              'Piece',  26,   true,  16),
      (17, 'SHRINK NYLON 50CL (BAGCO)',                'Roll',   NULL, false, 288),
      (18, 'SHRINK NYLON 50CL [HANA]',                 'Roll',   NULL, false, 0),
      (19, 'SHRINK NYLON 75CL (BAGCO)',                'Roll',   NULL, false, 188),
      (20, 'SHRINK NYLON 75CL [HANA]',                 'Roll',   NULL, false, 0),
      (21, 'SHRINK NYLON 50CL [MAPLE]',                'Roll',   NULL, false, 25),
      (22, 'SHRINK NYLON 50CL',                        'Roll',   NULL, false, 53),
      (23, 'SACHET ROLLS',                             'Roll',   NULL, false, 40),
      (24, 'SACHET ROLLS OMKA',                        'Roll',   NULL, false, 20),
      (25, 'JUG LABEL',                                'Piece',  NULL, false, 13000),
      (26, 'JUG SEAL',                                 'Piece',  NULL, false, 26000),
      (27, 'JUG CAP',                                  'Bag',    NULL, false, 28),
      (28, 'JUG TAMPER PROOF',                         'Piece',  NULL, false, 19200),
      (29, 'NEW BLOWN JUGS',                           'Piece',  NULL, false, 1006),
      (30, 'NEW DEFORMED JUGS',                        'Piece',  NULL, false, 130),
      (31, 'NEW PRODUCED JUG PACKING NYLON',           'Piece',  NULL, false, 7950),
      (32, 'DISPENSER PACKING NYLON',                  'Pack',   NULL, false, 190),
      (33, 'SACHET PACKING NYLON',                     'Pack',   NULL, false, 80),
      (34, 'BOTTLE CAP [GEETA 29MM]',                  'Carton', NULL, false, 0),
      (35, 'YUNO MOLD CAP',                            'Carton', NULL, false, 788),
      (36, 'BOTTLE CAP [PENTAGON 29MM]',               'Carton', NULL, false, 9),
      (37, 'BOTTLE CAP [SENTRIC 29MM]',                'Carton', NULL, false, 220),
      (38, 'BOTTLE CAP (PANAR) 29MM',                  'Carton', NULL, false, 5),
      (39, 'AUTOMATIC LABEL-50CL',                     'Carton', NULL, false, 50),
      (40, 'AUTOMATIC LABEL-75CL',                     'Carton', NULL, false, 208),
      (41, 'ADHESIVE GUM-50CL AUTOMATIC [HW50A]',      'Carton', NULL, false, 21),
      (42, 'ADHESIVE GUM-50CL AUTOMATIC [TEX 905C]',   'Carton', NULL, false, 0),
      (43, 'MANCAP LOGO',                              'Piece',  NULL, false, 2448)
    ) AS t(ord, name, unit, per_bag, is_preform, balance)
    ORDER BY ord
  LOOP
    -- Lugbe's material of the same name (case, spaces, punctuation ignored).
    v_n := (SELECT count(*) FROM raw_materials r
             WHERE r.factory_id = v_f
               AND lower(regexp_replace(r.name, '[^a-zA-Z0-9]', '', 'g'))
                 = lower(regexp_replace(l.name, '[^a-zA-Z0-9]', '', 'g')));
    IF v_n > 1 THEN
      v_skipped := v_skipped + 1;
      RAISE NOTICE 'SKIPPED  % -- Lugbe has % materials with this name; enter it on the Store page', l.name, v_n;
      v_log := v_log || jsonb_build_object('name', l.name, 'result', 'skipped: duplicate names');
      CONTINUE;
    END IF;
    v_mat := (SELECT r.id FROM raw_materials r
               WHERE r.factory_id = v_f
                 AND lower(regexp_replace(r.name, '[^a-zA-Z0-9]', '', 'g'))
                   = lower(regexp_replace(l.name, '[^a-zA-Z0-9]', '', 'g')));

    IF v_mat IS NULL THEN
      v_mat := gen_random_uuid();
      INSERT INTO raw_materials (id, factory_id, name, unit, opening_stock, current_stock, unit_cost, current_value,
                                 reorder_level, minimum_stock, approval_status, active, is_preform, pieces_per_bag)
      VALUES (v_mat, v_f, l.name, l.unit, 0, 0, 0, 0, 0, 0, 'approved', true, l.is_preform, l.per_bag);
      v_created := v_created + 1;
    ELSIF EXISTS (SELECT 1 FROM raw_material_movements WHERE material_id = v_mat)
       OR (SELECT current_stock FROM raw_materials WHERE id = v_mat) <> 0 THEN
      v_skipped := v_skipped + 1;
      RAISE NOTICE 'SKIPPED  % -- already has stock (%) or Store movements; not changed',
        l.name, (SELECT current_stock FROM raw_materials WHERE id = v_mat);
      v_log := v_log || jsonb_build_object('name', l.name, 'result', 'skipped: already has stock');
      CONTINUE;
    END IF;

    IF l.balance > 0 THEN
      v_cost := COALESCE((SELECT unit_cost FROM raw_materials WHERE id = v_mat), 0);
      UPDATE raw_materials
         SET opening_stock = l.balance, current_stock = l.balance,
             current_value = l.balance * v_cost, updated_at = now()
       WHERE id = v_mat;
      INSERT INTO raw_material_movements (factory_id, material_id, movement_type, quantity, unit_cost, reference,
                                          reason, user_id, quantity_before, quantity_after, created_at)
      VALUES (v_f, v_mat, 'opening_balance', l.balance, v_cost, v_ref,
              'Opening stock from the Lugbe Store sheet (1 Dec 2026)', auth.uid(), 0, l.balance, v_at);
      v_posted := v_posted + 1;
      RAISE NOTICE 'OPENED   % = % %', l.name, l.balance, (SELECT unit FROM raw_materials WHERE id = v_mat);
      v_log := v_log || jsonb_build_object('name', l.name, 'opening', l.balance);
    ELSE
      RAISE NOTICE 'ZERO     % -- balance 0, material kept with no stock', l.name;
      v_log := v_log || jsonb_build_object('name', l.name, 'opening', 0);
    END IF;
  END LOOP;

  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_f, 'opening_stock', 'raw_materials', v_ref,
          jsonb_build_object('date', '2026-12-01', 'source', 'Lugbe Store sheet, BALANCE column',
                             'posted', v_posted, 'materials_added', v_created, 'skipped', v_skipped,
                             'lines', v_log));
  RAISE NOTICE 'Lugbe Store opening stock: % posted, % new materials added, % skipped', v_posted, v_created, v_skipped;
END $$;
