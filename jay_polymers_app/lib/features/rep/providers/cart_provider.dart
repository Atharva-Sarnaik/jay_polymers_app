// ─────────────────────────────────────────────────────────────
// cart_provider.dart — Riverpod cart state for the active order
// ─────────────────────────────────────────────────────────────
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../shared/models/models.dart';

class CartNotifier extends Notifier<List<CartItem>> {
  @override
  List<CartItem> build() => [];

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
  }

  void setQty(String variantId, int qty) {
    if (qty <= 0) {
      removeItem(variantId);
      return;
    }
    state = state.map((i) => i.variant.id == variantId ? CartItem(variant: i.variant, qty: qty) : i).toList();
  }

  void removeItem(String variantId) {
    state = state.where((i) => i.variant.id != variantId).toList();
  }

  void clear() => state = [];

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
