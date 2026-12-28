import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('feature widgets cannot write tables or issue invoices directly', () {
    final mutations = RegExp(
      r"""\.from\s*\(\s*['"][a-z_]+['"]\s*\)\s*\.(insert|update|delete|upsert)\s*\(|\.rpc\s*\(\s*['"](invoice_event|issue_invoice|apply_discounts_atomic)['"]|\.functions\.invoke\s*\(\s*['"]generate-(chit|invoice)['"]""",
    );
    for (final file in Directory(
      'lib/features',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      expect(
        mutations.hasMatch(file.readAsStringSync()),
        isFalse,
        reason: file.path,
      );
    }
  });
}
