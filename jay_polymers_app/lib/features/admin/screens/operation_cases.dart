import 'package:flutter/material.dart';
import '../../../core/supabase/supabase_client.dart';

class OperationCases extends StatefulWidget {
  const OperationCases({super.key});

  @override
  State<OperationCases> createState() => _OperationCasesState();
}

class _OperationCasesState extends State<OperationCases> {
  final _rows = <Map<String, dynamic>>[];
  bool _loading = false;
  bool _failed = false;
  bool _more = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final result = await supabase.rpc(
        'operation_cases',
        params: {'p_after': _rows.isEmpty ? '' : _rows.last['support_id']},
      );
      final batch = List<Map<String, dynamic>>.from(result as List);
      _rows.addAll(batch);
      _more = batch.isNotEmpty;
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _history(String id) {
    final events = supabase.rpc('complete_order_timeline', params: {'p_order': id});
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Order activity'),
        content: SizedBox(
          width: 500,
          height: 400,
          child: FutureBuilder<dynamic>(
            future: events,
            builder: (context, snapshot) {
              if (snapshot.hasError)
                return const Text('Activity unavailable. Close and try again.');
              if (!snapshot.hasData)
                return const Center(child: CircularProgressIndicator());
              final rows = snapshot.data as List;
              if (rows.isEmpty)
                return const Text('No recorded activity for this order.');
              return ListView.builder(
                itemCount: rows.length,
                itemBuilder: (_, i) {
                  final row = rows[i];
                  return ListTile(
                    title: Text(row['outcome'] as String),
                    subtitle: SelectableText(
                      "${row['event_time']}  ${row['source']} #${row['event_id']}\n${row['actor_id'] ?? 'System or legacy'}",
                    ),
                  );
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Operations requiring review'),
    content: SizedBox(
      width: 560,
      height: 420,
      child: ListView.builder(
        itemCount: _rows.length + 1,
        itemBuilder: (context, i) {
          if (i == _rows.length) {
            if (_loading) return const LinearProgressIndicator();
            if (!_more)
              return Text(_rows.isEmpty ? 'No open cases.' : 'End of cases');
            return TextButton(
              onPressed: _load,
              child: Text(_failed ? 'Cases unavailable. Retry' : 'Load more'),
            );
          }
          final row = _rows[i];
          final orderId = row['order_id'] as String?;
          return ListTile(
            title: Text("${row['owner_role']} · ${row['issue']}"),
            subtitle: SelectableText(
              "${row['next_action']}\n${row['support_id']}",
            ),
            trailing: orderId == null
                ? null
                : IconButton(
                    tooltip: 'Order activity',
                    icon: const Icon(Icons.history),
                    onPressed: () => _history(orderId),
                  ),
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
    ],
  );
}
