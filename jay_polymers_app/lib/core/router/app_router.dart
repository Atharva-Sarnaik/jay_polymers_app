// ─────────────────────────────────────────────────────────────
// app_router.dart — GoRouter with role-based guards
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../auth/auth_provider.dart';

// Feature imports
import '../../features/auth/access_error_screen.dart';
import '../../features/auth/login_screen.dart';
import '../../features/auth/signup_screen.dart';
import '../auth/require_approval_wrapper.dart';
import '../../features/admin/admin_shell.dart';
import '../../features/admin/screens/app_settings_screen.dart';
import '../../features/admin/screens/brand_list_screen.dart';
import '../../features/admin/screens/bulk_pricing_screen.dart';
import '../../features/admin/screens/series_list_screen.dart';
import '../../features/admin/screens/variant_list_screen.dart';
import '../../features/admin/screens/bulk_move_screen.dart';
import '../../features/admin/screens/discount_rate_screen.dart';
import '../../features/admin/screens/customer_manager_screen.dart';
import '../../features/admin/screens/team_manager_screen.dart';
import '../../features/admin/screens/catalog_import_screen.dart';
import '../../features/admin/screens/kpi_dashboard_screen.dart';
import '../../features/admin/screens/tally_settings_screen.dart';
import '../../features/admin/screens/tally_sync_screen.dart';
import '../../features/rep/rep_shell.dart';
import '../../features/rep/screens/my_customers_screen.dart';
import '../../features/rep/screens/brand_catalog_screen.dart';
import '../../features/rep/screens/series_catalog_screen.dart';
import '../../features/rep/screens/variant_catalog_screen.dart';
import '../../features/rep/screens/cart_screen.dart';
import '../../features/rep/screens/order_history_screen.dart';
import '../../features/accountant/accountant_shell.dart';
import '../../features/accountant/screens/order_queue_screen.dart';
import '../../features/accountant/screens/counter_billing_screen.dart';
import '../../features/accountant/screens/order_detail_screen.dart';
import '../../features/accountant/screens/apply_discount_screen.dart';
import '../../features/accountant/screens/generate_invoice_screen.dart';
import '../../features/accountant/screens/catalog/accountant_brand_list_screen.dart';
import '../../features/accountant/screens/catalog/accountant_series_list_screen.dart';
import '../../features/accountant/screens/catalog/accountant_variant_list_screen.dart';
import '../../features/customer/customer_shell.dart';
import '../../features/customer/providers/customer_provider.dart';
import '../../features/customer/screens/customer_brand_catalog_screen.dart';
import '../../features/customer/screens/customer_business_details_screen.dart';
import '../../features/customer/screens/customer_series_catalog_screen.dart';
import '../../features/customer/screens/customer_variant_catalog_screen.dart';
import '../../features/customer/screens/customer_cart_screen.dart';
import '../../features/customer/screens/customer_order_detail_screen.dart';
import '../../shared/screens/splash_screen.dart';
import '../../shared/screens/brand_categories_screen.dart';
import '../../shared/screens/variant_search_screen.dart';

// ── Route paths ───────────────────────────────────────────────

class AppRoutes {
  static const splash = '/';
  static const login = '/login';
  static const signup = '/signup';
  static const accessError = '/access-error';

  // Admin
  static const admin = '/admin';
  static const adminDashboard = '/admin/dashboard';
  static const adminBrands = '/admin/brands';
  static const adminCategories = '/admin/brands/:brandId/categories';
  static const adminCategorySeries =
      '/admin/brands/:brandId/categories/:categoryId/series';
  static const adminCategoryVariants =
      '/admin/brands/:brandId/categories/:categoryId/series/:seriesId/variants';
  static const adminSeries = '/admin/brands/:brandId/series';
  static const adminVariants = '/admin/series/:seriesId/variants';
  static const adminMoveVariants = '/admin/series/:seriesId/move';
  static const adminCopyVariants = '/admin/series/:seriesId/copy';
  static const adminDiscount = '/admin/variants/:variantId/discount';
  static const adminCustomers = '/admin/customers';
  static const adminTeam = '/admin/team';
  static const adminImport = '/admin/import';
  static const adminTallySettings = '/admin/tally-settings';
  static const adminTallySync = '/admin/tally-sync';
  static const adminSettings = '/admin/settings';
  static const adminBulkPricing = '/admin/bulk-pricing';
  static const adminSearch = '/admin/search';

  // Rep
  static const rep = '/rep';
  static const repCustomers = '/rep/customers';
  static const repBrandCatalog = '/rep/customers/:customerId/brands';
  static const repCategories =
      '/rep/customers/:customerId/brands/:brandId/categories';
  static const repCategorySeriesCatalog =
      '/rep/customers/:customerId/brands/:brandId/categories/:categoryId/series';
  static const repCategoryVariantCatalog =
      '/rep/customers/:customerId/brands/:brandId/categories/:categoryId/series/:seriesId/variants';
  static const repSeriesCatalog = '/rep/customers/:customerId/brands/:brandId/series';
  static const repVariantCatalog = '/rep/customers/:customerId/series/:seriesId/variants';
  static const repCart = '/rep/customers/:customerId/cart';
  static const repSearch = '/rep/customers/:customerId/search';
  static const repOrderHistory = '/rep/orders';

  // Accountant
  static const accountant = '/accountant';
  static const accountantDashboard = '/accountant/dashboard';
  static const accountantQueue = '/accountant/queue';
  static const accountantNewBill = '/accountant/new-bill';
  static const accountantOrderDetail = '/accountant/orders/:orderId';
  static const accountantDiscount = '/accountant/orders/:orderId/discount';
  static const accountantInvoice = '/accountant/orders/:orderId/invoice';
  static const accountantBrands = '/accountant/brands';
  static const accountantCategories = '/accountant/brands/:brandId/categories';
  static const accountantCategorySeries =
      '/accountant/brands/:brandId/categories/:categoryId/series';
  static const accountantCategoryVariants =
      '/accountant/brands/:brandId/categories/:categoryId/series/:seriesId/variants';
  static const accountantSeries = '/accountant/brands/:brandId/series';
  static const accountantVariants = '/accountant/series/:seriesId/variants';
  static const accountantVariantDiscount = '/accountant/variants/:variantId/discount';
  static const accountantTallySettings = '/accountant/tally-settings';
  static const accountantTallySync = '/accountant/tally-sync';
  static const accountantSettings = '/accountant/settings';
  static const accountantBulkPricing = '/accountant/bulk-pricing';
  static const accountantSearch = '/accountant/search';

  // Customer
  static const customer = '/customer';
  static const customerCatalog = '/customer/catalog';
  static const customerCategories = '/customer/brands/:brandId/categories';
  static const customerCategorySeries =
      '/customer/brands/:brandId/categories/:categoryId/series';
  static const customerCategoryVariants =
      '/customer/brands/:brandId/categories/:categoryId/series/:seriesId/variants';
  static const customerSeries = '/customer/brands/:brandId/series';
  static const customerVariants = '/customer/series/:seriesId/variants';
  static const customerCart = '/customer/cart';
  static const customerOrders = '/customer/orders';
  static const customerOrderDetail = '/customer/orders/:orderId';
  static const customerSearch = '/customer/search';
  static const customerBusinessDetails = '/customer/business-details';

}

// ── Router provider ───────────────────────────────────────────

class _AuthRefreshNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

/// Keep billing links inside the workspace that opened them.
class BillingPaths {
  const BillingPaths._(this._root);
  final String _root;

  static const admin = BillingPaths._('/admin');
  static const accountant = BillingPaths._('/accountant');

  static BillingPaths of(BuildContext context) {
    final path = GoRouterState.of(context).matchedLocation;
    if (path.startsWith('/admin/')) return admin;
    if (path.startsWith('/accountant/')) return accountant;
    throw StateError('Billing requires a staff workspace');
  }

  String get queue => '$_root/queue';
  String get newBill => '$_root/new-bill';
  String get orderDetail => '$_root/orders/:orderId';
  String get discount => '$orderDetail/discount';
  String get invoice => '$orderDetail/invoice';
  String get tallySync => this == admin
      ? AppRoutes.adminTallySync
      : AppRoutes.accountantTallySync;

  void backOrQueue(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(queue);
    }
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  final refreshNotifier = _AuthRefreshNotifier();
  ref.listen<AuthState>(authProvider, (_, _) => refreshNotifier.notify());
  ref.onDispose(refreshNotifier.dispose);

  List<GoRoute> billingRoutes(BillingPaths paths) => [
    GoRoute(
        path: paths.queue,
        builder: (_, _) => const OrderQueueScreen()),
    GoRoute(
        path: paths.newBill,
        onExit: (context, _) {
          // Never block forced logout or expired/revoked sessions.
          if (!ref.read(authProvider).isAuthenticated) return true;
          return CounterBillingExitGuard.requestExit();
        },
        builder: (_, _) => const CounterBillingScreen()),
    GoRoute(
        path: paths.orderDetail,
        builder: (_, s) =>
            OrderDetailScreen(orderId: s.pathParameters['orderId']!)),
    GoRoute(
        path: paths.discount,
        builder: (_, s) =>
            ApplyDiscountScreen(orderId: s.pathParameters['orderId']!)),
    GoRoute(
        path: paths.invoice,
        builder: (_, s) => GenerateInvoiceScreen(
            orderId: s.pathParameters['orderId']!)),
  ];

  return GoRouter(
    initialLocation: AppRoutes.splash,
    refreshListenable: refreshNotifier,
    redirect: (context, state) {
      final authState = ref.read(authProvider);
      final isAuthenticated = authState.isAuthenticated;
      final role = authState.role;
      final loc = state.matchedLocation;
      final isLoggingIn = loc == AppRoutes.login || loc == AppRoutes.signup;

      if (!isAuthenticated) {
        if (!isLoggingIn && loc != AppRoutes.splash) {
          return AppRoutes.login;
        }
        return null;
      }

      // Authenticated users with missing/unknown role must go to access error
      if (role == null) {
        if (loc != AppRoutes.accessError && loc != AppRoutes.splash) {
          return AppRoutes.accessError;
        }
        return null;
      }

      // Authenticated users with a valid role shouldn't stay on login/signup/accessError
      if (isLoggingIn || loc == AppRoutes.accessError) {
        return _roleHome(role);
      }

      // Role-based route guards
      if (loc.startsWith('/admin') && role != AppRole.admin) {
        return _roleHome(role);
      }
      if (loc.startsWith('/accountant') && role != AppRole.accountant) {
        return _roleHome(role);
      }
      if (loc.startsWith('/rep') && role != AppRole.employee) {
        return _roleHome(role);
      }
      if (loc.startsWith('/customer') && role != AppRole.customer) {
        return _roleHome(role);
      }

      return null;
    },
    routes: [
      // Splash
      GoRoute(
        path: AppRoutes.splash,
        builder: (_, _) => const SplashScreen(),
      ),

      // Access Error
      GoRoute(
        path: AppRoutes.accessError,
        builder: (_, _) => const AccessErrorScreen(),
      ),

      // Login
      GoRoute(
        path: AppRoutes.login,
        builder: (_, _) => const LoginScreen(),
      ),

      // Sign Up
      GoRoute(
        path: AppRoutes.signup,
        builder: (_, _) => const SignUpScreen(),
      ),

      // ── Admin shell ──────────────────────────────────────
      ShellRoute(
        builder: (_, _, child) => AdminShell(child: child),
        routes: [
          ...billingRoutes(BillingPaths.admin),
          GoRoute(
              path: AppRoutes.adminDashboard,
              builder: (_, _) => const KpiDashboardScreen()),
          GoRoute(
              path: AppRoutes.adminBrands,
              builder: (_, _) => const BrandListScreen()),
          GoRoute(
              path: AppRoutes.adminCategories,
              builder: (_, s) => BrandCategoriesScreen(
                    brandId: s.pathParameters['brandId']!,
                    role: AppRole.admin,
                  )),
          GoRoute(
              path: AppRoutes.adminCategorySeries,
              builder: (_, s) => SeriesListScreen(
                    brandId: s.pathParameters['brandId']!,
                    categoryId: s.pathParameters['categoryId'],
                  )),
          GoRoute(
              path: AppRoutes.adminCategoryVariants,
              builder: (_, s) => VariantListScreen(
                    seriesId: s.pathParameters['seriesId']!,
                    brandId: s.pathParameters['brandId'],
                    categoryId: s.pathParameters['categoryId'],
                  )),
          GoRoute(
              path: AppRoutes.adminSeries,
              builder: (_, s) =>
                  SeriesListScreen(brandId: s.pathParameters['brandId']!)),
          GoRoute(
              path: AppRoutes.adminVariants,
              builder: (_, s) =>
                  VariantListScreen(seriesId: s.pathParameters['seriesId']!)),
          GoRoute(
              path: AppRoutes.adminMoveVariants,
              builder: (_, s) => BulkMoveScreen(
                    sourceSeriesId: s.pathParameters['seriesId']!,
                    initialVariantIds:
                        (s.extra as List<String>?) ?? const <String>[],
                  )),
          GoRoute(
              path: AppRoutes.adminCopyVariants,
              redirect: (_, s) => AppRoutes.adminMoveVariants.replaceFirst(
                    ':seriesId',
                    s.pathParameters['seriesId']!,
                  )),
          GoRoute(
              path: AppRoutes.adminDiscount,
              builder: (_, s) => DiscountRateScreen(
                  variantId: s.pathParameters['variantId']!)),
          GoRoute(
              path: AppRoutes.adminCustomers,
              builder: (_, _) => const CustomerManagerScreen()),
          GoRoute(
              path: AppRoutes.adminTeam,
              builder: (_, _) => const TeamManagerScreen()),
          GoRoute(
              path: AppRoutes.adminImport,
              builder: (_, _) => const CatalogImportScreen()),
          GoRoute(
              path: AppRoutes.adminTallySettings,
              builder: (_, _) => const TallySettingsScreen()),
          GoRoute(
              path: AppRoutes.adminTallySync,
              builder: (_, s) => TallySyncScreen(
                    restrictToVariantIds: s.extra as List<String>?,
                  )),
          GoRoute(
              path: AppRoutes.adminSettings,
              builder: (_, _) => const AppSettingsScreen()),
          GoRoute(
              path: AppRoutes.adminBulkPricing,
              builder: (_, _) => const BulkPricingScreen()),
          GoRoute(
              path: AppRoutes.adminSearch,
              builder: (_, _) => const VariantSearchScreen()),
        ],
      ),

      // ── Rep shell ────────────────────────────────────────
      ShellRoute(
        builder: (_, _, child) => RequireApprovalWrapper(child: RepShell(child: child)),
        routes: [
          GoRoute(
              path: AppRoutes.repCustomers,
              builder: (_, _) => const MyCustomersScreen()),
          GoRoute(
              path: AppRoutes.repBrandCatalog,
              builder: (_, s) => BrandCatalogScreen(
                  customerId: s.pathParameters['customerId']!)),
          GoRoute(
              path: AppRoutes.repCategories,
              builder: (_, s) => BrandCategoriesScreen(
                    brandId: s.pathParameters['brandId']!,
                    customerId: s.pathParameters['customerId']!,
                    role: AppRole.employee,
                  )),
          GoRoute(
              path: AppRoutes.repCategorySeriesCatalog,
              builder: (_, s) => SeriesCatalogScreen(
                    customerId: s.pathParameters['customerId']!,
                    brandId: s.pathParameters['brandId']!,
                    categoryId: s.pathParameters['categoryId'],
                  )),
          GoRoute(
              path: AppRoutes.repCategoryVariantCatalog,
              builder: (_, s) => VariantCatalogScreen(
                    customerId: s.pathParameters['customerId']!,
                    brandId: s.pathParameters['brandId'],
                    categoryId: s.pathParameters['categoryId'],
                    seriesId: s.pathParameters['seriesId']!,
                  )),
          GoRoute(
              path: AppRoutes.repSeriesCatalog,
              builder: (_, s) => SeriesCatalogScreen(
                    customerId: s.pathParameters['customerId']!,
                    brandId: s.pathParameters['brandId']!,
                  )),
          GoRoute(
              path: AppRoutes.repVariantCatalog,
              builder: (_, s) => VariantCatalogScreen(
                    customerId: s.pathParameters['customerId']!,
                    seriesId: s.pathParameters['seriesId']!,
                  )),
          GoRoute(
              path: AppRoutes.repCart,
              builder: (_, s) =>
                  CartScreen(customerId: s.pathParameters['customerId']!)),
          GoRoute(
              path: AppRoutes.repSearch,
              builder: (_, s) =>
                  VariantSearchScreen(customerId: s.pathParameters['customerId'])),
          GoRoute(
              path: AppRoutes.repOrderHistory,
              builder: (_, _) => const OrderHistoryScreen()),
        ],
      ),

      // ── Accountant shell ─────────────────────────────────
      ShellRoute(
        builder: (_, _, child) => RequireApprovalWrapper(child: AccountantShell(child: child)),
        routes: [
          GoRoute(
              path: AppRoutes.accountantDashboard,
              builder: (_, _) => const KpiDashboardScreen()),
          ...billingRoutes(BillingPaths.accountant),
          GoRoute(
              path: AppRoutes.accountantBrands,
              builder: (_, _) => const AccountantBrandListScreen()),
          GoRoute(
              path: AppRoutes.accountantCategories,
              builder: (_, s) => BrandCategoriesScreen(
                    brandId: s.pathParameters['brandId']!,
                    role: AppRole.accountant,
                  )),
          GoRoute(
              path: AppRoutes.accountantCategorySeries,
              builder: (_, s) => AccountantSeriesListScreen(
                    brandId: s.pathParameters['brandId']!,
                    categoryId: s.pathParameters['categoryId'],
                  )),
          GoRoute(
              path: AppRoutes.accountantCategoryVariants,
              builder: (_, s) => AccountantVariantListScreen(
                    seriesId: s.pathParameters['seriesId']!,
                    brandId: s.pathParameters['brandId'],
                    categoryId: s.pathParameters['categoryId'],
                  )),
          GoRoute(
              path: AppRoutes.accountantSeries,
              builder: (_, s) => AccountantSeriesListScreen(brandId: s.pathParameters['brandId']!)),
          GoRoute(
              path: AppRoutes.accountantVariants,
              builder: (_, s) => AccountantVariantListScreen(seriesId: s.pathParameters['seriesId']!)),
          GoRoute(
              path: AppRoutes.accountantVariantDiscount,
              builder: (_, s) => DiscountRateScreen(variantId: s.pathParameters['variantId']!)),
          GoRoute(
              path: AppRoutes.accountantTallySettings,
              builder: (_, _) => const TallySettingsScreen()),
          GoRoute(
              path: AppRoutes.accountantTallySync,
              builder: (_, s) => TallySyncScreen(
                    restrictToVariantIds: s.extra as List<String>?,
                  )),
          GoRoute(
              path: AppRoutes.accountantSettings,
              builder: (_, _) => const AppSettingsScreen()),
          GoRoute(
              path: AppRoutes.accountantBulkPricing,
              builder: (_, _) => const BulkPricingScreen()),
          GoRoute(
              path: AppRoutes.accountantSearch,
              builder: (_, _) => const VariantSearchScreen()),
        ],
      ),

      // ── Customer shell ─────────────────────────────────
      ShellRoute(
        builder: (_, _, child) => RequireApprovalWrapper(child: CustomerShell(child: child)),
        routes: [
          GoRoute(
            path: AppRoutes.customerCatalog,
            builder: (_, _) => Consumer(builder: (context, ref, _) {
              final cAsync = ref.watch(currentCustomerProvider);
              return cAsync.when(
                loading: () => const Scaffold(body: Center(child: CircularProgressIndicator())),
                error: (e, _) => Scaffold(body: Center(child: Text('Error: $e'))),
                data: (c) => c == null 
                  ? const Scaffold(body: Center(child: Text('Account not linked to a customer record.')))
                  : CustomerBrandCatalogScreen(customerId: c.id),
              );
            }),
          ),
          GoRoute(
            path: AppRoutes.customerCategories,
            builder: (_, s) => BrandCategoriesScreen(
              brandId: s.pathParameters['brandId']!,
              role: AppRole.customer,
            ),
          ),
          GoRoute(
            path: AppRoutes.customerCategorySeries,
            builder: (_, s) => CustomerSeriesCatalogScreen(
              brandId: s.pathParameters['brandId']!,
              categoryId: s.pathParameters['categoryId'],
            ),
          ),
          GoRoute(
            path: AppRoutes.customerCategoryVariants,
            builder: (_, s) => CustomerVariantCatalogScreen(
              seriesId: s.pathParameters['seriesId']!,
              brandId: s.pathParameters['brandId'],
              categoryId: s.pathParameters['categoryId'],
            ),
          ),
          GoRoute(
            path: AppRoutes.customerSeries,
            builder: (_, s) => CustomerSeriesCatalogScreen(brandId: s.pathParameters['brandId']!),
          ),
          GoRoute(
            path: AppRoutes.customerVariants,
            builder: (_, s) => CustomerVariantCatalogScreen(seriesId: s.pathParameters['seriesId']!),
          ),
          GoRoute(
            path: AppRoutes.customerCart,
            builder: (_, _) => const CustomerCartScreen(),
          ),
          GoRoute(
            path: AppRoutes.customerOrders,
            builder: (_, _) => const OrderHistoryScreen(), // Assuming this will be isolated too, or can be shared for now.
          ),
          GoRoute(
            path: AppRoutes.customerSearch,
            builder: (_, _) => const VariantSearchScreen(),
          ),
          GoRoute(
            path: AppRoutes.customerOrderDetail,
            builder: (_, s) => CustomerOrderDetailScreen(orderId: s.pathParameters['orderId']!),
          ),
          GoRoute(
            path: AppRoutes.customerBusinessDetails,
            builder: (_, _) => const CustomerBusinessDetailsScreen(),
          ),
        ],
      ),
    ],
  );
});

String _roleHome(AppRole? role) {
  switch (role) {
    case AppRole.admin:
      return AppRoutes.adminBrands;
    case AppRole.accountant:
      return AppRoutes.accountantQueue;
    case AppRole.customer:
      return AppRoutes.customerCatalog;
    case AppRole.employee:
      return AppRoutes.repCustomers;
    case null:
      return AppRoutes.accessError;
  }
}
