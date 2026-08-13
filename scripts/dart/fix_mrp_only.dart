// fix_mrp_only.dart — Updates MRPs using old CSV naming convention with correct catalog prices
// Run: dart run fix_mrp_only.dart admin@test.com password123
import 'dart:io';
import 'package:supabase/supabase.dart';

const supabaseUrl = 'https://rhyayyhodpsrzmqnlhvi.supabase.co';
const supabaseKey =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJoeWF5eWhvZHBzcnptcW5saHZpIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODYwNzU4MjQsImV4cCI6MjEwMTY1MTgyNH0.dSTGFCon2IHkvX-0kjumI3z5Dp_DT9GAlNwKFYrXb8c';

// ── CORRECTED MRPs from catalog (series → variant → correct MRP) ──────────
// Format: 'SeriesName|Variant Name (size)' → correctMRP
// Series names match what's already in the Supabase DB (from old CSV)
const correctMrps = <String, double>{
  // ── Cistern Tank ──────────────────────────────────────────────────────
  'PRO+|Single & Dual Flush Cistern Tank (8 L)': 1270,
  'SWIFT|Single & Dual Flush Cistern Tank (10 L)': 1410,
  'CENTRA|Single & Dual Flush Cistern Tank (10 L)': 1410,
  'SILK|Single & Dual Flush Cistern Tank (10 L)': 1360,
  'PRO|Single & Dual Flush Cistern Tank (10 L)': 1350,
  'SMART|Single & Dual Flush Cistern Tank (9 L)': 1601,
  'CHIC|Single & Dual Flush Cistern Tank (4/8 L)': 2025,

  // ── Toilet Seat Cover ─────────────────────────────────────────────────
  'Silk|Toilet Seat Cover': 580,
  'Smart|Toilet Seat Cover': 710,
  'Pro (Without Jet)|Toilet Seat Cover': 810,
  'Pro (With Jet)|Toilet Seat Cover': 910,
  'Hush|Soft Close Toilet Seat Cover': 1050,

  // ── Chic Dual (20mm) ──────────────────────────────────────────────────
  'Chic Dual|Angle Cock': 380,
  'Chic Dual|Bib Cock 90°': 468,
  'Chic Dual|Nozzle Cock': 504,
  'Chic Dual|Long Bib Cock 90°': 560,
  'Chic Dual|Pillar Cock 90°': 638,
  'Chic Dual|2 Way Angle Cock': 820,
  'Chic Dual|2 Way Bib Cock': 900,
  'Chic Dual|Sink Cock (W/M)': 919,
  'Chic Dual|Swan Neck (T/M)': 955,
  'Chic Dual|Basin Mixer': 1912,
  'Chic Dual|Wall Mixer with L-Bend': 2388,
  'Chic Dual|Wall Mixer Non-Telephonic': 1788,
  'Chic Dual|Sink Mixer': 1888,

  // ── Chic (20mm) ───────────────────────────────────────────────────────
  'Chic|Angle Cock': 380,
  'Chic|Bib Cock 90°': 468,
  'Chic|Nozzle Cock': 504,
  'Chic|Long Bib Cock 90°': 560,
  'Chic|Pillar Cock 90°': 638,
  'Chic|2 Way Angle Cock': 820,
  'Chic|2 Way Bib Cock': 900,
  'Chic|Sink Cock (W/M)': 919,
  'Chic|Swan Neck (T/M)': 955,
  'Chic|Basin Mixer': 1912,
  'Chic|Wall Mixer with L-Bend': 2388,
  'Chic|Wall Mixer Non-Telephonic': 1788,
  'Chic|Sink Mixer': 1925,

  // ── Pro (15mm) ────────────────────────────────────────────────────────
  'Pro|Angle Cock': 250,
  'Pro|Stop Cock (F)': 256,
  'Pro|Stop Cock (M)': 256,
  'Pro|Bib Cock': 250,
  'Pro|Nozzle Cock': 288,
  'Pro|Long Body Bib Cock': 325,
  'Pro|Pillar Cock': 363,
  'Pro|2 Way Angle Cock': 538,
  'Pro|2 Way Bib Cock': 575,
  'Pro|Mini Sink Cock (W/M)': 694,
  'Pro|Mini Swan Neck (T/M)': 700,
  'Pro|Sink Cock (W/M)': 755,
  'Pro|Swan Neck (T/M)': 769,
  'Pro|Sink Mixer': 1400,
  'Pro|Wall Mixer with L-Bend': 1813,

  // ── Smart Dual (15mm) ─────────────────────────────────────────────────
  'Smart Dual|Angle Cock': 250,
  'Smart Dual|Bib Cock': 257,
  'Smart Dual|Nozzle Cock': 294,
  'Smart Dual|Long Body Bib Cock': 289,
  'Smart Dual|Pillar Cock': 330,
  'Smart Dual|2 Way Angle Cock': 538,
  'Smart Dual|2 Way Bib Cock': 575,
  'Smart Dual|Mini Sink Cock (W/M)': 583,
  'Smart Dual|Mini Swan Neck (T/M)': 616,
  'Smart Dual|Sink Cock (W/M)': 600,
  'Smart Dual|Swan Neck (T/M)': 610,
  'Smart Dual|Wall Mixer Non-Telephonic': 1363,
  'Smart Dual|Sink Mixer': 1438,
  'Smart Dual|Basin Mixer': 1713,
  'Smart Dual|Wall Mixer with L-Bend': 1720,

  // ── Smart (15mm) ──────────────────────────────────────────────────────
  'Smart|Angle Cock': 250,
  'Smart|Bib Cock': 254,
  'Smart|Nozzle Cock': 294,
  'Smart|Long Body Bib Cock': 299,
  'Smart|Pillar Cock': 330,
  'Smart|2 Way Angle Cock': 538,  // was 530 in old CSV - corrected
  'Smart|2 Way Bib Cock': 575,
  'Smart|Mini Sink Cock (W/M)': 583,
  'Smart|Mini Swan Neck (T/M)': 616,
  'Smart|Sink Cock (W/M)': 600,
  'Smart|Swan Neck (T/M)': 610,
  'Smart|Wall Mixer Non-Telephonic': 1363,
  'Smart|Sink Mixer': 1438,
  'Smart|Basin Mixer': 1713,
  'Smart|Wall Mixer with L-Bend': 1720,

  // ── Silk (15mm) ───────────────────────────────────────────────────────
  'Silk|Angle Cock': 238,
  'Silk|Bib Cock': 226,
  'Silk|Nozzle Cock': 263,
  'Silk|Long Body Bib Cock': 258,
  'Silk|Pillar Cock': 308,
  'Silk|2 Way Angle Cock': 500,
  'Silk|2 Way Bib Cock': 525,
  'Silk|Mini Sink Cock (W/M)': 562,
  'Silk|Mini Swan Neck (T/M)': 600,
  'Silk|Sink Cock (W/M)': 585,
  'Silk|Swan Neck (T/M)': 600,
  'Silk|Wall Mixer Non-Telephonic': 1338,
  'Silk|Sink Mixer': 1388,
  'Silk|Basin Mixer': 1644,
  'Silk|Wall Mixer with L-Bend': 1661,

  // ── Sonic (15mm) — MAJOR CORRECTIONS ─────────────────────────────────
  'Sonic|Angle Cock': 325,        // was 250
  'Sonic|Bib Cock': 320,          // was 254
  'Sonic|Nozzle Cock': 340,       // was 294
  'Sonic|Long Body Bib Cock': 360, // was 299
  'Sonic|Pillar Cock': 520,       // was 330
  'Sonic|Washing Machine Cock': 340,
  'Sonic|2 Way Angle Cock': 600,  // was 530
  'Sonic|2 Way Bib Cock': 625,    // was 575
  'Sonic|Sink Cock (W/M)': 740,   // was 600
  'Sonic|Swan Neck (T/M)': 760,   // was 610
  'Sonic|Wall Mixer Non-Telephonic': 1770, // was 1363
  'Sonic|Sink Mixer': 1770,       // was 1438
  'Sonic|Center Hole Mixer': 1940,
  'Sonic|Wall Mixer with L-Bend': 2100,   // was 1720

  // ── Eco (PP, 15mm) — MAJOR CORRECTIONS ───────────────────────────────
  'Eco|Angle Cock': 128,          // was 152
  'Eco|Bib Cock': 128,            // was 152
  'Eco|Nozzle Cock': 140,         // was 165
  'Eco|Long Body Bib Cock': 156,  // was 180
  'Eco|Pillar Cock': 190,         // was 220
  'Eco|Washing Machine Cock': 140,
  'Eco|2 Way Angle Cock': 415,    // was 165 (very wrong!)
  'Eco|2 Way Bib Cock': 435,
  'Eco|Sink Cock (W/M)': 415,     // was 435
  'Eco|Swan Neck (T/M)': 435,     // was 455

  // ── Renova (PP, 15mm) — CORRECTIONS ──────────────────────────────────
  'Renova|Angle Cock': 338,       // was 240
  'Renova|Bib Cock': 338,         // was 255
  'Renova|Bib Cock Foam Flow': 380, // was 275
  'Renova|Long Body Bib Cock': 376, // was 305
  'Renova|Long Body Foam Flow': 376,
  'Renova|Pillar Cock': 568,      // was 305
  'Renova|Washing Machine Cock': 380,
  'Renova|2 Way Angle Cock': 662, // was 330
  'Renova|2 Way Bib Cock': 684,   // was 495
  'Renova|Sink Cock (W/M)': 811,  // was 255 (very wrong!)
  'Renova|Swan Neck (T/M)': 834,  // was 655
  'Renova|Wall Mixer Non-Telephonic': 1928,
  'Renova|Sink Mixer': 1928,      // was 1460
  'Renova|Center Hole Mixer': 2200,
  'Renova|Wall Mixer with L-Bend': 2292, // was 1575

  // ── Aqua (PP, 15mm) — CORRECTIONS ────────────────────────────────────
  'Aqua|Angle Cock': 240,
  'Aqua|Bib Cock': 255,
  'Aqua|Bib Cock Foam Flow': 275,
  'Aqua|Long Body Bib Cock': 305,
  'Aqua|Long Body Foam Flow': 320,
  'Aqua|Pillar Cock': 375,        // was 305
  'Aqua|Washing Machine Tap': 330,
  'Aqua|2 Way Angle Cock': 425,   // was 330
  'Aqua|2 Way Bib Cock': 495,
  'Aqua|Sink Cock (W/M)': 655,    // was 255 (very wrong!)
  'Aqua|Swan Neck (T/M)': 655,
  'Aqua|Sink Mixer': 1460,
  'Aqua|Wall Mixer with L-Bend': 1575,
  'Aqua|Centre Hole Mixer': 2060, // was "Basin Mixer" in old CSV

  // ── Rhino (PP, 15mm) — CORRECTIONS ───────────────────────────────────
  'Rhino|Angle Cock': 190,        // was 250
  'Rhino|Bib Cock': 200,          // was 265
  'Rhino|Bib Cock Nozzel Body': 220,
  'Rhino|Long Body Bib Cock': 230, // was 340 (old had 340, catalog says 230)
  'Rhino|Pillar Cock': 310,       // was 370
  'Rhino|Washing Machine Cock': 220,
  'Rhino|2 Way Angle Cock': 520,  // was 550
  'Rhino|2 Way Bib Cock': 540,    // was 590
  'Rhino|Sink Cock (W/M)': 520,   // was 610
  'Rhino|Swan Neck (T/M)': 540,   // was 625

  // ── Casa (15mm) ───────────────────────────────────────────────────────
  'Casa|Angle Cock': 350,
  'Casa|Bib Cock': 380,
  'Casa|Long Bib Cock': 410,
  'Casa|Pillar Cock': 630,

  // ── Tee (15mm) ────────────────────────────────────────────────────────
  'Tee|Bib Cock': 210,
  'Tee|Angle Cock': 210,
  'Tee|Long Bib Cock': 242,

  // ── Sony Series ───────────────────────────────────────────────────────
  'Sony|Sony Tap': 97,
  'Sony|Sink Cock Brass with Flexible Spout': 3650,
  'Sony|Swan Neck Brass with Flexible Spout': 3650,

  // ── Maria ─────────────────────────────────────────────────────────────
  'Maria|Maria Single Lever Basin Mixer Tall Body': 1900,

  // ── Showers ───────────────────────────────────────────────────────────
  'Showers|Skymist (with arm & flange) (6x8)': 743,
  'Showers|Theo (with arm & flange) (5x9)': 473,
  'Showers|Leo (with arm & flange) (3x9)': 360,
  'Showers|Juno (with arm & flange) (4x5)': 462,
  'Showers|Calvin (6 in)': 1404,
  'Showers|Calvin (4 in)': 925,
  'Showers|Delta': 900,
  'Showers|Donna': 910,
  'Showers|Creta Multiflow': 552,
  'Showers|Stella (80 mm)': 790,
  'Showers|Stella (125 mm)': 920,
  'Showers|Luca (6 in)': 640,
  'Showers|Luca (4 in)': 515,
  'Showers|Eric PTMT Hand Shower with Tube & Hook (1.5 m)': 640,
  'Showers|Eric PTMT Hand Shower with Tube & Hook (1 m)': 530,
  'Showers|Chrome Hand Shower': 1168,

  // ── Health Faucet ─────────────────────────────────────────────────────
  'Health Faucet|Alpha Health Faucet Gun': 225,
  'Health Faucet|Alpha (with hook & 1m pipe)': 490,
  'Health Faucet|Velto Health Faucet Gun': 270,
  'Health Faucet|Velto Health (with hook & 1m pipe)': 495,
  'Health Faucet|Emris (with hook & 1m pipe)': 495,
  'Health Faucet|Emris (with 1.5m chain & hook)': 550,
  'Health Faucet|Pablo': 590,
  'Health Faucet|Silk White': 702,
  'Health Faucet|Silk Black': 1050,
  'Health Faucet|Casper': 950,
  'Health Faucet|Luna': 964,
  'Health Faucet|Nova': 1100,

  // ── Bath Accessories ──────────────────────────────────────────────────
  'Bath Accessories|Corner Cabinet': 1990,
  'Bath Accessories|Cabinet Mirror (450x350x120 mm)': 3699,
  'Bath Accessories|Single Soap Dish Square': 145,
  'Bath Accessories|PTMT Tumbler Holder': 282,
  'Bath Accessories|Double Soap Dish Square': 165,
  'Bath Accessories|Single Shelf 18 (18 in)': 282,
  'Bath Accessories|Corner Shelf 3 Piece': 687,
  'Bath Accessories|Towel Ring Round/Square': 155,
  'Bath Accessories|Towel Rod 24 (24 in)': 226,
  'Bath Accessories|Soap Dispenser': 865,  // was 665, corrected
  'Bath Accessories|Extension Nipple (25 mm)': 19,
  'Bath Accessories|Extension Nipple (40 mm)': 22,
  'Bath Accessories|Extension Nipple (55 mm)': 25,
  'Bath Accessories|Washing Machine Inlet Pipe (1.5 m)': 368,
  'Bath Accessories|Washing Machine Inlet Pipe (2 m)': 402,
  'Bath Accessories|Washing Machine Inlet Pipe (3 m)': 493,
  'Bath Accessories|Washing Machine Inlet Pipe (4 m)': 575,
  'Bath Accessories|Washing Machine Outlet Pipe (1.5 m)': 170,
  'Bath Accessories|Washing Machine Outlet Pipe (3 m)': 225,
  'Bath Accessories|SS Braided Hose 18 (18 in)': 202,
  'Bath Accessories|SS Braided Hose 24 (24 in)': 225,
  'Bath Accessories|SS Chain Shower Hose + Brass Nuts 1-1.2 m (1.2 m)': 412,
  'Bath Accessories|SS Chain Shower Hose + Brass Nuts 1.5-1.7 m (1.7 m)': 520,
  'Bath Accessories|Kitchen Sink Coupling Round': 244,
  'Bath Accessories|Sink Coupling Square': 488,
  'Bath Accessories|PTMT Round Grating (102 mm)': 84,
  'Bath Accessories|PTMT Round Grating (127 mm)': 93,
  'Bath Accessories|PTMT Round Grating (152 mm)': 167,
  'Bath Accessories|PTMT Square Grating (102 mm)': 84,
  'Bath Accessories|PTMT Square Grating (127 mm)': 93,
  'Bath Accessories|PTMT Square Grating (152 mm)': 167,
  'Bath Accessories|PTMT Square Cockroach Grating (152 mm)': 335,
  'Bath Accessories|Jet Spray SS American (1.5 m)': 690,
  'Bath Accessories|Jet Spray SS American (1 m)': 600,
  'Bath Accessories|Jet Spray SS Multi (1.5 m)': 640,
  'Bath Accessories|Jet Spray SS Multi (1 m)': 570,
  'Bath Accessories|Jet Spray SS Butterfly (1.5 m)': 650,
  'Bath Accessories|Jet Spray SS Butterfly (1 m)': 620,
  'Bath Accessories|PTMT Jet Spray': 338,
  'Bath Accessories|Long Bend Plain': 170,
  'Bath Accessories|Long Bend with Adaptor': 210,
  'Bath Accessories|Detachable Long Bend': 231,
  'Bath Accessories|Foot Valve (25 mm)': 100,
  'Bath Accessories|Bottle Trap': 549,
  'Bath Accessories|Connecting Hose with Key (450 mm)': 108,
  'Bath Accessories|Connecting Hose with Key (600 mm)': 124,
  'Bath Accessories|Connecting Hose with Key (750 mm)': 146,
  'Bath Accessories|Connecting Hose with Key (900 mm)': 174,
  'Bath Accessories|Connecting Hose with Key (1200 mm)': 220,
  'Bath Accessories|Connecting Hose with Key (1500 mm)': 271,
  'Bath Accessories|Connecting Hose (450 mm)': 91,
  'Bath Accessories|Connecting Hose (600 mm)': 107,
  'Bath Accessories|Connecting Hose (750 mm)': 133,
  'Bath Accessories|Connecting Hose (900 mm)': 159,
  'Bath Accessories|Connecting Hose (1200 mm)': 195,
  'Bath Accessories|Connecting Hose (1500 mm)': 225,
  'Bath Accessories|PVC Waste Pipe': 226,
  'Bath Accessories|Collapsible Pipe': 100,
  'Bath Accessories|PTMT Ball Cock Body (15 mm)': 390,
  'Bath Accessories|PTMT Ball Cock Body (20 mm)': 485,
  'Bath Accessories|PTMT Ball Cock Body (25 mm)': 840,
  'Bath Accessories|PTFE Thread Seal Tape (12 mm x 5 m)': 19,
  'Bath Accessories|PTFE Thread Seal Tape (12 mm x 10 m)': 28,
  'Bath Accessories|PTMT Push Cock': 194,

  // ── Waste Couplings ───────────────────────────────────────────────────
  'Waste Couplings|PTMT Full Thread Waste Coupling': 105,
  'Waste Couplings|Vectus Premium Waste Coupling': 175,

  // ── Concealed Valve ───────────────────────────────────────────────────
  'Concealed Valve|Valve Presto': 485,
  'Concealed Valve|Valve Rhino': 485,
  'Concealed Valve|Valve Renova': 515,
  'Concealed Valve|Valve Smart': 515,
  'Concealed Valve|Valve Pro': 525,
  'Concealed Valve|Valve Wave': 545,
  'Concealed Valve|Valve Silk': 485,

  // ── Spare Parts ───────────────────────────────────────────────────────
  'Spare Parts|Cistern Fitting Set': 649,
  'Spare Parts|Single Flush Syphone': 281,
  'Spare Parts|Single Flush Ballcock': 303,
  'Spare Parts|Cistern Handle Assembly': 108,
  'Spare Parts|Long Ballcock': 238,

  // ── Tank Filter ───────────────────────────────────────────────────────
  'Tank Filter|Y Screen Filter (3/4 in (20 mm))': 670,
  'Tank Filter|Y Screen Filter (1 in (25 mm))': 670,
  'Tank Filter|Y Screen Filter (1-1/4 in (32 mm))': 2050,
  'Tank Filter|Y Screen Filter (1-1/2 in (40 mm))': 2050,

  // ── Kitchen Sink Silk ─────────────────────────────────────────────────
  'Kitchen Sink Silk|Silk Single Bowl Kitchen Sink (18x16x9)': 3100,
  'Kitchen Sink Silk|Silk Single Bowl Kitchen Sink (24x18x9)': 3900,
  'Kitchen Sink Silk|Silk Single Bowl Kitchen Sink with Drain Board (37x18x8)': 5300,
  'Kitchen Sink Silk|Silk Single Bowl Kitchen Sink with Drain Board (45x20x8)': 6600,
  'Kitchen Sink Silk|Silk Double Bowl Kitchen Sink (37x18x9)': 7300,
  'Kitchen Sink Silk|Silk Double Bowl Kitchen Sink (45x20x10)': 8600,

  // ── Kitchen Sink Chic ─────────────────────────────────────────────────
  'Kitchen Sink Chic|Chic Single Bowl Tap Hole Kitchen Sink Handmade (24x18x10)': 5620,
  'Kitchen Sink Chic|Chic Double Bowl Tap Hole Kitchen Sink Handmade (37x18x10)': 10500,
  'Kitchen Sink Chic|Chic Double Bowl Tap Hole Kitchen Sink Handmade (45x20x10)': 10850,
  'Kitchen Sink Chic|Chic Single Bowl Handmade Kitchen Sink (24x18x10)': 5525,
  'Kitchen Sink Chic|Chic Double Bowl Kitchen Sink Handmade (37x18x10)': 10395,
  'Kitchen Sink Chic|Chic Double Bowl Kitchen Sink Handmade (45x20x10)': 10810,
};

void main(List<String> args) async {
  if (args.length < 2) {
    print('Usage: dart run fix_mrp_only.dart <admin_email> <admin_password>');
    exit(1);
  }

  final supabase = SupabaseClient(supabaseUrl, supabaseKey);

  try {
    await supabase.auth.signInWithPassword(email: args[0], password: args[1]);
    print('Login successful!');

    // Get Vectus brand
    final brand = await supabase
        .from('brands').select('id').eq('name', 'Vectus').single();
    final brandId = brand['id'] as String;

    // Load all series for Vectus
    final allSeries = await supabase
        .from('series').select('id, name').eq('brand_id', brandId);
    final seriesMap = <String, String>{};
    for (final s in allSeries) {
      seriesMap[s['name'] as String] = s['id'] as String;
    }
    print('Found ${seriesMap.length} series in DB');

    // Load all variants
    final seriesIds = seriesMap.values.toList();
    final allVariants = await supabase
        .from('variants')
        .select('id, name, series_id, mrp')
        .inFilter('series_id', seriesIds);

    final seriesNameById = {for (final s in allSeries) s['id'] as String: s['name'] as String};

    // Build lookup: 'SeriesName|VariantName' → variantRecord
    final variantLookup = <String, Map<String, dynamic>>{};
    for (final v in allVariants) {
      final seriesName = seriesNameById[v['series_id'] as String] ?? '';
      final key = '$seriesName|${(v['name'] as String).trim()}';
      variantLookup[key] = Map<String, dynamic>.from(v);
    }
    print('Loaded ${variantLookup.length} variants');

    int updated = 0;
    int alreadyCorrect = 0;
    int notFound = 0;

    for (final entry in correctMrps.entries) {
      final key = entry.key;
      final newMrp = entry.value;

      final v = variantLookup[key];
      if (v == null) {
        // Try without size in parentheses (fallback)
        print('  ⚠ Not found: "$key"');
        notFound++;
        continue;
      }

      final currentMrp = (v['mrp'] as num).toDouble();
      if (currentMrp == newMrp) {
        alreadyCorrect++;
        continue;
      }

      await supabase
          .from('variants')
          .update({'mrp': newMrp})
          .eq('id', v['id'] as String);
      print('  ✓ ${key.split('|').last}: ₹$currentMrp → ₹$newMrp');
      updated++;
    }

    print('\n══════════════════════════════════════════════════');
    print('✅ Done!');
    print('   MRPs updated    : $updated');
    print('   Already correct : $alreadyCorrect');
    print('   Not found       : $notFound');
    print('══════════════════════════════════════════════════');
  } catch (e, st) {
    print('Error: $e\n$st');
  } finally {
    supabase.dispose();
    exit(0);
  }
}
