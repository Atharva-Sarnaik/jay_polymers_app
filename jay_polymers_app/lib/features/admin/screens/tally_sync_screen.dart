import '../../../core/tally/stock_auto_match.dart';
import '../../../core/supabase/pages.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/tally/tally_capability.dart';
import '../../../core/tally/tally_client.dart';
import '../../../core/tally/tally_gateway.dart';
import '../../../core/tally/tally_master_matcher.dart';
import '../../../core/tally/tally_payment_sync.dart';
import '../../../core/tally/tally_stock_observations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/app_card.dart';
import 'tally_settings_screen.dart';
import '../../accountant/screens/settlement_actions.dart';

class TallySyncScreen extends ConsumerStatefulWidget {
  final List<String>? restrictToVariantIds;
  const TallySyncScreen({super.key, this.restrictToVariantIds});

  @override
  ConsumerState<TallySyncScreen> createState() => _TallySyncScreenState();
}

class _TallySyncScreenState extends ConsumerState<TallySyncScreen> {
  bool _loading = false;
  bool _syncing = false;
  String? _error;

  List<Customer> _customers = [];
  List<Variant> _variants = [];
  List<TallyLedger> _tallyLedgers = [];
  List<TallyStockItem> _tallyItems = [];
  int? _loadedConfigVersion;
  String? _loadedCompanyName;
  final _variantSearchCtrl = TextEditingController();
  String _variantQuery = '';
  bool _unmappedVariantsOnly = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadAll());
  }

  @override
  void dispose() {
    _variantSearchCtrl.dispose();
    super.dispose();
  }

  Future<List<Variant>> _fetchAllActiveVariants() async {
    final rows=await allRows(
      supabase
          .from('variants')
          .select('*, series(name, brands(name))')
          .eq('is_active',true),
      sortBy:'name',
    );
    return rows.map(Variant.fromJson).toList();
  }

  TallyCapabilityState _capability() {
    return TallyCapabilityPolicy.evaluate(
      tallyAsync: ref.read(tallyConfigProvider),
    );
  }

  Future<void> _loadAll() async {
    try {
      await ref.read(tallyConfigProvider.future);
    } catch (_) {
      // Capability evaluation below surfaces config load error cleanly.
    }
    final cap = _capability();
    if (!cap.canRunTallyMasterSync || cap.tallyConfig == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = cap.blockedReason ?? 'Tally Master Sync is disabled.';
        });
      }
      return;
    }
    final cfg = cap.tallyConfig!;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final custRes = await allRows(supabase.from('customers').select().eq('is_active', true),sortBy:'name');
      final allVariants = await _fetchAllActiveVariants();

      final gateway = TallyGateway.forConfig(cfg);
      final ledgers = await gateway.fetchLedgers(cfg.companyName);
      final items = await gateway.fetchStockItems(cfg.companyName);

      if (mounted) {
        setState(() {
          _customers = (custRes as List).map((j) => Customer.fromJson(j)).toList();
          _variants = allVariants;
          _tallyLedgers = ledgers;
          _tallyItems = items;
          _loadedConfigVersion = cfg.configVersion;
          _loadedCompanyName = cfg.companyName;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Sync status unavailable. Check worker activity. [TLY-02]';
        });
      }
    }
  }

  ({int version, String company}) _requireLoadedConfig(TallyCapabilityState cap) {
    final cfg = cap.tallyConfig;
    if (cfg == null || _loadedConfigVersion == null || _loadedCompanyName == null) {
      throw StateError('Master data is not bound to a validated Tally configuration. Reload masters first.');
    }
    if (cfg.configVersion != _loadedConfigVersion || cfg.companyName != _loadedCompanyName) {
      if (mounted) {
        setState(() {
          _tallyLedgers = [];
          _tallyItems = [];
          _loadedConfigVersion = null;
          _loadedCompanyName = null;
        });
      }
      throw StateError('Tally configuration changed since masters were loaded. Please reload masters before saving.');
    }
    return (version: _loadedConfigVersion!, company: _loadedCompanyName!);
  }

  Future<void> _syncStockQuantities() async {
    final cap = _capability();
    if (!cap.canSyncStockQuantities || cap.tallyConfig == null) return;
    final cfg = cap.tallyConfig!;
    setState(() => _syncing = true);
    int updated = 0;
    int unmatched = 0;
    int ambiguous = 0;
    int unitMismatched = 0;
    int negativeInvalid = 0;
    int quarantined = 0;
    try {
      final bound = _requireLoadedConfig(cap);
      final gateway = TallyGateway.forConfig(cfg);
      final batch = await gateway.fetchStockSummaryBatch(cfg.companyName);
      final balances = batch.validItems;

      // Index verified balances by GUID first (preferred) and explicit mapped name second (legacy).
      // Never fall back to unmapped variant display name (`T07`, `T08`).
      final guidCounts = <String, int>{};
      final nameCounts = <String, int>{};
      for (final b in balances) {
        final g = b.guid?.trim().toLowerCase() ?? '';
        if (g.isNotEmpty) guidCounts[g] = (guidCounts[g] ?? 0) + 1;
        final n = b.name.trim().toLowerCase();
        nameCounts[n] = (nameCounts[n] ?? 0) + 1;
      }
      final uniqueByGuid = <String, TallyStockBalance>{
        for (final b in balances)
          if ((b.guid?.trim().isNotEmpty ?? false) &&
              guidCounts[b.guid!.trim().toLowerCase()] == 1)
            b.guid!.trim().toLowerCase(): b,
      };
      final uniqueByName = <String, TallyStockBalance>{
        for (final b in balances)
          if (nameCounts[b.name.trim().toLowerCase()] == 1)
            b.name.trim().toLowerCase(): b,
      };
      final quarantinedByGuid = <String, TallyStockBatchQuarantine>{
        for (final q in batch.quarantinedItems)
          if (q.guid?.trim().isNotEmpty ?? false) q.guid!.trim().toLowerCase(): q,
      };
      final quarantinedByName = <String, TallyStockBatchQuarantine>{
        for (final q in batch.quarantinedItems) q.name.trim().toLowerCase(): q,
      };

      final variantMappedNameCounts = <String, int>{};
      for (final v in _variants) {
        final mappedName = v.tallyStockItemName?.trim().toLowerCase() ?? '';
        if (mappedName.isNotEmpty) {
          variantMappedNameCounts[mappedName] = (variantMappedNameCounts[mappedName] ?? 0) + 1;
        }
      }

      String obsStatusDb(StockObservationStatus s) => switch (s) {
            StockObservationStatus.valid => 'VALID',
            StockObservationStatus.zero => 'ZERO',
            StockObservationStatus.negative => 'NEGATIVE',
            StockObservationStatus.unknownConversion => 'UNKNOWN_CONVERSION',
            StockObservationStatus.unitMismatch => 'UNIT_MISMATCH',
            StockObservationStatus.malformed => 'MALFORMED',
            StockObservationStatus.missing => 'MISSING',
            StockObservationStatus.stale => 'STALE',
          };

      final payload = <Map<String, dynamic>>[];
      final observationPayload = <Map<String, dynamic>>[];

      for (final v in _variants) {
        final vGuid = v.tallyGuid?.trim().toLowerCase() ?? '';
        final vMappedName = v.tallyStockItemName?.trim().toLowerCase() ?? '';
        void unavailable(String reason) {
          observationPayload.add({
            'variant_id': v.id, 'master_guid': v.tallyGuid, 'target_unit': v.tallyUnit,
            'status': 'MISSING', 'reason': reason,
          });
        }
        if (vGuid.isEmpty && vMappedName.isEmpty) {
          // Never update stock using bare display name fallback
          unavailable('No matching Tally stock observation');
          unmatched++;
          continue;
        }

        // Check if this verified item was quarantined in the mixed batch (N08)
        final qHit = (vGuid.isNotEmpty ? quarantinedByGuid[vGuid] : null) ??
            (vMappedName.isNotEmpty ? quarantinedByName[vMappedName] : null);
        if (qHit != null) {
          quarantined++;
          final obs = StockObservation.evaluate(
            companyName: cfg.companyName,
            variantId: v.id,
            masterGuid: v.tallyGuid ?? qHit.guid,
            rawSourceQty: qHit.rawBalance,
            sourceUnit: qHit.baseUnits,
            targetUnit: v.tallyUnit,
            lastVerifiedQty: v.stockQty,
          );
          observationPayload.add({
            'variant_id': v.id,
            'master_guid': obs.masterGuid,
            'raw_source_balance': obs.rawSourceBalance ?? qHit.rawBalance,
            'source_qty': obs.sourceQty,
            'source_unit': obs.sourceUnit,
            'target_unit': obs.targetUnit,
            'conversion_factor': obs.conversionFactor,
            'conversion_version': obs.conversionVersion,
            'converted_qty': obs.convertedQty,
            'status': obsStatusDb(obs.status),
            'reason': qHit.reason,
          });
          continue;
        }

        TallyStockBalance? match;
        if (vGuid.isNotEmpty) {
          if ((guidCounts[vGuid] ?? 0) > 1) {
            unavailable('Ambiguous Tally stock mapping');
            ambiguous++;
            continue;
          }
          match = uniqueByGuid[vGuid];
        } else if (vMappedName.isNotEmpty) {
          if ((nameCounts[vMappedName] ?? 0) > 1 || (variantMappedNameCounts[vMappedName] ?? 0) > 1) {
            unavailable('Ambiguous Tally stock mapping');
            ambiguous++;
            continue;
          }
          match = uniqueByName[vMappedName];
        }

        if (match == null) {
          unavailable('No matching Tally stock observation');
          unmatched++;
          continue;
        }

        final obs = StockObservation.evaluate(
          companyName: cfg.companyName,
          variantId: v.id,
          masterGuid: v.tallyGuid ?? match.guid,
          sourceObservedAt: match.sourceObservedAt,
          rawSourceQty: match.rawBalance.isNotEmpty
              ? match.rawBalance
              : '${match.closingQty} ${match.unit ?? ''}'.trim(),
          sourceUnit: match.baseUnits ?? match.unit,
          targetUnit: v.tallyUnit,
          lastVerifiedQty: v.stockQty,
        );
        observationPayload.add({
          'variant_id': v.id,
          'master_guid': obs.masterGuid,
          'raw_source_balance': obs.rawSourceBalance,
          'source_observed_at': obs.sourceObservedAt?.toUtc().toIso8601String(),
          'source_qty': obs.sourceQty,
          'source_unit': obs.sourceUnit,
          'target_unit': obs.targetUnit,
          'conversion_factor': obs.conversionFactor,
          'conversion_version': obs.conversionVersion,
          'converted_qty': obs.convertedQty,
          'status': obsStatusDb(obs.status),
          'reason': obs.reason,
        });

        if (obs.status == StockObservationStatus.unknownConversion ||
            obs.status == StockObservationStatus.unitMismatch) {
          unitMismatched++;
          continue;
        }
        if (obs.status == StockObservationStatus.negative ||
            obs.status == StockObservationStatus.malformed ||
            obs.status == StockObservationStatus.missing ||
            obs.convertedQty == null ||
            !obs.canApplyToSellableStock) {
          negativeInvalid++;
          continue;
        }
        // Reject silent truncation beyond 2-decimal legacy column contract instead of rounding via toStringAsFixed(2)
        final scaled100 = obs.convertedQty! * 100;
        if ((scaled100 - scaled100.roundToDouble()).abs() > 1e-6) {
          unitMismatched++;
          continue;
        }
        payload.add({
          'variant_id': v.id,
          'stock_qty': obs.convertedQty,
        });
      }

      if (observationPayload.isNotEmpty) {
        await supabase.rpc('record_tally_stock_observations', params: {
          'p_expected_config_version': bound.version,
          'p_expected_company_name': bound.company,
          'p_observations': observationPayload,
        });
      }

      if (payload.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'No stock quantities updated (unmatched: $unmatched, ambiguous: $ambiguous, quarantined: $quarantined, invalid: $negativeInvalid, unit mismatch: $unitMismatched).',
              ),
              backgroundColor: AppTheme.warningOrange,
            ),
          );
        }
        return;
      }

      final requestedIds = payload.map((e) => e['variant_id'] as String).toSet();
      final res = await supabase.rpc('sync_variant_stock_quantities', params: {
        'p_updates': payload,
        'p_expected_config_version': bound.version,
        'p_expected_company_name': bound.company,
      }) as Map<String, dynamic>;
      updated = (res['updated_count'] as num?)?.toInt() ?? 0;
      final updatedIds = (res['updated_ids'] as List<dynamic>? ?? const []).cast<String>().toSet();
      if (updated <= 0 || updatedIds.length != requestedIds.length || !updatedIds.containsAll(requestedIds)) {
        throw StateError('Stock sync reported mismatched updates (expected ${requestedIds.length}, got $updatedIds).');
      }

      await _loadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Synced $updated variant(s) (unmatched: $unmatched, ambiguous: $ambiguous, quarantined: $quarantined, invalid: $negativeInvalid, unit mismatch: $unitMismatched).',
            ),
            backgroundColor: AppTheme.statusSuccess,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Stock sync incomplete. Review mappings before retrying. [TLY-04]'), backgroundColor: AppTheme.errorRed),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _autoMatchCustomers() async {
    final cap = _capability();
    if (!cap.canMatchMasters) return;
    setState(() => _syncing = true);
    int matched = 0;
    int skippedAmbiguous = 0;
    try {
      final bound = _requireLoadedConfig(cap);
      for (final c in _customers) {
        if (c.tallyLedgerName != null && c.tallyLedgerName!.isNotEmpty) continue;
        final decision = TallyMasterMatcher.matchCustomer(customer: c, ledgers: _tallyLedgers);
        if (!decision.isAutoLinkSafe) {
          if (decision.confidence == MatchConfidence.ambiguous ||
              decision.confidence == MatchConfidence.conflict) {
            skippedAmbiguous++;
          }
          continue;
        }
        final ledger = decision.candidate!;
        if ((ledger.guid ?? '').trim().isEmpty) {
          skippedAmbiguous++;
          continue;
        }
        final res = await supabase.rpc('map_customer_tally_ledger', params: {
          'p_customer_id': c.id,
          'p_ledger_name': ledger.name,
          'p_expected_config_version': bound.version,
          'p_expected_company_name': bound.company,
          'p_guid': ledger.guid,
        });
        if (((res as Map)['updated_count'] as num?)?.toInt() == 1) {
          matched++;
        }
      }
      await _loadAll();
      if (mounted) {
        final msg = skippedAmbiguous > 0
            ? 'Auto-matched $matched customer(s); skipped $skippedAmbiguous ambiguous match(es) for manual selection.'
            : 'Auto-matched $matched customer(s)!';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), backgroundColor: AppTheme.statusSuccess),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Customer auto-match incomplete. Review mappings before retrying. [TLY-04]'), backgroundColor: AppTheme.errorRed),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _pushMissingCustomers() async {
    final cap = _capability();
    if (!cap.canCreateCustomerLedgers || cap.tallyConfig == null) return;
    final cfg = cap.tallyConfig!;
    setState(() => _syncing = true);
    int pushed = 0;
    int failed = 0;
    try {
      final bound = _requireLoadedConfig(cap);
      final gateway = TallyGateway.forConfig(cfg);
      for (final c in _customers) {
        if (c.tallyLedgerName != null && c.tallyLedgerName!.isNotEmpty) continue;
        try {
          final res = await gateway.upsertCustomerLedger(cfg.companyName, c);
          if (res.success) {
            // Read back created ledger from Tally to verify exact identity & GUID (T10)
            final latestLedgers = await gateway.fetchLedgers(cfg.companyName);
            final verified = latestLedgers
                .where((l) => l.name.trim().toLowerCase() == c.name.trim().toLowerCase())
                .toList();
            if (verified.length != 1) {
              failed++;
              await supabase.rpc('record_tally_master_setup_result', params: {
                'p_company_name': bound.company,
                'p_master_type': 'CUSTOMER_LEDGER',
                'p_local_id': c.id,
                'p_master_name': c.name,
                'p_status': 'UNCERTAIN',
                'p_detail': 'Readback found ${verified.length} matching ledger(s) after create.',
              });
              continue;
            }
            final mapRes = await supabase.rpc('map_customer_tally_ledger', params: {
              'p_customer_id': c.id,
              'p_ledger_name': verified.single.name,
              'p_expected_config_version': bound.version,
              'p_expected_company_name': bound.company,
              'p_guid': verified.single.guid,
            });
            if (((mapRes as Map)['updated_count'] as num?)?.toInt() == 1) {
              pushed++;
              await supabase.rpc('record_tally_master_setup_result', params: {
                'p_company_name': bound.company,
                'p_master_type': 'CUSTOMER_LEDGER',
                'p_local_id': c.id,
                'p_master_name': verified.single.name,
                'p_status': 'VERIFIED',
                'p_detail': verified.single.guid != null ? 'guid=${verified.single.guid}' : 'readback ok',
              });
            } else {
              failed++;
              await supabase.rpc('record_tally_master_setup_result', params: {
                'p_company_name': bound.company,
                'p_master_type': 'CUSTOMER_LEDGER',
                'p_local_id': c.id,
                'p_master_name': c.name,
                'p_status': 'FAILED',
                'p_detail': 'Mapping RPC updated 0 rows.',
              });
            }
          } else {
            failed++;
            await supabase.rpc('record_tally_master_setup_result', params: {
              'p_company_name': bound.company,
              'p_master_type': 'CUSTOMER_LEDGER',
              'p_local_id': c.id,
              'p_master_name': c.name,
              'p_status': 'FAILED',
              'p_detail': res.error ?? 'Tally import rejected ledger creation.',
            });
          }
        } catch (e) {
          failed++;
          try {
            await supabase.rpc('record_tally_master_setup_result', params: {
              'p_company_name': bound.company,
              'p_master_type': 'CUSTOMER_LEDGER',
              'p_local_id': c.id,
              'p_master_name': c.name,
              'p_status': 'FAILED',
              'p_detail': 'Master setup could not be confirmed [TLY-03]',
            });
          } catch (_) {}
        }
      }
      await _loadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(failed > 0
                ? 'Created $pushed customer ledger(s); $failed failed — review and retry unresolved records.'
                : 'Created $pushed customer ledger(s) in Tally!'),
            backgroundColor: failed > 0 ? AppTheme.warningOrange : AppTheme.statusSuccess,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _autoMatchVariants() async {
    final cap = _capability();
    if (!cap.canMatchMasters) return;
    setState(() => _syncing = true);
    var saved = 0;
    try {
      final bound = _requireLoadedConfig(cap);
      final scope = widget.restrictToVariantIds?.toSet();
      // Compute full-catalog duplicate checks across ALL _variants, then restrict writes if scoped (Fixes 5 & 7).
      final links = planStockLinks(_variants, _tallyItems)
          .where((l) => scope == null || scope.contains(l['id'] as String))
          .toList();
      final pending = _variants
          .where((v) =>
              (scope == null || scope.contains(v.id)) &&
              (v.tallyStockItemName ?? '').trim().isEmpty)
          .length;
      await saveStockLinks(links, (batch) async {
        if (!mounted) throw StateError('Screen closed');
        _requireLoadedConfig(_capability());
        return await supabase.rpc('match_tally_stock_batch', params: {
          'p_matches': batch,
          'p_expected_config_version': bound.version,
          'p_expected_company_name': bound.company,
        });
      }, (count) => saved = count);
      if (!mounted) return;
      await _loadAll();
      if (!mounted || _error != null) return;
      final remaining = _variants.where((v) => (v.tallyStockItemName ?? '').trim().isEmpty).length;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Saved $saved of $pending pending links. $remaining unmapped. '
            'Review duplicate names, units, HSN and existing links before manual mapping.'),
      ));
    } catch (e) {
      if (!mounted) return;
      final reason = stockMatchError(e);
      await _loadAll();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(seconds: 12),
        content: Text('Auto-Match stopped. $saved confirmed. $reason'),
        backgroundColor: AppTheme.errorRed,
      ));
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _pushMissingVariants() async {
    final cap = _capability();
    if (!cap.canCreateStockItems || cap.tallyConfig == null) return;
    final cfg = cap.tallyConfig!;
    final ({int version, String company}) bound;
    try {
      bound = _requireLoadedConfig(cap);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$e'), backgroundColor: AppTheme.errorRed),
        );
      }
      return;
    }

    // Fix 5: plan safe creates against the FULL catalog and FULL Tally item list BEFORE any outbound call.
    // Zero creates are sent for duplicate names, already-existing Tally items, or ambiguous/already-mapped entries.
    final plan = planSafeStockCreates(
      _variants,
      _tallyItems,
      restrictToVariantIds: widget.restrictToVariantIds,
    );

    if (plan.toCreate.isEmpty) {
      if (mounted) {
        final detail = plan.skipped.isNotEmpty
            ? 'Skipped ${plan.skipped.length} item(s) to prevent duplicate/ambiguous Tally stock masters. '
                'Example: ${plan.skipped.first.variant.name} — ${plan.skipped.first.reason}'
            : 'No unmapped stock items require creation in Tally.';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 8),
            content: Text(detail),
            backgroundColor: plan.skipped.isNotEmpty ? AppTheme.warningOrange : AppTheme.statusSuccess,
          ),
        );
      }
      return;
    }

    final previewNames = plan.toCreate.take(10).map((v) => '• ${v.name} (${v.tallyUnit})').join('\n');
    final more = plan.toCreate.length > 10 ? '\n...and ${plan.toCreate.length - 10} more.' : '';
    final skipNote = plan.skipped.isNotEmpty
        ? '\n\nSkipped ${plan.skipped.length} duplicate/existing/ambiguous item(s) (0 creates will be sent for them).'
        : '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Create ${plan.toCreate.length} New Stock Item(s) in Tally?'),
        content: SingleChildScrollView(
          child: Text(
            'Company: ${bound.company}\n\n'
            'Genuinely new stock masters to create:\n$previewNames$more$skipNote',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Create ${plan.toCreate.length} Item(s)'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _syncing = true);
    int pushed = 0;
    int failed = 0;
    final skippedCount = plan.skipped.length;
    try {
      final gateway = TallyGateway.forConfig(cfg);
      for (final v in plan.toCreate) {
        try {
          final res = await gateway.upsertStockItem(cfg.companyName, v);
          if (res.success) {
            // Read back created stock item from Tally to verify exact identity & GUID (T10)
            final latestItems = await gateway.fetchStockItems(cfg.companyName);
            final verified = latestItems
                .where((i) => i.name.trim().toLowerCase() == v.name.trim().toLowerCase())
                .toList();
            if (verified.length != 1) {
              failed++;
              await supabase.rpc('record_tally_master_setup_result', params: {
                'p_company_name': bound.company,
                'p_master_type': 'STOCK_ITEM',
                'p_local_id': v.id,
                'p_master_name': v.name,
                'p_status': 'UNCERTAIN',
                'p_detail': 'Readback found ${verified.length} matching stock item(s) after create.',
              });
              continue;
            }
            final mapRes = await supabase.rpc('map_variant_tally_stock_item', params: {
              'p_variant_id': v.id,
              'p_stock_item_name': verified.single.name,
              'p_expected_config_version': bound.version,
              'p_expected_company_name': bound.company,
              'p_guid': verified.single.guid,
            });
            if (((mapRes as Map)['updated_count'] as num?)?.toInt() == 1) {
              pushed++;
              await supabase.rpc('record_tally_master_setup_result', params: {
                'p_company_name': bound.company,
                'p_master_type': 'STOCK_ITEM',
                'p_local_id': v.id,
                'p_master_name': verified.single.name,
                'p_status': 'VERIFIED',
                'p_detail': verified.single.guid != null ? 'guid=${verified.single.guid}' : 'readback ok',
              });
            } else {
              failed++;
              await supabase.rpc('record_tally_master_setup_result', params: {
                'p_company_name': bound.company,
                'p_master_type': 'STOCK_ITEM',
                'p_local_id': v.id,
                'p_master_name': v.name,
                'p_status': 'FAILED',
                'p_detail': 'Mapping RPC updated 0 rows.',
              });
            }
          } else {
            failed++;
            await supabase.rpc('record_tally_master_setup_result', params: {
              'p_company_name': bound.company,
              'p_master_type': 'STOCK_ITEM',
              'p_local_id': v.id,
              'p_master_name': v.name,
              'p_status': 'FAILED',
              'p_detail': res.error ?? 'Tally import rejected stock item creation.',
            });
          }
        } catch (e) {
          failed++;
          try {
            await supabase.rpc('record_tally_master_setup_result', params: {
              'p_company_name': bound.company,
              'p_master_type': 'STOCK_ITEM',
              'p_local_id': v.id,
              'p_master_name': v.name,
              'p_status': 'FAILED',
              'p_detail': 'Master setup could not be confirmed [TLY-03]',
            });
          } catch (_) {}
        }
      }
      await _loadAll();
      if (mounted) {
        final skipSuffix = skippedCount > 0 ? '; skipped $skippedCount duplicate/existing' : '';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(failed > 0
                ? 'Created $pushed stock item(s); $failed failed$skipSuffix — review and retry unresolved records.'
                : 'Created $pushed stock item(s) in Tally$skipSuffix.'),
            backgroundColor: (failed > 0 || skippedCount > 0) ? AppTheme.warningOrange : AppTheme.statusSuccess,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _pickManualLedger(Customer c) async {
    if (!_capability().canMatchMasters) return;
    final res = await showManualMappingDialog<TallyLedger>(
      context: context,
      title: 'Map Ledger for ${c.name}',
      fieldLabel: 'Tally Sundry Debtor',
      currentName: c.tallyLedgerName,
      options: _tallyLedgers,
      nameOf: (l) => l.name,
    );
    if (res == null || res.action == ManualMappingAction.cancel) return;
    try {
      final bound = _requireLoadedConfig(_capability());
      if (res.action == ManualMappingAction.unlink) {
        await supabase.rpc('unlink_customer_tally_ledger', params: {
          'p_customer_id': c.id,
          'p_expected_config_version': bound.version,
          'p_expected_company_name': bound.company,
          'p_reason': 'Manual unlink from Tally Master Sync',
        });
        await _loadAll();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Unlinked ledger for ${c.name}.')),
          );
        }
        return;
      }
      if (res.selected == null) return;
      final ledger = res.selected!;
      if ((ledger.guid ?? '').trim().isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Selected Tally ledger is missing a GUID. Reload masters from Tally before mapping.'),
              backgroundColor: AppTheme.errorRed,
            ),
          );
        }
        return;
      }
      final rpcRes = await supabase.rpc('map_customer_tally_ledger', params: {
        'p_customer_id': c.id,
        'p_ledger_name': ledger.name,
        'p_expected_config_version': bound.version,
        'p_expected_company_name': bound.company,
        'p_guid': ledger.guid,
      }) as Map;
      if ((rpcRes['updated_count'] as num?)?.toInt() != 1) {
        throw StateError('Mapping RPC updated ${rpcRes['updated_count']} rows.');
      }
      await _loadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Mapped ${c.name} → ${ledger.name}'),
            backgroundColor: AppTheme.statusSuccess,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not save ledger mapping: $e'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    }
  }

  Future<void> _pickManualStockItem(Variant v) async {
    if (!_capability().canMatchMasters) return;
    final res = await showManualMappingDialog<TallyStockItem>(
      context: context,
      title: 'Map Stock Item for ${v.name}',
      fieldLabel: 'Tally Stock Item',
      currentName: v.tallyStockItemName,
      options: _tallyItems,
      nameOf: (i) => i.name,
    );
    if (res == null || res.action == ManualMappingAction.cancel) return;
    try {
      final bound = _requireLoadedConfig(_capability());
      if (res.action == ManualMappingAction.unlink) {
        await supabase.rpc('unlink_variant_tally_stock_item', params: {
          'p_variant_id': v.id,
          'p_expected_config_version': bound.version,
          'p_expected_company_name': bound.company,
          'p_reason': 'Manual unlink from Tally Master Sync',
        });
        await _loadAll();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Unlinked stock item for ${v.name}.')),
          );
        }
        return;
      }
      if (res.selected == null) return;
      final item = res.selected!;
      final rpcRes = await supabase.rpc('map_variant_tally_stock_item', params: {
        'p_variant_id': v.id,
        'p_stock_item_name': item.name,
        'p_expected_config_version': bound.version,
        'p_expected_company_name': bound.company,
        'p_guid': item.guid,
      }) as Map;
      if ((rpcRes['updated_count'] as num?)?.toInt() != 1) {
        throw StateError('Mapping RPC updated ${rpcRes['updated_count']} rows.');
      }
      await _loadAll();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Mapped ${v.name} → ${item.name}'),
            backgroundColor: AppTheme.statusSuccess,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not save stock item mapping: $e'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cap = TallyCapabilityPolicy.evaluate(
      tallyAsync: ref.watch(tallyConfigProvider),
    );
    final company = cap.tallyConfig?.companyName;
    final hasScope = widget.restrictToVariantIds != null && widget.restrictToVariantIds!.isNotEmpty;
    return DefaultTabController(
      length: 2,
      initialIndex: hasScope ? 1 : 0,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 24, 0),
              decoration: const BoxDecoration(
                color: AppTheme.surfaceElevated,
                border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (company != null) Text('Tally · $company'),
                  Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back_rounded, size: 20),
                        onPressed: () {
                          if (context.canPop()) context.pop();
                        },
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Tally Master Data Sync',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppTheme.textPrimary),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.fact_check_outlined),
                        tooltip: 'Review Tally receipt allocations',
                        onPressed: _loading || _syncing ? null : () => reviewReceiptReport(context),
                      ),
                      IconButton(
                        icon: const Icon(Icons.payments_outlined),
                        tooltip: 'Preview Payments from Tally (Preview Only)',
                        onPressed: _loading || _syncing
                            ? null
                            : () async {
                                final capability = TallyCapabilityPolicy.evaluate(
                                  tallyAsync: ref.read(tallyConfigProvider),
                                );
                                if (!capability.canPreviewPayments) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          capability.blockedReason ?? 'Tally mode is disabled.',
                                        ),
                                      ),
                                    );
                                  }
                                  return;
                                }
                                setState(() => _syncing = true);
                                try {
                                  final res = await TallyPaymentSyncService.syncPayments(capability.tallyConfig!);
                                  if (context.mounted) {
                                    if (res.error != null) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text('Payment preview error: ${res.error}'), backgroundColor: AppTheme.errorRed),
                                      );
                                    } else {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            res.summary,
                                          ),
                                          backgroundColor: AppTheme.accentPrimary,
                                        ),
                                      );
                                    }
                                  }
                                } finally {
                                  if (mounted) setState(() => _syncing = false);
                                }
                              },
                      ),
                      IconButton(
                        icon: const Icon(Icons.refresh_rounded),
                        onPressed: _loading ? null : _loadAll,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const TabBar(
                    indicatorColor: AppTheme.accentPrimary,
                    labelColor: AppTheme.accentPrimary,
                    unselectedLabelColor: AppTheme.textSecondary,
                    tabs: [
                      Tab(text: 'Customers ↔ Ledgers'),
                      Tab(text: 'Variants ↔ Stock Items'),
                    ],
                  ),
                ],
              ),
            ),
            if (_loading)
              const Expanded(child: Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)))
            else if (_error != null)
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.wifi_off_rounded, size: 48, color: AppTheme.errorRed),
                        const SizedBox(height: 12),
                        Text('Could not connect to Tally:\n$_error', textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.errorRed)),
                        const SizedBox(height: 16),
                        AppPrimaryButton(label: 'Retry', onPressed: _loadAll),
                      ],
                    ),
                  ),
                ),
              )
            else
              Expanded(
                child: TabBarView(
                  children: [
                    // Tab 1: Customers
                    Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(14),
                          child: Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            children: [
                              AppSecondaryButton(
                                label: 'Auto-Match (${_tallyLedgers.length} in Tally)',
                                icon: Icons.auto_fix_high_rounded,
                                isLoading: _syncing,
                                onPressed: cap.canMatchMasters ? _autoMatchCustomers : null,
                              ),
                              AppPrimaryButton(
                                label: 'Push Unmapped to Tally',
                                icon: Icons.cloud_upload_outlined,
                                isLoading: _syncing,
                                onPressed: cap.canCreateCustomerLedgers ? _pushMissingCustomers : null,
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: ListView.builder(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            itemCount: _customers.length,
                            itemBuilder: (_, i) {
                              final c = _customers[i];
                              final mapped = c.tallyLedgerName != null && c.tallyLedgerName!.isNotEmpty;
                              return AppCard(
                                margin: const EdgeInsets.only(bottom: 8),
                                statusColor: mapped ? AppTheme.statusSuccess : AppTheme.statusPending,
                                padding: const EdgeInsets.all(12),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(c.name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                                          Text(
                                            mapped ? 'Tally: ${c.tallyLedgerName}' : 'Not mapped to Tally',
                                            style: TextStyle(fontSize: 12, color: mapped ? AppTheme.statusSuccess : AppTheme.statusPending),
                                          ),
                                        ],
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: cap.canMatchMasters ? () => _pickManualLedger(c) : null,
                                      child: Text(mapped ? 'Change' : 'Map'),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                    // Tab 2: Variants
                    Builder(
                      builder: (context) {
                        final scopeSet = widget.restrictToVariantIds?.toSet();
                        final scopedVariants = scopeSet == null || scopeSet.isEmpty
                            ? _variants
                            : _variants.where((v) => scopeSet.contains(v.id)).toList();
                        final mappedCount = scopedVariants
                            .where((v) =>
                                v.tallyStockItemName != null &&
                                v.tallyStockItemName!.trim().isNotEmpty)
                            .length;
                        final unmappedCount = scopedVariants.length - mappedCount;
                        final filteredVariants = scopedVariants.where((v) {
                          if (_unmappedVariantsOnly &&
                              v.tallyStockItemName != null &&
                              v.tallyStockItemName!.trim().isNotEmpty) {
                            return false;
                          }
                          if (_variantQuery.isNotEmpty &&
                              !v.name
                                  .toLowerCase()
                                  .contains(_variantQuery.toLowerCase())) {
                            return false;
                          }
                          return true;
                        }).toList();
                        return Column(
                          children: [
                            if (scopeSet != null && scopeSet.isNotEmpty)
                              Container(
                                width: double.infinity,
                                margin: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                decoration: BoxDecoration(
                                  color: AppTheme.accentTint,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  'Scoped to current order: ${scopedVariants.length} item(s). Auto-Match and Push Unmapped only touch these items (full-catalog duplicate checks remain active).',
                                  style: const TextStyle(fontSize: 12, color: AppTheme.accentPrimary, fontWeight: FontWeight.w600),
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                              child: TextField(
                                controller: _variantSearchCtrl,
                                decoration: InputDecoration(
                                  hintText: 'Filter ${scopedVariants.length} variants...',
                                  prefixIcon: const Icon(Icons.search, size: 18),
                                  isDense: true,
                                  suffixIcon: _variantQuery.isNotEmpty
                                      ? IconButton(
                                          icon: const Icon(Icons.clear, size: 18),
                                          onPressed: () {
                                            _variantSearchCtrl.clear();
                                            setState(() => _variantQuery = '');
                                          },
                                        )
                                      : null,
                                ),
                                onChanged: (val) => setState(() => _variantQuery = val.trim()),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                              child: Wrap(
                                spacing: 10,
                                runSpacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  FilterChip(
                                    label: Text('Unmapped ($unmappedCount)'),
                                    selected: _unmappedVariantsOnly,
                                    onSelected: (v) => setState(() => _unmappedVariantsOnly = v),
                                  ),
                                  Text(
                                    'Mapped: $mappedCount / ${scopedVariants.length}',
                                    style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                                  ),
                                  AppSecondaryButton(
                                    label: 'Auto-Match (${_tallyItems.length} in Tally)',
                                    icon: Icons.auto_fix_high_rounded,
                                    isLoading: _syncing,
                                    onPressed: cap.canMatchMasters ? _autoMatchVariants : null,
                                  ),
                                  AppSecondaryButton(
                                    label: 'Sync Stock Qty',
                                    icon: Icons.inventory_2_outlined,
                                    isLoading: _syncing,
                                    onPressed: cap.canSyncStockQuantities ? _syncStockQuantities : null,
                                  ),
                                  AppPrimaryButton(
                                    label: 'Push Unmapped to Tally',
                                    icon: Icons.cloud_upload_outlined,
                                    isLoading: _syncing,
                                    onPressed: cap.canCreateStockItems ? _pushMissingVariants : null,
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: ListView.builder(
                                padding: const EdgeInsets.symmetric(horizontal: 16),
                                itemCount: filteredVariants.length,
                                itemBuilder: (_, i) {
                                  final v = filteredVariants[i];
                                  final mapped = v.tallyStockItemName != null && v.tallyStockItemName!.isNotEmpty;
                                  return AppCard(
                                    margin: const EdgeInsets.only(bottom: 8),
                                    statusColor: mapped ? AppTheme.statusSuccess : AppTheme.statusPending,
                                    padding: const EdgeInsets.all(12),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(v.name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                                              if (v.catalogBrand != null || v.catalogSeries != null || v.sku != null)
                                                Text(
                                                  '${v.catalogBrand ?? "—"} / ${v.catalogSeries ?? "—"} · SKU ${v.sku ?? "unassigned"} · ${v.tallyUnit}',
                                                  style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                                                ),
                                              Text(
                                                mapped
                                                    ? 'Tally: ${v.tallyStockItemName} • Stock: ${v.stockQty % 1 == 0 ? v.stockQty.toStringAsFixed(0) : v.stockQty.toStringAsFixed(2)} ${v.tallyUnit}'
                                                    : 'Not mapped to Tally • Stock: ${v.stockQty % 1 == 0 ? v.stockQty.toStringAsFixed(0) : v.stockQty.toStringAsFixed(2)} ${v.tallyUnit}',
                                                style: TextStyle(fontSize: 12, color: mapped ? AppTheme.statusSuccess : AppTheme.statusPending),
                                              ),
                                            ],
                                          ),
                                        ),
                                        TextButton(
                                          onPressed: cap.canMatchMasters ? () => _pickManualStockItem(v) : null,
                                          child: Text(mapped ? 'Change' : 'Map'),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

enum ManualMappingAction { cancel, save, unlink }

class ManualMappingResult<T> {
  final ManualMappingAction action;
  final T? selected;
  const ManualMappingResult({required this.action, this.selected});
}

/// Safe manual mapping dialog (`T12`): searchable picker (handles 2,000+ Tally
/// items and duplicate names without Dropdown assertions), handles deleted/renamed
/// entries explicitly, never throws when saving without a valid selection, and offers
/// audited Unlink.
Future<ManualMappingResult<T>?> showManualMappingDialog<T>({
  required BuildContext context,
  required String title,
  required String fieldLabel,
  required String? currentName,
  required List<T> options,
  required String Function(T) nameOf,
}) {
  final hasCurrent = currentName != null && currentName.trim().isNotEmpty;
  final currentIdx = hasCurrent
      ? options.indexWhere((o) => nameOf(o) == currentName)
      : -1;
  int? selectedIdx = currentIdx >= 0 ? currentIdx : null;
  String search = '';

  return showDialog<ManualMappingResult<T>>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (ctx, setDlgState) {
        final q = search.trim().toLowerCase();
        final matches = <int>[
          for (var i = 0; i < options.length; i++)
            if (q.isEmpty || nameOf(options[i]).toLowerCase().contains(q)) i,
        ];
        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (hasCurrent && currentIdx < 0)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      'Existing mapping "$currentName" is missing or renamed in Tally. Select a replacement or unlink.',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.warningOrange,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                TextField(
                  decoration: InputDecoration(
                    labelText: 'Search $fieldLabel (${options.length})',
                    prefixIcon: const Icon(Icons.search, size: 18),
                    isDense: true,
                  ),
                  onChanged: (v) => setDlgState(() => search = v),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 260,
                  child: matches.isEmpty
                      ? const Center(
                          child: Text(
                            'No matching Tally entry.',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        )
                      : ListView.builder(
                          itemCount: matches.length,
                          itemBuilder: (_, rowIdx) {
                            final idx = matches[rowIdx];
                            final label = nameOf(options[idx]);
                            final isSelected = selectedIdx == idx;
                            return ListTile(
                              dense: true,
                              selected: isSelected,
                              leading: Icon(
                                isSelected
                                    ? Icons.radio_button_checked
                                    : Icons.radio_button_off,
                                size: 18,
                                color: isSelected
                                    ? AppTheme.accentPrimary
                                    : AppTheme.textMuted,
                              ),
                              title: Text(
                                label,
                                style: const TextStyle(fontSize: 13),
                              ),
                              onTap: () =>
                                  setDlgState(() => selectedIdx = idx),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            if (hasCurrent)
              TextButton(
                onPressed: () => Navigator.pop(
                  ctx,
                  ManualMappingResult<T>(action: ManualMappingAction.unlink),
                ),
                child: const Text(
                  'Unlink',
                  style: TextStyle(color: AppTheme.errorRed),
                ),
              ),
            TextButton(
              onPressed: () => Navigator.pop(
                ctx,
                ManualMappingResult<T>(action: ManualMappingAction.cancel),
              ),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                if (selectedIdx == null ||
                    selectedIdx! < 0 ||
                    selectedIdx! >= options.length) {
                  Navigator.pop(
                    ctx,
                    ManualMappingResult<T>(action: ManualMappingAction.cancel),
                  );
                  return;
                }
                Navigator.pop(
                  ctx,
                  ManualMappingResult<T>(
                    action: ManualMappingAction.save,
                    selected: options[selectedIdx!],
                  ),
                );
              },
              child: const Text('Save'),
            ),
          ],
        );
      },
    ),
  );
}
