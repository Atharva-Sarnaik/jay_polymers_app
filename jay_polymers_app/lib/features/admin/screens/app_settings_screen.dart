import '../../../shared/widgets/invoice_details_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/auth_provider.dart';
import '../../../core/config/app_settings_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/app_card.dart';

class AppSettingsScreen extends ConsumerStatefulWidget {
  const AppSettingsScreen({super.key});

  @override
  ConsumerState<AppSettingsScreen> createState() => _AppSettingsScreenState();
}

class _AppSettingsScreenState extends ConsumerState<AppSettingsScreen> {
  final _companyNameCtrl = TextEditingController();
  final _gstinCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _prefixCtrl = TextEditingController();
  final _termsCtrl = TextEditingController();
  final _defaultGstCtrl = TextEditingController();
  final _maxAcctDiscCtrl = TextEditingController();

  bool _roundOffEnabled = true;
  bool _allowDiscountStacking = false;
  bool _enforcePkgMultiples = false;
  bool _requireChitBeforeInvoice = true;
  bool _enforceCreditLimit = false;
  bool _autoApproveCustomers = false;
  bool _customerSelfOrderEnabled = true;
  bool _customerShowDiscounts = true;

  bool _initialized = false;
  int? _loadedVersion;
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [
      _companyNameCtrl,
      _gstinCtrl,
      _addressCtrl,
      _phoneCtrl,
      _emailCtrl,
      _prefixCtrl,
      _termsCtrl,
      _defaultGstCtrl,
      _maxAcctDiscCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _populate(AppSettings s) {
    if (_initialized) return;
    _companyNameCtrl.text = s.companyName;
    _gstinCtrl.text = s.sellerGstin;
    _addressCtrl.text = s.sellerAddress;
    _phoneCtrl.text = s.sellerPhone;
    _emailCtrl.text = s.sellerEmail;
    _prefixCtrl.text = s.invoicePrefix;
    _termsCtrl.text = s.invoiceTerms;
    _defaultGstCtrl.text = s.defaultGstRatePct.toStringAsFixed(2);
    _maxAcctDiscCtrl.text = s.maxAccountantDiscountPct.toStringAsFixed(2);
    _roundOffEnabled = s.roundOffEnabled;
    _allowDiscountStacking = s.allowDiscountStacking;
    _enforcePkgMultiples = s.enforcePkgMultiples;
    _requireChitBeforeInvoice = s.requireChitBeforeInvoice;
    _enforceCreditLimit = s.enforceCreditLimit;
    _autoApproveCustomers = s.autoApproveCustomers;
    _customerSelfOrderEnabled = s.customerSelfOrderEnabled;
    _customerShowDiscounts = s.customerShowDiscounts;
    _loadedVersion = s.settingsVersion;
    _initialized = true;
  }

  Future<void> _save(AppSettings existing) async {
    if (existing.id.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Settings row not found. Run migration 010_app_settings.sql first.'),
          backgroundColor: AppTheme.errorRed,
        ),
      );
      return;
    }

    final parsedGst = double.tryParse(_defaultGstCtrl.text.trim());
    if (parsedGst == null || !parsedGst.isFinite || parsedGst < 0 || parsedGst > 28) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Default GST rate must be a valid decimal between 0 and 28.'),
          backgroundColor: AppTheme.errorRed,
        ),
      );
      return;
    }

    final parsedMaxDisc = double.tryParse(_maxAcctDiscCtrl.text.trim());
    if (parsedMaxDisc == null || !parsedMaxDisc.isFinite || parsedMaxDisc < 0 || parsedMaxDisc > 100) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Max Accountant Discount must be a valid decimal between 0 and 100.'),
          backgroundColor: AppTheme.errorRed,
        ),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      final updated = AppSettings(
        id: existing.id,
        companyName: _companyNameCtrl.text.trim().isEmpty ? 'Jay Polymers' : _companyNameCtrl.text.trim(),
        sellerGstin: _gstinCtrl.text.trim().toUpperCase(),
        sellerAddress: _addressCtrl.text.trim(),
        sellerPhone: _phoneCtrl.text.trim(),
        sellerEmail: _emailCtrl.text.trim(),
        invoicePrefix: _prefixCtrl.text.trim().isEmpty ? 'JP' : _prefixCtrl.text.trim().toUpperCase(),
        invoiceTerms: _termsCtrl.text.trim(),
        defaultGstRatePct: double.parse(parsedGst.toStringAsFixed(2)),
        roundOffEnabled: _roundOffEnabled,
        maxAccountantDiscountPct: double.parse(parsedMaxDisc.toStringAsFixed(2)),
        allowDiscountStacking: _allowDiscountStacking,
        enforcePkgMultiples: _enforcePkgMultiples,
        requireChitBeforeInvoice: _requireChitBeforeInvoice,
        enforceCreditLimit: _enforceCreditLimit,
        autoApproveCustomers: _autoApproveCustomers,
        customerSelfOrderEnabled: _customerSelfOrderEnabled,
        customerShowDiscounts: _customerShowDiscounts,
        settingsVersion: existing.settingsVersion,
      );

      await supabase.rpc('update_app_settings_cas', params: {
        'p_expected_version': _loadedVersion ?? existing.settingsVersion,
        'p_payload': updated.toUpdateJson(updatedBy: supabase.auth.currentUser?.id),
      });

      setState(() => _initialized = false);
      ref.invalidate(appSettingsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Business settings saved!'),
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
                  ? 'Another administrator updated business settings. Your unsaved edits are preserved—tap Reload to fetch latest.'
                  : 'Settings not confirmed. Reload before saving again. [CFG-01]',
            ),
            backgroundColor: AppTheme.errorRed,
            action: isStale
                ? SnackBarAction(
                    label: 'Reload',
                    textColor: Colors.white,
                    onPressed: () {
                      setState(() => _initialized = false);
                      ref.invalidate(appSettingsProvider);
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
    final settingsAsync = ref.watch(appSettingsProvider);
    final isAdmin = ref.watch(roleProvider) == AppRole.admin;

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
                  'Business & Workflow Settings',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                    letterSpacing: -0.3,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Self-service controls for Company GST profile, discount rules, and order workflows',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              ],
            ),
          ),
          Expanded(
            child: settingsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator(color: AppTheme.accentPrimary)),
              error: (e, _) => Center(child: Text('Unable to confirm the result. Refresh before trying again. [OPS-01]', style: const TextStyle(color: AppTheme.errorRed))),
              data: (s) {
                _populate(s);
                return SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 1. Company & GST Profile
                        AppCard(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Company & GST Profile', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                              const SizedBox(height: 14),
                              TextField(controller: _companyNameCtrl, decoration: const InputDecoration(labelText: 'Company / Legal Name')),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(child: TextField(controller: _gstinCtrl, decoration: const InputDecoration(labelText: 'Seller GSTIN'))),
                                  const SizedBox(width: 12),
                                  SizedBox(
                                    width: 140,
                                    child: TextField(controller: _prefixCtrl, decoration: const InputDecoration(labelText: 'Invoice Prefix')),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(child: TextField(controller: _phoneCtrl, decoration: const InputDecoration(labelText: 'Phone'))),
                                  const SizedBox(width: 12),
                                  Expanded(child: TextField(controller: _emailCtrl, decoration: const InputDecoration(labelText: 'Email'))),
                                ],
                              ),
                              const SizedBox(height: 12),
                              TextField(controller: _addressCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'Seller Address')),
                              const SizedBox(height: 12),
                              if (isAdmin)
                                OutlinedButton.icon(
                                  icon: const Icon(Icons.account_balance_outlined),
                                  onPressed: () => editPaymentProfile(context,s.sellerGstin),
                                  label: const Text('Invoice bank, UPI QR & UDYAM'),
                                ),
                              const SizedBox(height: 12),
                              TextField(controller: _termsCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'Invoice Footer Terms')),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),

                        // 2. Tax & Pricing Rules
                        AppCard(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Tax & Pricing Rules', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                              const SizedBox(height: 14),
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: _defaultGstCtrl,
                                      keyboardType: TextInputType.number,
                                      decoration: const InputDecoration(labelText: 'Default GST Rate (%)'),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: TextField(
                                      controller: _maxAcctDiscCtrl,
                                      keyboardType: TextInputType.number,
                                      decoration: const InputDecoration(labelText: 'Max Accountant Extra Disc (%)'),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                activeColor: AppTheme.accentPrimary,
                                title: const Text('Round Off Invoice Totals to Nearest ₹1'),
                                value: _roundOffEnabled,
                                onChanged: (v) => setState(() => _roundOffEnabled = v),
                              ),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                activeColor: AppTheme.accentPrimary,
                                title: const Text('Allow Discount Stacking (Line + Flat Order Disc)'),
                                value: _allowDiscountStacking,
                                onChanged: (v) => setState(() => _allowDiscountStacking = v),
                              ),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                activeColor: AppTheme.accentPrimary,
                                title: const Text('Enforce Standard Package Multiples in Cart'),
                                value: _enforcePkgMultiples,
                                onChanged: (v) => setState(() => _enforcePkgMultiples = v),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),

                        // 3. Workflow & Portal Controls
                        AppCard(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Order & Portal Workflow', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                              const SizedBox(height: 8),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                activeColor: AppTheme.accentPrimary,
                                title: const Text('Require Warehouse Chit Before Invoice'),
                                value: _requireChitBeforeInvoice,
                                onChanged: (v) => setState(() => _requireChitBeforeInvoice = v),
                              ),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                activeColor: AppTheme.accentPrimary,
                                title: const Text('Enforce Customer Credit Limit on Checkout'),
                                value: _enforceCreditLimit,
                                onChanged: (v) => setState(() => _enforceCreditLimit = v),
                              ),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                activeColor: AppTheme.accentPrimary,
                                title: const Text('Auto-Approve New Customer Registrations'),
                                value: _autoApproveCustomers,
                                subtitle: const Text('Unavailable. New buyers require an approved dealer membership.'),
                                onChanged: null,
                              ),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                activeColor: AppTheme.accentPrimary,
                                title: const Text('Enable Customer Self-Service Ordering'),
                                value: _customerSelfOrderEnabled,
                                onChanged: (v) => setState(() => _customerSelfOrderEnabled = v),
                              ),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                activeColor: AppTheme.accentPrimary,
                                title: const Text('Show Standard Discounts in Customer Portal'),
                                value: _customerShowDiscounts,
                                onChanged: (v) => setState(() => _customerShowDiscounts = v),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),

                        // 4. Quick Links to Bulk Pricing & Tally
                        AppSecondaryButton(
                          label: 'Bulk Discount, GST & HSN Manager',
                          icon: Icons.percent_rounded,
                          width: double.infinity,
                          onPressed: () => context.push(
                            isAdmin ? AppRoutes.adminBulkPricing : AppRoutes.accountantBulkPricing,
                          ),
                        ),
                        const SizedBox(height: 10),
                        AppSecondaryButton(
                          label: 'Open Tally Connection & Ledger Settings',
                          icon: Icons.sync_alt_rounded,
                          width: double.infinity,
                          onPressed: () => context.push(
                            isAdmin ? AppRoutes.adminTallySettings : AppRoutes.accountantTallySettings,
                          ),
                        ),
                        const SizedBox(height: 12),
                        AppPrimaryButton(
                          label: 'Save Business Settings',
                          icon: Icons.save_outlined,
                          width: double.infinity,
                          isLoading: _saving,
                          onPressed: () => _save(s),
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
