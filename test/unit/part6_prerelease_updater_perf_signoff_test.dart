import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:pharmacy_app/database/db_helper.dart';
import 'package:pharmacy_app/providers/pharmacy_provider.dart';
import 'package:pharmacy_app/services/app_notification_service.dart';
import 'package:pharmacy_app/services/daily_snapshot_service.dart';
import 'package:pharmacy_app/services/database_maintenance_service.dart';
import 'package:pharmacy_app/services/delta_sync_service.dart';
import 'package:pharmacy_app/services/gst_report_service.dart';
import 'package:pharmacy_app/services/lan_sync_service.dart';
import 'package:pharmacy_app/services/server_config_service.dart';
import 'package:pharmacy_app/services/supabase_realtime_service.dart';
import 'package:pharmacy_app/services/supabase_sync_service.dart';
import 'package:pharmacy_app/services/update_checker_service.dart';
import 'package:pharmacy_app/utils/theme_constants.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String originalDbPath;
  late Directory tempRootDir;

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    originalDbPath = await databaseFactory.getDatabasesPath();
  });

  tearDownAll(() async {
    await databaseFactory.setDatabasesPath(originalDbPath);
  });

  setUp(() async {
    tempRootDir = await Directory.systemTemp.createTemp('pharmapro_part6_');
    await databaseFactory.setDatabasesPath(tempRootDir.path);
    SharedPreferences.setMockInitialValues({
      'is_server_mode': false,
      'is_offline_mode_selected': true,
      'store_branch_id': 'MAIN_STORE',
      'terminal_id': 'POS-01',
    });
    await ServerConfigService.instance.init();
    ServerConfigService.instance.stopWatchdog();
    await ServerConfigService.instance.setSyncMode(AppSyncMode.offline);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async => tempRootDir.path,
    );

    await DbHelper.instance.closeDatabase();
    DbHelper.instance.setMockDatabase(null);
  });

  tearDown(() async {
    DeltaSyncService.instance.stopPeriodicSync();
    SupabaseSyncService.instance.stopRealtimeListeners();
    SupabaseRealtimeService.instance.disposeAll();
    LanSyncService.instance.dispose();
    DailySnapshotService.instance.stopMidnightScheduler();
    ServerConfigService.instance.stopWatchdog();
    ServerConfigService.instance.resetHttpClient();
    await DbHelper.instance.closeDatabase();
    DbHelper.instance.setMockDatabase(null);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );

    if (await tempRootDir.exists()) {
      try {
        await tempRootDir.delete(recursive: true);
      } catch (_) {}
    }
  });

  group('Part 6: Packaging, Updater & Pre-Release Sign-Off', () {
    test('Version parity across pubspec.yaml, UpdateCheckerService, installer.iss, build_distribution.ps1 & version.json', () async {
      final projectRoot = Directory.current.path;

      final pubspecText = await File(p.join(projectRoot, 'pubspec.yaml')).readAsString();
      final pubspecVerMatch = RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)', multiLine: true).firstMatch(pubspecText);
      expect(pubspecVerMatch, isNotNull, reason: 'pubspec.yaml missing version field');
      final pubspecVersion = pubspecVerMatch!.group(1)!;
      expect(pubspecVersion, equals(UpdateCheckerService.defaultCodeVersion));

      final issText = await File(p.join(projectRoot, 'packaging', 'installer.iss')).readAsString();
      final issVerMatch = RegExp(r'#define\s+MyAppVersion\s+"([^"]+)"').firstMatch(issText);
      expect(issVerMatch?.group(1), equals(pubspecVersion));
      expect(issText.contains(r'{#SourceDir}\updater.exe'), isTrue,
          reason: 'installer.iss must bundle updater.exe for in-app updates');
      expect(issText.contains(r'{#SourceDir}\version.json'), isTrue);
      expect(issText.contains(r'{#SourceDir}\native_assets.json'), isTrue);
      expect(issText.contains('AppMutex=SahakarPharmacyERPMutex'), isTrue);

      final ps1Text = await File(p.join(projectRoot, 'packaging', 'build_distribution.ps1')).readAsString();
      final ps1VerMatch = RegExp(r'\$Version\s*=\s*"([^"]+)"').firstMatch(ps1Text);
      expect(ps1VerMatch?.group(1), equals(pubspecVersion));

      final updateVersionFile = File(p.join(projectRoot, 'PharmaPro_Update_Files', 'version.json'));
      if (await updateVersionFile.exists()) {
        final decoded = jsonDecode(await updateVersionFile.readAsString()) as Map<String, dynamic>;
        expect(decoded['version']?.toString(), equals(pubspecVersion));
      }
    });

    test('UpdateCheckerService semver & fetchSupabaseVersionPolicy handles valid, malformed, and error payloads cleanly', () async {
      expect(UpdateCheckerService.compareSemver('v4.6.2', '4.6.1'), greaterThan(0));
      expect(UpdateCheckerService.compareSemver('4.6.1+1', 'v4.6.1'), equals(0));
      expect(UpdateCheckerService.compareSemver('4.6.10', '4.6.2'), greaterThan(0));
      expect(UpdateCheckerService.isVersionNewer('4.6.1', '4.6.1'), isFalse);

      await ServerConfigService.instance.connectServer(
        url: 'https://example.supabase.co',
        anonKey: 'test-anon-key',
        branchId: 'PART6_SANDBOX',
        enableMode: false,
        silent: true,
      );
      ServerConfigService.instance.stopWatchdog();

      final validClient = MockClient((req) async {
        expect(req.url.path, endsWith('/rest/v1/app_versions'));
        return http.Response(
          jsonEncode([
            {
              'version': '4.7.0',
              'min_supported_version': '99.0.0',
              'release_name': 'Critical Patch v4.7.0',
              'release_notes': 'Fixes multi-PC sync',
              'download_url': 'https://example.com/update.zip',
              'is_mandatory': false,
            }
          ]),
          200,
        );
      });

      final policy = await UpdateCheckerService.fetchSupabaseVersionPolicy(httpClient: validClient);
      expect(policy, isNotNull);
      expect(policy!.latestVersion, equals('4.7.0'));
      expect(policy.minSupportedVersion, equals('99.0.0'));
      expect(policy.isMandatory, isTrue, reason: 'minSupportedVersion 99.0.0 > the installed version must force mandatory');

      // Malformed non-list JSON on 200 must return null cleanly without throwing
      final malformedClient = MockClient((_) async {
        return http.Response('{"message":"unexpected object"}', 200);
      });
      final malformed = await UpdateCheckerService.fetchSupabaseVersionPolicy(httpClient: malformedClient);
      expect(malformed, isNull);

      // Server 500 must return null cleanly
      final errClient = MockClient((_) async {
        return http.Response('Internal Server Error', 500);
      });
      final serverErr = await UpdateCheckerService.fetchSupabaseVersionPolicy(httpClient: errClient);
      expect(serverErr, isNull);
    });

    testWidgets('checkForUpdates closes loading spinner on network error & renders Dark/Light update dialog cleanly', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await ServerConfigService.instance.connectServer(
        url: '',
        anonKey: '',
        branchId: 'MAIN_STORE',
        enableMode: false,
        silent: true,
      );
      ServerConfigService.instance.stopWatchdog();

      late BuildContext capturedCtx;
      final themeModeNotifier = ValueNotifier<ThemeMode>(ThemeMode.dark);
      addTearDown(themeModeNotifier.dispose);

      await tester.pumpWidget(
        ValueListenableBuilder<ThemeMode>(
          valueListenable: themeModeNotifier,
          builder: (context, mode, _) => MaterialApp(
            themeMode: mode,
            theme: ThemeData.light(useMaterial3: true),
            darkTheme: ThemeData.dark(useMaterial3: true),
            home: Scaffold(
              body: Builder(
                builder: (ctx) {
                  capturedCtx = ctx;
                  return const Center(child: Text('Host Screen'));
                },
              ),
            ),
          ),
        ),
      );

      // 1. Network exception during checkForUpdates must pop spinner dialog before showing Connection Error dialog
      final failingClient = MockClient((_) async {
        throw const SocketException('Simulated DNS failure');
      });

      unawaited(UpdateCheckerService.checkForUpdates(
        capturedCtx,
        silent: false,
        repoPath: 'jiyadpn0/pharmacy_app',
        httpClient: failingClient,
      ));
      await tester.pumpAndSettle();

      expect(find.text('Connection Error'), findsOneWidget);
      expect(find.textContaining('Checking for Updates'), findsNothing,
          reason: 'Loading spinner dialog must be popped cleanly on error');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Connection Error'), findsNothing);
      expect(find.text('Host Screen'), findsOneWidget);

      // 2. GitHub 403 rate-limit + Supabase cloudPolicy fallback in Dark Mode
      await ServerConfigService.instance.connectServer(
        url: 'https://example.supabase.co',
        anonKey: 'test-key',
        branchId: 'PART6_SANDBOX',
        enableMode: false,
        silent: true,
      );
      ServerConfigService.instance.stopWatchdog();
      final fallbackClient = MockClient((req) async {
        if (req.url.host == 'example.supabase.co') {
          return http.Response(
            jsonEncode([
              {
                'version': '4.8.0',
                'min_supported_version': '4.6.1',
                'release_name': 'Dark Mode & Scale Update',
                'release_notes': 'All systems verified for production.',
                'download_url': 'https://example.com/PharmacyERP_v4.8.0_Portable.zip',
                'is_mandatory': false,
              }
            ]),
            200,
          );
        }
        return http.Response('Rate limit exceeded', 403);
      });

      unawaited(UpdateCheckerService.checkForUpdates(
        capturedCtx,
        silent: false,
        repoPath: 'jiyadpn0/pharmacy_app',
        httpClient: fallbackClient,
      ));
      await tester.pumpAndSettle();

      expect(find.text('New Update Available!'), findsOneWidget);
      expect(find.text('Latest: v4.8.0'), findsOneWidget);
      expect(find.text('All systems verified for production.'), findsOneWidget);
      expect(find.text('UPDATE DIRECTLY IN APP'), findsOneWidget);
      expect(AppNotificationService.instance.notifications.any((n) => n.title == 'Software Update Available'), isTrue);

      // Verify contrast color helper in dark & light mode
      expect(AppColors.mode(true).primaryText, equals(const Color(0xFFFFFFFF)));
      expect(AppColors.mode(false).primaryText, equals(Colors.black));

      // Switch to light mode while dialog is open to confirm dynamic theme rebuild without exceptions
      themeModeNotifier.value = ThemeMode.light;
      await tester.pumpAndSettle();
      expect(find.text('New Update Available!'), findsOneWidget);

      await tester.tap(find.text('LATER'));
      await tester.pumpAndSettle();
      expect(find.text('New Update Available!'), findsNothing);
    });

    testWidgets('performDirectInAppUpdate resolves relative redirects, rejects archive missing binaries, and disposes notifiers cleanly', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final updateScratchDir = Directory(p.join(tempRootDir.path, 'update_dl_test'));
      late List<int> invalidZipBytes;

      await tester.runAsync(() async {
        await updateScratchDir.create(recursive: true);
        final dummyContentDir = Directory(p.join(updateScratchDir.path, 'src'));
        await dummyContentDir.create(recursive: true);
        await File(p.join(dummyContentDir.path, 'readme.txt')).writeAsString('No exe binary here');

        final invalidZipPath = p.join(updateScratchDir.path, 'invalid_update.zip');
        final psRes = await Process.run('powershell', [
          '-NoProfile',
          '-Command',
          'Compress-Archive -Path "${dummyContentDir.path}\\*" -DestinationPath "$invalidZipPath" -Force',
        ]);
        expect(psRes.exitCode, equals(0), reason: 'Failed to create test ZIP: ${psRes.stderr}');
        invalidZipBytes = await File(invalidZipPath).readAsBytes();
      });

      late BuildContext capturedCtx;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                capturedCtx = ctx;
                return const Text('Updater Host');
              },
            ),
          ),
        ),
      );

      final mockDownloadClient = MockClient.streaming((request, bodyStream) async {
        if (request.url.path == '/releases/latest.zip') {
          return http.StreamedResponse(
            const Stream<List<int>>.empty(),
            302,
            headers: {'location': '/cdn/actual_archive.zip'},
          );
        }
        if (request.url.path == '/cdn/actual_archive.zip') {
          return http.StreamedResponse(
            Stream.value(invalidZipBytes),
            200,
            contentLength: invalidZipBytes.length,
          );
        }
        return http.StreamedResponse(const Stream<List<int>>.empty(), 404);
      });

      late Future<void> updateFuture;
      await tester.runAsync(() async {
        updateFuture = UpdateCheckerService.performDirectInAppUpdate(
          capturedCtx,
          'https://updates.example.com/releases/latest.zip',
          'v4.9.0',
          httpClient: mockDownloadClient,
          tempDirOverride: updateScratchDir,
          skipTrustChecks: true,
        );
      });

      await tester.pump();
      await tester.runAsync(() => updateFuture);
      await tester.pumpAndSettle();

      expect(find.text('Direct Update Failed'), findsOneWidget);
      expect(find.textContaining('missing pharmacy_app.exe and flutter_windows.dll'), findsOneWidget);

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Direct Update Failed'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    test('50,000+ product catalog & 2,000+ invoice scale benchmark (FTS5 search, provider load, GST reports & dispose)', () async {
      final db = await DbHelper.instance.database;

      // 1. Seed 50,000 products + 3,000 batches + 2,000 sales invoices (4,000 items) in batched WAL transactions
      const int totalProducts = 50000;
      const int totalBatches = 3000;
      const int totalInvoices = 2000;

      // Drop FTS triggers during bulk load, then restore via canonical DbHelper.instance.ensureFtsSearch(db)
      await db.execute('DROP TRIGGER IF EXISTS ai_product_master_fts;');
      await db.execute('DROP TRIGGER IF EXISTS au_product_master_fts;');
      await db.execute('DROP TRIGGER IF EXISTS ad_product_master_fts;');

      final seedSw = Stopwatch()..start();
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (int i = 0; i < totalProducts; i++) {
          final id = 'P${i.toString().padLeft(6, '0')}';
          final active = i < 2500 ? 1 : 0;
          final name = i == 49999
              ? 'Paracetamol Ultra Rare 650mg'
              : 'PharmaMed ${i % 200 == 0 ? 'Paracetamol' : 'Formulation'} $i';
          batch.insert('product_master', {
            'id': id,
            'name': name,
            'generic_name': i % 200 == 0 ? 'Paracetamol IP 650mg' : 'Composition-$i',
            'barcode': '890${i.toString().padLeft(10, '0')}',
            'sku': 'SKU-${i.toString().padLeft(6, '0')}',
            'hsn_code': i % 2 == 0 ? '3004' : '3003',
            'rack_id': 'R-${i % 50}',
            'gst_percent': i % 2 == 0 ? 12.0 : 5.0,
            'packing': 10,
            'mrp': 100.0 + (i % 50),
            'purchase_rate': 70.0,
            'sale_rate': 95.0,
            'is_active': active,
          });
        }
        await batch.commit(noResult: true);
      });

      // Restore canonical FTS5 table + triggers + 50,000-row FTS backfill
      await DbHelper.instance.ensureFtsSearch(db);

      await db.transaction((txn) async {
        final batch = txn.batch();
        for (int i = 0; i < totalBatches; i++) {
          final pid = 'P${i.toString().padLeft(6, '0')}';
          batch.insert('stock_batches', {
            'product_id': pid,
            'batch_number': 'B-$i',
            'expiry_date': '2028-12',
            'current_stock': 25,
            'current_quantity': 25,
            'purchase_rate': 70.0,
            'landing_cost': 70.0,
            'mrp': 100.0,
            'sale_rate': 95.0,
            'gst_percent': 12.0,
            'financial_year': '2026-27',
            'branch_id': 'MAIN_STORE',
          });
        }
        await batch.commit(noResult: true);
      });

      final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (int inv = 1; inv <= totalInvoices; inv++) {
          final entryNo = 'INV-${inv.toString().padLeft(5, '0')}';
          batch.insert('sales_invoices', {
            'entry_no': entryNo,
            'invoice_no': entryNo,
            'date': '${today}T10:00:00.000',
            'invoice_date': '${today}T10:00:00.000',
            'customer_acc': 'Cash',
            'patient': 'Walk-in',
            'sub_total': 200.0,
            'grand_total': 224.0,
            'financial_year': '2026-27',
            'branch_id': 'MAIN_STORE',
            'is_deleted': 0,
            'is_paid': 1,
          });
          for (int line = 0; line < 2; line++) {
            final pid = 'P${((inv + line) % 500).toString().padLeft(6, '0')}';
            batch.insert('sales_items', {
              'invoice_no': entryNo,
              'product_id': pid,
              'product_name': 'PharmaMed Paracetamol',
              'batch_number': 'B-1',
              'qty': 1,
              'total': 112.0,
              'gst_percent': 12.0,
              'gst_amt': 12.0,
              'cgst_amt': 6.0,
              'sgst_amt': 6.0,
              'igst_amt': 0.0,
              'extra': line == 0 ? '3004' : '3003',
            });
          }
        }
        await batch.commit(noResult: true);
      });
      seedSw.stop();

      // Verify all 50,000 products indexed in FTS5 including sku column
      final ftsCount = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM product_search_fts')) ?? 0;
      expect(ftsCount, equals(totalProducts));

      // Verify FTS5 trigger update keeps sku intact on subsequent UPDATE
      await db.update(
        'product_master',
        {'sku': 'SKU-UPDATED-49999'},
        where: 'id = ?',
        whereArgs: ['P049999'],
      );
      final updatedSkuRows = await db.rawQuery(
        "SELECT id, sku FROM product_search_fts WHERE product_search_fts MATCH '\"SKU-UPDATED-49999\"*'",
      );
      expect(updatedSkuRows.length, equals(1));
      expect(updatedSkuRows.first['id'], equals('P049999'));

      final provider = PharmacyProvider();
      await (provider.initFutureForTest ?? Future.value());

      // 2. Benchmark PharmacyProvider.loadFromDatabase() on 50k master + 3k batches + 2k invoices
      final loadSw = Stopwatch()..start();
      await provider.loadFromDatabase(forceReloadMaster: true);
      loadSw.stop();
      expect(loadSw.elapsedMilliseconds, lessThan(3000),
          reason: 'Cold catalog+recent load took ${loadSw.elapsedMilliseconds}ms');
      // Only active items (2,500) loaded into memory; inactive 47,500 served on-demand via FTS5!
      expect(provider.productMaster.length, equals(2500));
      // Recent sales list stays bounded for responsive UI
      expect(provider.sales.length, lessThanOrEqualTo(50));

      // 3. Benchmark FTS5 SQL search latency across 50,000 products (both active & inactive items!)
      final searchSw1 = Stopwatch()..start();
      final nameResults = await provider.searchProductsSql('paracetamol', limit: 50);
      searchSw1.stop();
      expect(nameResults, isNotEmpty);
      expect(searchSw1.elapsedMilliseconds, lessThan(250),
          reason: '50k FTS5 name search took ${searchSw1.elapsedMilliseconds}ms');

      final searchSw2 = Stopwatch()..start();
      final rareResults = await provider.searchProductsSql('Ultra Rare', limit: 20);
      searchSw2.stop();
      expect(rareResults.any((p) => p.id == 'P049999'), isTrue);
      expect(searchSw2.elapsedMilliseconds, lessThan(250),
          reason: '50k FTS5 rare inactive catalog search took ${searchSw2.elapsedMilliseconds}ms');

      // 4. Benchmark GST HSN & GSTR-3B aggregation across 2,000 invoices / 4,000 items
      final now = DateTime.now();
      final gstSw = Stopwatch()..start();
      final hsnRows = await GstReportService.instance.fetchHsnSummary(now, now);
      final gstr3b = await GstReportService.instance.computeGstr3bSummary(now, now);
      gstSw.stop();

      expect(hsnRows.length, equals(2));
      expect(gstr3b.outwardTotalTax, closeTo(48000.0, 0.01));
      expect(gstr3b.outwardTaxable, closeTo(400000.0, 0.01));
      expect(gstSw.elapsedMilliseconds, lessThan(1000),
          reason: '2k-invoice GST aggregation took ${gstSw.elapsedMilliseconds}ms');

      // 5. Verify DatabaseMaintenanceService quick health check & clean disposal (no timer/listener leak)
      final health = await DatabaseMaintenanceService.instance.getHealthReport(targetDb: db);
      expect(health.isHealthy, isTrue);

      provider.dispose();
      // Calling notifyListeners after dispose must remain a safe no-op
      provider.invalidateSearchProductsCache();

      debugPrint(
        '📊 [Part 6 50k Scale Benchmark] seed=${seedSw.elapsedMilliseconds}ms | '
        'load=${loadSw.elapsedMilliseconds}ms | ftsName=${searchSw1.elapsedMilliseconds}ms | '
        'ftsRare=${searchSw2.elapsedMilliseconds}ms | gst2k=${gstSw.elapsedMilliseconds}ms',
      );
    });
  });
}
