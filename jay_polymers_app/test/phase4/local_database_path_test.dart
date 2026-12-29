import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:jay_polymers_app/core/db/local_database.dart';

void main() {
  late Directory root;
  late Directory docsDir;
  late Directory supportDir;
  late Directory fallbackDir;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('jp_db_path_');
    docsDir = Directory(p.join(root.path, 'docs'));
    supportDir = Directory(p.join(root.path, 'support'));
    fallbackDir = Directory(p.join(root.path, 'fallback'));
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('existing DB in documentsDir is always preserved even on Windows', () async {
    await docsDir.create(recursive: true);
    final existing = File(p.join(docsDir.path, 'jay_polymers.db'));
    await existing.writeAsBytes([1, 2, 3]);

    final resolved = await LocalDatabase.resolveDatabaseFile(
      documentsDir: docsDir,
      supportDir: supportDir,
      fallbackDir: fallbackDir,
      databaseName: 'jay_polymers.db',
      preferSupportDir: true,
      probeWritable: (_) async => false,
    );
    expect(resolved.path, existing.path);
  });

  test('existing DB in supportDir or fallbackDir is reused across restarts', () async {
    await supportDir.create(recursive: true);
    final supportDb = File(p.join(supportDir.path, 'jay_polymers.db'));
    await supportDb.writeAsBytes([1, 2, 3]);

    final resolvedSupport = await LocalDatabase.resolveDatabaseFile(
      documentsDir: docsDir,
      supportDir: supportDir,
      fallbackDir: fallbackDir,
      databaseName: 'jay_polymers.db',
      preferSupportDir: false,
      probeWritable: (_) async => false,
    );
    expect(resolvedSupport.path, supportDb.path);

    await supportDb.delete();
    await fallbackDir.create(recursive: true);
    final fallbackDb = File(p.join(fallbackDir.path, 'jay_polymers.db'));
    await fallbackDb.writeAsBytes([4, 5, 6]);

    final resolvedFallback = await LocalDatabase.resolveDatabaseFile(
      documentsDir: docsDir,
      supportDir: supportDir,
      fallbackDir: fallbackDir,
      databaseName: 'jay_polymers.db',
      preferSupportDir: true,
      probeWritable: (_) async => false,
    );
    expect(resolvedFallback.path, fallbackDb.path);
  });

  test('new Windows install prefers supportDir and falls back through docsDir then fallbackDir', () async {
    final probed = <String>[];
    final preferred = await LocalDatabase.resolveDatabaseFile(
      documentsDir: docsDir,
      supportDir: supportDir,
      fallbackDir: fallbackDir,
      databaseName: 'jay_polymers.db',
      preferSupportDir: true,
      probeWritable: (d) async {
        probed.add(d.path);
        return d.path == supportDir.path;
      },
    );
    expect(preferred.path, p.join(supportDir.path, 'jay_polymers.db'));
    expect(probed, [supportDir.path]);

    probed.clear();
    final fallback = await LocalDatabase.resolveDatabaseFile(
      documentsDir: docsDir,
      supportDir: supportDir,
      fallbackDir: fallbackDir,
      databaseName: 'jay_polymers.db',
      preferSupportDir: true,
      probeWritable: (d) async {
        probed.add(d.path);
        return d.path == fallbackDir.path;
      },
    );
    expect(fallback.path, p.join(fallbackDir.path, 'jay_polymers.db'));
    expect(probed, [supportDir.path, docsDir.path, fallbackDir.path]);
  });

  test('new mobile install prefers documentsDir and falls back to supportDir', () async {
    final probed = <String>[];
    final resolved = await LocalDatabase.resolveDatabaseFile(
      documentsDir: docsDir,
      supportDir: supportDir,
      databaseName: 'jay_polymers.db',
      preferSupportDir: false,
      probeWritable: (d) async {
        probed.add(d.path);
        return d.path == supportDir.path;
      },
    );
    expect(resolved.path, p.join(supportDir.path, 'jay_polymers.db'));
    expect(probed, [docsDir.path, supportDir.path]);
  });

  test('throws clear StateError when no candidate directory is SQLite-writable', () async {
    await expectLater(
      () => LocalDatabase.resolveDatabaseFile(
        documentsDir: docsDir,
        supportDir: supportDir,
        fallbackDir: fallbackDir,
        databaseName: 'jay_polymers.db',
        preferSupportDir: true,
        probeWritable: (_) async => false,
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('real SQLite directory probe creates, verifies, and removes probe artifacts', () async {
    final ok = await LocalDatabase.probeSqliteDirectoryWritable(supportDir);
    expect(ok, isTrue);
    expect(supportDir.listSync(), isEmpty);
  });
}
