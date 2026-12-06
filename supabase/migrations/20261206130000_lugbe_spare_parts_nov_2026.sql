-- ============================================================================
-- Lugbe Maintenance › Parts Inventory: November 2026 spare parts sheet
-- ----------------------------------------------------------------------------
-- User (2026-12-06), with the factory's "MONTHLY REPORT FOR SPARE PARTS STORE
-- NOVEMBER 2026": "record the items according to the excel field ... opening
-- stock, quantity in will come from new stock, quantity out will be stock
-- issued out for any reason, total is stock plus stock in, and total stock
-- will be closing stock at the end of the day and opening stock in the new
-- day".
--
-- Loads the 301 rows of the sheet into the Lugbe parts ledger:
--   Opening stock -> 'opening' on 1 Nov 2026
--   New stock     -> 'received' on 30 Nov 2026
--   Qty out       -> 'issued' on 30 Nov 2026, to the "Received by" name
--   stock on hand  = Closing stock (opening for 1 Dec onward)
-- Every row tallies (Opening + New = Total, Total - Out = Closing).
-- S/N goes in Part # (3 digits). Same-name rows on the sheet (Air filter
-- regulator big, Copline 25mm, Cutting machine big) keep apart as "(2)".
-- Sheet notes: 49/50 sliding bars keep their size in the name ("34 BY 11",
-- "36 BY 16") with qty 1; 92 Blue Seal Vaseline out 3 to MMS; 138 Plugs for
-- bus (struck out) = 0; 210 Fork top closing (blank) = 52; 220 Candle filter
-- jumbo 9 -> 5 means out 4; 234 Socket 29 -> 28 means out 1; 291 Gen parts
-- 600KVA (blank) = 0.
--
-- A part already in Lugbe Parts Inventory is found by name (case, spaces,
-- punctuation ignored), else by its Part # = S/N. If it only has opening
-- stock lines they are replaced by the sheet; if it has real receipts or
-- issues it is left alone and reported. Parts not on the sheet are left
-- alone and listed. Safe to run again (rows already loaded are skipped).
-- Ends with a result table.
-- ============================================================================

DROP TABLE IF EXISTS _parts_report;
CREATE TEMP TABLE _parts_report(line int, sn int, description text, result text);

DO $$
DECLARE
  v_factory uuid := (SELECT id FROM factories WHERE lower(code) = 'lugbe');
  v_ref text := 'SHEET-2026-11';
  r record;
  v_part uuid;
  v_hand numeric;
BEGIN
  IF v_factory IS NULL THEN
    INSERT INTO _parts_report VALUES (0, NULL, NULL, 'Lugbe factory not found -- nothing loaded');
    RETURN;
  END IF;

  CREATE TEMP TABLE _sheet(line int, sn int, name text, o numeric, n numeric, x numeric, who text, c numeric,
                           part uuid, k text) ON COMMIT DROP;
  INSERT INTO _sheet(line, sn, name, o, n, x, who, c) VALUES
  (1, 1, 'ELECTRIC MOTOR AUTO SHRINK', 2, 0, 0, NULL, 2),
  (2, 2, 'ELECTRIC MOTOR FOR TONEL', 8, 0, 0, NULL, 8),
  (3, 3, 'PREFORM ELEVATOR MOTOR', 1, 0, 0, NULL, 1),
  (4, 4, 'FLAT AIR CYLINDER', 1, 0, 0, NULL, 1),
  (5, 5, 'AIR CYLINDER SEMI AUTO PUSHER', 7, 0, 0, NULL, 7),
  (6, 6, 'FILLING STRETCH CYLINDER', 1, 0, 0, NULL, 1),
  (7, 7, 'SELONOID VALVE 210', 0, 1, 0, NULL, 1),
  (8, 8, 'GENERAL USE VALVE', 2, 0, 0, NULL, 2),
  (9, 9, 'SENSOR FOR AUTO LABELER LX 100', 1, 0, 0, NULL, 1),
  (10, 10, 'ENCODER FOR AUTO LABELLER', 2, 0, 0, NULL, 2),
  (11, 11, 'LABEL FLUID SENSOR', 2, 0, 0, NULL, 2),
  (12, 12, 'AIR CYLINDER SENSOR FOR SHRINK', 0, 0, 0, NULL, 0),
  (13, 13, 'BLOWING RUBBER SEMI AUTO', 19, 0, 7, 'BOSS', 12),
  (14, 14, 'SELICON RUBBER', 60, 0, 0, NULL, 60),
  (15, 15, 'HORIZONTAL RUBBER', 8, 0, 4, 'MIKE', 4),
  (16, 16, 'VERTICAL RUBBER', 86, 0, 2, 'MIKE', 84),
  (17, 17, 'ON AND OFF SWITCH (GREEN)', 19, 0, 0, NULL, 19),
  (18, 18, 'ON AND OFF SWITCH (RED)', 7, 0, 1, 'SESAN', 6),
  (19, 19, 'SELENOID VALVE BASE (AUTO)', 7, 0, 0, NULL, 7),
  (20, 20, 'SELINOID VALVE BASE (MANUAL)', 1, 0, 0, NULL, 1),
  (21, 21, 'MONOBLOCK SENSOR', 2, 0, 0, NULL, 2),
  (22, 22, 'MONOBLOCK PLC CABLE', 7, 1, 0, NULL, 8),
  (23, 23, 'HEAT ELEMENT SATCHET (SHORT)', 72, 0, 0, NULL, 72),
  (24, 24, 'HEAT ELEMENT SATCHET (LONG)', 60, 0, 8, 'MIKE', 52),
  (25, 25, 'BOTTLE PICKER (BIG SIZE)', 2, 0, 1, 'MIKE', 1),
  (26, 26, 'BOTTLE PICKER (SMALL SIZE)', 4, 0, 0, NULL, 4),
  (27, 27, 'BEARING FOR AUTO LABELLER', 24, 0, 0, NULL, 24),
  (28, 28, 'BOTTLE PICKER CYLINDER', 3, 0, 0, NULL, 3),
  (29, 29, 'GASKET FOR COMPRESSOR', 3, 0, 0, NULL, 3),
  (30, 30, 'HEATING ELEMENT AUTO LABEL', 10, 0, 0, NULL, 10),
  (31, 31, 'TIMING BELL AUTO LABELLER', 8, 0, 0, NULL, 8),
  (32, 32, 'VOLTAGE REGULATOR', 3, 0, 0, NULL, 3),
  (33, 33, 'PLC SENSOR', 1, 0, 0, NULL, 1),
  (34, 34, 'INVERTER FOR MONOBLOCK', 4, 0, 0, NULL, 4),
  (35, 35, 'FORD ALTERNATOR', 2, 0, 0, NULL, 2),
  (36, 36, 'PREFORM SORTING MOTOR', 2, 0, 0, NULL, 2),
  (37, 37, 'PREFORM ROLLER MOTOR', 1, 0, 0, NULL, 1),
  (38, 38, 'MOTOR DRIVE FOR MONOBLOCK', 0, 0, 0, NULL, 0),
  (39, 39, 'HEATING ELEMENT (SIX HOLE)', 24, 0, 0, NULL, 24),
  (40, 40, 'HEATING ELEMENT (EIGHT HOLE)', 3, 0, 0, NULL, 3),
  (41, 41, 'HEATING ELEMENT (SMALL BASE)', 1, 0, 0, NULL, 1),
  (42, 42, 'THERMOCOPLE SEMI AUTO BLOW', 11, 0, 0, NULL, 11),
  (43, 43, 'THERMACOPLE FOR SATCHET', 17, 0, 0, NULL, 17),
  (44, 44, 'THERMACOPLE SEMI AUTO SHRINK', 1, 0, 0, NULL, 1),
  (45, 45, 'THERMACOPLE SEMI BLOWING', 2, 0, 0, NULL, 2),
  (46, 46, 'CONVEYOR MOTOR SEMI SHRINK', 1, 0, 0, NULL, 1),
  (47, 47, 'TEMP CONTROL SEMI SHRINK', 8, 0, 0, NULL, 8),
  (48, 48, 'TEMP CONTROL SATCHET', 18, 0, 0, NULL, 18),
  (49, 49, 'SLIDING BAR MONOBLOCK TYPE 1 (34 BY 11)', 1, 0, 0, NULL, 1),
  (50, 50, 'SLIDING BAR MONOBLOCK TYPE 2 (36 BY 16)', 1, 0, 0, NULL, 1),
  (51, 51, 'CAP SCREW 29/30MM', 35, 0, 0, NULL, 35),
  (52, 52, 'PREFORM PLACE NECK', 11, 0, 0, NULL, 11),
  (53, 53, 'ELECTRIC CONNECTOR', 3, 0, 0, NULL, 3),
  (54, 54, 'HARD DRIVE', 4, 0, 0, NULL, 4),
  (55, 55, 'CONVEYOR GUIDE', 4, 0, 0, NULL, 4),
  (56, 56, 'CAPACITORS', 1, 0, 0, NULL, 1),
  (57, 57, 'VIEWTECH CAMERA (2MP SHORT)', 2, 0, 0, NULL, 2),
  (58, 58, 'VIEWTECH CAMERA (2MP LONG)', 12, 0, 2, 'EMEKA', 10),
  (59, 59, 'HIKVISSION CAMERA (720)', 4, 0, 0, NULL, 4),
  (60, 60, 'FACE FAILURE', 7, 0, 2, 'BOSAN', 5),
  (61, 61, 'RELAY BIG', 8, 0, 0, NULL, 8),
  (62, 62, 'RELAY SMALL', 8, 0, 0, NULL, 8),
  (63, 63, 'GREES GUN', 1, 0, 0, NULL, 1),
  (64, 64, 'GENERATOR START BOTTEN', 2, 0, 0, NULL, 2),
  (65, 65, 'BATTERY FOR METER', 5, 0, 0, NULL, 5),
  (66, 66, 'ELECTRIC TAPE', 42, 0, 15, 'ALL', 27),
  (67, 67, 'THREAD TAPE', 0, 0, 0, NULL, 0),
  (68, 68, 'WATER TAPE', 1, 0, 0, NULL, 1),
  (69, 69, 'CONTACTOR BIG SIZE', 3, 0, 2, 'BOSS', 1),
  (70, 70, 'CONTACTOR SMALL SIZE', 15, 0, 1, 'MURPHY', 14),
  (71, 71, 'PROTECTIVE RELAY', 0, 0, 0, NULL, 0),
  (72, 72, 'SAFETY VALVE', 1, 0, 0, NULL, 1),
  (73, 73, 'BEARING FOR VEHICLES', 9, 0, 1, 'PAUL', 8),
  (74, 74, 'BEARING FOR MONOBLOCK', 15, 0, 0, NULL, 15),
  (75, 75, 'BEARING FOR BLOWING', 26, 0, 0, NULL, 26),
  (76, 76, 'TRANSFORMER FUSE', 3, 0, 0, NULL, 3),
  (77, 77, 'DAHUA BEARING', 1, 0, 0, NULL, 1),
  (78, 78, 'BEARING FOR 75CL BOTTLE HANGER', 2, 0, 0, NULL, 2),
  (79, 79, 'TAPE RULE BIG SIZE', 1, 0, 0, NULL, 1),
  (80, 80, 'GUAGE FOR VEHICLE TYRES', 1, 0, 0, NULL, 1),
  (81, 81, 'SOLDERING IRON', 1, 0, 1, 'MURPHY', 0),
  (82, 82, 'VANILER CALIPER', 1, 0, 0, NULL, 1),
  (83, 83, 'RE-BEAT MACHINE', 2, 0, 0, NULL, 2),
  (84, 84, 'TAP AND DIE SET', 1, 0, 0, NULL, 1),
  (85, 85, 'CABLE TIE', 22, 0, 0, NULL, 22),
  (86, 86, 'FLOAT SWITCH EROSION TANK', 2, 0, 2, 'MURPHY', 0),
  (87, 87, 'VENTILATION FAN', 3, 0, 0, NULL, 3),
  (88, 88, 'U.V.LIGHT LONG TUBES SIZE', 13, 0, 1, 'QC', 12),
  (89, 89, 'U.V.LIGHT SHORT TUBES SIZE', 70, 0, 0, NULL, 70),
  (90, 90, 'UV LIGHT LAMP HOLDER SHORT', 2, 0, 0, NULL, 2),
  (91, 91, 'ADHESIVE TAPE', 18, 0, 0, NULL, 18),
  (92, 92, 'BLUE SEAL VASELINE', 1, 2, 3, 'MMS', 0),
  (93, 93, 'ROTTWELL PANEL', 1, 0, 0, NULL, 1),
  (94, 94, 'TV GUARD', 1, 0, 0, NULL, 1),
  (95, 95, 'HIJECT SHOCK ABSORBER', 1, 0, 0, NULL, 1),
  (96, 96, 'ELECTRIC MOTOR/GEARBOX', 5, 0, 0, NULL, 5),
  (97, 97, 'BRAKE PADS(SHORT)', 6, 0, 0, NULL, 6),
  (98, 98, 'BRAKE PADS(LONG)', 3, 0, 0, NULL, 3),
  (99, 99, 'HEAD LIGHT BULBS', 4, 2, 0, NULL, 6),
  (100, 100, 'TRAFICATOR LIGHT BULBS', 15, 0, 0, NULL, 15),
  (101, 101, 'BRAKER ONE POLE', 9, 0, 3, 'PAUL', 6),
  (102, 102, 'BRAKER THREE POLE SMAL', 6, 0, 0, NULL, 6),
  (103, 103, 'BRAKER THREE POLE BIG', 10, 0, 2, 'MURPHY', 8),
  (104, 104, 'BRAKER FOUR POLE', 0, 0, 0, NULL, 0),
  (105, 105, 'HEAT GUN', 1, 0, 0, NULL, 1),
  (106, 106, 'BLOWING CART', 4, 0, 1, 'BOSS', 3),
  (107, 107, 'BRAIN BOX', 8, 1, 0, NULL, 9),
  (108, 108, 'STAINLESS ELECTRODE IN PIECES', 0, 2, 0, NULL, 2),
  (109, 109, 'IRON ELECTRODE IN PIECES', 1, 1, 0, NULL, 2),
  (110, 110, 'PREFORM HOLDER', 36, 0, 0, NULL, 36),
  (111, 111, 'LIGHT CABLE 25MM', 1, 0, 0, NULL, 1),
  (112, 112, 'CABLE LUCK OTHERS', 23, 0, 0, NULL, 23),
  (113, 113, 'CABLE LUCK 70MM', 13, 0, 0, NULL, 13),
  (114, 114, 'CABLE LUCK 25MM', 0, 0, 0, NULL, 0),
  (115, 115, 'CABLE LUCK 240MM', 4, 0, 0, NULL, 4),
  (116, 116, 'CABLE LUCK 150MM', 26, 0, 0, NULL, 26),
  (117, 117, 'CABLE LUCK 300MM', 4, 0, 0, NULL, 4),
  (118, 118, 'FILTER FOR CODINE BIG', 3, 0, 0, NULL, 3),
  (119, 119, 'FILTER FOR CODINE 10IU', 4, 0, 0, NULL, 4),
  (120, 120, 'FILTER FOR CODINE 100 IU', 1, 0, 0, NULL, 1),
  (121, 121, 'ELECTRIC MAGNETIC STARTER', 1, 0, 0, NULL, 1),
  (122, 122, 'OPTEX SENSOR', 2, 0, 0, NULL, 2),
  (123, 123, 'PH METRE', 1, 0, 0, NULL, 1),
  (124, 124, 'THREE CAVITY BEARINGS', 0, 0, 0, NULL, 0),
  (125, 125, 'PRESSURE CONTROL DEVICE', 1, 0, 1, 'BOSS', 0),
  (126, 126, 'BRAKE FLUID', 9, 0, 9, 'PAUL', 0),
  (127, 127, 'INJECTOR CLEANER', 7, 0, 5, NULL, 2),
  (128, 128, 'AC SPEED DRIVE', 2, 0, 0, NULL, 2),
  (129, 129, 'FUMIGATION CHEMICAL', 2, 0, 0, NULL, 2),
  (130, 130, 'AIR FILTER REGULATOR BIG', 1, 0, 0, NULL, 1),
  (131, 131, 'AIR FILTER REGULATOR BIG (2)', 2, 0, 0, NULL, 2),
  (132, 132, 'SPRAY PAINT', 3, 0, 0, NULL, 3),
  (133, 133, 'COPLINE 25MM', 1, 0, 0, NULL, 1),
  (134, 134, 'OIL FILTER COROLLA/DIANA', 7, 0, 2, 'PAUL', 5),
  (135, 135, 'OIL FILTER FORD', 9, 0, 0, NULL, 9),
  (136, 136, 'FUEL PUMP', 3, 0, 2, 'O/I', 1),
  (137, 137, 'GASKET SHELAC', 3, 0, 0, NULL, 3),
  (138, 138, 'PLUGS FOR BUS', 0, 0, 0, NULL, 0),
  (139, 139, 'PLUGS FOR DIANA/COROLLA', 16, 0, 0, NULL, 16),
  (140, 140, 'A AND B GUM', 7, 0, 4, 'PAUL', 3),
  (141, 141, 'BLACK GUM', 3, 0, 2, 'PAUL', 1),
  (142, 142, 'SUPER GLUE', 5, 0, 0, NULL, 5),
  (143, 143, 'DYNA GEAR SEAL', 4, 0, 0, NULL, 4),
  (144, 144, 'KEKE CHARGER', 2, 0, 0, NULL, 2),
  (145, 145, 'THREE CAVITY EXUST', 2, 0, 0, NULL, 2),
  (146, 146, 'MONOBLOCK HOLDER', 2, 0, 0, NULL, 2),
  (147, 147, 'GAS CYLINDER FOR AC', 3, 0, 0, NULL, 3),
  (148, 148, 'POLES FOR SOLAR', 20, 0, 0, NULL, 20),
  (149, 149, 'TINY HOSE', 1, 0, 0, NULL, 1),
  (150, 150, 'COMMUNICATION CABLE', 1, 0, 0, NULL, 1),
  (151, 151, 'ELECTRIC HOSE', 3, 0, 0, NULL, 3),
  (152, 152, 'GLOVES', 2, 0, 0, NULL, 2),
  (153, 153, 'GEARBOX FOR MONOBLOCK', 2, 0, 0, NULL, 2),
  (154, 154, 'TEFLON FOR GENERAL PURPOSE', 1, 0, 0, NULL, 1),
  (155, 155, 'ELEMENT SEMI AUTO SHRINK', 22, 0, 0, NULL, 22),
  (156, 156, 'ELEMENT AUTOMATIC SHRINK', 29, 0, 1, 'MURPHY', 28),
  (157, 157, 'BLOCK FOR SEMI AUTO SHRINK', 6, 0, 0, NULL, 6),
  (158, 158, 'BLADE FOR SEMI AUTO SHRINK', 7, 0, 0, NULL, 7),
  (159, 159, 'FILLING NOZLE FOR MONOBLOCK', 15, 0, 0, NULL, 15),
  (160, 160, 'AIR HOSE 6MM', 1, 0, 0, NULL, 1),
  (161, 161, 'AIR HOSE 8MM', 1, 0, 0, NULL, 1),
  (162, 162, 'AIR HOSE 10MM', 1, 0, 0, NULL, 1),
  (163, 163, 'AIR HOSE 12MM', 0, 1, 0, NULL, 1),
  (164, 164, 'ELEVATOR BELT', 3, 0, 0, NULL, 3),
  (165, 165, 'CABLE LUCK COMPRESSOR', 2, 0, 0, NULL, 2),
  (166, 166, 'ONE HP PUMP', 0, 0, 0, NULL, 0),
  (167, 167, 'SAN PAPER', 1, 0, 1, NULL, 0),
  (168, 168, 'FOUR CAVITY SLATE', 2, 0, 0, NULL, 2),
  (169, 169, 'FOUR CAVITY POINTER', 1, 0, 0, NULL, 1),
  (170, 170, 'FAN PLASTIC FOR COMPRESOR', 2, 0, 0, NULL, 2),
  (171, 171, 'GRASS CUTTING BLADE', 1, 0, 0, NULL, 1),
  (172, 172, 'SEMI AUTO THREADED RODE', 2, 0, 0, NULL, 2),
  (173, 173, 'SEWING MACHINE OIL', 1, 0, 0, NULL, 1),
  (174, 174, 'ZOOM 3F', 2, 0, 0, NULL, 2),
  (175, 175, 'MODEL CA 85', 2, 0, 0, NULL, 2),
  (176, 176, 'BOLT JOINT FOR FORD BUS', 2, 0, 0, NULL, 2),
  (177, 177, 'BASE AND ALPHABETS', 24, 0, 0, NULL, 24),
  (178, 178, 'TRIMMER LINE', 1, 0, 0, NULL, 1),
  (179, 179, 'PAINT BRUSH', 3, 0, 0, NULL, 3),
  (180, 180, 'FISHER', 1, 0, 0, NULL, 1),
  (181, 181, 'SWITH ONE POLE BIG', 1, 0, 0, NULL, 1),
  (182, 182, 'NONE RETURN VALVE FOR AIR HOSE', 1, 0, 0, NULL, 1),
  (183, 183, 'STEAM GENERATOR', 6, 0, 0, NULL, 6),
  (184, 184, 'SHRINK CUTTING MACHINE', 7, 0, 0, NULL, 7),
  (185, 185, 'NOZLE FOR JUG MACHINE', 1, 0, 1, 'MURPHY', 0),
  (186, 186, 'COIL SMALL SIZE', 10, 0, 0, NULL, 10),
  (187, 187, 'SWITCHES', 3, 0, 0, NULL, 3),
  (188, 188, 'FUSE', 7, 1, 0, NULL, 8),
  (189, 189, 'SENSOR FOR MONOBLOCK SHRINK', 1, 0, 1, 'MURPHY', 0),
  (190, 190, 'SENSOR NP AND NC', 3, 0, 0, NULL, 3),
  (191, 191, 'SENSOR FOR LABELLER', 6, 0, 0, NULL, 6),
  (192, 192, 'LABEL ROPE WIRE', 1, 0, 0, NULL, 1),
  (193, 193, 'REOSTART', 2, 0, 0, NULL, 2),
  (194, 194, 'NIPPLE STRAIGHT', 127, 0, 5, 'BOSS', 122),
  (195, 195, 'NIPPLE BEND', 94, 5, 0, NULL, 99),
  (196, 196, 'COPLINE 25MM (2)', 1, 0, 0, NULL, 1),
  (197, 197, 'GREESE', 1, 0, 0, NULL, 1),
  (198, 198, 'JESCO ATF NEW', 7, 0, 3, NULL, 4),
  (199, 199, 'PLASTIC PALLETS', 5, 0, 0, NULL, 5),
  (200, 200, 'BLOWING MACHINE LIGHT (AUTO)', 4, 5, 0, NULL, 9),
  (201, 201, 'BLOWING MACHINE LIGHT (MANUAL)', 18, 0, 2, 'BOSS', 16),
  (202, 202, 'PPR MACHINE', 3, 0, 1, 'MURPHY', 2),
  (203, 203, 'DRILLING MACHINES', 2, 0, 0, NULL, 2),
  (204, 204, 'DIZING MACHINE KIT', 1, 0, 0, NULL, 1),
  (205, 205, 'YANG ROPE', 2, 0, 0, NULL, 2),
  (206, 206, 'BELT', 18, 0, 3, 'PAUL', 15),
  (207, 207, 'SPRING', 2, 0, 0, NULL, 2),
  (208, 208, 'COMPRESSOR HEAD', 1, 0, 0, NULL, 1),
  (209, 209, 'BOHOLE SWITCH', 4, 0, 0, NULL, 4),
  (210, 210, 'FORK TOP', 52, 0, 0, NULL, 52),
  (211, 211, 'ELECTRIC MOTOR RECOILED', 8, 0, 1, 'BOSS', 7),
  (212, 212, 'WHEEL', 2, 0, 0, NULL, 2),
  (213, 213, 'CONVEYOR PLASTIC CHAIN', 1, 1, 0, NULL, 2),
  (214, 214, 'CONVEYOR MAT', 2, 0, 0, NULL, 2),
  (215, 215, 'BLOWING MACHINE HOSE', 6, 4, 2, 'BOSS', 8),
  (216, 216, 'THREADED FILTER JUMBO', 8, 0, 0, NULL, 8),
  (217, 217, 'FILTER CASING SMALL', 14, 0, 2, NULL, 12),
  (218, 218, 'THREADED FILTER IN CASE SMALL', 23, 0, 0, NULL, 23),
  (219, 219, 'THREADED FILTER WITHOUT CASE SMALL', 0, 0, 0, NULL, 0),
  (220, 220, 'CANDLE FILTER JUMBO SIZE', 9, 0, 4, 'QC', 5),
  (221, 221, 'CANDLE FILTER SMALL SIZE', 25, 0, 3, 'QC', 22),
  (222, 222, 'CABON FILTER JUMBO SIZE', 3, 0, 0, NULL, 3),
  (223, 223, 'CABON FILTER SMALL SIZE', 15, 0, 1, 'QC', 14),
  (224, 224, 'ABSOLUTE FILTER', 19, 0, 2, 'QC', 17),
  (225, 225, 'MEMBRANE 40/40', 4, 0, 0, NULL, 4),
  (226, 226, 'MEMBRANE 40/80', 1, 0, 0, NULL, 1),
  (227, 227, 'EMPTY DRUM', 1, 0, 0, NULL, 1),
  (228, 228, 'COSTIC SODA', 8, 0, 0, NULL, 8),
  (229, 229, 'CITRIC ACID', 1, 0, 1, 'QC', 0),
  (230, 230, 'RASIN', 23, 0, 0, NULL, 23),
  (231, 231, 'UNION', 12, 0, 1, 'MURPHY', 11),
  (232, 232, 'ELBOW', 138, 0, 1, 'MURPHY', 137),
  (233, 233, 'TEE', 97, 0, 0, NULL, 97),
  (234, 234, 'SOCKET', 29, 0, 1, NULL, 28),
  (235, 235, 'BOLGAGE', 42, 0, 0, NULL, 42),
  (236, 236, 'PUMPS RECOILED', 4, 8, 0, NULL, 12),
  (237, 237, 'SUMO PUMP 2HP', 1, 0, 0, NULL, 1),
  (238, 236, 'TYRES FOR VEHICLE', 3, 0, 0, NULL, 3),
  (239, 237, 'WATER SAVER', 3, 0, 0, NULL, 3),
  (240, 238, 'ELECTRIC PANEL', 3, 0, 0, NULL, 3),
  (241, 239, 'WASH HAND BASIN', 2, 0, 0, NULL, 2),
  (242, 240, 'SHOWER PIPE', 2, 0, 0, NULL, 2),
  (243, 241, 'SOLAR LIGHT', 2, 0, 0, NULL, 2),
  (244, 242, 'BULBS 15WATTS', 14, 0, 5, 'PD', 9),
  (245, 243, 'ONE GANG SWITCH 20A', 4, 0, 2, 'MURPHY', 2),
  (246, 244, 'ONE GANG SWITCH', 3, 0, 0, NULL, 3),
  (247, 245, 'TWO GANG SWITCH', 11, 0, 0, NULL, 11),
  (248, 246, 'THREE GANG SWITCH', 3, 0, 0, NULL, 3),
  (249, 247, 'ONE GANG SOCKET', 2, 0, 0, NULL, 2),
  (250, 248, 'TWO GANG SOCKET', 3, 0, 2, 'PM', 1),
  (251, 249, 'LED CEILING LIGHT', 3, 0, 0, NULL, 3),
  (252, 250, 'LAMP HOLDERS', 16, 0, 1, 'MURPHY', 15),
  (253, 251, 'ELECTRIC CASING STAINLESS', 10, 0, 0, NULL, 10),
  (254, 252, 'ELECTRIC CASING PLASTIC', 0, 0, 0, NULL, 0),
  (255, 253, 'SEMI AUTO ELEMENT FOR SHRINK', 46, 0, 0, NULL, 46),
  (256, 254, 'AUTOMATIC ELEMENT FOR SHRINK', 47, 0, 1, 'MIKE', 46),
  (257, 255, 'SELICON RUBBER FOR LABELLER', 20, 0, 0, NULL, 20),
  (258, 256, 'COMPLETE CEILING JAW', 10, 0, 0, NULL, 10),
  (259, 257, 'OZONE GENERATOR', 2, 0, 0, NULL, 2),
  (260, 258, 'COOLING FAN', 9, 0, 0, NULL, 9),
  (261, 259, 'ELECTRIC MOTOR', 1, 0, 0, NULL, 1),
  (262, 260, 'MAIN MOTOR FOR LABELLER', 1, 0, 0, NULL, 1),
  (263, 261, 'DESKTOP', 1, 0, 0, NULL, 1),
  (264, 262, '75CL AUTOMATIC LABELLING PARTS', 1, 0, 0, NULL, 1),
  (265, 263, 'CONC ACID', 1, 0, 0, NULL, 1),
  (266, 264, 'TOYIN CHANGE', 1, 0, 0, NULL, 1),
  (267, 265, 'TONEL', 2, 0, 0, NULL, 2),
  (268, 266, '150AMS CAT GEN BATTERY', 0, 0, 0, NULL, 0),
  (269, 267, 'VERTICAL PUMP', 1, 0, 0, NULL, 1),
  (270, 268, 'WOODING PANEL FOR JUG', 1, 0, 0, NULL, 1),
  (271, 269, 'VICE', 1, 0, 0, NULL, 1),
  (272, 268, 'WELDING MACHINE', 1, 0, 0, NULL, 1),
  (273, 269, 'CUTTING MACHINE BIG', 1, 0, 0, NULL, 1),
  (274, 270, 'CUTTING MACHINE BIG (2)', 1, 0, 0, NULL, 1),
  (275, 271, 'GREESE MACHINE', 1, 0, 0, NULL, 1),
  (276, 272, 'FUMIGATION GADGET', 1, 0, 0, NULL, 1),
  (277, 273, 'PULLEY BIG SIZE', 1, 0, 0, NULL, 1),
  (278, 274, 'PULLEY SMALL SIZE', 1, 0, 0, NULL, 1),
  (279, 275, 'CCTV CABLE', 1, 0, 0, NULL, 1),
  (280, 276, 'HIGH SPEED CABLE', 0, 0, 0, NULL, 0),
  (281, 277, 'COMPUTER CABLE', 1, 0, 0, NULL, 1),
  (282, 278, 'SPLITER', 0, 0, 0, NULL, 0),
  (283, 279, 'EXTENDER', 0, 0, 0, NULL, 0),
  (284, 280, 'POWER SUPPLY', 1, 0, 0, NULL, 1),
  (285, 281, 'VIEWTECH HIGH QUALITY CABLE', 0, 0, 0, NULL, 0),
  (286, 282, 'CCTV CONNECTOR BIG MOUTH', 0, 0, 0, NULL, 0),
  (287, 283, 'CCTV CONNECTOR SMALL MOUTH', 0, 0, 0, NULL, 0),
  (288, 284, 'TURBO FOR CCTV', 0, 0, 0, NULL, 0),
  (289, 285, 'LOW PRESSURE COMPRESOR OLD', 4, 0, 0, NULL, 4),
  (290, 286, 'COMPRESOR CYLINDERS', 5, 0, 0, NULL, 5),
  (291, 287, 'BLOWING MACHINE', 1, 0, 0, NULL, 1),
  (292, 288, 'HOLDING TANKS OLD', 4, 0, 0, NULL, 4),
  (293, 289, 'MONOBLOCKS', 4, 0, 0, NULL, 4),
  (294, 290, 'NYLON MACHINE', 1, 0, 0, NULL, 1),
  (295, 291, 'GEN PARTS 600KVA CATERPILLER', 0, 0, 0, NULL, 0),
  (296, 292, 'CUP WATER MACHINE', 1, 0, 0, NULL, 1),
  (297, 293, 'ALLUMINIUN ZINC', 1, 0, 0, NULL, 1),
  (298, 294, 'PAINT BUCKETS EMPTY', 60, 0, 0, NULL, 60),
  (299, 295, 'HOLDING TANK STAINLESS SHEETS', 8, 0, 0, NULL, 8),
  (300, 296, 'SCRUBING HARD BRUSH', 15, 0, 0, NULL, 15),
  (301, 297, 'SCALF FOLD', 1, 0, 0, NULL, 1);
  UPDATE _sheet SET k = lower(regexp_replace(name, '[^a-zA-Z0-9]', '', 'g'));

  IF EXISTS (SELECT 1 FROM _sheet WHERE o + n - x <> c OR o < 0 OR n < 0 OR x < 0) THEN
    RAISE EXCEPTION 'Sheet rows do not tally -- nothing loaded';
  END IF;

  -- 1. find by name (one part only)
  UPDATE _sheet s SET part = m.id
    FROM (SELECT lower(regexp_replace(p.name, '[^a-zA-Z0-9]', '', 'g')) AS k, min(p.id::text)::uuid AS id, count(*) AS cnt
            FROM maintenance_parts p WHERE p.factory_id = v_factory GROUP BY 1) m
   WHERE m.k = s.k AND m.cnt = 1;

  -- 2. else by Part # = S/N, when the S/N is single on the sheet and that part's name is not on the sheet
  UPDATE _sheet s SET part = m.id
    FROM (SELECT NULLIF(regexp_replace(COALESCE(p.part_number, ''), '[^0-9]', '', 'g'), '')::int AS sn,
                 min(p.id::text)::uuid AS id, count(*) AS cnt
            FROM maintenance_parts p
           WHERE p.factory_id = v_factory
             AND lower(regexp_replace(p.name, '[^a-zA-Z0-9]', '', 'g')) NOT IN (SELECT k FROM _sheet)
           GROUP BY 1) m
   WHERE s.part IS NULL AND m.sn = s.sn AND m.cnt = 1
     AND (SELECT count(*) FROM _sheet z WHERE z.sn = s.sn) = 1
     AND NOT EXISTS (SELECT 1 FROM _sheet z WHERE z.part = m.id);

  FOR r IN SELECT * FROM _sheet ORDER BY line LOOP
    v_part := r.part;
    IF v_part IS NOT NULL THEN
      IF EXISTS (SELECT 1 FROM maintenance_stock_movements WHERE part_id = v_part AND reference = v_ref) THEN
        INSERT INTO _parts_report VALUES (r.line, r.sn, r.name, 'already loaded -- left as is');
        CONTINUE;
      END IF;
      IF EXISTS (SELECT 1 FROM maintenance_stock_movements WHERE part_id = v_part AND movement_type <> 'opening') THEN
        SELECT quantity_on_hand INTO v_hand FROM maintenance_parts WHERE id = v_part;
        INSERT INTO _parts_report VALUES (r.line, r.sn, r.name,
          'NOT loaded: already has receipts/issues in Parts Inventory, stock ' || trim_scale(v_hand));
        CONTINUE;
      END IF;
      DELETE FROM maintenance_stock_movements WHERE part_id = v_part;
      UPDATE maintenance_parts
         SET quantity_on_hand = 0, is_active = true,
             part_number = COALESCE(NULLIF(btrim(part_number), ''), lpad(r.sn::text, 3, '0')),
             updated_at = now()
       WHERE id = v_part;
    ELSE
      INSERT INTO maintenance_parts(factory_id, name, part_number, category, unit)
      VALUES (v_factory, r.name, lpad(r.sn::text, 3, '0'), 'other', 'pcs')
      RETURNING id INTO v_part;
      UPDATE _sheet SET part = v_part WHERE line = r.line;
    END IF;

    IF r.o > 0 THEN
      PERFORM public._maintenance_move(v_part, 'opening', r.o, NULL, '2026-11-01', NULL, v_ref,
                                       'Opening stock, November 2026 spare parts sheet', NULL, NULL, NULL);
    END IF;
    IF r.n > 0 THEN
      PERFORM public._maintenance_move(v_part, 'received', r.n, NULL, '2026-11-30', NULL, v_ref,
                                       'New stock, November 2026 spare parts sheet', NULL, NULL, NULL);
    END IF;
    IF r.x > 0 THEN
      PERFORM public._maintenance_move(v_part, 'issued', -r.x, NULL, '2026-11-30', r.who, v_ref,
                                       'Qty out, November 2026 spare parts sheet', NULL, NULL, NULL);
    END IF;
    INSERT INTO _parts_report VALUES (r.line, r.sn, r.name,
      format('%s: opening %s, new %s, total %s, out %s%s, closing %s',
             CASE WHEN r.part IS NULL THEN 'added' ELSE 'reset to sheet' END,
             trim_scale(r.o), trim_scale(r.n), trim_scale(r.o + r.n), trim_scale(r.x),
             COALESCE(' to ' || r.who, ''), trim_scale(r.c)));
  END LOOP;

  -- parts in Lugbe Parts Inventory that are not on the sheet
  INSERT INTO _parts_report
  SELECT 9000, NULL, p.name, 'not on the sheet -- left as is, stock ' || trim_scale(p.quantity_on_hand)
    FROM maintenance_parts p
   WHERE p.factory_id = v_factory AND p.id NOT IN (SELECT part FROM _sheet WHERE part IS NOT NULL)
     AND NOT EXISTS (SELECT 1 FROM maintenance_stock_movements m WHERE m.part_id = p.id AND m.reference = v_ref);

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (NULL, v_factory, 'load_spare_parts_sheet', 'maintenance_parts', v_ref,
          jsonb_build_object('rows', (SELECT count(*) FROM _sheet),
                             'opening', (SELECT sum(o) FROM _sheet), 'new', (SELECT sum(n) FROM _sheet),
                             'out', (SELECT sum(x) FROM _sheet), 'closing', (SELECT sum(c) FROM _sheet)));
END $$;

SELECT line, sn AS "S/N", description, result FROM _parts_report ORDER BY line;
