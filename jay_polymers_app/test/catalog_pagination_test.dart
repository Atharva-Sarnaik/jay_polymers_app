import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/catalog/paged_category_products.dart';
import 'package:jay_polymers_app/core/supabase/catalog_category_commands.dart';

void main() {
  group('PagedCatalogController (Fix #3)', () {
    test('paginates 302 products (250 + 52) with zero duplicates across boundary', () async {
      final all = List.generate(302, (i) => 'id-$i');
      final ctrl = PagedCatalogController<String>(
        pageSize: 250,
        idOf: (s) => s,
        fetcher: ({required query, required page, required pageSize}) async {
          final start = page * pageSize;
          final slice = start >= all.length
              ? <String>[]
              : all.sublist(start, (start + pageSize).clamp(0, all.length));
          return CatalogPage<String>(
            items: slice,
            page: page,
            pageSize: pageSize,
            hasMore: start + slice.length < all.length,
            totalCount: all.length,
            catalogRevision: 10,
          );
        },
      );

      await ctrl.loadInitial();
      expect(ctrl.items.length, 250);
      expect(ctrl.hasMore, isTrue);
      expect(ctrl.totalCount, 302);

      await ctrl.loadMore();
      expect(ctrl.items.length, 302);
      expect(ctrl.items.toSet().length, 302);
      expect(ctrl.hasMore, isFalse);
      ctrl.dispose();
    });

    test('deduplicates overlapping page responses safely', () async {
      final ctrl = PagedCatalogController<String>(
        pageSize: 2,
        idOf: (s) => s,
        fetcher: ({required query, required page, required pageSize}) async {
          if (page == 0) {
            return const CatalogPage(
              items: ['a', 'b'],
              page: 0,
              pageSize: 2,
              hasMore: true,
              totalCount: 3,
              catalogRevision: 1,
            );
          }
          // Intentional overlap on 'b'
          return const CatalogPage(
            items: ['b', 'c'],
            page: 1,
            pageSize: 2,
            hasMore: false,
            totalCount: 3,
            catalogRevision: 1,
          );
        },
      );
      await ctrl.loadInitial();
      await ctrl.loadMore();
      expect(ctrl.items, ['a', 'b', 'c']);
      ctrl.dispose();
    });

    test('failed next page retries cleanly without losing loaded rows', () async {
      var failOnce = true;
      final ctrl = PagedCatalogController<String>(
        pageSize: 2,
        idOf: (s) => s,
        fetcher: ({required query, required page, required pageSize}) async {
          if (page == 1 && failOnce) {
            failOnce = false;
            throw Exception('Network blip');
          }
          return CatalogPage(
            items: page == 0 ? const ['a', 'b'] : const ['c'],
            page: page,
            pageSize: 2,
            hasMore: page == 0,
            totalCount: 3,
            catalogRevision: 1,
          );
        },
      );

      await ctrl.loadInitial();
      await ctrl.loadMore();
      expect(ctrl.items, ['a', 'b']);
      expect(ctrl.loadMoreError, isNotNull);

      await ctrl.retry();
      expect(ctrl.loadMoreError, isNull);
      expect(ctrl.items, ['a', 'b', 'c']);
      expect(ctrl.hasMore, isFalse);
      ctrl.dispose();
    });

    test('rapid search ignores delayed stale response', () async {
      final firstGate = Completer<CatalogPage<String>>();
      final ctrl = PagedCatalogController<String>(
        pageSize: 50,
        idOf: (s) => s,
        fetcher: ({required query, required page, required pageSize}) async {
          if (query == 'old') return firstGate.future;
          return const CatalogPage(
            items: ['new-item'],
            page: 0,
            pageSize: 50,
            hasMore: false,
            totalCount: 1,
            catalogRevision: 1,
          );
        },
      );

      ctrl.setQuery('old', debounce: Duration.zero);
      ctrl.setQuery('new', debounce: Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.items, ['new-item']);

      // Now complete stale 'old' response -> MUST be ignored!
      firstGate.complete(const CatalogPage(
        items: ['stale-item'],
        page: 0,
        pageSize: 50,
        hasMore: false,
        totalCount: 1,
        catalogRevision: 1,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.items, ['new-item']);
      ctrl.dispose();
    });

    test('removeItemsById updates count and items immediately after move', () async {
      final ctrl = PagedCatalogController<String>(
        pageSize: 50,
        idOf: (s) => s,
        fetcher: ({required query, required page, required pageSize}) async =>
            const CatalogPage(
          items: ['p1', 'p2', 'p3'],
          page: 0,
          pageSize: 50,
          hasMore: false,
          totalCount: 3,
          catalogRevision: 1,
        ),
      );
      await ctrl.loadInitial();
      ctrl.removeItemsById(['p2']);
      expect(ctrl.items, ['p1', 'p3']);
      expect(ctrl.totalCount, 2);
      ctrl.dispose();
    });

    test('catalog revision drift mid-pagination restarts cleanly from page 0', () async {
      var callCount = 0;
      final ctrl = PagedCatalogController<String>(
        pageSize: 2,
        idOf: (s) => s,
        fetcher: ({required query, required page, required pageSize}) async {
          callCount++;
          if (callCount == 1) {
            return const CatalogPage(
              items: ['a', 'b'],
              page: 0,
              pageSize: 2,
              hasMore: true,
              totalCount: 3,
              catalogRevision: 10,
            );
          }
          if (callCount == 2) {
            // Revision bumped to 11!
            return const CatalogPage(
              items: ['c'],
              page: 1,
              pageSize: 2,
              hasMore: false,
              totalCount: 2,
              catalogRevision: 11,
            );
          }
          return const CatalogPage(
            items: ['x', 'y'],
            page: 0,
            pageSize: 2,
            hasMore: false,
            totalCount: 2,
            catalogRevision: 11,
          );
        },
      );
      await ctrl.loadInitial();
      await ctrl.loadMore();
      expect(ctrl.items, ['x', 'y']);
      expect(ctrl.catalogRevision, 11);
      ctrl.dispose();
    });
  });

  testWidgets('CatalogPaginationFooter renders Load More and Retry states', (t) async {
    var loadMoreTapped = 0;
    var retryTapped = 0;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            CatalogPaginationFooter(
              loadedCount: 50,
              totalCount: 302,
              hasMore: true,
              isLoadingMore: false,
              loadMoreError: null,
              onLoadMore: () => loadMoreTapped++,
              onRetry: () => retryTapped++,
            ),
            CatalogPaginationFooter(
              loadedCount: 50,
              totalCount: 302,
              hasMore: true,
              isLoadingMore: false,
              loadMoreError: Exception('fail'),
              onLoadMore: () => loadMoreTapped++,
              onRetry: () => retryTapped++,
            ),
          ],
        ),
      ),
    ));

    await t.tap(find.text('Load More (50 of 302)'));
    await t.tap(find.text('Retry Page'));
    expect(loadMoreTapped, 1);
    expect(retryTapped, 1);
  });
}
