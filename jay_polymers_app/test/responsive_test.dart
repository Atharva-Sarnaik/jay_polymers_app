import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/db/sync_service.dart';
import 'package:jay_polymers_app/core/theme/responsive.dart';
import 'package:jay_polymers_app/shared/widgets/adaptive_shell.dart';
import 'package:jay_polymers_app/shared/widgets/app_sidebar.dart';

class _TestSignedOutAuth extends AuthNotifier {
  @override
  AuthState build() => const AuthState();
}

void main() {
  group('Responsive breakpoints', () {
    test('sizeForWidth classifies mobile, tablet, and desktop tiers', () {
      expect(Responsive.sizeForWidth(360), ScreenSize.mobile);
      expect(Responsive.sizeForWidth(599), ScreenSize.mobile);
      expect(Responsive.sizeForWidth(600), ScreenSize.tablet);
      expect(Responsive.sizeForWidth(900), ScreenSize.tablet);
      expect(Responsive.sizeForWidth(1023), ScreenSize.tablet);
      expect(Responsive.sizeForWidth(1024), ScreenSize.desktop);
      expect(Responsive.sizeForWidth(1440), ScreenSize.desktop);
    });

    test('gridColumns scales cleanly across mobile, tablet, desktop, wideDesktop', () {
      expect(Responsive.gridColumns(360), 2);
      expect(Responsive.gridColumns(768), 3);
      expect(Responsive.gridColumns(1100), 5);
      expect(Responsive.gridColumns(1440, wideDesktop: 6), 6);
    });
  });

  group('AdaptiveShell hamburger menu', () {
    const items = [
      AppNavItem('/a', Icons.analytics_outlined, Icons.analytics, 'Overview'),
      AppNavItem('/b', Icons.category_outlined, Icons.category, 'Catalog'),
      AppNavItem('/c', Icons.people_outline, Icons.people, 'Customers'),
      AppNavItem('/d', Icons.badge_outlined, Icons.badge, 'Team'),
      AppNavItem('/e', Icons.settings_outlined, Icons.settings, 'Settings'),
    ];

    testWidgets('mobile exposes hamburger icon that opens drawer with all nav items', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith(_TestSignedOutAuth.new),
            pendingSyncCountProvider.overrideWith((_) => Stream.value(0)),
          ],
          child: MaterialApp(
            home: AdaptiveShell(
            navItems: items,
            selectedIndex: 0,
            roleLabel: 'Admin',
            mobileTitle: 'Jay Polymers',
            onSelectIndex: (_) {},
            onSignOut: () {},
            child: const Center(child: Text('Body')),
          ),
        ),
        ),
      );

      expect(find.byIcon(Icons.menu_rounded), findsOneWidget);
      expect(find.text('Menu'), findsNothing);
      await tester.tap(find.byTooltip('Open Menu'));
      await tester.pumpAndSettle();

      expect(find.byType(Drawer), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
    });

    testWidgets('desktop collapses sidebar when top-bar hamburger toggle is tapped', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith(_TestSignedOutAuth.new),
            pendingSyncCountProvider.overrideWith((_) => Stream.value(0)),
          ],
          child: MaterialApp(
            home: AdaptiveShell(
            navItems: items,
            selectedIndex: 0,
            roleLabel: 'Admin',
            mobileTitle: 'Jay Polymers',
            onSelectIndex: (_) {},
            onSignOut: () {},
            child: const Center(child: Text('Desktop Body')),
          ),
        ),
        ),
      );

      expect(find.text('WORKSPACE'), findsOneWidget);
      await tester.tap(find.byTooltip('Collapse navigation menu'));
      await tester.pumpAndSettle();
      expect(find.text('WORKSPACE'), findsNothing);
    });
  });
}
