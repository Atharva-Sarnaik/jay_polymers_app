import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/theme/responsive.dart';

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
}
