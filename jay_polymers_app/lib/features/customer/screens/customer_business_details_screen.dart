// ─────────────────────────────────────────────────────────────
// customer_business_details_screen.dart — Dealer self-service
// GSTIN / place-of-supply state / contact details screen
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/gst_states.dart';
import '../../../core/router/app_router.dart';
import '../../../core/supabase/operations_commands.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_buttons.dart';
import '../../../shared/widgets/app_card.dart';
import '../providers/customer_provider.dart';

/// Injectable save callback so widget tests can verify form behavior cleanly.
final saveDealerBusinessDetailsProvider = Provider<
    Future<Map<String, dynamic>> Function({
      required String customerId,
      required String gstRegistrationType,
      String? gstin,
      String? stateCode,
      String? address,
      String? phone,
    })>((ref) {
  return OperationsCommands.updateMyDealerBusinessDetails;
});

class CustomerBusinessDetailsScreen extends ConsumerStatefulWidget {
  const CustomerBusinessDetailsScreen({super.key});

  @override
  ConsumerState<CustomerBusinessDetailsScreen> createState() =>
      _CustomerBusinessDetailsScreenState();
}

class _CustomerBusinessDetailsScreenState
    extends ConsumerState<CustomerBusinessDetailsScreen> {
  final _gstinCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();

  String? _loadedDealerId;
  String _registrationType = 'REGISTERED';
  String? _stateCode;
  bool _saving = false;
  String? _formError;

  @override
  void dispose() {
    _gstinCtrl.dispose();
    _phoneCtrl.dispose();
    _addressCtrl.dispose();
    super.dispose();
  }

  void _populate(Customer customer) {
    if (_loadedDealerId == customer.id) return;
    _loadedDealerId = customer.id;
    final reg = customer.gstRegistrationType.toUpperCase();
    final existingGstin = (customer.gstin ?? '').trim().toUpperCase();
    if (reg == 'UNREGISTERED') {
      _registrationType = 'UNREGISTERED';
    } else if (reg == 'REGISTERED' || existingGstin.isNotEmpty) {
      _registrationType = 'REGISTERED';
    } else {
      _registrationType = 'REGISTERED';
    }
    _gstinCtrl.text = existingGstin;
    final derivedState =
        existingGstin.isNotEmpty ? GstStates.gstinStateCode(existingGstin) : null;
    final existingState = customer.stateCode?.trim();
    _stateCode = GstStates.isValidStateCode(existingState)
        ? existingState
        : derivedState;
    _phoneCtrl.text = customer.phone ?? '';
    _addressCtrl.text = customer.address ?? '';
    _formError = null;
  }

  Future<void> _save(Customer customer) async {
    setState(() => _formError = null);

    String? gstinToSave;
    String? stateToSave;

    if (_registrationType == 'REGISTERED') {
      final normalized = GstStates.normalizeGstin(_gstinCtrl.text);
      if (normalized.isEmpty) {
        setState(() {
          _formError =
              'Enter your 15-character GSTIN, or switch to Unregistered if you do not have one.';
        });
        return;
      }
      if (!GstStates.isValidGstin(normalized)) {
        setState(() {
          _formError =
              'Enter a valid 15-character GSTIN (first 2 digits must be a valid Indian state code).';
        });
        return;
      }
      gstinToSave = normalized;
      stateToSave = GstStates.gstinStateCode(normalized);
    } else {
      if (!GstStates.isValidStateCode(_stateCode)) {
        setState(() {
          _formError = 'Select your state (place of supply) before saving.';
        });
        return;
      }
      gstinToSave = null;
      stateToSave = _stateCode!.trim();
    }

    setState(() => _saving = true);
    try {
      final saveFn = ref.read(saveDealerBusinessDetailsProvider);
      await saveFn(
        customerId: customer.id,
        gstRegistrationType: _registrationType,
        gstin: gstinToSave,
        stateCode: stateToSave,
        phone: _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
        address:
            _addressCtrl.text.trim().isEmpty ? null : _addressCtrl.text.trim(),
      );
      ref.invalidate(activeDealerMembershipsProvider);
      ref.invalidate(currentCustomerProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Business details saved.'),
            backgroundColor: AppTheme.statusSuccess,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        final raw = e.toString();
        setState(() {
          _formError = _friendlySaveError(raw);
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _friendlySaveError(String raw) {
    final lower = raw.toLowerCase();
    if (lower.contains('pgrst202') ||
        (lower.contains('update_my_dealer_business_details') &&
            (lower.contains('could not find') ||
                lower.contains('does not exist')))) {
      return 'Business details update is not yet enabled on the server. Apply migration 046_dealer_business_details.sql first.';
    }
    if (lower.contains('access denied') || lower.contains('not active')) {
      return 'You do not have permission to update this dealer account.';
    }
    if (lower.contains('conflicts with gstin prefix') ||
        lower.contains('valid place-of-supply') ||
        lower.contains('invalid indian state code')) {
      return 'Select a valid Indian state code matching your GSTIN or place of supply.';
    }
    if (lower.contains('valid 15-character gstin') ||
        lower.contains('gstin is required') ||
        lower.contains('gstin must be blank')) {
      return 'Could not save GSTIN. Verify the 15-character GSTIN format and state code.';
    }
    return 'Could not save business details. Check your connection and try again.';
  }

  @override
  Widget build(BuildContext context) {
    final customerAsync = ref.watch(currentCustomerProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: Responsive.headerPadding(context),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(
                bottom: BorderSide(color: AppTheme.cardBorder, width: 1),
              ),
            ),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(
                    Icons.arrow_back_rounded,
                    size: 20,
                    color: AppTheme.textPrimary,
                  ),
                  onPressed: () {
                    if (context.canPop()) {
                      context.pop();
                    } else {
                      context.go(AppRoutes.customerCatalog);
                    }
                  },
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Business Details',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.textPrimary,
                          letterSpacing: -0.3,
                        ),
                      ),
                      Text(
                        'GST registration, place of supply, and contact info',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: customerAsync.when(
              loading: () => const Center(
                child: CircularProgressIndicator(color: AppTheme.accentPrimary),
              ),
              error: (e, _) => const Center(
                child: Text(
                  'Unable to load dealer details. Refresh and try again.',
                  style: TextStyle(color: AppTheme.errorRed),
                ),
              ),
              data: (customer) {
                if (customer == null) {
                  return const Center(
                    child: Text(
                      'No active dealer account is selected.',
                      style: TextStyle(color: AppTheme.textSecondary),
                    ),
                  );
                }
                _populate(customer);
                final incomplete = GstStates.needsDealerTaxDetails(customer);
                final detectedPrefix =
                    GstStates.gstinStateCode(_gstinCtrl.text);

                return SingleChildScrollView(
                  padding: Responsive.pagePadding(context),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 600),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: incomplete
                                ? AppTheme.statusPendingBg
                                : AppTheme.statusSuccess.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: incomplete
                                  ? AppTheme.warningOrange.withValues(alpha: 0.4)
                                  : AppTheme.statusSuccess.withValues(alpha: 0.4),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                incomplete
                                    ? Icons.info_outline_rounded
                                    : Icons.check_circle_outline_rounded,
                                color: incomplete
                                    ? AppTheme.warningOrange
                                    : AppTheme.statusSuccess,
                                size: 20,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  incomplete
                                      ? 'Complete your GST registration and state so orders can calculate tax correctly.'
                                      : 'Your GST / place-of-supply details are complete for ordering.',
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    color: AppTheme.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        AppCard(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                customer.name,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 4),
                              const Text(
                                'Applicable GST tax rates are still calculated by the server using seller and buyer state codes.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: AppTheme.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 18),
                              const Text(
                                'GST Registration Status',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 8),
                              SegmentedButton<String>(
                                segments: const [
                                  ButtonSegment(
                                    value: 'REGISTERED',
                                    label: Text('GST Registered'),
                                    icon: Icon(Icons.verified_outlined, size: 18),
                                  ),
                                  ButtonSegment(
                                    value: 'UNREGISTERED',
                                    label: Text('Unregistered'),
                                    icon: Icon(Icons.person_outline, size: 18),
                                  ),
                                ],
                                selected: {_registrationType},
                                onSelectionChanged: _saving
                                    ? null
                                    : (selection) {
                                        setState(() {
                                          _registrationType = selection.first;
                                          _formError = null;
                                          if (_registrationType ==
                                                  'REGISTERED' &&
                                              _gstinCtrl.text.isNotEmpty) {
                                            final pfx = GstStates.gstinStateCode(
                                              _gstinCtrl.text,
                                            );
                                            if (pfx != null) _stateCode = pfx;
                                          }
                                        });
                                      },
                              ),
                              const SizedBox(height: 16),
                              if (_registrationType == 'REGISTERED') ...[
                                TextField(
                                  controller: _gstinCtrl,
                                  enabled: !_saving,
                                  textCapitalization:
                                      TextCapitalization.characters,
                                  maxLength: 15,
                                  decoration: InputDecoration(
                                    labelText: 'GSTIN (15 characters) *',
                                    hintText: 'e.g. 27ABCDE1234F1Z5',
                                    helperText: detectedPrefix != null
                                        ? 'State detected: ${GstStates.label(detectedPrefix)}'
                                        : 'First 2 digits identify your state code',
                                  ),
                                  onChanged: (v) {
                                    setState(() {
                                      final pfx = GstStates.gstinStateCode(v);
                                      if (pfx != null) _stateCode = pfx;
                                      _formError = null;
                                    });
                                  },
                                ),
                              ] else ...[
                                DropdownButtonFormField<String>(
                                  initialValue:
                                      GstStates.isValidStateCode(_stateCode)
                                          ? _stateCode
                                          : null,
                                  isExpanded: true,
                                  decoration: const InputDecoration(
                                    labelText: 'State (Place of Supply) *',
                                    helperText:
                                        'Required so the server can determine CGST+SGST vs IGST',
                                  ),
                                  items: GstStates.codes.entries
                                      .map(
                                        (e) => DropdownMenuItem(
                                          value: e.key,
                                          child: Text('${e.key} — ${e.value}'),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: _saving
                                      ? null
                                      : (v) => setState(() {
                                            _stateCode = v;
                                            _formError = null;
                                          }),
                                ),
                              ],
                              const SizedBox(height: 16),
                              TextField(
                                controller: _phoneCtrl,
                                enabled: !_saving,
                                keyboardType: TextInputType.phone,
                                decoration: const InputDecoration(
                                  labelText: 'Business Phone (optional)',
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                controller: _addressCtrl,
                                enabled: !_saving,
                                maxLines: 2,
                                decoration: const InputDecoration(
                                  labelText:
                                      'Billing / Delivery Address (optional)',
                                ),
                              ),
                              if (_formError != null) ...[
                                const SizedBox(height: 14),
                                Text(
                                  _formError!,
                                  style: const TextStyle(
                                    color: AppTheme.errorRed,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 18),
                              AppPrimaryButton(
                                label: 'Save Business Details',
                                icon: Icons.save_outlined,
                                width: double.infinity,
                                height: 46,
                                isLoading: _saving,
                                onPressed:
                                    _saving ? null : () => _save(customer),
                              ),
                            ],
                          ),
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
