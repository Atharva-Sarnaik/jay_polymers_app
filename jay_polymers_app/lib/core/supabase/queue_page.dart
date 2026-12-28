/// Orders are sorted by creation time and then UUID, both descending.
typedef QueueCursor = ({DateTime createdAt, String id});

String olderOrders(QueueCursor last) {
  final timestamp = last.createdAt.toUtc().toIso8601String();
  return 'created_at.lt.$timestamp,and(created_at.eq.$timestamp,id.lt.${last.id})';
}

/// PostgREST may cap responses below the requested limit. Only an empty
/// response proves exhaustion. A full page can require one final probe.
Future<List<Map<String, dynamic>>> readQueuePage({
  required int size,
  required QueueCursor? after,
  required Future<List<Map<String, dynamic>>> Function(QueueCursor?, int) fetch,
}) async {
  final rows = <Map<String, dynamic>>[];
  var cursor = after;
  while (rows.length < size) {
    final batch = await fetch(cursor, size - rows.length);
    if (batch.isEmpty) break;
    for (final row in batch) {
      final next = (
        createdAt: DateTime.parse(row['created_at'] as String),
        id: row['id'] as String,
      );
      if (cursor != null &&
          (next.createdAt.isAfter(cursor.createdAt) ||
              (next.createdAt.isAtSameMomentAs(cursor.createdAt) &&
                  next.id.compareTo(cursor.id) >= 0))) {
        throw StateError('Queue cursor did not advance');
      }
      cursor = next;
      rows.add(row);
    }
  }
  return rows;
}
