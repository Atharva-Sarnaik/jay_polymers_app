import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/supabase/queue_page.dart';

void main() {
  test('a seven-row cap and a new head do not skip tied orders', () async {
    final date = DateTime.utc(2026, 1, 1, 12, 0, 0, 0, 123);
    final source = List.generate(
      1051,
      (i) => (1051 - i).toString().padLeft(5, '0'),
    );
    final expected = source.toList();
    final seen = <String>[];
    QueueCursor? last;
    while (true) {
      final rows = await readQueuePage(
        size: 50,
        after: last,
        fetch: (cursor, count) async {
          final matches = source.where(
            (id) => cursor == null || id.compareTo(cursor.id) < 0,
          );
          return matches
              .take(count)
              .take(7)
              .map((id) => {'id': id, 'created_at': date.toIso8601String()})
              .toList();
        },
      );
      seen.addAll(rows.map((r) => r['id'] as String));
      if (rows.length < 50) break;
      if (last == null) source.insert(0, '09999');
      last = (createdAt: date, id: seen.last);
    }
    expect(seen, expected);
    expect(
      olderOrders((createdAt: date, id: 'a')),
      'created_at.lt.2026-01-01T12:00:00.000123Z,and(created_at.eq.2026-01-01T12:00:00.000123Z,id.lt.a)',
    );
  });

  test('repeated pages fail instead of looping', () {
    expect(
      readQueuePage(
        size: 3,
        after: null,
        fetch: (_, _) async => [
          {'id': 'a', 'created_at': '2026-01-01'},
        ],
      ),
      throwsStateError,
    );
  });
}
