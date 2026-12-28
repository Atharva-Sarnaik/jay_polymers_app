import '../../shared/models/models.dart';
import 'tally_client.dart';

enum MatchConfidence { exactGuid, exactAgreed, ambiguous, conflict, unmatched }

class MasterMatchDecision<T> {
  final MatchConfidence confidence;
  final T? candidate;
  final List<T> ambiguousCandidates;
  final String reason;

  const MasterMatchDecision({
    required this.confidence,
    this.candidate,
    this.ambiguousCandidates = const [],
    required this.reason,
  });

  bool get isAutoLinkSafe =>
      (confidence == MatchConfidence.exactGuid || confidence == MatchConfidence.exactAgreed) &&
      candidate != null;
}

/// Safe company-scoped master matcher (`T07`).
/// Never merges distinct customers or products solely on name when GSTIN, unit,
/// duplicate names, or GUID evidence disagree.
class TallyMasterMatcher {
  TallyMasterMatcher._();

  static String _norm(String? s) => (s ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  static String _normGstin(String? s) => (s ?? '').trim().toUpperCase().replaceAll(' ', '');

  static MasterMatchDecision<TallyLedger> matchCustomer({
    required Customer customer,
    required List<TallyLedger> ledgers,
  }) {
    final savedGuid = _norm(customer.tallyGuid);
    if (savedGuid.isNotEmpty) {
      final guidHits = ledgers.where((l) => _norm(l.guid) == savedGuid).toList();
      if (guidHits.length == 1) {
        return MasterMatchDecision(
          confidence: MatchConfidence.exactGuid,
          candidate: guidHits.single,
          reason: 'Matched by stable Tally GUID (handles renames safely).',
        );
      }
      if (guidHits.length > 1) {
        return MasterMatchDecision(
          confidence: MatchConfidence.ambiguous,
          ambiguousCandidates: guidHits,
          reason: 'Duplicate Tally GUID detected across ${guidHits.length} ledgers.',
        );
      }
    }

    final custName = _norm(customer.name);
    final custGstin = _normGstin(customer.gstin);
    final nameHits = ledgers.where((l) => _norm(l.name) == custName).toList();
    final gstinHits = custGstin.isEmpty
        ? const <TallyLedger>[]
        : ledgers.where((l) => _normGstin(l.gstin) == custGstin).toList();

    if (nameHits.length > 1) {
      return MasterMatchDecision(
        confidence: MatchConfidence.ambiguous,
        ambiguousCandidates: nameHits,
        reason: 'Duplicate Tally ledger name "${customer.name}" (${nameHits.length} matches).',
      );
    }
    if (gstinHits.length > 1) {
      return MasterMatchDecision(
        confidence: MatchConfidence.ambiguous,
        ambiguousCandidates: gstinHits,
        reason: 'Duplicate Tally GSTIN "$custGstin" (${gstinHits.length} matches).',
      );
    }

    if (nameHits.length == 1 && gstinHits.length == 1) {
      if (nameHits.single.name != gstinHits.single.name || nameHits.single.guid != gstinHits.single.guid) {
        return MasterMatchDecision(
          confidence: MatchConfidence.conflict,
          ambiguousCandidates: [nameHits.single, gstinHits.single],
          reason: 'Name matches "${nameHits.single.name}" while GSTIN matches "${gstinHits.single.name}".',
        );
      }
      return MasterMatchDecision(
        confidence: MatchConfidence.exactAgreed,
        candidate: nameHits.single,
        reason: 'Exact unique name and GSTIN agreement.',
      );
    }

    if (nameHits.length == 1) {
      final ledger = nameHits.single;
      final ledgerGstin = _normGstin(ledger.gstin);
      if (custGstin.isNotEmpty && ledgerGstin.isNotEmpty && custGstin != ledgerGstin) {
        return MasterMatchDecision(
          confidence: MatchConfidence.conflict,
          ambiguousCandidates: [ledger],
          reason: 'Name matches "${ledger.name}" but GSTIN disagrees (app=$custGstin, Tally=$ledgerGstin).',
        );
      }
      if (custGstin.isNotEmpty && ledgerGstin.isEmpty) {
        return MasterMatchDecision(
          confidence: MatchConfidence.ambiguous,
          ambiguousCandidates: [ledger],
          reason: 'Name matches "${ledger.name}" but Tally ledger is missing GSTIN $custGstin; review manually.',
        );
      }
      return MasterMatchDecision(
        confidence: MatchConfidence.exactAgreed,
        candidate: ledger,
        reason: 'Unique exact name match with no conflicting GSTIN.',
      );
    }

    if (gstinHits.length == 1) {
      return MasterMatchDecision(
        confidence: MatchConfidence.ambiguous,
        ambiguousCandidates: gstinHits,
        reason: 'GSTIN matches "${gstinHits.single.name}" but names differ ("${customer.name}"); review manually.',
      );
    }

    return const MasterMatchDecision(
      confidence: MatchConfidence.unmatched,
      reason: 'No matching Tally ledger found.',
    );
  }

  static MasterMatchDecision<TallyStockItem> matchVariant({
    required Variant variant,
    required List<TallyStockItem> items,
    required int localDuplicateNameCount,
  }) {
    final savedGuid = _norm(variant.tallyGuid);
    if (savedGuid.isNotEmpty) {
      final guidHits = items.where((i) => _norm(i.guid) == savedGuid).toList();
      if (guidHits.length == 1) {
        return MasterMatchDecision(
          confidence: MatchConfidence.exactGuid,
          candidate: guidHits.single,
          reason: 'Matched by stable Tally StockItem GUID.',
        );
      }
      if (guidHits.length > 1) {
        return MasterMatchDecision(
          confidence: MatchConfidence.ambiguous,
          ambiguousCandidates: guidHits,
          reason: 'Duplicate Tally StockItem GUID detected.',
        );
      }
    }

    if (localDuplicateNameCount > 1) {
      return MasterMatchDecision(
        confidence: MatchConfidence.ambiguous,
        reason: 'Multiple active variants share name "${variant.name}" across brands/series; manual link required.',
      );
    }

    final vName = _norm(variant.tallyStockItemName ?? variant.name);
    final hits = items.where((i) => _norm(i.name) == vName).toList();
    if (hits.length > 1) {
      return MasterMatchDecision(
        confidence: MatchConfidence.ambiguous,
        ambiguousCandidates: hits,
        reason: 'Duplicate Tally StockItem name "${variant.name}" (${hits.length} matches).',
      );
    }
    if (hits.length == 1) {
      final item = hits.single;
      final vUnit = _norm(variant.tallyUnit);
      final iUnit = _norm(item.baseUnits);
      if (vUnit.isNotEmpty && iUnit.isNotEmpty && vUnit != iUnit) {
        return MasterMatchDecision(
          confidence: MatchConfidence.conflict,
          ambiguousCandidates: [item],
          reason: 'Unit mismatch (app=$vUnit, Tally=$iUnit); explicit conversion required.',
        );
      }
      final vHsn = _norm(variant.hsnCode);
      final iHsn = _norm(item.hsnCode);
      if (vHsn.isNotEmpty && iHsn.isNotEmpty && vHsn != iHsn) {
        return MasterMatchDecision(
          confidence: MatchConfidence.conflict,
          ambiguousCandidates: [item],
          reason: 'HSN mismatch (app=$vHsn, Tally=$iHsn).',
        );
      }
      return MasterMatchDecision(
        confidence: MatchConfidence.exactAgreed,
        candidate: item,
        reason: 'Unique exact name match with compatible unit/HSN.',
      );
    }
    return const MasterMatchDecision(
      confidence: MatchConfidence.unmatched,
      reason: 'No matching Tally StockItem found.',
    );
  }
}
