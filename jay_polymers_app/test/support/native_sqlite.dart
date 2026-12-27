import 'dart:ffi';
import 'dart:io';

import 'package:sqlite3/open.dart';

void useTestSqlite() {
  if (Platform.isWindows) {
    open.overrideFor(
      OperatingSystem.windows,
      () => DynamicLibrary.open('winsqlite3.dll'),
    );
  }
}
