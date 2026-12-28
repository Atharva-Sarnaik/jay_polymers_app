import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/auth_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/tally/tally_client.dart';
import '../../../core/tally/tally_gateway.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/app_card.dart';

final tallyConfigProvider = FutureProvider.autoDispose<TallyConfig?>((ref) async {
  final rows = await supabase.from('tally_config').select().limit(2) as List;
  if (rows.isEmpty) return null;
  if (rows.length > 1) {
    throw StateError('Ambiguous Tally configuration (multiple rows found). Contact an administrator.');
  }
  return TallyConfig.fromJson(rows.first as Map<String, dynamic>);
});

class TallySettingsScreen extends ConsumerStatefulWidget {
  const TallySettingsScreen({super.key});

  @override
  ConsumerState<TallySettingsScreen> createState() => _TallySettingsScreenState();
}

class _TallySettingsScreenState extends ConsumerState<TallySettingsScreen> {
  final _hostCtrl = TextEditingController();
  final _companyCtrl = TextEditingController();
  final _voucherTypeCtrl = TextEditingController();
  final _salesLedgerCtrl = TextEditingController();
  final _cgstCtrl = TextEditingController();
  final _sgstCtrl = TextEditingController();
  final _igstCtrl = TextEditingController();
  final _roundOffCtrl = TextEditingController();

  bool _isEnabled = true;
  String _issuerMode = 'DISABLED';
  bool _initialized = false;
  int? _loadedVersion;
  bool _saving = false;
  bool _testing = false;
  TallyConnectionResult? _testResult;

  @override
  void dispose() {
    for (final c in [
      _hostCtrl,
      _companyCtrl,
      _voucherTypeCtrl,
      _salesLedgerCtrl,
      _cgstCtrl,
      _sgstCtrl,
      _igstCtrl,
      _roundOffCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _populate(TallyConfig cfg) {
    if (_initialized) return;
    _hostCtrl.text = cfg.host;
    _companyCtrl.text = cfg.companyName;
    _voucherTypeCtrl.text = cfg.salesVoucherType;
    _salesLedgerCtrl.text = cfg.salesLedgerName;
    _cgstCtrl.text = cfg.cgstLedgerName;
    _sgstCtrl.text = cfg.sgstLedgerName;
    _igstCtrl.text = cfg.igstLedgerName;
    _roundOffCtrl.text = cfg.roundOffLedgerName;
    _isEnabled = cfg.isEnabled;
    _issuerMode = (cfg.issuerMode ?? (cfg.isEnabled ? 'TALLY' : 'DISABLED')).toUpperCase();
    _loadedVersion = cfg.configVersion ?? 1;
    _initialized = true;
  }

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    final loadedCfg = ref.read(tallyConfigProvider).valueOrNull;
    if (loadedCfg == null) {
      if (mounted) {
        setState(() {
          _testing = false;
          _testResult = const TallyConnectionResult(
            connected: false,
            message: 'Tally configuration is unavailable; reload before testing connection.',
          );
        });
      }
      return;
    }
    final effectiveCfg = loadedCfg.copyWith(
      host: _hostCtrl.text.trim(),
      companyName: _companyCtrl.text.trim(),
    );
    final gateway = TallyGateway.forConfig(effectiveCfg);
    TallyConnectionResult res;
    try {
      res = await gateway.testConnection(effectiveCfg.companyName);
    } catch (e) {
      res = TallyConnectionResult(connected: false, message: 'Check the worker and company connection. [TLY-01]');
    }
    if (mounted) {
      setState(() {
        _testing = false;
        _testResult = res;
      });
    }
  }

  Future<void> _save(TallyConfig cfg) async {
    setState(() => _saving = true);
    try {
      final updated = cfg.copyWith(
        host: _hostCtrl.text.trim(),
        companyName: _companyCtrl.text.trim(),
        salesVoucherType: _voucherTypeCtrl.text.trim(),
        salesLedgerName: _salesLedgerCtrl.text.trim(),
        cgstLedgerName: _cgstCtrl.text.trim(),
        sgstLedgerName: _sgstCtrl.text.trim(),
        igstLedgerName: _igstCtrl.text.trim(),
        roundOffLedgerName: _roundOffCtrl.text.trim(),
        isEnabled: _issuerMode == 'TALLY',
      );

      await supabase.rpc('update_tally_config_cas', params: {
        'p_expected_version': _loadedVersion ?? cfg.configVersion ?? 1,
        'p_payload': updated.toUpdateJson(),
        'p_issuer_mode': _issuerMode,
      });

      setState(() => _initialized = false);
      ref.invalidate(tallyConfigProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Tally settings saved!'),
            backgroundColor: AppTheme.statusSuccess,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        final msg = e.toString();
        final isStale = msg.contains('Stale') || msg.contains('version');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isStale
                  ? 'Another administrator updated Tally settings. Your unsaved edits are preserved—tap Reload to fetch latest.'
                  : 'Settings not confirmed. Reload before saving again. [CFG-01]',
            ),
            backgroundColor: AppTheme.errorRed,
            action: isStale
                ? SnackBarAction(
                    label: 'Reload',
                    textColor: Colors.white,
                    onPressed: () {
                      setState(() => _initialized = false);
                      ref.invalidate(tallyConfigProvider);
                    },
                  )
                : null,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final configAsync = ref.watch(tallyConfigProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Tally Integration',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                    letterSpacing: -0.3,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Configure TallyPrime XML server and ledger mappings for single-invoice billing',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              ],
            ),
          ),
          Expanded(
            child: configAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]', style: const TextStyle(color: AppTheme.errorRed))),
              data: (cfg) {
                if (cfg == null) {
                  return const Center(child: Text('No tally_config row found. Run migration 008.'));
                }
                _populate(cfg);

                return SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AppCard(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Explicit Invoice Issuer Mode',
                                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: AppTheme.textPrimary),
                              ),
                              const SizedBox(height: 6),
                              const Text(
                                'Select the active invoice issuer. Disabling Tally never automatically authorizes Standalone invoicing.',
                                style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                              ),
                              const SizedBox(height: 12),
                              Builder(
                                builder: (context) {
                                  final isAdmin = ref.watch(authProvider).role == AppRole.admin;
                                  return DropdownButtonFormField<String>(
                                    initialValue: ['TALLY', 'STANDALONE', 'DISABLED', 'MAINTENANCE'].contains(_issuerMode)
                                        ? _issuerMode
                                        : 'DISABLED',
                                    decoration: const InputDecoration(labelText: 'Issuer Mode'),
                                    items: [
                                      const DropdownMenuItem(value: 'TALLY', child: Text('TALLY (Single-Invoice TallyPrime)')),
                                      DropdownMenuItem(
                                        value: 'STANDALONE',
                                        enabled: isAdmin || _issuerMode == 'STANDALONE',
                                        child: Text(
                                          isAdmin
                                              ? 'STANDALONE (Admin Authorized)'
                                              : 'STANDALONE (Admin Authorization Required)',
                                        ),
                                      ),
                                      const DropdownMenuItem(value: 'DISABLED', child: Text('DISABLED (No Invoicing)')),
                                      const DropdownMenuItem(value: 'MAINTENANCE', child: Text('MAINTENANCE (Paused)')),
                                    ],
                                    onChanged: (val) {
                                      if (val == null) return;
                                      if (val == 'STANDALONE' && !isAdmin) return;
                                      setState(() {
                                        _issuerMode = val;
                                        _isEnabled = val == 'TALLY';
                                      });
                                    },
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        AppCard(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Connection', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppTheme.textPrimary)),
                              const SizedBox(height: 14),
                              TextField(
                                controller: _hostCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Tally XML Server URL',
                                  hintText: 'http://localhost:9000',
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                controller: _companyCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Tally Company Name (exact)',
                                ),
                              ),
                              const SizedBox(height: 14),
                              Wrap(
                                spacing: 10,
                                runSpacing: 8,
                                children: [
                                  AppSecondaryButton(
                                    label: _testing ? 'Testing...' : 'Test Connection',
                                    icon: Icons.wifi_tethering_rounded,
                                    isLoading: _testing,
                                    onPressed: _testConnection,
                                  ),
                                  AppSecondaryButton(
                                    label: 'Verify / Create System Ledgers',
                                    icon: Icons.verified_outlined,
                                    onPressed: () async {
                                      try {
                                        final currentCfg = cfg.copyWith(
                                          host: _hostCtrl.text.trim(),
                                          companyName: _companyCtrl.text.trim(),
                                          salesVoucherType: _voucherTypeCtrl.text.trim(),
                                          salesLedgerName: _salesLedgerCtrl.text.trim(),
                                          cgstLedgerName: _cgstCtrl.text.trim(),
                                          sgstLedgerName: _sgstCtrl.text.trim(),
                                          igstLedgerName: _igstCtrl.text.trim(),
                                          roundOffLedgerName: _roundOffCtrl.text.trim(),
                                          isEnabled: _isEnabled,
                                        );
                                        final created = await TallyGateway.forConfig(currentCfg).ensureSystemLedgers(currentCfg);
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            SnackBar(
                                              content: Text(created.isEmpty
                                                  ? 'All required Sales & GST ledgers exist in Tally!'
                                                  : 'Created missing ledgers in Tally: ${created.join(", ")}'),
                                              backgroundColor: AppTheme.statusSuccess,
                                            ),
                                          );
                                        }
                                      } catch (e) {
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            SnackBar(content: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]'), backgroundColor: AppTheme.errorRed),
                                          );
                                        }
                                      }
                                    },
                                  ),
                                ],
                              ),
                              if (_testResult != null) ...[
                                const SizedBox(height: 12),
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: _testResult!.connected
                                        ? AppTheme.statusSuccessBg
                                        : const Color(0xFFFEE2E2),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        _testResult!.connected ? Icons.check_circle_outline : Icons.error_outline,
                                        size: 18,
                                        color: _testResult!.connected ? AppTheme.statusSuccess : AppTheme.errorRed,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          _testResult!.message,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: _testResult!.connected ? AppTheme.statusSuccess : AppTheme.errorRed,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        AppCard(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Voucher & Tax Ledger Names', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppTheme.textPrimary)),
                              const SizedBox(height: 14),
                              TextField(controller: _voucherTypeCtrl, decoration: const InputDecoration(labelText: 'Sales Voucher Type')),
                              const SizedBox(height: 12),
                              TextField(controller: _salesLedgerCtrl, decoration: const InputDecoration(labelText: 'Sales Ledger Name')),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(child: TextField(controller: _cgstCtrl, decoration: const InputDecoration(labelText: 'CGST Ledger'))),
                                  const SizedBox(width: 12),
                                  Expanded(child: TextField(controller: _sgstCtrl, decoration: const InputDecoration(labelText: 'SGST Ledger'))),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(child: TextField(controller: _igstCtrl, decoration: const InputDecoration(labelText: 'IGST Ledger'))),
                                  const SizedBox(width: 12),
                                  Expanded(child: TextField(controller: _roundOffCtrl, decoration: const InputDecoration(labelText: 'Round Off Ledger'))),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        AppSecondaryButton(
                          label: 'Master Data Sync (Customers & Stock Items)',
                          icon: Icons.sync_rounded,
                          width: double.infinity,
                          onPressed: () {
                            final isAdmin = ref.read(roleProvider) == AppRole.admin;
                            context.push(isAdmin ? AppRoutes.adminTallySync : AppRoutes.accountantTallySync);
                          },
                        ),
                        const SizedBox(height: 12),
                        AppPrimaryButton(
                          label: 'Save Tally Settings',
                          icon: Icons.save_outlined,
                          width: double.infinity,
                          isLoading: _saving,
                          onPressed: () => _save(cfg),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
