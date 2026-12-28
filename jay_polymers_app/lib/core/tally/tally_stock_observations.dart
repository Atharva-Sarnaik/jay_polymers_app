import 'tally_client.dart';

enum StockObservationStatus {
  valid,
  zero,
  negative,
  unknownConversion,
  unitMismatch,
  malformed,
  missing,
  stale,
}

class UnitConversionRule {
  final String fromUnit;
  final String toUnit;
  final double factor;
  final int version;

  const UnitConversionRule({
    required this.fromUnit,
    required this.toUnit,
    required this.factor,
    this.version = 1,
  });
}

/// Signed decimal stock observation model (`T08`, `N07`) separating raw Tally observations
/// from sellable stock policies. Reuses [TallyClient.parseStockClosingBalance] so all stock
/// paths share one strict validator, never coerces invalid inputs to zero, preserves exact
/// 4-decimal precision, and never fabricates a source observation timestamp.
class StockObservation {
  final String companyName;
  final String variantId;
  final String? masterGuid;
  final String? rawSourceBalance;
  final double? sourceQty;
  final String? sourceUnit;
  final String targetUnit;
  final double conversionFactor;
  final int conversionVersion;
  final double? convertedQty;
  final StockObservationStatus status;
  final DateTime? sourceObservedAt;
  final DateTime importedAt;
  final double? lastVerifiedQty;
  final String? reason;

  const StockObservation({
    required this.companyName,
    required this.variantId,
    this.masterGuid,
    this.rawSourceBalance,
    this.sourceQty,
    this.sourceUnit,
    required this.targetUnit,
    this.conversionFactor = 1.0,
    this.conversionVersion = 1,
    this.convertedQty,
    required this.status,
    this.sourceObservedAt,
    required this.importedAt,
    this.lastVerifiedQty,
    this.reason,
  });

  bool get blocksPosting =>
      status == StockObservationStatus.unknownConversion ||
      status == StockObservationStatus.unitMismatch ||
      status == StockObservationStatus.malformed ||
      status == StockObservationStatus.missing;

  bool get canApplyToSellableStock =>
      status == StockObservationStatus.valid || status == StockObservationStatus.zero;

  static String _normUnit(String? u) => TallyClient.normalizeStockUnit(u);

  /// Evaluates a raw Tally stock balance string against expected target unit
  /// and explicit [conversions]. Uses [TallyClient.parseStockClosingBalance] as
  /// the single strict parser; rejects missing units (`N07`), invalid groupings,
  /// multiple decimal points, compound values, and conflicting units.
  static StockObservation evaluate({
    required String companyName,
    required String variantId,
    String? masterGuid,
    required String? rawSourceQty,
    required String? sourceUnit,
    required String targetUnit,
    double? lastVerifiedQty,
    DateTime? sourceObservedAt,
    DateTime? importedAt,
    List<UnitConversionRule> conversions = const [],
  }) {
    final now = (importedAt ?? DateTime.now()).toUtc();
    final trimmedRaw = rawSourceQty?.trim() ?? '';
    if (trimmedRaw.isEmpty) {
      return StockObservation(
        companyName: companyName,
        variantId: variantId,
        masterGuid: masterGuid,
        rawSourceBalance: rawSourceQty,
        sourceUnit: sourceUnit,
        targetUnit: targetUnit,
        status: StockObservationStatus.missing,
        sourceObservedAt: sourceObservedAt,
        importedAt: now,
        lastVerifiedQty: lastVerifiedQty,
        reason: 'Source balance missing; prior value preserved.',
      );
    }

    final ({double qty, String? unit}) parsedBalance;
    try {
      parsedBalance = TallyClient.parseStockClosingBalance(
        trimmedRaw,
        baseUnits: sourceUnit,
      );
    } on TallyValidationException catch (e) {
      final isMissingUnit = e.message.toLowerCase().contains('missing stock unit');
      final isUnitConflict = e.message.toLowerCase().contains('conflicts with baseunits');
      return StockObservation(
        companyName: companyName,
        variantId: variantId,
        masterGuid: masterGuid,
        rawSourceBalance: trimmedRaw,
        sourceUnit: sourceUnit,
        targetUnit: targetUnit,
        status: isMissingUnit
            ? StockObservationStatus.missing
            : (isUnitConflict
                ? StockObservationStatus.unitMismatch
                : StockObservationStatus.malformed),
        sourceObservedAt: sourceObservedAt,
        importedAt: now,
        lastVerifiedQty: lastVerifiedQty,
        reason: e.message,
      );
    }

    final parsed = parsedBalance.qty;
    final resolvedSourceUnit = parsedBalance.unit ?? sourceUnit;
    final sUnit = _normUnit(resolvedSourceUnit);
    final tUnit = _normUnit(targetUnit);

    if (sUnit.isEmpty) {
      return StockObservation(
        companyName: companyName,
        variantId: variantId,
        masterGuid: masterGuid,
        rawSourceBalance: trimmedRaw,
        sourceQty: parsed,
        sourceUnit: resolvedSourceUnit,
        targetUnit: targetUnit,
        status: StockObservationStatus.missing,
        sourceObservedAt: sourceObservedAt,
        importedAt: now,
        lastVerifiedQty: lastVerifiedQty,
        reason: 'Missing verifiable unit; balance cannot be treated as sellable stock.',
      );
    }

    double factor = 1.0;
    int version = 1;

    if (tUnit.isNotEmpty && sUnit != tUnit) {
      final rule = conversions
          .where((r) => _normUnit(r.fromUnit) == sUnit && _normUnit(r.toUnit) == tUnit)
          .firstOrNull;
      if (rule == null || rule.factor <= 0 || !rule.factor.isFinite) {
        return StockObservation(
          companyName: companyName,
          variantId: variantId,
          masterGuid: masterGuid,
          rawSourceBalance: trimmedRaw,
          sourceQty: parsed,
          sourceUnit: resolvedSourceUnit,
          targetUnit: targetUnit,
          status: StockObservationStatus.unknownConversion,
          sourceObservedAt: sourceObservedAt,
          importedAt: now,
          lastVerifiedQty: lastVerifiedQty,
          reason: 'No approved conversion rule from "$resolvedSourceUnit" to "$targetUnit".',
        );
      }
      factor = rule.factor;
      version = rule.version;
    }

    // Preserve exact 4-decimal precision matching PostgreSQL NUMERIC(16,4)
    final converted = double.parse((parsed * factor).toStringAsFixed(4));
    final status = converted < 0
        ? StockObservationStatus.negative
        : (converted == 0 ? StockObservationStatus.zero : StockObservationStatus.valid);

    return StockObservation(
      companyName: companyName,
      variantId: variantId,
      masterGuid: masterGuid,
      rawSourceBalance: trimmedRaw,
      sourceQty: parsed,
      sourceUnit: resolvedSourceUnit,
      targetUnit: targetUnit,
      conversionFactor: factor,
      conversionVersion: version,
      convertedQty: converted,
      status: status,
      sourceObservedAt: sourceObservedAt,
      importedAt: now,
      lastVerifiedQty: lastVerifiedQty,
      reason: status == StockObservationStatus.negative
          ? 'Negative closing balance preserved as observation for review.'
          : null,
    );
  }
}
