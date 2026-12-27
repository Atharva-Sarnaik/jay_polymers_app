import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../shared/models/models.dart';

enum TallyIssuerMode { unconfigured, tally, standalone, disabled, maintenance }

class TallyCapabilityState {
  final bool isLoading;
  final bool hasError;
  final TallyIssuerMode issuerMode;
  final TallyConfig? tallyConfig;
  final AppSettings? appSettings;
  final String? blockedReason;

  const TallyCapabilityState({
    required this.isLoading,
    required this.hasError,
    required this.issuerMode,
    this.tallyConfig,
    this.appSettings,
    this.blockedReason,
  });

  bool get canIssueInvoice =>
      !isLoading &&
      !hasError &&
      (issuerMode == TallyIssuerMode.tally ||
          issuerMode == TallyIssuerMode.standalone);

  bool get canIssueTallyInvoice =>
      !isLoading && !hasError && issuerMode == TallyIssuerMode.tally;

  bool get canIssueStandaloneInvoice =>
      !isLoading && !hasError && issuerMode == TallyIssuerMode.standalone;

  bool get canRunTallyMasterSync =>
      !isLoading && !hasError && issuerMode == TallyIssuerMode.tally;

  bool get canCreateCustomerLedgers => canRunTallyMasterSync;
  bool get canCreateStockItems => canRunTallyMasterSync;
  bool get canSyncStockQuantities => canRunTallyMasterSync;
  bool get canMatchMasters => canRunTallyMasterSync;
  bool get canRetryTallySync => canRunTallyMasterSync;
  bool get canRunBackgroundTallySync => canRunTallyMasterSync;

  /// Phase 1: Payment sync is strictly preview-only when Tally mode is enabled.
  bool get canPreviewPayments =>
      !isLoading && !hasError && issuerMode == TallyIssuerMode.tally;

  bool get canApplyPaymentWrites => false;

  int? get configVersion => tallyConfig?.configVersion;
}

class TallyCapabilityPolicy {
  TallyCapabilityPolicy._();

  static TallyCapabilityState evaluate({
    required AsyncValue<TallyConfig?> tallyAsync,
    AsyncValue<AppSettings>? settingsAsync,
  }) {
    final settingsLoading = settingsAsync?.isLoading ?? false;
    final settingsError = settingsAsync?.hasError ?? false;
    final settings = settingsAsync?.valueOrNull;

    if (tallyAsync.isLoading || settingsLoading) {
      return const TallyCapabilityState(
        isLoading: true,
        hasError: false,
        issuerMode: TallyIssuerMode.unconfigured,
        blockedReason: 'Loading configuration...',
      );
    }

    if (tallyAsync.hasError || settingsError) {
      return const TallyCapabilityState(
        isLoading: false,
        hasError: true,
        issuerMode: TallyIssuerMode.unconfigured,
        blockedReason: 'Configuration failed to load. Retry before proceeding.',
      );
    }

    final cfg = tallyAsync.valueOrNull;
    if (cfg == null || cfg.id.isEmpty) {
      return const TallyCapabilityState(
        isLoading: false,
        hasError: true,
        issuerMode: TallyIssuerMode.unconfigured,
        blockedReason: 'Tally configuration is missing.',
      );
    }

    if (settingsAsync != null && (settings == null || settings.id.isEmpty)) {
      return const TallyCapabilityState(
        isLoading: false,
        hasError: true,
        issuerMode: TallyIssuerMode.unconfigured,
        blockedReason: 'Business settings are missing.',
      );
    }

    final rawMode = (cfg.issuerMode ?? '').trim().toUpperCase();
    if (rawMode == 'MAINTENANCE') {
      return TallyCapabilityState(
        isLoading: false,
        hasError: false,
        issuerMode: TallyIssuerMode.maintenance,
        tallyConfig: cfg,
        appSettings: settings,
        blockedReason: 'Invoicing and Tally sync are paused for maintenance.',
      );
    }

    if (rawMode == 'UNCONFIGURED') {
      return TallyCapabilityState(
        isLoading: false,
        hasError: true,
        issuerMode: TallyIssuerMode.unconfigured,
        tallyConfig: cfg,
        appSettings: settings,
        blockedReason: 'Invoice issuer mode is unconfigured.',
      );
    }

    if (rawMode == 'STANDALONE') {
      if (cfg.isEnabled) {
        return TallyCapabilityState(
          isLoading: false,
          hasError: true,
          issuerMode: TallyIssuerMode.unconfigured,
          tallyConfig: cfg,
          appSettings: settings,
          blockedReason: 'Conflicting issuer configuration: Tally is enabled.',
        );
      }
      if (cfg.standaloneAuthorizedBy == null ||
          cfg.standaloneAuthorizedBy!.trim().isEmpty) {
        return TallyCapabilityState(
          isLoading: false,
          hasError: true,
          issuerMode: TallyIssuerMode.disabled,
          tallyConfig: cfg,
          appSettings: settings,
          blockedReason:
              'Standalone invoicing requires explicit administrative authorization.',
        );
      }
      return TallyCapabilityState(
        isLoading: false,
        hasError: false,
        issuerMode: TallyIssuerMode.standalone,
        tallyConfig: cfg,
        appSettings: settings,
      );
    }

    if (rawMode == 'DISABLED' || !cfg.isEnabled) {
      return TallyCapabilityState(
        isLoading: false,
        hasError: false,
        issuerMode: TallyIssuerMode.disabled,
        tallyConfig: cfg,
        appSettings: settings,
        blockedReason: 'Tally is disabled and standalone invoicing is not authorized.',
      );
    }

    if (cfg.companyName.trim().isEmpty) {
      return TallyCapabilityState(
        isLoading: false,
        hasError: true,
        issuerMode: TallyIssuerMode.unconfigured,
        tallyConfig: cfg,
        appSettings: settings,
        blockedReason: 'Tally company name is required when Tally mode is enabled.',
      );
    }

    return TallyCapabilityState(
      isLoading: false,
      hasError: false,
      issuerMode: TallyIssuerMode.tally,
      tallyConfig: cfg,
      appSettings: settings,
    );
  }
}
