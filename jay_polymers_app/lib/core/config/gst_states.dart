// ─────────────────────────────────────────────────────────────
// gst_states.dart — Indian GST state codes and validation helpers
// ─────────────────────────────────────────────────────────────
import '../../shared/models/models.dart';

class GstStates {
  GstStates._();

  /// Active CBIC Indian GST state / UT codes (matches migration 046).
  static const Map<String, String> codes = {
    '01': 'Jammu & Kashmir',
    '02': 'Himachal Pradesh',
    '03': 'Punjab',
    '04': 'Chandigarh',
    '05': 'Uttarakhand',
    '06': 'Haryana',
    '07': 'Delhi',
    '08': 'Rajasthan',
    '09': 'Uttar Pradesh',
    '10': 'Bihar',
    '11': 'Sikkim',
    '12': 'Arunachal Pradesh',
    '13': 'Nagaland',
    '14': 'Manipur',
    '15': 'Mizoram',
    '16': 'Tripura',
    '17': 'Meghalaya',
    '18': 'Assam',
    '19': 'West Bengal',
    '20': 'Jharkhand',
    '21': 'Odisha',
    '22': 'Chhattisgarh',
    '23': 'Madhya Pradesh',
    '24': 'Gujarat',
    '26': 'Dadra & Nagar Haveli and Daman & Diu',
    '27': 'Maharashtra',
    '29': 'Karnataka',
    '30': 'Goa',
    '31': 'Lakshadweep',
    '32': 'Kerala',
    '33': 'Tamil Nadu',
    '34': 'Puducherry',
    '35': 'Andaman & Nicobar Islands',
    '36': 'Telangana',
    '37': 'Andhra Pradesh',
    '38': 'Ladakh',
    '97': 'Other Territory',
  };

  static final RegExp _gstinPattern = RegExp(
    r'^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$',
  );

  static String normalizeGstin(String raw) => raw.trim().toUpperCase();

  static bool isValidStateCode(String? code) {
    if (code == null) return false;
    return codes.containsKey(code.trim());
  }

  static String? gstinStateCode(String raw) {
    final g = normalizeGstin(raw);
    if (g.length < 2) return null;
    final prefix = g.substring(0, 2);
    return codes.containsKey(prefix) ? prefix : null;
  }

  static bool isValidGstin(String raw) {
    final g = normalizeGstin(raw);
    if (!_gstinPattern.hasMatch(g)) return false;
    return codes.containsKey(g.substring(0, 2));
  }

  static String label(String code) {
    final name = codes[code.trim()];
    return name == null ? code : '$code — $name';
  }

  /// Returns true when the dealer still needs to complete or fix GST / state
  /// details before an order can pass server-side supply-state validation.
  static bool needsDealerTaxDetails(Customer customer) {
    final reg = customer.gstRegistrationType.toUpperCase();
    final gstin = customer.gstin?.trim() ?? '';
    final state = customer.stateCode?.trim() ?? '';

    if (reg == 'CONFLICT') return true;
    if (reg == 'REGISTERED') {
      if (gstin.isEmpty || !isValidGstin(gstin)) return true;
      final prefix = gstinStateCode(gstin);
      if (state.isNotEmpty && state != prefix) return true;
      return false;
    }
    if (reg == 'UNREGISTERED') {
      return !isValidStateCode(state);
    }
    // UNKNOWN or legacy record
    if (gstin.isNotEmpty && isValidGstin(gstin)) {
      final prefix = gstinStateCode(gstin);
      return state.isNotEmpty && state != prefix;
    }
    return !isValidStateCode(state);
  }
}

/// Maps checkout errors to clear user-facing guidance without exposing secrets
/// or hiding actionable GST configuration errors behind `[ORD-01]`.
({String message, bool openBusinessDetails}) describeCheckoutError(Object error) {
  final lower = error.toString().toLowerCase();
  if (lower.contains('quote_changed')) {
    return (
      message: 'Price changed. Submit again to review the new total.',
      openBusinessDetails: false,
    );
  }
  if (lower.contains('both seller and buyer state codes are missing')) {
    return (
      message:
          'Seller and dealer GST details are missing. Add your details in Business Details and ask the administrator to set Seller GSTIN in Settings.',
      openBusinessDetails: true,
    );
  }
  if (lower.contains('seller state code is missing') ||
      lower.contains('seller state_code conflicts')) {
    return (
      message:
          'Seller GSTIN is not properly configured yet. Ask the administrator to update Seller GSTIN in Business Settings.',
      openBusinessDetails: false,
    );
  }
  if (lower.contains('buyer state_code') ||
      lower.contains('buyer gst registration') ||
      lower.contains('unregistered buyer requires explicit place-of-supply')) {
    return (
      message:
          'Your GST or state details are missing or conflicting. Update them in Business Details before submitting.',
      openBusinessDetails: true,
    );
  }
  return (
    message: 'Check history and pending orders before retrying. [ORD-01]',
    openBusinessDetails: false,
  );
}
