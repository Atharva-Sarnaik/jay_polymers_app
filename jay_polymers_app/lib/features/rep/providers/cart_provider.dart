// ─────────────────────────────────────────────────────────────
// cart_provider.dart — Riverpod cart state with local persistence
// ─────────────────────────────────────────────────────────────
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/auth/auth_provider.dart';
import '../../../core/config/app_config.dart';
import '../../../shared/models/models.dart';

class CartNotifier extends Notifier<List<CartItem>> {
  String? _activeUserId;

  String _storageKeyFor(String? userId) =>
      '${AppConfig.target.cartKey}_${userId ?? 'anon'}';

  @override
  List<CartItem> build() {
    final userId = ref.watch(authProvider.select((s) => s.user?.id));
    _activeUserId = userId;
    if (userId != null) {
      _restoreCart(userId);
    }
    return [];
  }

  Future<void> _restoreCart(String expectedUserId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKeyFor(expectedUserId));
      if (raw == null || raw.isEmpty) return;
      if (_activeUserId != expectedUserId) return;

      final decoded = jsonDecode(raw) as List<dynamic>;
      final restored = decoded.map((entry) {
        final m = entry as Map<String, dynamic>;
        final variant = Variant(
          id: m['id'] as String,
          seriesId: m['series_id'] as String,
          name: m['name'] as String,
          mrp: (m['mrp'] as num).toDouble(),
          stdPkgQty: m['std_pkg_qty'] as int? ?? 1,
          boxPkgQty: m['box_pkg_qty'] as int? ?? 1,
          hsnCode: m['hsn_code'] as String?,
          currentDiscountRate: (m['current_discount_rate'] as num?)?.toDouble() ?? 0,
          createdAt: DateTime.tryParse(m['created_at'] as String? ?? '') ?? DateTime.now(),
        );
        return CartItem(variant: variant, qty: m['qty'] as int);
      }).toList();

      if (state.isEmpty && restored.isNotEmpty) {
        state = restored;
      }
    } catch (_) {
      // Ignore storage errors (e.g. in headless unit tests)
    }
  }

  Future<void> _persistCart(List<CartItem> items) async {
    try {
      final userId = _activeUserId;
      if (userId == null) return;
      final prefs = await SharedPreferences.getInstance();
      final key = _storageKeyFor(userId);
      if (items.isEmpty) {
        await prefs.remove(key);
      } else {
        final encoded = jsonEncode(
          items
              .map((i) => {
                    'id': i.variant.id,
                    'series_id': i.variant.seriesId,
                    'name': i.variant.name,
                    'mrp': i.variant.mrp,
                    'std_pkg_qty': i.variant.stdPkgQty,
                    'box_pkg_qty': i.variant.boxPkgQty,
                    'hsn_code': i.variant.hsnCode,
                    'current_discount_rate': i.variant.currentDiscountRate,
                    'created_at': i.variant.createdAt.toIso8601String(),
                    'qty': i.qty,
                  })
              .toList(),
        );
        await prefs.setString(key, encoded);
      }
    } catch (_) {
      // Ignore storage errors
    }
  }

  void addItem(Variant variant) {
    final idx = state.indexWhere((i) => i.variant.id == variant.id);
    if (idx >= 0) {
      state = [
        ...state.sublist(0, idx),
        CartItem(variant: variant, qty: state[idx].qty + 1),
        ...state.sublist(idx + 1),
      ];
    } else {
      state = [...state, CartItem(variant: variant, qty: 1)];
    }
    _persistCart(state);
  }

  void setVariantQty(Variant variant, int qty) {
    if (qty <= 0) {
      removeItem(variant.id);
      return;
    }
    final idx = state.indexWhere((i) => i.variant.id == variant.id);
    if (idx >= 0) {
      state = [
        ...state.sublist(0, idx),
        CartItem(variant: variant, qty: qty),
        ...state.sublist(idx + 1),
      ];
    } else {
      state = [...state, CartItem(variant: variant, qty: qty)];
    }
    _persistCart(state);
  }

  void setQty(String variantId, int qty) {
    if (qty <= 0) {
      removeItem(variantId);
      return;
    }
    state = state.map((i) => i.variant.id == variantId ? CartItem(variant: i.variant, qty: qty) : i).toList();
    _persistCart(state);
  }

  void removeItem(String variantId) {
    state = state.where((i) => i.variant.id != variantId).toList();
    _persistCart(state);
  }

  void clear() {
    state = [];
    _persistCart(state);
  }

  int qtyFor(String variantId) {
    final idx = state.indexWhere((i) => i.variant.id == variantId);
    return idx >= 0 ? state[idx].qty : 0;
  }

  double get totalMrp => state.fold(0, (s, i) => s + i.variant.mrp * i.qty);
  double get totalAfterDiscount => state.fold(0, (s, i) => s + i.variant.discountedMrp * i.qty);
  int get itemCount => state.length;
}

final cartProvider = NotifierProvider<CartNotifier, List<CartItem>>(CartNotifier.new);

// Currently selected customer for order in progress
final activeCustomerProvider = StateProvider<Customer?>((ref) => null);
