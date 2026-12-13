import 'dart:math' as math;
import 'package:flutter/material.dart';

enum ScreenSize { mobile, tablet, desktop }

/// Shared responsive breakpoints and layout helpers across Mobile, Tablet, and Desktop.
class Responsive {
  Responsive._();

  static const double tabletBreakpoint = 600;
  static const double desktopBreakpoint = 1024;

  static ScreenSize sizeForWidth(double width) {
    if (width >= desktopBreakpoint) return ScreenSize.desktop;
    if (width >= tabletBreakpoint) return ScreenSize.tablet;
    return ScreenSize.mobile;
  }

  static ScreenSize of(BuildContext context) =>
      sizeForWidth(MediaQuery.sizeOf(context).width);

  static bool isMobile(BuildContext context) => of(context) == ScreenSize.mobile;
  static bool isTablet(BuildContext context) => of(context) == ScreenSize.tablet;
  static bool isDesktop(BuildContext context) => of(context) == ScreenSize.desktop;

  static int gridColumns(
    double width, {
    int mobile = 2,
    int tablet = 3,
    int desktop = 5,
    int wideDesktop = 5,
  }) {
    if (width >= 1360) return wideDesktop;
    if (width >= desktopBreakpoint) return desktop;
    if (width >= tabletBreakpoint) return tablet;
    return mobile;
  }

  static EdgeInsets pagePadding(BuildContext context) {
    switch (of(context)) {
      case ScreenSize.mobile:
        return const EdgeInsets.all(14);
      case ScreenSize.tablet:
        return const EdgeInsets.all(18);
      case ScreenSize.desktop:
        return const EdgeInsets.all(24);
    }
  }

  static EdgeInsets headerPadding(BuildContext context) {
    switch (of(context)) {
      case ScreenSize.mobile:
        return const EdgeInsets.fromLTRB(14, 12, 14, 12);
      case ScreenSize.tablet:
        return const EdgeInsets.fromLTRB(20, 16, 20, 12);
      case ScreenSize.desktop:
        return const EdgeInsets.fromLTRB(24, 20, 24, 14);
    }
  }

  /// Safe dialog width that shrinks smoothly on narrow phones.
  static double dialogWidth(BuildContext context, {double maxWidth = 420}) {
    final screenW = MediaQuery.sizeOf(context).width;
    return math.min(maxWidth, math.max(260, screenW - 48));
  }
}
