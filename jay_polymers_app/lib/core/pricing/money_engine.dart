import '../../shared/models/models.dart';

/// Fixed-precision integer-paise line quote matching PostgreSQL `compute_order_quote_internal`.
class MoneyQuoteLine {
  final String variantId;
  final int qty;
  final double mrp;
  final double stdDiscountPct;
  final double additionalDiscountPct;
  final double gstRatePct;
  final int taxablePaise;
  final int taxPaise;
  final int cgstPaise;
  final int sgstPaise;
  final int igstPaise;
  final int totalPaise;

  const MoneyQuoteLine({
    required this.variantId,
    required this.qty,
    required this.mrp,
    required this.stdDiscountPct,
    required this.additionalDiscountPct,
    required this.gstRatePct,
    required this.taxablePaise,
    required this.taxPaise,
    required this.cgstPaise,
    required this.sgstPaise,
    required this.igstPaise,
    required this.totalPaise,
  });

  double get taxableRupees => taxablePaise / 100.0;
  double get taxRupees => taxPaise / 100.0;
  double get totalRupees => totalPaise / 100.0;
}

/// Fixed-precision integer-paise quote result matching PostgreSQL `compute_order_quote_internal`.
class MoneyQuote {
  final int taxablePaise;
  final int cgstPaise;
  final int sgstPaise;
  final int igstPaise;
  final int totalTaxPaise;
  final int roundOffPaise;
  final int payablePaise;
  final String taxRegime;
  final List<MoneyQuoteLine> lines;

  const MoneyQuote({
    required this.taxablePaise,
    required this.cgstPaise,
    required this.sgstPaise,
    required this.igstPaise,
    required this.totalTaxPaise,
    required this.roundOffPaise,
    required this.payablePaise,
    required this.taxRegime,
    required this.lines,
  });

  double get taxableRupees => taxablePaise / 100.0;
  double get cgstRupees => cgstPaise / 100.0;
  double get sgstRupees => sgstPaise / 100.0;
  double get igstRupees => igstPaise / 100.0;
  double get totalTaxRupees => totalTaxPaise / 100.0;
  double get roundOffRupees => roundOffPaise / 100.0;
  double get payableRupees => payablePaise / 100.0;

  factory MoneyQuote.fromRpc(Map<String, dynamic> j) {
    final rawLines = (j['lines'] as List<dynamic>? ?? const []);
    return MoneyQuote(
      taxablePaise: (j['taxable_paise'] as num).toInt(),
      cgstPaise: (j['cgst_paise'] as num).toInt(),
      sgstPaise: (j['sgst_paise'] as num).toInt(),
      igstPaise: (j['igst_paise'] as num).toInt(),
      totalTaxPaise: (j['total_tax_paise'] as num).toInt(),
      roundOffPaise: (j['round_off_paise'] as num).toInt(),
      payablePaise: (j['payable_paise'] as num).toInt(),
      taxRegime: j['tax_regime'] as String? ?? 'LOCAL',
      lines: rawLines.map((e) {
        final m = e as Map<String, dynamic>;
        return MoneyQuoteLine(
          variantId: m['variant_id'] as String,
          qty: (m['qty'] as num).toInt(),
          mrp: (m['mrp_snapshot'] as num).toDouble(),
          stdDiscountPct: (m['std_discount_rate_snapshot'] as num?)?.toDouble() ?? 0,
          additionalDiscountPct: (m['additional_discount_rate'] as num?)?.toDouble() ?? 0,
          gstRatePct: (m['gst_rate_pct'] as num?)?.toDouble() ?? 18.0,
          taxablePaise: (m['line_taxable_paise'] as num).toInt(),
          taxPaise: (m['line_tax_paise'] as num).toInt(),
          cgstPaise: (m['line_cgst_paise'] as num).toInt(),
          sgstPaise: (m['line_sgst_paise'] as num).toInt(),
          igstPaise: (m['line_igst_paise'] as num).toInt(),
          totalPaise: (m['line_total_paise'] as num).toInt(),
        );
      }).toList(),
    );
  }
}

class MoneyLineInput {
  final String variantId;
  final int qty;
  final double mrp;
  final double stdDiscountPct;
  final double additionalDiscountPct;
  final double gstRatePct;

  const MoneyLineInput({
    required this.variantId,
    required this.qty,
    required this.mrp,
    this.stdDiscountPct = 0,
    this.additionalDiscountPct = 0,
    this.gstRatePct = 18.0,
  });
}

/// Shared fixed-precision money and package-quantity helper.
/// Uses scaled integer arithmetic (`1e8` for rates/discounts) and exact half-away-from-zero
/// rounding so Dart and PostgreSQL `NUMERIC` produce identical paise results.
class MoneyEngine {
  MoneyEngine._();

  static final BigInt _p10000 = BigInt.from(10000); // 100% * 100 (2 decimal pct)

  /// Converts a double with up to [decimals] decimal places into scaled BigInt.
  static BigInt _toScaled(double value, int decimals) {
    final fixed = value.toStringAsFixed(decimals);
    final neg = fixed.startsWith('-');
    final clean = neg ? fixed.substring(1) : fixed;
    final parts = clean.split('.');
    final whole = BigInt.parse(parts[0]);
    final frac = decimals > 0 ? BigInt.parse(parts[1].padRight(decimals, '0').substring(0, decimals)) : BigInt.zero;
    final scale = BigInt.from(10).pow(decimals);
    final mag = whole * scale + frac;
    return neg ? -mag : mag;
  }

  /// Half-away-from-zero integer division `num / den`.
  static BigInt _divRoundHalfAway(BigInt num, BigInt den) {
    if (den == BigInt.zero) throw ArgumentError('Division by zero');
    final negative = (num.isNegative) ^ (den.isNegative);
    final absNum = num.abs();
    final absDen = den.abs();
    final q = absNum ~/ absDen;
    final r = absNum % absDen;
    final roundUp = (r * BigInt.two) >= absDen;
    final mag = roundUp ? q + BigInt.one : q;
    return negative ? -mag : mag;
  }

  /// Rounds paise to nearest rupee (multiple of 100 paise) using half-up at 50 paise.
  static int roundPaiseToRupee(int paise) {
    final negative = paise < 0;
    final absP = paise.abs();
    final rem = absP % 100;
    final base = (absP ~/ 100) * 100;
    final rounded = rem >= 50 ? base + 100 : base;
    return negative ? -rounded : rounded;
  }

  static MoneyQuote computeQuote({
    required List<MoneyLineInput> lines,
    double orderDiscountPct = 0,
    bool isInterState = false,
    bool roundOffEnabled = true,
  }) {
    final orderFactor = _p10000 - _toScaled(orderDiscountPct, 2); // out of 10000
    final denom = _p10000 * _p10000 * _p10000; // 10^12

    int taxableTotal = 0;
    int totalTax = 0;
    int cgstTotal = 0;
    int sgstTotal = 0;
    int igstTotal = 0;
    final outLines = <MoneyQuoteLine>[];

    for (final line in lines) {
      // mrp in paise (2 decimals -> *100)
      final mrpPaise = _toScaled(line.mrp, 2);
      final stdFactor = _p10000 - _toScaled(line.stdDiscountPct, 2);
      final addlFactor = _p10000 - _toScaled(line.additionalDiscountPct, 2);
      final qtyBig = BigInt.from(line.qty);

      final num = mrpPaise * stdFactor * addlFactor * orderFactor * qtyBig;
      final lineTaxable = _divRoundHalfAway(num, denom).toInt();

      // Tax: ROUND(line_taxable_paise * gst_pct / 100)
      final gstScaled = _toScaled(line.gstRatePct, 2); // gst% * 100
      final lineTax = _divRoundHalfAway(BigInt.from(lineTaxable) * gstScaled, _p10000).toInt();

      final int lCgst;
      final int lSgst;
      final int lIgst;
      if (isInterState) {
        lCgst = 0;
        lSgst = 0;
        lIgst = lineTax;
      } else {
        lCgst = lineTax ~/ 2;
        lSgst = lineTax - lCgst;
        lIgst = 0;
      }

      taxableTotal += lineTaxable;
      totalTax += lineTax;
      cgstTotal += lCgst;
      sgstTotal += lSgst;
      igstTotal += lIgst;

      outLines.add(MoneyQuoteLine(
        variantId: line.variantId,
        qty: line.qty,
        mrp: line.mrp,
        stdDiscountPct: line.stdDiscountPct,
        additionalDiscountPct: line.additionalDiscountPct,
        gstRatePct: line.gstRatePct,
        taxablePaise: lineTaxable,
        taxPaise: lineTax,
        cgstPaise: lCgst,
        sgstPaise: lSgst,
        igstPaise: lIgst,
        totalPaise: lineTaxable + lineTax,
      ));
    }

    final rawTotal = taxableTotal + totalTax;
    final payable = roundOffEnabled ? roundPaiseToRupee(rawTotal) : rawTotal;
    final roundOff = payable - rawTotal;

    return MoneyQuote(
      taxablePaise: taxableTotal,
      cgstPaise: cgstTotal,
      sgstPaise: sgstTotal,
      igstPaise: igstTotal,
      totalTaxPaise: totalTax,
      roundOffPaise: roundOff,
      payablePaise: payable,
      taxRegime: isInterState ? 'INTERSTATE' : 'LOCAL',
      lines: outLines,
    );
  }

  /// Authoritative package-multiple validation (`A09`) shared across catalog, search,
  /// both carts, reorder, and offline checks.
  static String? validatePackageQty({
    required Variant variant,
    required int qty,
    required bool enforcePkgMultiples,
  }) {
    if (qty <= 0) {
      return 'Quantity for ${variant.name} must be positive.';
    }
    if (enforcePkgMultiples && variant.stdPkgQty > 0 && (qty % variant.stdPkgQty) != 0) {
      return '${variant.name} must be ordered in multiples of ${variant.stdPkgQty} ${variant.tallyUnit}.';
    }
    return null;
  }

  /// Computes a valid step quantity when incrementing/decrementing in catalog/cart.
  static int stepForVariant(Variant variant, bool enforcePkgMultiples) {
    if (enforcePkgMultiples && variant.stdPkgQty > 1) return variant.stdPkgQty;
    return 1;
  }
}
