// ─────────────────────────────────────────────────────────────
// paged_category_products.dart — Reusable deterministic paged
// loader with deduplication, retry, stale-response guard, and
// catalog-revision consistency (Fix #3 & Fix #5).
// ─────────────────────────────────────────────────────────────
import 'dart:async';

import 'package:flutter/material.dart';

import '../supabase/catalog_category_commands.dart';
import '../theme/app_theme.dart';

typedef PagedFetcher<T> = Future<CatalogPage<T>> Function({
  required String query,
  required int page,
  required int pageSize,
});

/// Generic paginated catalog list controller.
/// - Guarantees unique items by [idOf].
/// - Ignores delayed responses belonging to superseded queries or resets.
/// - Supports retrying a failed next-page request without losing loaded rows.
/// - Detects catalog revision drift between pages and safely restarts page 0.
class PagedCatalogController<T> extends ChangeNotifier {
  final PagedFetcher<T> fetcher;
  final String Function(T item) idOf;
  final int pageSize;

  PagedCatalogController({
    required this.fetcher,
    required this.idOf,
    this.pageSize = 50,
  });

  final List<T> _items = [];
  final Set<String> _seenIds = {};
  String _query = '';
  int _nextPage = 0;
  int _totalCount = 0;
  int _catalogRevision = 0;
  bool _hasMore = false;
  bool _isInitialLoading = false;
  bool _isLoadingMore = false;
  Object? _error;
  Object? _loadMoreError;
  int _generation = 0;
  bool _disposed = false;
  Timer? _debounce;

  List<T> get items => List.unmodifiable(_items);
  String get query => _query;
  int get nextPage => _nextPage;
  int get totalCount => _totalCount;
  int get catalogRevision => _catalogRevision;
  bool get hasMore => _hasMore;
  bool get isInitialLoading => _isInitialLoading;
  bool get isLoadingMore => _isLoadingMore;
  Object? get error => _error;
  Object? get loadMoreError => _loadMoreError;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  /// Updates the search query (with optional debounce) and restarts at page 0.
  void setQuery(String value, {Duration debounce = const Duration(milliseconds: 220)}) {
    final normalized = value.trim();
    if (normalized == _query && (_isInitialLoading || _error == null)) {
      return;
    }
    _query = normalized;
    _debounce?.cancel();
    if (debounce == Duration.zero) {
      unawaited(loadInitial());
      return;
    }
    // Bump generation immediately so any in-flight response for the previous
    // query is discarded even while debouncing.
    _generation++;
    _debounce = Timer(debounce, () {
      if (!_disposed) {
        unawaited(loadInitial());
      }
    });
  }

  /// Resets pagination and fetches page 0 for the current query.
  Future<void> loadInitial({bool clearExisting = true}) async {
    _debounce?.cancel();
    final gen = ++_generation;
    _isInitialLoading = true;
    _isLoadingMore = false;
    _error = null;
    _loadMoreError = null;
    _nextPage = 0;
    _hasMore = false;
    if (clearExisting) {
      _items.clear();
      _seenIds.clear();
      _totalCount = 0;
    }
    _safeNotify();

    try {
      final page = await fetcher(
        query: _query,
        page: 0,
        pageSize: pageSize,
      );
      if (_disposed || gen != _generation) return;
      _items.clear();
      _seenIds.clear();
      for (final item in page.items) {
        final id = idOf(item);
        if (_seenIds.add(id)) {
          _items.add(item);
        }
      }
      _nextPage = 1;
      _hasMore = page.hasMore;
      _totalCount = page.totalCount;
      _catalogRevision = page.catalogRevision;
      _isInitialLoading = false;
      _error = null;
      _safeNotify();
    } catch (e) {
      if (_disposed || gen != _generation) return;
      _isInitialLoading = false;
      _error = e;
      _safeNotify();
    }
  }

  /// Fetches the next page without duplicating existing IDs.
  Future<void> loadMore() async {
    if (_isInitialLoading || _isLoadingMore || !_hasMore || _disposed) return;
    final gen = _generation;
    final requestedPage = _nextPage;
    _isLoadingMore = true;
    _loadMoreError = null;
    _safeNotify();

    try {
      final page = await fetcher(
        query: _query,
        page: requestedPage,
        pageSize: pageSize,
      );
      if (_disposed || gen != _generation) return;

      // If catalog revision drifted mid-pagination, safely restart from page 0
      // to avoid silently skipping or duplicating shifted records.
      if (_catalogRevision > 0 &&
          page.catalogRevision > 0 &&
          page.catalogRevision != _catalogRevision) {
        _isLoadingMore = false;
        await loadInitial(clearExisting: true);
        return;
      }

      for (final item in page.items) {
        final id = idOf(item);
        if (_seenIds.add(id)) {
          _items.add(item);
        }
      }
      _nextPage = requestedPage + 1;
      _hasMore = page.hasMore;
      _totalCount = page.totalCount;
      _catalogRevision = page.catalogRevision;
      _isLoadingMore = false;
      _loadMoreError = null;
      _safeNotify();
    } catch (e) {
      if (_disposed || gen != _generation) return;
      _isLoadingMore = false;
      _loadMoreError = e;
      _safeNotify();
    }
  }

  /// Retries the failed page (or initial load if page 0 failed).
  Future<void> retry() {
    if (_error != null || _nextPage == 0) {
      return loadInitial();
    }
    return loadMore();
  }

  /// Removes specific item IDs optimistically (e.g. immediately after move)
  /// before background refresh completes.
  void removeItemsById(Iterable<String> ids) {
    final removeSet = ids.toSet();
    if (removeSet.isEmpty) return;
    final before = _items.length;
    _items.removeWhere((item) => removeSet.contains(idOf(item)));
    _seenIds.removeAll(removeSet);
    final diff = before - _items.length;
    if (diff > 0) {
      _totalCount = (_totalCount - diff).clamp(0, _totalCount);
      _safeNotify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _debounce?.cancel();
    super.dispose();
  }
}

/// Shared footer widget for paginated catalog lists (infinite scroll / Load More / Retry).
class CatalogPaginationFooter extends StatelessWidget {
  final int loadedCount;
  final int totalCount;
  final bool hasMore;
  final bool isLoadingMore;
  final Object? loadMoreError;
  final VoidCallback onLoadMore;
  final VoidCallback onRetry;

  const CatalogPaginationFooter({
    super.key,
    required this.loadedCount,
    required this.totalCount,
    required this.hasMore,
    required this.isLoadingMore,
    required this.loadMoreError,
    required this.onLoadMore,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    if (isLoadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2.2,
              color: AppTheme.accentPrimary,
            ),
          ),
        ),
      );
    }
    if (loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Could not load the next page. Tap to retry.',
                style: TextStyle(fontSize: 12.5, color: AppTheme.errorRed),
              ),
              const SizedBox(height: 6),
              OutlinedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Retry Page'),
              ),
            ],
          ),
        ),
      );
    }
    if (!hasMore) {
      if (loadedCount == 0) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Center(
          child: Text(
            'Showing all $loadedCount product${loadedCount == 1 ? '' : 's'}',
            style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
      child: Center(
        child: OutlinedButton.icon(
          onPressed: onLoadMore,
          icon: const Icon(Icons.expand_more_rounded, size: 18),
          label: Text(
            totalCount > 0
                ? 'Load More ($loadedCount of $totalCount)'
                : 'Load More',
          ),
        ),
      ),
    );
  }
}
