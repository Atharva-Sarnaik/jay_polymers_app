// ─────────────────────────────────────────────────────────────
// app_theme.dart — Design system: colors, typography, components
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class AppTheme {
  AppTheme._();

  // ── Brand palette ─────────────────────────────────────────
  static const Color pageBackground = Color(0xFFF7F5F0);
  static const Color surfaceElevated = Color(0xFFFFFFFF);
  static const Color accentPrimary = Color(0xFFEA9B2E);
  static const Color accentSecondary = Color(0xFFB8712A);
  static const Color accentText = Color(0xFF3D2705);

  static const Color surfaceDark = Color(0xFFFFFFFF); // Kept for 1:1 migration, same as surfacePrimary
  static const Color surfacePrimary = Color(0xFFFFFFFF);
  static const Color surfaceHover = Color(0xFFF9FAFB); // Slight gray hover

  static const Color textPrimary = Color(0xFF1E2A38);
  static const Color textSecondary = Color(0xFF6B7280);
  static const Color textMuted = Color(0xFF8A8578);

  static const Color statusDraft = Color(0xFF64748B);
  static const Color statusSubmitted = Color(0xFF1D4ED8);
  static const Color statusChit = Color(0xFF7E22CE);
  static const Color statusDiscounted = Color(0xFF96591A);
  static const Color statusInvoiced = Color(0xFF1F9254);
  static const Color statusSent = Color(0xFF1F9254);

  static const Color errorRed = Color(0xFFEF4444);
  static const Color successGreen = Color(0xFF1F9254);
  static const Color warningOrange = Color(0xFF96591A);
  static const Color divider = Color(0xFFE5E1D6);

  // ── Typography ────────────────────────────────────────────

  static TextTheme get _textTheme => GoogleFonts.outfitTextTheme(
        const TextTheme(
          displayLarge: TextStyle(
              fontSize: 32,
              fontWeight: FontWeight.w700,
              color: textPrimary,
              letterSpacing: -0.5),
          displayMedium: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w600,
              color: textPrimary),
          titleLarge: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: textPrimary),
          titleMedium: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: textPrimary),
          titleSmall: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: textSecondary),
          bodyLarge: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w400,
              color: textPrimary),
          bodyMedium: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w400,
              color: textSecondary),
          bodySmall: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w400,
              color: textMuted),
          labelLarge: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: textPrimary,
              letterSpacing: 0.3),
        ),
      );

  // ── Light Theme ───────────────────────────────────

  static ThemeData get lightTheme => ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
        colorScheme: const ColorScheme.light(
          primary: accentPrimary,
          onPrimary: accentText,
          secondary: accentSecondary,
          surface: pageBackground,
          onSurface: textPrimary,
          error: errorRed,
        ),
        scaffoldBackgroundColor: pageBackground,
        textTheme: _textTheme,
        appBarTheme: AppBarTheme(
          backgroundColor: surfaceElevated,
          elevation: 0,
          centerTitle: false,
          titleTextStyle: GoogleFonts.outfit(
            fontSize: 20,
            fontWeight: FontWeight.w600,
            color: textPrimary,
          ),
          iconTheme: const IconThemeData(color: textPrimary),
        ),
        cardTheme: CardThemeData(
          color: surfacePrimary,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: divider, width: 1), // Using 1px border for crispness on Windows
          ),
          margin: EdgeInsets.zero,
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: accentPrimary,
            foregroundColor: accentText,
            elevation: 0,
            padding:
                const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12)),
            textStyle: GoogleFonts.outfit(
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: accentPrimary,
            side: const BorderSide(color: accentPrimary, width: 1.5),
            padding:
                const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12)),
            textStyle: GoogleFonts.outfit(
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: accentPrimary,
            textStyle: GoogleFonts.outfit(
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: surfacePrimary,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: divider),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: divider),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide:
                const BorderSide(color: accentPrimary, width: 1.5),
          ),
          labelStyle: const TextStyle(color: textSecondary),
          hintStyle: const TextStyle(color: textMuted),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        ),
        dividerTheme:
            const DividerThemeData(color: divider, thickness: 1),
        iconTheme: const IconThemeData(color: textSecondary),
        bottomNavigationBarTheme: const BottomNavigationBarThemeData(
          backgroundColor: surfaceElevated,
          selectedItemColor: accentPrimary,
          unselectedItemColor: textMuted,
          type: BottomNavigationBarType.fixed,
          elevation: 0,
        ),
        navigationRailTheme: const NavigationRailThemeData(
          backgroundColor: surfaceElevated,
          selectedIconTheme: IconThemeData(color: accentSecondary),
          unselectedIconTheme: IconThemeData(color: textMuted),
          selectedLabelTextStyle: TextStyle(color: accentPrimary),
          unselectedLabelTextStyle: TextStyle(color: textMuted),
          indicatorColor: Color(0x30E8A020),
        ),
        chipTheme: ChipThemeData(
          backgroundColor: surfacePrimary,
          labelStyle: const TextStyle(color: textSecondary, fontSize: 13),
          side: const BorderSide(color: divider),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        floatingActionButtonTheme: const FloatingActionButtonThemeData(
          backgroundColor: accentPrimary,
          foregroundColor: accentText,
          elevation: 4,
        ),
      );

  // ── Status color helper ───────────────────────────────────
  static Color statusColor(String status) {
    switch (status) {
      case 'DRAFT':
        return statusDraft;
      case 'SUBMITTED':
        return statusSubmitted;
      case 'CHIT_GENERATED':
        return statusChit;
      case 'DISCOUNTED':
        return statusDiscounted;
      case 'INVOICED':
        return statusInvoiced;
      case 'SENT_TO_CUSTOMER':
        return statusSent;
      default:
        return textMuted;
    }
  }

  static String statusLabel(String status) {
    switch (status) {
      case 'DRAFT':
        return 'Draft';
      case 'SUBMITTED':
        return 'New Order';
      case 'CHIT_GENERATED':
        return 'Chit Sent';
      case 'DISCOUNTED':
        return 'Ready to Invoice';
      case 'INVOICED':
        return 'Invoice Generated';
      case 'SENT_TO_CUSTOMER':
        return 'Complete';
      default:
        return status;
    }
  }
}
