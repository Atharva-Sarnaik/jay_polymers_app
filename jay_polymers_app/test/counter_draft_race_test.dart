import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/features/accountant/providers/counter_draft_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Draft concurrency & tombstones (Fix 3)', () {
    test('deleted draft is NEVER resurrected by a delayed save', () async {
      final d = CounterDraft.create(ownerUserId: 'acct-1').copyWith(
        items: const [
          CounterDraftItem(
            variantId: 'v-a',
            name: 'Ball Valve 1in',
            mrp: 100,
            qty: 2,
          ),
        ],
      );
      await CounterDraftStore.saveDraft(d);
      final stale = d.copyWith(notes: 'delayed save after delete');

      await CounterDraftStore.deleteDraft('acct-1', d.draftId);
      await CounterDraftStore.saveDraft(stale);

      expect(await CounterDraftStore.loadAll('acct-1'), isEmpty);
    });

    test('rapid overlapping saves across two drafts preserve both without cross-overwrite', () async {
      final a = CounterDraft.create(ownerUserId: 'acct-1').withNotes('A-1');
      final b = CounterDraft.create(ownerUserId: 'acct-1').withNotes('B-1');
      final a2 = a.withNotes('A-2');
      final b2 = b.withNotes('B-2');

      await Future.wait([
        CounterDraftStore.saveDraft(a2),
        CounterDraftStore.saveDraft(b2),
        CounterDraftStore.saveDraft(a),
        CounterDraftStore.saveDraft(b),
      ]);

      final all = {for (final d in await CounterDraftStore.loadAll('acct-1')) d.draftId: d};
      expect(all.keys, {a.draftId, b.draftId});
      expect(all[a.draftId]!.notes, 'A-2');
      expect(all[b.draftId]!.notes, 'B-2');
    });

    test('user isolation keeps drafts and pending ledger ops strictly scoped per user', () async {
      final d1 = CounterDraft.create(ownerUserId: 'acct-1').withNotes('Secret A');
      final d2 = CounterDraft.create(ownerUserId: 'acct-2').withNotes('Secret B');
      await CounterDraftStore.saveDraft(d1);
      await CounterDraftStore.saveDraft(d2);

      await CounterDraftStore.savePendingLedgerOp(PendingLedgerOp(
        operationId: 'op-a',
        ownerUserId: 'acct-1',
        customerId: 'cust-1',
        companyName: 'Sandbox Co',
        configVersion: 1,
        ledgerName: 'Buyer A',
        host: 'http://127.0.0.1:19000',
        updatedAt: DateTime.now().toUtc(),
      ));

      expect((await CounterDraftStore.loadAll('acct-1')).single.notes, 'Secret A');
      expect((await CounterDraftStore.loadAll('acct-2')).single.notes, 'Secret B');
      expect(await CounterDraftStore.loadPendingLedgerOps('acct-2'), isEmpty);
    });

    test('explicit buyer switch clears notes, quote, approval flags, and pending op while keeping items', () {
      final original = CounterDraft.create(ownerUserId: 'acct-1')
          .withCustomer(id: 'c1', name: 'Buyer A', gstin: '27ABCDE1234F1Z5')
          .copyWith(
            items: const [
              CounterDraftItem(variantId: 'v1', name: 'Valve', mrp: 100, qty: 3),
            ],
            notes: 'Buyer A private note',
            quotedVersion: 'qv-1',
            quotedPayablePaise: 35400,
            approvalPending: true,
            submitUncertain: true,
            pendingLedgerOp: PendingLedgerOp(
              operationId: 'op-1',
              ownerUserId: 'acct-1',
              customerId: 'c1',
              companyName: 'Sandbox Co',
              configVersion: 1,
              ledgerName: 'Buyer A',
              host: 'http://127.0.0.1:19000',
              updatedAt: DateTime.now().toUtc(),
            ),
          );

      final switched = original.withCustomer(
        id: 'c2',
        name: 'Buyer B',
        stateCode: '24',
        regType: 'UNREGISTERED',
        newDraftId: 'ctr-buyer-b',
      );
      expect(switched.draftId, 'ctr-buyer-b');
      expect(switched.items.single.qty, 3);
      expect(switched.notes, isEmpty);
      expect(switched.quotedVersion, isNull);
      expect(switched.quotedPayablePaise, isNull);
      expect(switched.approvalPending, isFalse);
      expect(switched.submitUncertain, isFalse);
      expect(switched.pendingLedgerOp, isNull);
      expect(switched.financialRevision, greaterThan(original.financialRevision));
    });
  });

  group('Notes persistence & quote revision isolation (Fix 4)', () {
    test('notes-only edits bump revision WITHOUT bumping financialRevision or clearing quote', () async {
      final base = CounterDraft.create(ownerUserId: 'acct-1')
          .withCustomer(id: 'c1', name: 'Buyer A')
          .copyWith(
            items: const [
              CounterDraftItem(variantId: 'v1', name: 'Pipe', mrp: 100, qty: 2),
            ],
            quotedVersion: 'qv-1',
            quotedPayablePaise: 23600,
          );
      final withNote1 = base.withNotes('PO #1');
      final withNote2 = withNote1.withNotes('PO #12345');

      expect(withNote2.revision, base.revision + 2);
      expect(withNote2.financialRevision, base.financialRevision);
      expect(withNote2.quotedVersion, 'qv-1');
      expect(withNote2.quotedPayablePaise, 23600);

      await CounterDraftStore.saveDraft(withNote2);
      final reloaded = (await CounterDraftStore.loadAll('acct-1')).single;
      expect(reloaded.notes, 'PO #12345');
      expect(reloaded.financialRevision, base.financialRevision);
      expect(reloaded.quotedVersion, 'qv-1');
    });

    test('item quantity change DOES bump financialRevision and clears stale quote', () {
      final quoted = CounterDraft.create(ownerUserId: 'acct-1')
          .withCustomer(id: 'c1', name: 'Buyer A')
          .copyWith(
            items: const [
              CounterDraftItem(variantId: 'v1', name: 'Pipe', mrp: 100, qty: 2),
            ],
            quotedVersion: 'qv-1',
            quotedPayablePaise: 23600,
          );
      final edited = quoted.copyWith(
        items: const [
          CounterDraftItem(variantId: 'v1', name: 'Pipe', mrp: 100, qty: 4),
        ],
        clearQuote: true,
      );

      expect(edited.financialRevision, greaterThan(quoted.financialRevision));
      expect(edited.quotedVersion, isNull);
      expect(edited.quotedPayablePaise, isNull);
    });
  });
}
