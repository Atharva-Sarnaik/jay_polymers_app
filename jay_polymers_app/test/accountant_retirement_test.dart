import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/features/admin/screens/team_manager_screen.dart';

void main() {
  const legacy = EmployeeProfile(
    id: 'old',
    fullName: 'Legacy user',
    role: 'accountant',
  );
  for (final active in [true, false]) {
    testWidgets('Team controls with active Accountant = $active', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            repsProvider.overrideWith(
              (ref) async => const [
                EmployeeProfile(id: 'rep', fullName: 'Sales', role: 'employee'),
              ],
            ),
            accountantsProvider.overrideWith(
              (ref) async => [if (active) legacy],
            ),
            adminsProvider.overrideWith((ref) async => []),
            pendingEmployeesProvider.overrideWith((ref) async => [legacy]),
            disabledStaffProvider.overrideWith((ref) async => [legacy]),
            staffInvitationsProvider.overrideWith((ref) async => []),
          ],
          child: const MaterialApp(home: TeamManagerScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Legacy Accountants'),
        active ? findsOneWidget : findsNothing,
      );
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      expect(find.text('Set Role: Admin'), findsOneWidget);
      expect(find.text('Set Role: Accountant'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      for (final tab in ['Pending Requests', 'Disabled']) {
        await tester.tap(find.text(tab));
        await tester.pumpAndSettle();
        expect(find.text('Legacy user'), findsOneWidget);
        expect(find.text('Approve'), findsNothing);
        expect(find.text('Reactivate'), findsNothing);
      }
      await tester.tap(find.text('Invite Staff'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sales Representative').last);
      await tester.pumpAndSettle();
      expect(find.text('Administrator'), findsWidgets);
      expect(find.text('Accountant'), findsNothing);
    });
  }
}
