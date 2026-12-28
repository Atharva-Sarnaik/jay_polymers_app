// ─────────────────────────────────────────────────────────────
// app_theme.dart — Design system: colors, typography, components
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class AppTheme {
  AppTheme._();

  // ── Brand palette (Direction + Crevio inspired crisp light ERP) ──
  static const Color pageBackground = Color(0xFFF6F8FB);
  static const Color surfaceElevated = Color(0xFFFFFFFF);
  static const Color surfacePrimary = Color(0xFFFFFFFF);
  static const Color surfaceDark = Color(0xFFFFFFFF);
  static const Color surfaceHover = Color(0xFFF1F5F9);

  // ── Accent (Modern Cyan-Teal + Sky) ────────────────────────
  static const Color accentPrimary = Color(0xFF0E7490);
  static const Color accentHover = Color(0xFF155E75);
  static const Color accentSecondary = Color(0xFF0EA5E9);
  static const Color accentTint = Color(0xFFE0F2FE);
  static const Color accentText = Color(0xFFFFFFFF);

  // ── Text colors ────────────────────────────────────────────
  static const Color textPrimary = Color(0xFF0F172A);
  static const Color textSecondary = Color(0xFF475569);
  static const Color textMuted = Color(0xFF94A3B8);

  // ── Status colors & tints ──────────────────────────────────
  static const Color statusSuccess = Color(0xFF16A34A);
  static const Color statusSuccessBg = Color(0xFFDCFCE7);

  static const Color statusPending = Color(0xFFEA580C);
  static const Color statusPendingBg = Color(0xFFFFEDD5);

  static const Color statusInProgress = Color(0xFF2563EB);
  static const Color statusInProgressBg = Color(0xFFDBEAFE);

  // Status mapping aliases
  static const Color statusDraft = Color(0xFF64748B);
  static const Color statusDraftBg = Color(0xFFF1F5F9);

  static const Color statusSubmitted = Color(0xFFEA580C);
  static const Color statusSubmittedBg = Color(0xFFFFEDD5);

  static const Color statusChit = Color(0xFF2563EB);
  static const Color statusChitBg = Color(0xFFDBEAFE);

  static const Color statusDiscounted = Color(0xFF7C3AED);
  static const Color statusDiscountedBg = Color(0xFFEDE9FE);

  static const Color statusInvoiced = Color(0xFF16A34A);
  static const Color statusInvoicedBg = Color(0xFFDCFCE7);

  static const Color statusSent = Color(0xFF16A34A);
  static const Color statusSentBg = Color(0xFFDCFCE7);

  // Utility colors
  static const Color errorRed = Color(0xFFDC2626);
  static const Color successGreen = Color(0xFF16A34A);
  static const Color successTint = Color(0xFFDCFCE7);
  static const Color pendingTint = Color(0xFFFFEDD5);
  static const Color inProgressTint = Color(0xFFDBEAFE);
  static const Color warningOrange = Color(0xFFEA580C);

  // Borders & Dividers
  static const Color cardBorder = Color(0xFFE2E8F0);
  static const Color divider = Color(0xFFE2E8F0);
  static const Color dividerSubtle = Color(0xFFF1F5F9);

  // ── Typography ────────────────────────────────────────────
  static TextStyle get monoCode => GoogleFonts.jetBrainsMono(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: textMuted,
        letterSpacing: -0.2,
      );

  static TextStyle get monoCodeSmall => GoogleFonts.jetBrainsMono(
        fontSize: 11,
        fontWeight: FontWeight.w500,
        color: textMuted,
        letterSpacing: -0.2,
      );

  static TextTheme get _textTheme => GoogleFonts.interTextTheme(
        const TextTheme(
          displayLarge: TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.w700,
              color: textPrimary,
              letterSpacing: -0.5),
          displayMedium: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w600,
              color: textPrimary,
              letterSpacing: -0.3),
          titleLarge: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: textPrimary,
              letterSpacing: -0.2),
          titleMedium: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: textPrimary),
          titleSmall: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: textSecondary),
          bodyLarge: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w400,
              color: textPrimary),
          bodyMedium: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w400,
              color: textSecondary),
          bodySmall: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w400,
              color: textMuted),
          labelLarge: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: textPrimary,
              letterSpacing: 0.2),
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
          scrolledUnderElevation: 0,
          centerTitle: false,
          titleTextStyle: GoogleFonts.inter(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            color: textPrimary,
          ),
          iconTheme: const IconThemeData(color: textPrimary),
          shape: const Border(
            bottom: BorderSide(color: cardBorder, width: 0.5),
          ),
        ),
        cardTheme: CardThemeData(
          color: surfacePrimary,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: cardBorder, width: 1),
          ),
          margin: EdgeInsets.zero,
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: accentPrimary,
            foregroundColor: accentText,
            elevation: 0,
            shadowColor: Colors.transparent,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            textStyle: GoogleFonts.inter(
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            backgroundColor: surfacePrimary,
            foregroundColor: textPrimary,
            elevation: 0,
            side: const BorderSide(color: cardBorder, width: 1),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            textStyle: GoogleFonts.inter(
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: accentPrimary,
            textStyle: GoogleFonts.inter(
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: surfacePrimary,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: cardBorder, width: 0.5),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: cardBorder, width: 0.5),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: accentPrimary, width: 1.5),
          ),
          labelStyle: const TextStyle(color: textSecondary, fontSize: 13),
          hintStyle: const TextStyle(color: textMuted, fontSize: 13),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
        dividerTheme: const DividerThemeData(
          color: cardBorder,
          thickness: 0.5,
          space: 1,
        ),
        iconTheme: const IconThemeData(color: textSecondary),
        bottomNavigationBarTheme: const BottomNavigationBarThemeData(
          backgroundColor: surfaceElevated,
          selectedItemColor: accentPrimary,
          unselectedItemColor: textMuted,
          type: BottomNavigationBarType.fixed,
          elevation: 0,
          selectedLabelStyle:
              TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
          unselectedLabelStyle:
              TextStyle(fontWeight: FontWeight.w400, fontSize: 12),
        ),
        navigationRailTheme: const NavigationRailThemeData(
          backgroundColor: surfaceElevated,
          selectedIconTheme: IconThemeData(color: accentPrimary),
          unselectedIconTheme: IconThemeData(color: textMuted),
          selectedLabelTextStyle: TextStyle(
            color: accentPrimary,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          ),
          unselectedLabelTextStyle: TextStyle(
            color: textMuted,
            fontWeight: FontWeight.w400,
            fontSize: 13,
          ),
          indicatorColor: accentTint,
        ),
        chipTheme: ChipThemeData(
          backgroundColor: surfacePrimary,
          selectedColor: accentTint,
          labelStyle: const TextStyle(color: textSecondary, fontSize: 12),
          side: const BorderSide(color: cardBorder, width: 0.5),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
          ),
        ),
        floatingActionButtonTheme: const FloatingActionButtonThemeData(
          backgroundColor: accentPrimary,
          foregroundColor: accentText,
          elevation: 2,
        ),
      );

  // ── Status helpers ───────────────────────────────────────
  static Color statusColor(String status) {
    switch (status.toUpperCase()) {
      case 'DRAFT':
        return statusDraft;
      case 'SUBMITTED':
      case 'PENDING':
        return statusPending;
      case 'CHIT_GENERATED':
      case 'DISCOUNTED':
      case 'PROCESSING':
      case 'IN_PROGRESS':
        return statusInProgress;
      case 'INVOICED':
      case 'SENT_TO_CUSTOMER':
      case 'COMPLETED':
      case 'APPROVED':
        return statusSuccess;
      default:
        return textMuted;
    }
  }

  static Color statusBgColor(String status) {
    switch (status.toUpperCase()) {
      case 'DRAFT':
        return statusDraftBg;
      case 'SUBMITTED':
      case 'PENDING':
        return statusPendingBg;
      case 'CHIT_GENERATED':
      case 'DISCOUNTED':
      case 'PROCESSING':
      case 'IN_PROGRESS':
        return statusInProgressBg;
      case 'INVOICED':
      case 'SENT_TO_CUSTOMER':
      case 'COMPLETED':
      case 'APPROVED':
        return statusSuccessBg;
      default:
        return const Color(0xFFF3F4F6);
    }
  }

  static String statusLabel(String status) {
    switch (status.toUpperCase()) {
      case 'DRAFT':
        return 'Draft';
      case 'SUBMITTED':
        return 'New Order';
      case 'PENDING':
        return 'Pending';
      case 'CHIT_GENERATED':
        return 'Chit Sent';
      case 'DISCOUNTED':
        return 'Ready to Invoice';
      case 'IN_PROGRESS':
      case 'PROCESSING':
        return 'Processing';
      case 'INVOICED':
        return 'Invoiced';
      case 'SENT_TO_CUSTOMER':
        return 'Sent to Customer';
      case 'CANCELLED':
        return 'Cancelled';
      case 'REJECTED':
        return 'Rejected';
      case 'COMPLETED':
        return 'Completed';
      case 'APPROVED':
        return 'Approved';
      default:
        return status;
    }
  }
}
