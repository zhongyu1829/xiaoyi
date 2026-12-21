import 'dart:ffi';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart' as sqlite;
import 'package:xiaoyi/store.dart';

Future<MemoryStore> testStore(Directory dir) async {
  if (Platform.isWindows) {
    sqlite.open.overrideFor(
      sqlite.OperatingSystem.windows,
      () => DynamicLibrary.open('winsqlite3.dll'),
    );
  } else {
    sqfliteFfiInit();
  }
  return MemoryStore.open(
    databaseFactoryFfiNoIsolate,
    p.join(dir.path, 'test.db'),
    Directory(p.join(dir.path, 'media')),
  );
}
