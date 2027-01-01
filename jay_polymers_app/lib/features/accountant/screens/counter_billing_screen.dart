// ─────────────────────────────────────────────────────────────
// counter_billing_screen.dart — Accountant: Counter Billing (POS)
// Walk-in billing without requiring customer signup or app access.
// Reuses existing server pricing, tax, credit, chit, Tally and PDF
// invoice lifecycle (`049_counter_billing.sql`).
// ─────────────────────────────────────────────────────────────
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../../core/auth/auth_provider.dart';
import '../../../core/config/app_settings_provider.dart';
import '../../../core/config/gst_states.dart';
import '../../../core/pricing/money_engine.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/counter_commands.dart';
import '../../../core/supabase/order_submission_service.dart';
import '../../../core/tally/tally_capability.dart';
import '../../../core/tally/tally_client.dart';
import '../../../core/tally/tally_gateway.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/app_card.dart';
import '../../admin/screens/tally_settings_screen.dart';
import '../providers/counter_draft_store.dart';
import '../providers/counter_ledger_recovery.dart';
import '../widgets/counter_catalog_picker.dart';

/// Immutable snapshot captured at checkout confirmation time (`Fix 3`).
/// Approval and submission read exclusively from this snapshot — never from
/// mutable controllers or `_draft` after an asynchronous boundary.
class _CounterSubmissionSnapshot {
  final String ownerUserId;
  final String draftId;
  final int financialRevision;
  final String customerId;
  final String customerName;
  final String? customerGstin;
  final String? customerTallyLedger;
  final String? customerTallyGuid;
  final List<CounterDraftItem> items;
  final String notes;
  final MoneyQuote quote;
  final String quoteVersion;
  final bool isTallyMode;
  final TallyConfig? tallyConfig;
  final AppSettings? appSettings;

  const _CounterSubmissionSnapshot({
    required this.ownerUserId,
    required this.draftId,
    required this.financialRevision,
    required this.customerId,
    required this.customerName,
    this.customerGstin,
    this.customerTallyLedger,
    this.customerTallyGuid,
    required this.items,
    required this.notes,
    required this.quote,
    required this.quoteVersion,
    required this.isTallyMode,
    this.tallyConfig,
    this.appSettings,
  });

  List<OrderLinePayload> get payloads =>
      items.map((i) => OrderLinePayload(variantId: i.variantId, qty: i.qty)).toList();
}

/// Centralized exit coordinator shared by `PopScope`, `GoRoute.onExit`, and
/// `AccountantShell` logout. Never blocks forced auth redirects.
class CounterBillingExitGuard {
  CounterBillingExitGuard._();

  static Future<bool> Function({required bool popNavigatorOnAllow})? _handler;
  static Future<void> Function()? _bestEffortFlush;
  static Future<bool>? _inFlightExit;

  static void _register({
    required Future<bool> Function({required bool popNavigatorOnAllow}) handler,
    required Future<void> Function() bestEffortFlush,
  }) {
    _handler = handler;
    _bestEffortFlush = bestEffortFlush;
  }

  static void _unregister(
    Future<bool> Function({required bool popNavigatorOnAllow}) handler,
  ) {
    if (identical(_handler, handler)) {
      _handler = null;
      _bestEffortFlush = null;
    }
  }

  /// Called by `GoRoute.onExit` in both staff workspaces.
  /// Concurrent navigation attempts coalesce onto a single in-flight decision.
  static Future<bool> requestExit({bool popNavigatorOnAllow = false}) {
    final handler = _handler;
    if (handler == null) return Future<bool>.value(true);
    final existing = _inFlightExit;
    if (existing != null) return existing;
    final future = handler(popNavigatorOnAllow: popNavigatorOnAllow).whenComplete(
      () => _inFlightExit = null,
    );
    _inFlightExit = future;
    return future;
  }

  /// Best-effort non-blocking save called before intentional sign-out.
  static Future<void> flushBestEffort() async {
    final fn = _bestEffortFlush;
    if (fn == null) return;
    try {
      await fn();
    } catch (_) {}
  }
}

class CounterBillingScreen extends ConsumerStatefulWidget {
  final CounterLedgerRecoveryService? ledgerRecoveryService;
  const CounterBillingScreen({super.key, this.ledgerRecoveryService});

  @override
  ConsumerState<CounterBillingScreen> createState() =>
      _CounterBillingScreenState();
}

class _CounterBillingScreenState extends ConsumerState<CounterBillingScreen> {
  final _currencyFmt = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '₹',
    decimalDigits: 2,
  );
  final _productCtrl = TextEditingController();
  final _customerCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  Timer? _prodDebounce;
  Timer? _custDebounce;
  Timer? _notesDebounce;
  bool _notesDirty = false;
  bool _notesDiscarded = false;
  bool _allowPopOnce = false;
  bool _exitDialogOpen = false;
  String? _notesDirtyDraftId;
  int _notesSaveGen = 0;
  Future<bool>? _notesInFlight;
  String? _notesError;

  CounterDraft? _draft;
  List<CounterDraft> _savedDrafts = const [];
  bool _loadingDrafts = true;
  bool _creatingDraft = false;
  bool _submitting = false;
  bool _reconcilingDraft = false;
  bool _preflightingBillwise = false;
  bool _recoveringLedger = false;
  late final CounterLedgerRecoveryService _ledgerRecovery =
      widget.ledgerRecoveryService ?? CounterLedgerRecoveryService();

  // Product search state
  List<Variant> _productResults = const [];
  bool _searchingProducts = false;
  int _productPage = 0;
  int _productReqSeq = 0;

  // Customer search state
  List<Customer> _customerResults = const [];
  bool _searchingCustomers = false;
  int _customerReqSeq = 0;

  // Quote & Tally link state (guarded by financialRevision + sequence)
  MoneyQuote? _liveQuote;
  String? _liveQuoteVersion;
  int? _liveQuoteFinancialRev;
  int? _priorQuotePaise;
  bool _quoting = false;
  String? _quoteError;
  int _quoteSeq = 0;
  Map<String, CounterStockAvailability> _stockAvail = const {};
  Map<String, dynamic>? _ledgerProgress;
  Map<String, dynamic>? _activeLedgerClaim;
  bool _creatingLedger = false;

  bool get _isBusy =>
      _creatingDraft ||
      _submitting ||
      _creatingLedger ||
      _recoveringLedger ||
      _reconcilingDraft ||
      _preflightingBillwise;

  @override
  void initState() {
    super.initState();
    CounterBillingExitGuard._register(
      handler: _requestExit,
      bestEffortFlush: _flushPendingNotesBestEffort,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _initDrafts());
  }

  @override
  void dispose() {
    CounterBillingExitGuard._unregister(_requestExit);
    _prodDebounce?.cancel();
    _custDebounce?.cancel();
    _notesDebounce?.cancel();
    // Best-effort flush ONLY if dirty and not explicitly discarded; never leak unhandled errors.
    if (_notesDirty &&
        !_notesDiscarded &&
        _draft != null &&
        _notesDirtyDraftId == _draft!.draftId) {
      final snap = _draft!.withNotes(_notesCtrl.text);
      unawaited(CounterDraftStore.saveDraft(snap).catchError((_) {}));
    }
    _productCtrl.dispose();
    _customerCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _flushPendingNotesBestEffort() async {
    try {
      await _flushPendingNotes();
    } catch (_) {}
  }

  /// Single exit decision path used by `PopScope` (Back / `maybePop`) and
  /// `GoRoute.onExit` (`context.go` / sidebar / mobile navigation).
  Future<bool> _requestExit({required bool popNavigatorOnAllow}) async {
    if (!mounted) return true;
    if (_isBusy) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please wait for the active operation to complete before leaving.'),
          backgroundColor: AppTheme.warningOrange,
        ),
      );
      return false;
    }
    if (!_notesDirty || _notesDiscarded) {
      return true;
    }

    final saved = await _flushPendingNotes();
    if (!mounted) return true;
    if (saved) {
      if (popNavigatorOnAllow) {
        _allowPopOnce = true;
        setState(() {});
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) Navigator.of(context).pop();
        });
      }
      return true;
    }

    if (_exitDialogOpen) return false;
    setState(() => _exitDialogOpen = true);
    bool? discard;
    try {
      discard = await showDialog<bool>(
        context: context,
        barrierDismissible: true,
        builder: (ctx) => AlertDialog(
          title: const Text('Unsaved Notes'),
          content: const Text(
            'We couldn’t save your latest counter billing notes. Stay here to retry, or discard the unsaved changes and leave.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Stay & Retry'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.errorRed,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Discard Notes & Leave'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _exitDialogOpen = false);
    }

    if (discard == true && mounted) {
      _notesDebounce?.cancel();
      _notesDiscarded = true;
      _notesDirty = false;
      _notesDirtyDraftId = null;
      _notesError = null;
      if (popNavigatorOnAllow) {
        _allowPopOnce = true;
        setState(() {});
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) Navigator.of(context).pop();
        });
      }
      return true;
    }
    return false;
  }

  String? get _userId => ref.read(authProvider).user?.id;

  void _onNotesChanged(String value) {
    final current = _draft;
    if (current == null || _isBusy || current.remoteOrderId != null) return;
    final wasDirty = _notesDirty;
    // Update the latest current draft WITHOUT bumping financialRevision or invalidating a valid quote.
    final updated = current.withNotes(value);
    _draft = updated;
    _notesSaveGen++;
    _notesDirty = true;
    _notesDiscarded = false;
    _notesDirtyDraftId = updated.draftId;
    // Trigger immediate rebuild on first dirty keystroke so PopScope.canPop is never stale!
    if (!wasDirty || _notesError != null) {
      setState(() => _notesError = null);
    }
    _notesDebounce?.cancel();
    _notesDebounce = Timer(const Duration(milliseconds: 350), () {
      unawaited(_flushPendingNotes());
    });
  }

  Future<bool> _flushPendingNotes() async {
    _notesDebounce?.cancel();
    if (_notesInFlight != null) {
      final priorOk = await _notesInFlight!;
      if (!priorOk) return false;
    }
    final current = _draft;
    if (!_notesDirty || current == null || _notesDirtyDraftId != current.draftId) {
      return !_notesDirty;
    }
    final completer = Completer<bool>();
    _notesInFlight = completer.future;
    try {
      while (_notesDirty && mounted) {
        final active = _draft;
        if (active == null || _notesDirtyDraftId != active.draftId) {
          completer.complete(true);
          return true;
        }
        final gen = _notesSaveGen;
        final text = _notesCtrl.text;
        final latest = active.withNotes(text);
        if (_draft?.draftId == latest.draftId) {
          _draft = latest;
        }
        try {
          await CounterDraftStore.saveDraft(latest);
        } catch (_) {
          // Preserve dirty state & latest notes on storage failure (Fix 3).
          _notesDirty = true;
          _notesDirtyDraftId = latest.draftId;
          if (mounted) {
            setState(() {
              _notesError =
                  'Could not save notes on this device. Retry before switching drafts or leaving.';
            });
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Could not save notes on this device. Your latest notes remain in memory.'),
                backgroundColor: AppTheme.warningOrange,
              ),
            );
          }
          completer.complete(false);
          return false;
        }
        if (mounted) {
          setState(() {
            _notesError = null;
            _savedDrafts = [
              latest,
              ..._savedDrafts.where((d) => d.draftId != latest.draftId),
            ];
          });
        }
        // Clear dirty ONLY if no newer edit arrived while this write was in flight.
        if (_notesSaveGen == gen && _notesDirtyDraftId == latest.draftId) {
          _notesDirty = false;
          _notesDirtyDraftId = null;
          break;
        }
      }
      completer.complete(!_notesDirty);
      return !_notesDirty;
    } finally {
      _notesInFlight = null;
    }
  }

  /// Explicitly activates a user-chosen, newly created, or replacement draft
  /// without loosening the identity guard on ordinary background `_persistDraft`.
  void _activateDraft(
    CounterDraft next, {
    bool clearSearchResults = false,
  }) {
    _quoteSeq++;
    _notesDebounce?.cancel();
    _notesDirty = false;
    _notesDiscarded = false;
    _notesDirtyDraftId = null;
    _notesError = null;
    _notesCtrl.text = next.notes;
    setState(() {
      _draft = next;
      _savedDrafts = [
        next,
        ..._savedDrafts.where((d) => d.draftId != next.draftId),
      ];
      _liveQuote = null;
      _liveQuoteVersion = null;
      _liveQuoteFinancialRev = null;
      _priorQuotePaise = null;
      _quoteError = null;
      _quoting = false;
      _ledgerProgress = null;
      _activeLedgerClaim = null;
      _stockAvail = const {};
      if (clearSearchResults) {
        _customerResults = const [];
        _customerCtrl.clear();
        _productResults = const [];
        _productCtrl.clear();
        _productPage = 0;
      }
    });
  }

  Future<void> _initDrafts() async {
    final uid = _userId;
    if (uid == null) return;
    final all = await CounterDraftStore.loadAll(uid);
    final preferredId = await CounterDraftStore.loadActiveDraftId(uid);
    CounterDraft active;
    if (all.isNotEmpty) {
      active = (preferredId != null
              ? all.where((d) => d.draftId == preferredId).firstOrNull
              : null) ??
          all.first;
    } else {
      active = CounterDraft.create(ownerUserId: uid);
      await CounterDraftStore.saveDraft(active);
      try {
        await CounterDraftStore.setActiveDraftId(uid, active.draftId);
      } catch (_) {}
    }
    if (!mounted || _userId != uid) return;
    setState(() {
      _savedDrafts = all.isEmpty ? [active] : all;
      _draft = active;
      _notesCtrl.text = active.notes;
      _loadingDrafts = false;
    });
    await _reconcileDraftIfUnresolved(active);
    await _refreshLinksAndQuote();
  }

  Future<bool> _persistDraft(CounterDraft updated, {bool updateState = true}) async {
    if (updateState && mounted && _userId == updated.ownerUserId) {
      setState(() {
        if (_draft?.draftId == updated.draftId || _draft == null) {
          _draft = updated;
        }
        _savedDrafts = [
          updated,
          ..._savedDrafts.where((d) => d.draftId != updated.draftId),
        ];
      });
    }
    try {
      await CounterDraftStore.saveDraft(updated);
      return true;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not persist counter draft on this device.'),
            backgroundColor: AppTheme.warningOrange,
          ),
        );
      }
      return false;
    }
  }

  /// Checks server receipt for any draft whose previous approval/submit outcome
  /// may be uncertain (called on restore/open AND before any new submit).
  Future<CounterDraft?> _reconcileDraftIfUnresolved(CounterDraft d) async {
    if (d.remoteOrderId != null ||
        d.customerId == null ||
        (!d.approvalPending && !d.submitUncertain)) {
      return d;
    }
    final expectedUser = d.ownerUserId;
    final expectedDraft = d.draftId;
    if (mounted) setState(() => _reconcilingDraft = true);
    try {
      final lookup = await CounterCommands.lookupOrderReceipt(
        customerId: d.customerId!,
        localDraftId: d.draftId,
      );
      if (!mounted || _userId != expectedUser || _draft?.draftId != expectedDraft) {
        return _draft;
      }
      if (lookup.found &&
          !lookup.foundInvalid &&
          lookup.validationErrors.isEmpty &&
          (lookup.orderId ?? '').isNotEmpty) {
        final resolved = d.copyWith(
          remoteOrderId: lookup.orderId!,
          approvalPending: false,
          submitUncertain: false,
        );
        await _persistDraft(resolved);
        return resolved;
      }
      if (lookup.isAuthoritativelyAbsent) {
        // Keep approvalPending if unsubmitted approval might still exist until user cancels/submits.
        final cleared = d.submitUncertain ? d.copyWith(submitUncertain: false) : d;
        if (cleared != d) await _persistDraft(cleared);
        return cleared;
      }
      // Malformed / uncertain lookup response: stay conservatively blocked.
      return d;
    } catch (_) {
      return d;
    } finally {
      if (mounted) setState(() => _reconcilingDraft = false);
    }
  }

  Future<void> _newDraft() async {
    if (_isBusy) return;
    final uid = _userId;
    final originDraftId = _draft?.draftId;
    if (uid == null) return;
    setState(() => _creatingDraft = true);
    try {
      final notesSaved = await _flushPendingNotes();
      if (!notesSaved || !mounted || _userId != uid || _draft?.draftId != originDraftId) {
        return;
      }
      final next = CounterDraft.create(ownerUserId: uid);
      final saved = await _persistDraft(next, updateState: false);
      if (!saved || !mounted || _userId != uid) {
        return;
      }
      try {
        await CounterDraftStore.setActiveDraftId(uid, next.draftId);
      } catch (_) {}
      if (!mounted || _userId != uid) return;
      _activateDraft(next, clearSearchResults: true);
    } finally {
      if (mounted) setState(() => _creatingDraft = false);
    }
  }

  Future<void> _switchDraft(CounterDraft d) async {
    if (_isBusy || _draft?.draftId == d.draftId) return;
    final uid = _userId;
    final originDraftId = _draft?.draftId;
    final notesSaved = await _flushPendingNotes();
    if (!notesSaved || !mounted || _userId != uid || _draft?.draftId != originDraftId) {
      return;
    }
    try {
      await CounterDraftStore.setActiveDraftId(d.ownerUserId, d.draftId);
    } catch (_) {}
    if (!mounted || _userId != uid) return;
    _activateDraft(d);
    await _reconcileDraftIfUnresolved(d);
    await _refreshLinksAndQuote();
  }

  Future<void> _discardCurrentDraft() async {
    if (_isBusy) return;
    final current = _draft;
    final uid = _userId;
    if (current == null || uid == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Discard Counter Draft?'),
        content: Text(
          current.remoteOrderId != null
              ? 'This draft is linked to submitted order #${current.remoteOrderId!.substring(0, 8)}. Discarding only removes the local draft shortcut; the order remains safely in the queue.'
              : 'Remove this draft and its ${current.items.length} item(s)?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.errorRed,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (ok != true || _isBusy || !mounted) return;
    _notesDebounce?.cancel();
    _notesDirty = false;
    _notesDirtyDraftId = null;
    await CounterDraftStore.deleteDraft(uid, current.draftId);
    final remaining = await CounterDraftStore.loadAll(uid);
    final next = remaining.isNotEmpty
        ? remaining.first
        : CounterDraft.create(ownerUserId: uid);
    if (remaining.isEmpty) await CounterDraftStore.saveDraft(next);
    try {
      await CounterDraftStore.setActiveDraftId(uid, next.draftId);
    } catch (_) {}
    if (!mounted || _userId != uid) return;
    _savedDrafts = remaining.isEmpty ? [next] : remaining;
    _activateDraft(next, clearSearchResults: true);
    await _reconcileDraftIfUnresolved(next);
    await _refreshLinksAndQuote();
  }

  Future<void> _selectCustomer(Customer c) async {
    final current = _draft;
    if (current == null || _isBusy) return;
    if (current.remoteOrderId != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This draft already created an order. Start a New Draft to bill another buyer.',
          ),
        ),
      );
      return;
    }

    final isBuyerChange = current.customerId != null && current.customerId != c.id;
    // Ask the user to confirm BEFORE cancelling any approval or mutating server state (Fix 3).
    if (isBuyerChange) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Switch Buyer?'),
          content: Text(
            'Switch from "${current.customerName}" to "${c.name}"?\n\n'
            'Notes, discounts, and the previous quote will be cleared and a fresh server quote will be requested.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Switch Buyer'),
            ),
          ],
        ),
      );
      if (confirm != true || _isBusy || !mounted) return;
    }

    final notesSaved = await _flushPendingNotes();
    if (!notesSaved || !mounted || _draft?.draftId != current.draftId) return;

    // Reconcile any uncertain or previously approved submission BEFORE allowing buyer switch.
    String? replacementDraftId;
    if (isBuyerChange && (current.submitUncertain || current.approvalPending)) {
      if (mounted) setState(() => _reconcilingDraft = true);
      try {
        final lookup = await CounterCommands.lookupOrderReceipt(
          customerId: current.customerId!,
          localDraftId: current.draftId,
        );
        if (!mounted || _draft?.draftId != current.draftId) return;
        if (lookup.found &&
            !lookup.foundInvalid &&
            lookup.validationErrors.isEmpty &&
            (lookup.orderId ?? '').isNotEmpty) {
          final existingId = lookup.orderId!;
          await _persistDraft(
            current.copyWith(
              remoteOrderId: existingId,
              approvalPending: false,
              submitUncertain: false,
            ),
          );
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Previous order #${existingId.substring(0, 8)} already exists for ${current.customerName}. Resuming it instead of switching buyer.',
                ),
                backgroundColor: AppTheme.warningOrange,
              ),
            );
          }
          return;
        }
        if (!lookup.isAuthoritativelyAbsent) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Could not confirm status of previous submission. Retry before switching buyers.',
                ),
                backgroundColor: AppTheme.warningOrange,
              ),
            );
          }
          return;
        }
        // Definitively absent: safely cancel unconsumed approval and issue a fresh draft ID for B.
        if (current.approvalPending) {
          await CounterCommands.cancelDraftApproval(current.draftId);
        }
        replacementDraftId = 'ctr-${const Uuid().v4()}';
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(describeCounterError(e)),
              backgroundColor: AppTheme.errorRed,
            ),
          );
        }
        return;
      } finally {
        if (mounted) setState(() => _reconcilingDraft = false);
      }
    }

    if (!mounted || _draft?.draftId != current.draftId) return;
    final updated = current.withCustomer(
      id: c.id,
      name: c.name,
      gstin: c.gstin,
      stateCode: c.stateCode,
      regType: c.gstRegistrationType,
      tallyLedger: c.tallyLedgerName,
      tallyGuid: c.tallyGuid,
      newDraftId: replacementDraftId,
    );
    final saved = await _persistDraft(updated, updateState: false);
    if (!saved || !mounted || _userId != updated.ownerUserId) return;
    if (replacementDraftId != null) {
      // Remove superseded unsubmitted buyer-A draft ONLY after replacement is durably saved.
      try {
        await CounterDraftStore.deleteDraft(current.ownerUserId, current.draftId);
      } catch (_) {}
      try {
        await CounterDraftStore.setActiveDraftId(updated.ownerUserId, updated.draftId);
      } catch (_) {}
      if (!mounted || _userId != updated.ownerUserId) return;
      _savedDrafts = [
        updated,
        ..._savedDrafts.where((d) => d.draftId != current.draftId && d.draftId != updated.draftId),
      ];
      _activateDraft(updated, clearSearchResults: true);
    } else {
      if (isBuyerChange) {
        _notesCtrl.clear();
        _notesDirty = false;
        _notesDirtyDraftId = null;
        _notesError = null;
      }
      _quoteSeq++;
      setState(() {
        _draft = updated;
        _savedDrafts = [
          updated,
          ..._savedDrafts.where((d) => d.draftId != updated.draftId),
        ];
        _liveQuote = null;
        _liveQuoteVersion = null;
        _liveQuoteFinancialRev = null;
        _priorQuotePaise = null;
        _quoteError = null;
        _quoting = false;
        _ledgerProgress = null;
        _activeLedgerClaim = null;
        _customerResults = const [];
        _customerCtrl.clear();
      });
    }
    await _refreshLinksAndQuote();
  }

  void _onCustomerQueryChanged(String value) {
    _custDebounce?.cancel();
    if (value.trim().isEmpty) {
      setState(() => _customerResults = const []);
      return;
    }
    _custDebounce = Timer(const Duration(milliseconds: 280), () async {
      final seq = ++_customerReqSeq;
      setState(() => _searchingCustomers = true);
      try {
        final rows = await CounterCommands.searchCustomers(value);
        if (!mounted || seq != _customerReqSeq) return;
        setState(() {
          _customerResults = rows;
          _searchingCustomers = false;
        });
      } catch (e) {
        if (!mounted || seq != _customerReqSeq) return;
        setState(() => _searchingCustomers = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(describeCounterError(e)),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    });
  }

  void _onProductQueryChanged(String value) {
    _prodDebounce?.cancel();
    _productPage = 0;
    if (value.trim().isEmpty) {
      setState(() => _productResults = const []);
      return;
    }
    _prodDebounce = Timer(
      const Duration(milliseconds: 280),
      () => _runProductSearch(value, 0),
    );
  }

  Future<void> _runProductSearch(String value, int page) async {
    final seq = ++_productReqSeq;
    setState(() => _searchingProducts = true);
    try {
      final rows = await CounterCommands.searchProducts(value, page);
      if (!mounted || seq != _productReqSeq) return;
      setState(() {
        _productResults = rows;
        _productPage = page;
        _searchingProducts = false;
      });
    } catch (e) {
      if (!mounted || seq != _productReqSeq) return;
      setState(() => _searchingProducts = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(describeCounterError(e)),
          backgroundColor: AppTheme.errorRed,
        ),
      );
    }
  }

  Future<void> _addQueue = Future<void>.value();

  Future<bool> _addProduct(Variant v, {int? qtyOverride}) {
    final completer = Completer<bool>();
    _addQueue = _addQueue.then((_) async {
      try {
        final ok = await _addProductNow(v, qtyOverride: qtyOverride);
        completer.complete(ok);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<bool> _addProductNow(Variant v, {int? qtyOverride}) async {
    final current = _draft;
    if (current == null || _isBusy || current.remoteOrderId != null) {
      return false;
    }
    final step = v.stdPkgQty > 0 ? v.stdPkgQty : 1;
    final addQty = (qtyOverride != null && qtyOverride > 0) ? qtyOverride : step;
    final existingIdx =
        current.items.indexWhere((i) => i.variantId == v.id);
    final nextItems = List<CounterDraftItem>.from(current.items);
    if (existingIdx >= 0) {
      nextItems[existingIdx] = nextItems[existingIdx]
          .copyWith(qty: nextItems[existingIdx].qty + addQty);
    } else {
      nextItems.add(
        CounterDraftItem(
          variantId: v.id,
          name: v.name,
          brandName: v.catalogBrand,
          seriesName: v.catalogSeries,
          sku: v.sku,
          unit: v.tallyUnit,
          stdPkgQty: step,
          mrp: v.mrp,
          gstRatePct: v.gstRatePct,
          qty: addQty,
        ),
      );
    }
    setState(() {
      _liveQuote = null;
      _liveQuoteVersion = null;
      _liveQuoteFinancialRev = null;
    });
    final saved = await _persistDraft(
      current.copyWith(items: nextItems, clearQuote: true),
    );
    await _refreshLinksAndQuote();
    return saved;
  }

  Future<void> _openCatalogPicker(bool isTallyMode) async {
    final originDraft = _draft;
    final originUserId = _userId;
    if (originDraft == null || originUserId == null) return;
    await CounterCatalogPicker.show(
      context,
      isTallyMode: isTallyMode,
      readOnly: _isBusy || originDraft.remoteOrderId != null,
      stockAvail: _stockAvail,
      loadStockAvailability: CounterCommands.fetchStockAvailability,
      qtyInBasket: (variantId) {
        final d = _draft;
        if (d == null) return 0;
        for (final it in d.items) {
          if (it.variantId == variantId) return it.qty;
        }
        return 0;
      },
      onAddVariant: (variant, qty) async {
        // Strict ownership guard: reject mutations if draft or signed-in user changed
        // or the draft was submitted while the picker was open.
        if (!mounted ||
            _userId != originUserId ||
            _draft?.draftId != originDraft.draftId ||
            _isBusy ||
            _draft?.remoteOrderId != null) {
          return false;
        }
        return _addProduct(variant, qtyOverride: qty);
      },
    );
  }

  Future<void> _setItemQty(String variantId, int qty) async {
    final current = _draft;
    if (current == null || _isBusy || current.remoteOrderId != null) return;
    final nextItems = qty <= 0
        ? current.items.where((i) => i.variantId != variantId).toList()
        : current.items
            .map((i) => i.variantId == variantId ? i.copyWith(qty: qty) : i)
            .toList();
    setState(() {
      _liveQuote = null;
      _liveQuoteVersion = null;
      _liveQuoteFinancialRev = null;
    });
    await _persistDraft(current.copyWith(items: nextItems, clearQuote: true));
    await _refreshLinksAndQuote();
  }

  Future<void> _refreshLinksAndQuote() async {
    final d = _draft;
    if (d == null) return;
    final seq = ++_quoteSeq;
    final expectedUser = d.ownerUserId;
    final expectedDraftId = d.draftId;
    final expectedCustomer = d.customerId;
    // Key quote staleness strictly on financialRevision so notes edits never stall or invalidate quotes (Fix 4).
    final expectedFinRev = d.financialRevision;

    bool isCurrent() =>
        mounted &&
        seq == _quoteSeq &&
        _userId == expectedUser &&
        _draft?.draftId == expectedDraftId &&
        _draft?.customerId == expectedCustomer &&
        _draft?.financialRevision == expectedFinRev;

    // Fetch truthful server-backed stock availability and Tally link status (Fix 7).
    try {
      final avail = await CounterCommands.fetchStockAvailability(
        d.items.map((e) => e.variantId).toList(),
      );
      if (isCurrent()) {
        setState(() => _stockAvail = avail);
      }
    } catch (_) {
      // Offline draft editing continues; server enforces checks on submit/invoice.
    }

    if (expectedCustomer != null) {
      final cfg = ref.read(tallyConfigProvider).valueOrNull;
      try {
        final prog = await CounterCommands.getLedgerProgress(expectedCustomer);
        if (isCurrent()) {
          setState(() => _ledgerProgress = prog);
        }
      } catch (_) {}
      try {
        final activeClaim = await _ledgerRecovery.backend.getActiveClaim(
          customerId: expectedCustomer,
          expectedCompanyName: cfg?.companyName,
        );
        if (isCurrent()) {
          setState(() => _activeLedgerClaim = activeClaim);
        }
      } catch (_) {}
    }

    if (expectedCustomer == null || d.items.isEmpty) {
      if (isCurrent()) {
        setState(() {
          _liveQuote = null;
          _liveQuoteVersion = null;
          _liveQuoteFinancialRev = null;
          _quoteError = null;
          _quoting = false;
        });
      }
      return;
    }

    if (isCurrent()) {
      setState(() {
        _quoting = true;
        _quoteError = null;
      });
    }
    try {
      final payloads = d.items
          .map((i) => OrderLinePayload(variantId: i.variantId, qty: i.qty))
          .toList();
      final raw = await CounterCommands.previewQuoteRaw(
        customerId: expectedCustomer,
        items: payloads,
      );
      final q = MoneyQuote.fromRpc(raw);
      final qVer = raw['quote_version'] as String?;
      if (!isCurrent()) return;
      final prev = _priorQuotePaise ?? d.quotedPayablePaise;
      setState(() {
        _priorQuotePaise =
            (prev != null && prev != q.payablePaise) ? prev : null;
        _liveQuote = q;
        _liveQuoteVersion = qVer;
        _liveQuoteFinancialRev = expectedFinRev;
        _quoteError = null;
        _quoting = false;
      });
    } catch (e) {
      if (!isCurrent()) return;
      setState(() {
        _liveQuote = null;
        _liveQuoteVersion = null;
        _liveQuoteFinancialRev = null;
        _quoteError = describeCounterError(e);
        _quoting = false;
      });
    }
  }

  Future<void> _openNewCustomerDialog({
    String? prefillName,
    String? prefillGstin,
    TallyLedger? linkLedger,
    TallyConfig? linkConfig,
  }) async {
    if (_isBusy) return;
    final created = await showDialog<Customer>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _NewCounterCustomerDialog(
        prefillName: prefillName,
        prefillGstin: prefillGstin,
        linkLedger: linkLedger,
        linkConfig: linkConfig,
      ),
    );
    if (created != null && mounted) {
      await _selectCustomer(created);
    }
  }

  Future<void> _openTallyDebtorSearch(TallyCapabilityState cap) async {
    if (_isBusy) return;
    final cfg = cap.tallyConfig;
    if (cfg == null) return;
    final picked = await showDialog<TallyLedger>(
      context: context,
      builder: (_) => _TallyDebtorSearchDialog(config: cfg),
    );
    if (picked == null || !mounted) return;
    final guid = (picked.guid ?? '').trim();
    if (guid.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Selected Tally ledger has no verified GUID and cannot be linked.'),
          backgroundColor: AppTheme.errorRed,
        ),
      );
      return;
    }
    if (!picked.billWise) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            picked.isBillWiseExplicitlyDisabled
                ? 'Ledger "${picked.name}" has bill-wise details OFF. Enable "Maintain balances bill-by-bill" in Tally before linking.'
                : 'Bill-wise status is unavailable for "${picked.name}". Update the Tally worker or refresh from Tally before linking.',
          ),
          backgroundColor: AppTheme.warningOrange,
        ),
      );
      return;
    }

    // Exact server-backed identity lookup independent of paginated display search (Fix 2).
    try {
      final lookup = await CounterCommands.findCustomerByTallyIdentity(
        companyName: cfg.companyName,
        guid: guid,
        ledgerName: picked.name,
      );
      if (!mounted) return;

      if (lookup.guidMatches.length > 1) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Conflict: multiple app customers share this Tally GUID. Resolve in Admin → Customers.',
            ),
            backgroundColor: AppTheme.errorRed,
          ),
        );
        return;
      }

      if (lookup.guidMatches.length == 1) {
        final match = lookup.guidMatches.single;
        if (!match.isActive) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Linked customer "${match.name}" is inactive/disabled. Ask an administrator to review.',
              ),
              backgroundColor: AppTheme.errorRed,
            ),
          );
          return;
        }
        final lGstin = (picked.gstin ?? '').trim().toUpperCase();
        final cGstin = (match.gstin ?? '').trim().toUpperCase();
        if (lGstin.isNotEmpty && cGstin.isNotEmpty && lGstin != cGstin) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Conflict: matched GUID has a different GSTIN than the Tally ledger. Review before billing.',
              ),
              backgroundColor: AppTheme.errorRed,
            ),
          );
          return;
        }
        await _selectCustomer(match);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Selected linked customer "${match.name}" (verified GUID).'),
              backgroundColor: AppTheme.statusSuccess,
            ),
          );
        }
        return;
      }

      // NEVER fall back to matching name when GUIDs disagree (Fix 2).
      if (lookup.nameMatches.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Conflict: "${picked.name}" matches an existing customer by name, not by Tally GUID. Review manually instead of auto-linking.',
            ),
            backgroundColor: AppTheme.warningOrange,
          ),
        );
        return;
      }

      // Genuinely Tally-only debtor: preview dialog to collect missing fields and create/link.
      await _openNewCustomerDialog(
        prefillName: picked.name,
        prefillGstin: picked.gstin,
        linkLedger: picked,
        linkConfig: cfg,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(describeCounterError(e)),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    }
  }

  Future<void> _handleLedgerAction(TallyCapabilityState cap, LedgerActionKind kind) async {
    if (_isBusy) return;
    switch (kind) {
      case LedgerActionKind.create:
        await _createDebtorInTally(cap);
      case LedgerActionKind.checkLedger:
      case LedgerActionKind.resumeVerification:
      case LedgerActionKind.reviewConflict:
        await _recoverLedgerInTally(cap);
      case LedgerActionKind.verified:
      case LedgerActionKind.blocked:
        return;
    }
  }

  Future<void> _applyLedgerOutcome({
    required CounterDraft originatingDraft,
    required TallyConfig cfg,
    required LedgerOpOutcome outcome,
  }) async {
    if (!mounted ||
        _userId != originatingDraft.ownerUserId ||
        _draft?.draftId != originatingDraft.draftId ||
        _draft?.customerId != originatingDraft.customerId) {
      return;
    }

    if (outcome.isVerified &&
        outcome.ledgerName != null &&
        outcome.ledgerGuid != null) {
      final updated = _draft!.withCustomer(
        id: originatingDraft.customerId,
        name: originatingDraft.customerName,
        gstin: originatingDraft.customerGstin,
        stateCode: originatingDraft.customerStateCode,
        regType: originatingDraft.customerRegType,
        tallyLedger: outcome.ledgerName,
        tallyGuid: outcome.ledgerGuid,
      );
      await _persistDraft(updated);
      await _refreshLinksAndQuote();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(outcome.message),
            backgroundColor: AppTheme.statusSuccess,
          ),
        );
      }
      return;
    }

    if (outcome.status == LedgerOpOutcomeStatus.existingFound &&
        outcome.existingLedger != null) {
      final existing = outcome.existingLedger!;
      final link = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Existing Tally Ledger Found'),
          content: Text(
            '${outcome.message}\n\n'
            'Ledger: ${existing.name}\n'
            'GUID: ${existing.guid ?? "missing"}\n'
            'Bill-wise: ${existing.billWise ? "ON" : existing.isBillWiseExplicitlyDisabled ? "OFF (blocked)" : "Unknown (blocked)"}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: existing.billWise && (existing.guid ?? '').trim().isNotEmpty
                  ? () => Navigator.pop(ctx, true)
                  : null,
              child: const Text('Verify & Link Existing'),
            ),
          ],
        ),
      );
      if (link == true && mounted) {
        final linkOutcome = await _ledgerRecovery.verifyAndLinkExistingLedger(
          config: cfg,
          userId: originatingDraft.ownerUserId,
          customerId: originatingDraft.customerId!,
          customerGstin: originatingDraft.customerGstin,
          ledger: existing,
        );
        await _applyLedgerOutcome(
          originatingDraft: originatingDraft,
          cfg: cfg,
          outcome: linkOutcome,
        );
      }
      return;
    }

    await _refreshLinksAndQuote();
    if (mounted) {
      final isError = outcome.status == LedgerOpOutcomeStatus.conflict ||
          outcome.status == LedgerOpOutcomeStatus.blocked;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(outcome.message),
          backgroundColor: isError ? AppTheme.errorRed : AppTheme.warningOrange,
        ),
      );
    }
  }

  /// Read-only recovery handler invoked by "Check Ledger", "Resume Verification",
  /// and "Review Ledger Conflict". NEVER creates a Tally ledger (`Fix 2`).
  Future<void> _recoverLedgerInTally(TallyCapabilityState cap) async {
    final d = _draft;
    final cfg = cap.tallyConfig;
    final uid = _userId;
    if (d == null || d.customerId == null || cfg == null || uid == null || _isBusy) {
      return;
    }
    setState(() => _recoveringLedger = true);
    try {
      final outcome = await _ledgerRecovery.recoverExistingLedgerOperation(
        config: cfg,
        userId: uid,
        customerId: d.customerId!,
        customerGstin: d.customerGstin,
        fallbackLedgerName: d.customerName ?? '',
      );
      await _applyLedgerOutcome(originatingDraft: d, cfg: cfg, outcome: outcome);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(describeCounterError(e)),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _recoveringLedger = false);
    }
  }

  Future<void> _createDebtorInTally(TallyCapabilityState cap) async {
    final d = _draft;
    final cfg = cap.tallyConfig;
    final uid = _userId;
    if (d == null || d.customerId == null || cfg == null || uid == null || _isBusy) {
      return;
    }
    final blocked = CounterLedgerRecoveryService.creationBlockedReason(cfg);
    if (blocked != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(blocked),
          backgroundColor: AppTheme.warningOrange,
        ),
      );
      return;
    }
    final ledgerName = d.customerName ?? '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create Debtor Ledger in Tally?'),
        content: Text(
          'Company: ${cfg.companyName}\n'
          'Ledger: $ledgerName\n\n'
          'This acquires an exclusive server claim, checks for existing ledgers first, '
          'creates a Sundry Debtor (bill-wise ON) in TallyPrime, and verifies its GUID & bill-wise flag via readback before linking.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Create & Verify Ledger'),
          ),
        ],
      ),
    );
    if (confirmed != true || _isBusy || !mounted) return;

    setState(() => _creatingLedger = true);
    try {
      final outcome = await _ledgerRecovery.createDebtorInTally(
        config: cfg,
        userId: uid,
        customer: Customer(
          id: d.customerId!,
          name: ledgerName,
          gstin: d.customerGstin,
          stateCode: d.customerStateCode,
          gstRegistrationType: d.customerRegType ?? 'UNKNOWN',
        ),
      );
      await _applyLedgerOutcome(originatingDraft: d, cfg: cfg, outcome: outcome);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(describeCounterError(e)),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _creatingLedger = false);
    }
  }

  bool _capabilityMatches(TallyCapabilityState current, TallyCapabilityState initial) {
    if (!current.canIssueInvoice || current.issuerMode != initial.issuerMode) {
      return false;
    }
    if (initial.issuerMode == TallyIssuerMode.tally) {
      final curCfg = current.tallyConfig;
      final initCfg = initial.tallyConfig;
      if (curCfg == null || initCfg == null) return false;
      return curCfg.companyName.trim().toLowerCase() ==
              initCfg.companyName.trim().toLowerCase() &&
          (curCfg.companyGuid ?? '').trim().toLowerCase() ==
              (initCfg.companyGuid ?? '').trim().toLowerCase() &&
          curCfg.configVersion == initCfg.configVersion &&
          curCfg.workerModeEnabled == initCfg.workerModeEnabled &&
          curCfg.directClientTallyDisabled == initCfg.directClientTallyDisabled;
    }
    return true;
  }

  TallyCapabilityState _readCurrentCapability() => TallyCapabilityPolicy.evaluate(
        tallyAsync: ref.read(tallyConfigProvider),
        settingsAsync: ref.read(appSettingsProvider),
      );

  Future<void> _submitAndProceed(TallyCapabilityState cap) async {
    var d = _draft;
    if (d == null || _isBusy) return;

    // Already created an order for this draft: always allow safe recovery/resumption (Fix 4).
    if (d.remoteOrderId != null) {
      _navigateToOrder(d.remoteOrderId!, cap.appSettings);
      return;
    }

    // Fix 4: Authoritative capability gate — NEVER infer standalone from non-Tally mode!
    final initialCap = _readCurrentCapability();
    if (!initialCap.canIssueInvoice || !cap.canIssueInvoice) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            initialCap.blockedReason ??
                cap.blockedReason ??
                'Invoice issuing is currently unavailable. Refresh configuration before creating a new order.',
          ),
          backgroundColor: AppTheme.errorRed,
        ),
      );
      return;
    }

    // Flush any pending debounced notes edit durably BEFORE capturing snapshot.
    final notesFlushed = await _flushPendingNotes();
    if (!notesFlushed || !mounted) return;
    d = _draft;
    if (d == null || d.customerId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select or add a buyer first.')),
      );
      return;
    }
    if (d.items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add at least one product to the bill.')),
      );
      return;
    }

    // Reconcile any prior uncertain/approved submission BEFORE attempting a new submit.
    if (d.approvalPending || d.submitUncertain) {
      final reconciled = await _reconcileDraftIfUnresolved(d);
      if (!mounted || reconciled == null) return;
      d = reconciled;
      if (d.remoteOrderId != null) {
        _navigateToOrder(d.remoteOrderId!, initialCap.appSettings);
        return;
      }
      if (d.submitUncertain) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Previous order submission status could not be confirmed yet. Check Order Queue or retry when connected.',
            ),
            backgroundColor: AppTheme.warningOrange,
          ),
        );
        return;
      }
    }

    final q = _liveQuote;
    final qVer = _liveQuoteVersion;
    if (q == null ||
        qVer == null ||
        _liveQuoteFinancialRev != d.financialRevision) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Wait for a valid server quote before billing.'),
        ),
      );
      return;
    }

    final isTallyMode = initialCap.canIssueTallyInvoice;
    if (isTallyMode) {
      final cfg = initialCap.tallyConfig;
      if (cfg == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Tally configuration is unavailable. Reload Tally Settings.'),
            backgroundColor: AppTheme.errorRed,
          ),
        );
        return;
      }
      if ((d.customerTallyLedger ?? '').trim().isEmpty ||
          (d.customerTallyGuid ?? '').trim().isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Link a verified Tally debtor ledger (with GUID and bill-wise ON) before issuing in Tally mode.',
            ),
            backgroundColor: AppTheme.warningOrange,
          ),
        );
        return;
      }
      final unmapped = d.items
          .where((i) => !(_stockAvail[i.variantId]?.isMapped ?? false))
          .toList();
      if (unmapped.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${unmapped.length} item(s) missing Tally stock links. Tap "Match This Order" first.',
            ),
            backgroundColor: AppTheme.warningOrange,
          ),
        );
        return;
      }

      // Live bill-wise, duplicate-name & authoritative ownership preflight (Fix 2).
      if (mounted) setState(() => _preflightingBillwise = true);
      final BillWisePreflightResult preflight;
      try {
        preflight = await _ledgerRecovery.verifyLedgerBillWiseEligibility(
          config: cfg,
          customerId: d.customerId!,
          customerGstin: d.customerGstin,
          expectedLedgerName: d.customerTallyLedger,
          expectedGuid: d.customerTallyGuid,
        );
      } finally {
        if (mounted) setState(() => _preflightingBillwise = false);
      }
      if (!mounted || _draft?.draftId != d.draftId) return;
      if (!preflight.eligible) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(preflight.message),
            backgroundColor: AppTheme.errorRed,
          ),
        );
        return;
      }
      // Revalidate capability after async preflight (Fix 4).
      if (!_capabilityMatches(_readCurrentCapability(), initialCap)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Invoice configuration changed during verification. Refresh and try again.'),
            backgroundColor: AppTheme.warningOrange,
          ),
        );
        return;
      }
    }

    // Capture one immutable snapshot for the entire confirm/approve/submit flow.
    final snap = _CounterSubmissionSnapshot(
      ownerUserId: d.ownerUserId,
      draftId: d.draftId,
      financialRevision: d.financialRevision,
      customerId: d.customerId!,
      customerName: d.customerName ?? '',
      customerGstin: d.customerGstin,
      customerTallyLedger: d.customerTallyLedger,
      customerTallyGuid: d.customerTallyGuid,
      items: List<CounterDraftItem>.unmodifiable(d.items),
      notes: d.notes.trim(),
      quote: q,
      quoteVersion: qVer,
      isTallyMode: isTallyMode,
      tallyConfig: initialCap.tallyConfig,
      appSettings: initialCap.appSettings,
    );

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Counter Sale'),
        content: Text(
          'Buyer: ${snap.customerName}\n'
          'Items: ${snap.items.length} SKU(s)\n'
          'Taxable: ${_currencyFmt.format(snap.quote.taxablePaise / 100)}\n'
          'Tax (${snap.quote.taxRegime}): ${_currencyFmt.format(snap.quote.totalTaxPaise / 100)}\n'
          'Round off: ${_currencyFmt.format(snap.quote.roundOffPaise / 100)}\n'
          'Payable: ${_currencyFmt.format(snap.quote.payablePaise / 100)}\n'
          '${snap.notes.isNotEmpty ? "Notes: ${snap.notes}\n" : ""}\n'
          '${snap.isTallyMode ? "Next step opens invoice review to post 1 Sales Voucher in TallyPrime (${snap.tallyConfig?.companyName})." : "Next step opens standalone invoice generation (no Tally voucher)."}\n'
          'Invoices are NOT marked paid automatically.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirm & Continue'),
          ),
        ],
      ),
    );
    if (confirm != true || _isBusy || !mounted || _userId != snap.ownerUserId) {
      return;
    }

    // Revalidate capability immediately before persisting intent & approving (Fix 4).
    if (!_capabilityMatches(_readCurrentCapability(), initialCap)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Invoice configuration changed before confirmation. Refresh and try again.'),
          backgroundColor: AppTheme.warningOrange,
        ),
      );
      return;
    }

    setState(() => _submitting = true);
    var approvedDraft = d.copyWith(
      approvalPending: true,
      submitUncertain: false,
      quotedVersion: snap.quoteVersion,
      quotedPayablePaise: snap.quote.payablePaise,
    );
    final persistedBeforeSend = await _persistDraft(approvedDraft);
    if (!persistedBeforeSend) {
      if (mounted) {
        setState(() => _submitting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not save draft recovery state on this device. Order was NOT submitted; your basket is preserved.',
            ),
            backgroundColor: AppTheme.errorRed,
          ),
        );
      }
      return;
    }

    try {
      final payloads = snap.payloads;
      await CounterCommands.approveCheckout(
        customerId: snap.customerId,
        draftId: snap.draftId,
        items: payloads,
        quoteVersion: snap.quoteVersion,
      );

      // Revalidate capability immediately after approval and before submit (Fix 4).
      if (!_capabilityMatches(_readCurrentCapability(), initialCap)) {
        await _persistDraft(
          approvedDraft.copyWith(approvalPending: true, submitUncertain: false),
          updateState: _draft?.draftId == snap.draftId,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Invoice configuration changed before order submission. Order was NOT submitted.'),
              backgroundColor: AppTheme.warningOrange,
            ),
          );
        }
        return;
      }

      final receipt = await CounterCommands.submitCounterOrder(
        customerId: snap.customerId,
        localDraftId: snap.draftId,
        items: payloads,
        expectedQuote: snap.quote,
        notes: snap.notes,
      );
      if (receipt.orderId.isEmpty) {
        throw StateError('Missing order ID in server receipt.');
      }
      final notice = receipt.stockNotice;
      final bound = approvedDraft.copyWith(
        remoteOrderId: receipt.orderId,
        approvalPending: false,
        submitUncertain: false,
        stockNotice: notice,
      );
      await _persistDraft(bound, updateState: _draft?.draftId == snap.draftId);
      // Guard UI feedback & navigation strictly to originating user + draft (Fix 3).
      if (mounted &&
          _userId == snap.ownerUserId &&
          _draft?.draftId == snap.draftId) {
        final noticeSuffix = notice == 'SHORT'
            ? ' · ⚠ Stock shortage detected'
            : notice == 'UNKNOWN'
                ? ' · Stock availability unverified'
                : '';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Counter order #${receipt.orderId.substring(0, 8)} ready for invoicing$noticeSuffix.',
            ),
            backgroundColor:
                notice == 'SHORT' ? AppTheme.warningOrange : AppTheme.statusSuccess,
          ),
        );
        _navigateToOrder(receipt.orderId, snap.appSettings);
      }
    } catch (e) {
      await _persistDraft(
        approvedDraft.copyWith(submitUncertain: true),
        updateState: _draft?.draftId == snap.draftId,
      );
      if (mounted &&
          _userId == snap.ownerUserId &&
          _draft?.draftId == snap.draftId) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(describeCounterError(e)),
            backgroundColor: AppTheme.errorRed,
          ),
        );
        await _refreshLinksAndQuote();
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _navigateToOrder(String orderId, AppSettings? settings) {
    final requireChit = settings?.requireChitBeforeInvoice ?? true;
    if (requireChit) {
      context.push(
        BillingPaths.of(context).orderDetail.replaceFirst(':orderId', orderId),
      );
    } else {
      context.push(
        BillingPaths.of(context).invoice.replaceFirst(':orderId', orderId),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final tallyAsync = ref.watch(tallyConfigProvider);
    final settingsAsync = ref.watch(appSettingsProvider);
    final cap = TallyCapabilityPolicy.evaluate(
      tallyAsync: tallyAsync,
      settingsAsync: settingsAsync,
    );
    final isTallyMode = cap.issuerMode == TallyIssuerMode.tally;

    if (_loadingDrafts || _draft == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final d = _draft!;
    final unmappedCount = isTallyMode
        ? d.items
            .where((i) => !(_stockAvail[i.variantId]?.isMapped ?? false))
            .length
        : 0;

    final leftColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildBuyerCard(d, cap, isTallyMode),
        const SizedBox(height: 12),
        _buildProductSearchCard(d, isTallyMode),
      ],
    );

    final rightColumn = _buildBasketAndQuoteCard(
      d,
      cap,
      isTallyMode,
      unmappedCount,
    );

    return PopScope(
      canPop: _allowPopOnce || (!_isBusy && !_notesDirty && !_exitDialogOpen),
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) {
          _allowPopOnce = false;
          return;
        }
        await CounterBillingExitGuard.requestExit(popNavigatorOnAllow: true);
      },
      child: Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: Responsive.headerPadding(context),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(
                bottom: BorderSide(color: AppTheme.cardBorder, width: 1),
              ),
            ),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'New Bill (Counter Sale)',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    Text(
                      'Draft ${d.draftId.substring(0, 12)} · '
                      '${isTallyMode ? "Tally: ${cap.tallyConfig?.companyName}" : "Mode: ${cap.issuerMode.name.toUpperCase()}"}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    if (_savedDrafts.length > 1)
                      PopupMenuButton<CounterDraft>(
                        enabled: !_isBusy,
                        tooltip: 'Saved drafts',
                        onSelected: _switchDraft,
                        itemBuilder: (_) => _savedDrafts
                            .map(
                              (s) => PopupMenuItem(
                                value: s,
                                child: Text(
                                  '${s.customerName ?? "No buyer"} · ${s.items.length} item(s)',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        child: Chip(
                          avatar: const Icon(Icons.folder_open, size: 16),
                          label: Text('Drafts (${_savedDrafts.length})'),
                        ),
                      ),
                    AppSecondaryButton(
                      label: 'New Draft',
                      icon: Icons.add,
                      height: 36,
                      onPressed: _isBusy ? null : _newDraft,
                    ),
                    AppSecondaryButton(
                      label: 'Discard',
                      icon: Icons.delete_outline,
                      height: 36,
                      onPressed: _isBusy ? null : _discardCurrentDraft,
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 960;
                final pad = Responsive.pagePadding(context);
                if (wide) {
                  return SingleChildScrollView(
                    padding: pad,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(flex: 7, child: leftColumn),
                        const SizedBox(width: 16),
                        Expanded(flex: 5, child: rightColumn),
                      ],
                    ),
                  );
                }
                return SingleChildScrollView(
                  padding: pad,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      leftColumn,
                      const SizedBox(height: 16),
                      rightColumn,
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildBuyerCard(
    CounterDraft d,
    TallyCapabilityState cap,
    bool isTallyMode,
  ) {
    final hasBuyer = d.customerId != null;
    final missingLedger = isTallyMode &&
        hasBuyer &&
        ((d.customerTallyLedger ?? '').trim().isEmpty ||
            (d.customerTallyGuid ?? '').trim().isEmpty);

    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                '1. Buyer',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              Wrap(
                spacing: 8,
                children: [
                  if (isTallyMode)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.sync_alt, size: 16),
                      label: const Text('Tally Debtors'),
                      onPressed: _isBusy ? null : () => _openTallyDebtorSearch(cap),
                    ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.person_add_outlined, size: 16),
                    label: const Text('New Customer'),
                    onPressed: _isBusy ? null : () => _openNewCustomerDialog(),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (hasBuyer)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.accentTint.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  const Icon(Icons.storefront_outlined,
                      color: AppTheme.accentPrimary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          d.customerName ?? '',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          [
                            d.customerRegType ?? 'UNKNOWN',
                            if ((d.customerGstin ?? '').isNotEmpty)
                              'GSTIN ${d.customerGstin}',
                            if ((d.customerStateCode ?? '').isNotEmpty)
                              'State ${d.customerStateCode}',
                            if ((d.customerTallyLedger ?? '').isNotEmpty)
                              'Tally: ${d.customerTallyLedger}',
                          ].join(' · '),
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (missingLedger)
                    Builder(builder: (_) {
                      final action = resolveLedgerAction(
                        isTallyMode: isTallyMode,
                        config: cap.tallyConfig,
                        draft: d,
                        activeClaim: _activeLedgerClaim ??
                            (_ledgerProgress?['status'] != null
                                ? {'state': _ledgerProgress!['status']}
                                : null),
                      );
                      final isWorking = _creatingLedger || _recoveringLedger;
                      final icon = switch (action.kind) {
                        LedgerActionKind.checkLedger => Icons.fact_check_outlined,
                        LedgerActionKind.resumeVerification => Icons.sync_outlined,
                        LedgerActionKind.reviewConflict => Icons.warning_amber_rounded,
                        LedgerActionKind.blocked => Icons.block_outlined,
                        _ => Icons.cloud_upload_outlined,
                      };
                      return TextButton.icon(
                        onPressed: (_isBusy || action.kind == LedgerActionKind.blocked)
                            ? null
                            : () => _handleLedgerAction(cap, action.kind),
                        icon: isWorking
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : Icon(icon, size: 16),
                        label: Text(action.label),
                      );
                    }),
                ],
              ),
            ),
          const SizedBox(height: 10),
          TextField(
            controller: _customerCtrl,
            enabled: !_isBusy && d.remoteOrderId == null,
            decoration: const InputDecoration(
              labelText: 'Search app customers (name, phone, GSTIN)',
              prefixIcon: Icon(Icons.search, size: 18),
              isDense: true,
            ),
            onChanged: _onCustomerQueryChanged,
          ),
          if (_searchingCustomers)
            const Padding(
              padding: EdgeInsets.all(8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (_customerResults.isNotEmpty) ...[
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _customerResults.length,
                itemBuilder: (_, i) {
                  final c = _customerResults[i];
                  return ListTile(
                    dense: true,
                    title: Text(c.name),
                    subtitle: Text(
                      [
                        if ((c.phone ?? '').isNotEmpty) c.phone!,
                        if ((c.gstin ?? '').isNotEmpty) c.gstin!,
                        if ((c.tallyLedgerName ?? '').isNotEmpty)
                          'Tally: ${c.tallyLedgerName}',
                      ].join(' · '),
                    ),
                    trailing: const Text('Select'),
                    onTap: _isBusy ? null : () => _selectCustomer(c),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProductSearchCard(CounterDraft d, bool isTallyMode) {
    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                '2. Add Products (brand, series, SKU, name)',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.grid_view_rounded, size: 17),
                label: const Text('Browse Catalog'),
                onPressed: (_isBusy || d.remoteOrderId != null)
                    ? null
                    : () => _openCatalogPicker(isTallyMode),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _productCtrl,
            decoration: const InputDecoration(
              hintText: 'Search catalog products...',
              prefixIcon: Icon(Icons.search, size: 18),
              isDense: true,
            ),
            onChanged: _onProductQueryChanged,
          ),
          if (_searchingProducts)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (_productResults.isNotEmpty) ...[
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 340),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _productResults.length.clamp(0, 50),
                itemBuilder: (_, i) {
                  final v = _productResults[i];
                  return ListTile(
                    dense: true,
                    title: Text(
                      v.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      '${v.catalogBrand ?? "—"} / ${v.catalogSeries ?? "—"} · '
                      'SKU ${v.sku ?? "unassigned"} · '
                      'MRP ${_currencyFmt.format(v.mrp)} · '
                      'GST ${v.gstRatePct.toStringAsFixed(0)}% · '
                      'Pack ${v.stdPkgQty} ${v.tallyUnit}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    trailing: FilledButton.tonal(
                      onPressed: (_isBusy || d.remoteOrderId != null)
                          ? null
                          : () => _addProduct(v),
                      child: const Text('Add'),
                    ),
                  );
                },
              ),
            ),
            if (_productPage > 0 || _productResults.length > 50)
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    icon: const Icon(Icons.chevron_left),
                    onPressed: _productPage == 0
                        ? null
                        : () =>
                            _runProductSearch(_productCtrl.text, _productPage - 1),
                  ),
                  Text('Page ${_productPage + 1}'),
                  IconButton(
                    icon: const Icon(Icons.chevron_right),
                    onPressed: _productResults.length <= 50
                        ? null
                        : () =>
                            _runProductSearch(_productCtrl.text, _productPage + 1),
                  ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildBasketAndQuoteCard(
    CounterDraft d,
    TallyCapabilityState cap,
    bool isTallyMode,
    int unmappedCount,
  ) {
    final q = _liveQuote;
    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '3. Bill Summary (${d.items.length} SKU)',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.refresh, size: 18),
                tooltip: 'Refresh quote & Tally links',
                onPressed: _isBusy ? null : _refreshLinksAndQuote,
              ),
            ],
          ),
          if (d.items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Text(
                'No items added yet. You can add products before or after choosing a buyer.',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 12.5),
              ),
            )
          else ...[
            for (final item in d.items) ...[
              Builder(builder: (_) {
                final avail = _stockAvail[item.variantId];
                final unlinked = isTallyMode && !(avail?.isMapped ?? false);
                final stockLabel = switch (avail?.status) {
                  'VERIFIED' =>
                    'Avail: ${avail!.availableQty?.toStringAsFixed(0)} ${avail.unit}'
                        '${(avail.availableQty ?? 0) < item.qty ? " (SHORT)" : ""}',
                  'ZERO' => 'Stock: 0 ${avail!.unit} (SHORT)',
                  'NEGATIVE' =>
                    'Stock: ${avail!.observedQty?.toStringAsFixed(2)} ${avail.unit} (NEGATIVE)',
                  'UNRECONCILED' =>
                    'Stock: unreconciled open orders (${avail!.unit})',
                  'STALE' => 'Stock: stale observation (>24h)',
                  'UNMAPPED' => 'Tally stock link missing',
                  _ => 'Stock: unknown / unverified',
                };
                final stockColor = switch (avail?.status) {
                  'VERIFIED' when (avail?.availableQty ?? 0) >= item.qty =>
                    AppTheme.statusSuccess,
                  'UNMAPPED' || 'NEGATIVE' || 'ZERO' => AppTheme.errorRed,
                  _ => AppTheme.warningOrange,
                };
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                            Text(
                              '${item.brandName ?? "—"} / ${item.seriesName ?? "—"} · SKU ${item.sku ?? "—"} · ${_currencyFmt.format(item.mrp)}',
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppTheme.textSecondary,
                              ),
                            ),
                            Text(
                              stockLabel,
                              style: TextStyle(
                                fontSize: 11,
                                color: unlinked ? AppTheme.errorRed : stockColor,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                      AppQtyStepper(
                        value: item.qty,
                        onChanged: (_isBusy || d.remoteOrderId != null)
                            ? (_) {}
                            : (val) => _setItemQty(item.variantId, val),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline,
                            size: 18, color: AppTheme.errorRed),
                        onPressed: (_isBusy || d.remoteOrderId != null)
                            ? null
                            : () => _setItemQty(item.variantId, 0),
                      ),
                    ],
                  ),
                );
              }),
              const Divider(height: 1),
            ],
          ],
          if (unmappedCount > 0) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.statusPendingBg,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '$unmappedCount item(s) missing Tally stock link.',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  TextButton(
                    onPressed: _isBusy
                        ? null
                        : () async {
                            final saved = await _flushPendingNotes();
                            if (!saved || !mounted) return;
                            final restrictIds =
                                d.items.map((e) => e.variantId).toSet().toList();
                            await context.push(
                              BillingPaths.of(context).tallySync,
                              extra: restrictIds,
                            );
                            if (mounted) _refreshLinksAndQuote();
                          },
                    child: const Text('Match This Order'),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _notesCtrl,
            enabled: !_isBusy && d.remoteOrderId == null,
            maxLines: 2,
            decoration: InputDecoration(
              labelText: 'Counter Notes / PO ref (optional)',
              isDense: true,
              errorText: _notesError,
            ),
            onChanged: _onNotesChanged,
          ),
          if (_notesError != null)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _isBusy ? null : () => _flushPendingNotes(),
                icon: const Icon(Icons.refresh, size: 15),
                label: const Text('Retry Save Notes'),
              ),
            ),
          const SizedBox(height: 12),
          if (_quoting)
            const LinearProgressIndicator(minHeight: 2)
          else if (_quoteError != null)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFFEE2E2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _quoteError!,
                style: const TextStyle(color: AppTheme.errorRed, fontSize: 12),
              ),
            )
          else if (q != null) ...[
            if (_priorQuotePaise != null)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppTheme.statusPendingBg,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'Quote updated: was ${_currencyFmt.format(_priorQuotePaise! / 100)}, now ${_currencyFmt.format(q.payablePaise / 100)}. Review before confirming.',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
            _row('Taxable', _currencyFmt.format(q.taxablePaise / 100)),
            if (q.igstPaise > 0)
              _row('IGST', _currencyFmt.format(q.igstPaise / 100))
            else ...[
              _row('CGST', _currencyFmt.format(q.cgstPaise / 100)),
              _row('SGST', _currencyFmt.format(q.sgstPaise / 100)),
            ],
            _row('Round Off', _currencyFmt.format(q.roundOffPaise / 100)),
            const Divider(height: 14),
            _row(
              'TOTAL PAYABLE',
              _currencyFmt.format(q.payablePaise / 100),
              bold: true,
            ),
          ],
          const SizedBox(height: 14),
          if (d.remoteOrderId == null && !cap.canIssueInvoice)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFFEE2E2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline, color: AppTheme.errorRed, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      cap.blockedReason ?? 'Invoice issuing is currently unavailable.',
                      style: const TextStyle(color: AppTheme.errorRed, fontSize: 12),
                    ),
                  ),
                  TextButton(
                    onPressed: _isBusy
                        ? null
                        : () {
                            ref.invalidate(tallyConfigProvider);
                            ref.invalidate(appSettingsProvider);
                          },
                    child: const Text('Refresh'),
                  ),
                ],
              ),
            ),
          AppPrimaryButton(
            label: d.remoteOrderId != null
                ? 'Resume Order & Invoice'
                : cap.isLoading
                    ? 'Loading Configuration...'
                    : !cap.canIssueInvoice
                        ? 'Configuration Unavailable'
                        : _preflightingBillwise
                            ? 'Verifying Bill-Wise Ledger...'
                            : _reconcilingDraft
                                ? 'Checking Previous Submission...'
                                : cap.canIssueTallyInvoice
                                    ? 'Create Order & Issue Tally Invoice'
                                    : 'Create Order & Issue Standalone Invoice',
            icon: Icons.receipt_long_outlined,
            width: double.infinity,
            height: 46,
            isLoading: _submitting || _preflightingBillwise || _reconcilingDraft,
            onPressed: (_isBusy ||
                    (d.remoteOrderId == null &&
                        (!cap.canIssueInvoice ||
                            _quoting ||
                            _liveQuote == null ||
                            _liveQuoteFinancialRev != d.financialRevision)))
                ? null
                : () => _submitAndProceed(cap),
          ),
        ],
      ),
    );
  }

  Widget _row(String label, String value, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: bold ? 14 : 12.5,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
            Text(
              value,
              style: TextStyle(
                fontSize: bold ? 16 : 12.5,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
                color: bold ? AppTheme.accentPrimary : AppTheme.textPrimary,
              ),
            ),
          ],
        ),
      );
}

// ── Inline New Walk-In Customer Dialog ────────────────────────

class _NewCounterCustomerDialog extends StatefulWidget {
  final String? prefillName;
  final String? prefillGstin;
  final TallyLedger? linkLedger;
  final TallyConfig? linkConfig;

  const _NewCounterCustomerDialog({
    this.prefillName,
    this.prefillGstin,
    this.linkLedger,
    this.linkConfig,
  });

  @override
  State<_NewCounterCustomerDialog> createState() =>
      _NewCounterCustomerDialogState();
}

class _NewCounterCustomerDialogState extends State<_NewCounterCustomerDialog> {
  final _nameCtrl = TextEditingController();
  final _gstinCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _operationId = const Uuid().v4();

  String _regType = 'REGISTERED';
  String? _stateCode;
  bool _saving = false;
  bool _dupAck = false;
  List<Map<String, dynamic>> _duplicates = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameCtrl.text = widget.prefillName ?? '';
    final g = (widget.prefillGstin ?? '').trim().toUpperCase();
    _gstinCtrl.text = g;
    if (g.isNotEmpty) {
      _regType = 'REGISTERED';
      _stateCode = GstStates.gstinStateCode(g);
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _gstinCtrl.dispose();
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    _addressCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() => _error = null);
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Business or customer name is required.');
      return;
    }
    String? gstin;
    String? stateCode;
    if (_regType == 'REGISTERED') {
      final norm = GstStates.normalizeGstin(_gstinCtrl.text);
      if (!GstStates.isValidGstin(norm)) {
        setState(() => _error = 'Enter a valid 15-character GSTIN.');
        return;
      }
      gstin = norm;
      stateCode = GstStates.gstinStateCode(norm);
    } else {
      if (!GstStates.isValidStateCode(_stateCode)) {
        setState(() => _error = 'Select place-of-supply state code.');
        return;
      }
      stateCode = _stateCode;
    }

    setState(() => _saving = true);
    try {
      if (!_dupAck) {
        final dups = await CounterCommands.checkDuplicates(
          name: name,
          phone: _phoneCtrl.text,
          gstin: gstin,
        );
        if (dups.isNotEmpty) {
          setState(() {
            _duplicates = dups;
            _saving = false;
            _error = dups.any((d) => d['match_reason'] == 'GSTIN')
                ? 'A customer with this GSTIN already exists. Cancel and select that customer instead.'
                : 'Possible matching customer(s) found below. Review and check confirmation to create a separate record.';
          });
          return;
        }
      }

      final created = await CounterCommands.createCounterCustomer(
        operationId: _operationId,
        name: name,
        gstRegistrationType: _regType,
        gstin: gstin,
        stateCode: stateCode,
        phone: _phoneCtrl.text,
        email: _emailCtrl.text,
        address: _addressCtrl.text,
        tallyLedgerName: widget.linkLedger?.name,
        tallyGuid: widget.linkLedger?.guid,
        expectedConfigVersion: widget.linkConfig?.configVersion,
        expectedCompanyName: widget.linkConfig?.companyName,
        confirmDuplicateAck: _dupAck,
      );
      if (mounted) Navigator.pop(context, created);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeCounterError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasGstinDup = _duplicates.any((d) => d['match_reason'] == 'GSTIN');
    return AlertDialog(
      title: Text(
        widget.linkLedger != null
            ? 'Create & Link Tally Debtor'
            : 'New Walk-In Customer',
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.linkLedger != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    'Linking to ${widget.linkConfig?.companyName}: '
                    '${widget.linkLedger!.name} (GUID: ${widget.linkLedger!.guid ?? "missing"})',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.accentPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              const Text(
                'No app account, login, invitation, or unlimited credit is created.',
                style: TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(labelText: 'Business / Buyer Name *'),
              ),
              const SizedBox(height: 10),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'REGISTERED', label: Text('GST Registered')),
                  ButtonSegment(value: 'UNREGISTERED', label: Text('Unregistered')),
                ],
                selected: {_regType},
                onSelectionChanged: (s) => setState(() {
                  _regType = s.first;
                  _error = null;
                }),
              ),
              const SizedBox(height: 10),
              if (_regType == 'REGISTERED')
                TextField(
                  controller: _gstinCtrl,
                  textCapitalization: TextCapitalization.characters,
                  maxLength: 15,
                  decoration: const InputDecoration(labelText: 'GSTIN (15 chars) *'),
                )
              else
                DropdownButtonFormField<String>(
                  initialValue: _stateCode,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Place of Supply State *'),
                  items: GstStates.codes.entries
                      .map((e) => DropdownMenuItem(
                            value: e.key,
                            child: Text('${e.key} — ${e.value}'),
                          ))
                      .toList(),
                  onChanged: (v) => setState(() => _stateCode = v),
                ),
              const SizedBox(height: 8),
              TextField(
                controller: _phoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Phone (optional)'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _addressCtrl,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Billing Address'),
              ),
              if (_duplicates.isNotEmpty) ...[
                const SizedBox(height: 10),
                for (final dup in _duplicates)
                  Text(
                    '• [${dup['match_reason']}] ${dup['name']} '
                    '(${dup['phone'] ?? "no phone"}, ${dup['gstin'] ?? "no GSTIN"}, ${dup['lifecycle_state']})',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                if (!hasGstinDup)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _dupAck,
                    onChanged: (v) => setState(() => _dupAck = v ?? false),
                    title: const Text(
                      'I verified this is a distinct buyer',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: const TextStyle(color: AppTheme.errorRed, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: (_saving || (hasGstinDup)) ? null : _submit,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : const Text('Create Customer'),
        ),
      ],
    );
  }
}

// ── Tally Debtor Search Dialog ────────────────────────────────

class _TallyDebtorSearchDialog extends StatefulWidget {
  final TallyConfig config;
  const _TallyDebtorSearchDialog({required this.config});

  @override
  State<_TallyDebtorSearchDialog> createState() =>
      _TallyDebtorSearchDialogState();
}

class _TallyDebtorSearchDialogState extends State<_TallyDebtorSearchDialog> {
  List<TallyLedger> _ledgers = const [];
  bool _loading = true;
  String? _error;
  String _search = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final gw = TallyGateway.forConfig(widget.config);
      final rows = await gw.fetchLedgers(widget.config.companyName);
      if (mounted) {
        setState(() {
          _ledgers = rows;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Could not load debtor ledgers from Tally (${widget.config.companyName}).';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.trim().toLowerCase();
    final filtered = _ledgers
        .where(
          (l) =>
              q.isEmpty ||
              l.name.toLowerCase().contains(q) ||
              (l.gstin ?? '').toLowerCase().contains(q),
        )
        .toList();

    return AlertDialog(
      title: Row(
        children: [
          Expanded(child: Text('Tally Debtors · ${widget.config.companyName}')),
          IconButton(
            tooltip: 'Refresh ledgers',
            icon: const Icon(Icons.refresh, size: 18),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      content: SizedBox(
        width: 480,
        height: 360,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(
                    child: Text(
                      _error!,
                      style: const TextStyle(color: AppTheme.errorRed),
                    ),
                  )
                : Column(
                    children: [
                      TextField(
                        decoration: InputDecoration(
                          labelText: 'Search ${_ledgers.length} Tally ledgers',
                          prefixIcon: const Icon(Icons.search, size: 18),
                          isDense: true,
                        ),
                        onChanged: (v) => setState(() => _search = v),
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        child: ListView.builder(
                          itemCount: filtered.length,
                          itemBuilder: (_, i) {
                            final l = filtered[i];
                            final hasGuid = (l.guid ?? '').trim().isNotEmpty;
                            final eligible = hasGuid && l.billWise;
                            final bwLabel = l.billWise
                                ? 'Bill-wise ON'
                                : l.isBillWiseExplicitlyDisabled
                                    ? 'Bill-wise OFF (blocked)'
                                    : 'Bill-wise unverified (blocked)';
                            return ListTile(
                              dense: true,
                              enabled: eligible,
                              title: Text(l.name),
                              subtitle: Text(
                                'GUID: ${hasGuid ? l.guid : "missing"}'
                                '${(l.gstin ?? '').isNotEmpty ? " · GSTIN ${l.gstin}" : ""}'
                                ' · $bwLabel',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: eligible ? AppTheme.textSecondary : AppTheme.warningOrange,
                                ),
                              ),
                              trailing: Icon(
                                eligible ? Icons.check_circle_outline : Icons.block_outlined,
                                size: 16,
                                color: eligible ? AppTheme.statusSuccess : AppTheme.warningOrange,
                              ),
                              onTap: eligible ? () => Navigator.pop(context, l) : null,
                            );
                          },
                        ),
                      ),
                    ],
                  ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
