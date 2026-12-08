import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pharmacy_app/database/db_helper.dart';
import 'package:pharmacy_app/services/server_config_service.dart';
import 'package:pharmacy_app/services/supabase_sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Entries that come down from the cloud are already on the server. They must be marked
/// cloud-synced (so the delta sync never pushes them back as "unsynced") and keep the
/// terminal that created them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String originalDbPath;
  late Directory tempRootDir;

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    originalDbPath = await databaseFactory.getDatabasesPath();
  });

  tearDownAll(() async {
    await databaseFactory.setDatabasesPath(originalDbPath);
  });

  setUp(() async {
    tempRootDir = await Directory.systemTemp.createTemp('pharmapro_pulled_docs_');
    await databaseFactory.setDatabasesPath(tempRootDir.path);
    SharedPreferences.setMockInitialValues({
      'supabase_server_url': 'https://example.supabase.co',
      'supabase_anon_key': 'test-anon-key',
      'store_branch_id': 'MAIN_STORE',
      'terminal_id': 'POS-02',
    });
    await ServerConfigService.instance.init();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async => tempRootDir.path,
    );
    await DbHelper.instance.closeDatabase();
    DbHelper.instance.setMockDatabase(null);
  });

  tearDown(() async {
    await DbHelper.instance.closeDatabase();
    DbHelper.instance.setMockDatabase(null);
    try {
      if (await tempRootDir.exists()) await tempRootDir.delete(recursive: true);
    } catch (_) {}
  });

  test('a purchase pulled from the cloud keeps its terminal and is marked cloud-synced', () async {
    final db = await DbHelper.instance.database;

    final client = MockClient((req) async {
      final path = req.url.path;
      if (path.endsWith('/rest/v1/purchase_entries')) {
        return http.Response(
          jsonEncode([
            {
              'entry_no': '5',
              'date': '2026-12-08T10:00:00.000',
              'terminal_id': 'POS-01',
              'financial_year': '2026-27',
              'is_deleted': 0,
              'grand_total': 100.0,
              'updated_at': '2026-12-08T10:00:00.000Z',
            }
          ]),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('[]', 200, headers: {'content-type': 'application/json'});
    });

    final pulled = await http.runWithClient(
      () => SupabaseSyncService.instance.syncAllPendingCloudRecords(limit: 30),
      () => client,
    );
    expect(pulled, greaterThanOrEqualTo(1));

    final rows = await db.query('purchase_entries', where: 'entry_no = ?', whereArgs: ['5']);
    expect(rows, hasLength(1));
    expect(rows.first['terminal_id'], 'POS-01', reason: 'the creating terminal must be kept');
    expect(rows.first['is_synced'], 1);
    expect(rows.first['is_cloud_synced'], 1, reason: 'a pulled row is already on the server');

    // The delta sync pushes anything with is_synced = 0 OR is_cloud_synced = 0: nothing is left to push.
    final stillPushable = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM purchase_entries WHERE is_synced = 0 OR is_cloud_synced = 0');
    expect(stillPushable.first['c'], 0);
  });

  test('server refusal text is shortened for the log', () {
    expect(SupabaseSyncService.shortServerReply('  {"code":"23505",\n "message":"duplicate"}  '),
        '{"code":"23505", "message":"duplicate"}');
    final long = 'x' * 500;
    final out = SupabaseSyncService.shortServerReply(long);
    expect(out.length, 301);
    expect(out.endsWith('…'), isTrue);
  });

  test('first-sync pull of sales and purchases keeps terminal, time and cloud-synced flag (source check)', () {
    final src = File('lib/services/supabase_sync_service.dart').readAsStringSync();
    // Both the sales_invoices and purchase_entries inserts of the full pull must carry the three fields.
    final marker = RegExp(r"'terminal_id': item\['terminal_id'\]\?\.toString\(\) \?\? '',\s*'updated_at': item\['updated_at'\]\?\.toString\(\),\s*'is_cloud_synced': 1,");
    expect(marker.allMatches(src).length, 2);
  });
}
