// Some tests here are slow (UI fuzzing, sandbox flows against a local fake Supabase); allow 3 minutes
// so a busy machine does not fail them.
@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/fake_supabase_rest.dart';
import 'package:pharmacy_app/controllers/sales_controller.dart';
import 'package:pharmacy_app/database/db_helper.dart';
import 'package:pharmacy_app/providers/app_provider.dart';
import 'package:pharmacy_app/providers/gmail_account_provider.dart';
import 'package:pharmacy_app/providers/gst_provider.dart';
import 'package:pharmacy_app/providers/inventory_provider.dart';
import 'package:pharmacy_app/providers/master_data_provider.dart';
import 'package:pharmacy_app/providers/mdi_controller.dart';
import 'package:pharmacy_app/providers/pharmacy_provider.dart';
import 'package:pharmacy_app/providers/purchase_provider.dart';
import 'package:pharmacy_app/providers/sales_provider.dart';
import 'package:pharmacy_app/screens/consolidate_stock_screen.dart';
import 'package:pharmacy_app/screens/customer_ledger_screen.dart';
import 'package:pharmacy_app/screens/damage_entry_screen.dart';
import 'package:pharmacy_app/screens/damage_expiry_screen.dart';
import 'package:pharmacy_app/screens/gst_report_screen.dart';
import 'package:pharmacy_app/screens/main_shell.dart';
import 'package:pharmacy_app/screens/master/account_registration_screen.dart';
import 'package:pharmacy_app/screens/master/ledger_registration_screen.dart';
import 'package:pharmacy_app/screens/master/patient_registration_screen.dart';
import 'package:pharmacy_app/screens/master/product_registration_screen.dart';
import 'package:pharmacy_app/screens/master/staff_registration_screen.dart';
import 'package:pharmacy_app/screens/order_confirmation_screen.dart';
import 'package:pharmacy_app/screens/order_screen.dart';
import 'package:pharmacy_app/screens/payment_entry_screen.dart';
import 'package:pharmacy_app/screens/product_profile_screen.dart';
import 'package:pharmacy_app/screens/purchase_return_screen.dart';
import 'package:pharmacy_app/screens/purchase_screen.dart';
import 'package:pharmacy_app/screens/quick_adjust_dialog.dart';
import 'package:pharmacy_app/screens/reports/daily_report_screen.dart';
import 'package:pharmacy_app/screens/reports/financial_statements_screen.dart';
import 'package:pharmacy_app/screens/reports/gmail_purchase_import_screen.dart';
import 'package:pharmacy_app/screens/reports/order_book_screen.dart';
import 'package:pharmacy_app/screens/reports/product_ranking_screen.dart' hide ColumnType;
import 'package:pharmacy_app/screens/reports/purchase_history_screen.dart' hide ColumnType;
import 'package:pharmacy_app/screens/reports/sales_history_screen.dart' hide ColumnType;
import 'package:pharmacy_app/screens/reports/stock_enquiries_screen.dart';
import 'package:pharmacy_app/screens/sales_report_screen.dart' hide ColumnType;
import 'package:pharmacy_app/screens/sales_return_screen.dart';
import 'package:pharmacy_app/screens/sales_screen.dart';
import 'package:pharmacy_app/screens/server_settings_screen.dart';
import 'package:pharmacy_app/screens/settings_screen.dart';
import 'package:pharmacy_app/screens/stock_adjustment_batch_screen.dart';
import 'package:pharmacy_app/screens/supplier_ledger_screen.dart';
import 'package:pharmacy_app/services/clinical_interaction_service.dart';
import 'package:pharmacy_app/services/lan_sync_service.dart';
import 'package:pharmacy_app/services/server_config_service.dart';
import 'package:pharmacy_app/services/supabase_sync_service.dart';
import 'package:pharmacy_app/services/delta_sync_service.dart';
import 'package:pharmacy_app/services/supabase_realtime_service.dart';
import 'package:pharmacy_app/models/filter_models.dart';
import 'package:pharmacy_app/models/pharmacy_email_account.dart';
import 'package:pharmacy_app/widgets/advanced_filter_dialog.dart';
import 'package:pharmacy_app/widgets/dynamic_excel_mapping_dialog.dart';
import 'package:pharmacy_app/widgets/live_system_counts_dialog.dart';
import 'package:pharmacy_app/widgets/notification_panel_dialog.dart';
import 'package:pharmacy_app/widgets/numeric_filter_dialog.dart';
import 'package:pharmacy_app/widgets/payment_received_dialog.dart';
import 'package:pharmacy_app/widgets/purchase_rule_config_dialog.dart';
import 'package:pharmacy_app/widgets/sales/clinical_interaction_dialog.dart';
import 'package:pharmacy_app/widgets/sales/dynamic_upi_qr_dialog.dart';
import 'package:pharmacy_app/widgets/schedule_h1_compliance_dialog.dart';
import 'package:pharmacy_app/widgets/server_discrepancy_dialog.dart';
import 'package:pharmacy_app/widgets/smart_searchable_dropdown.dart';
import 'package:pharmacy_app/widgets/split_order_drawer.dart';
import 'package:pharmacy_app/widgets/table_dropdown_cell.dart';
import 'package:pharmacy_app/widgets/text_filter_dialog.dart';

// Set to the local fake server's address by the test that needs it (no internet, no real project).
String _part3SupabaseUrl = 'http://127.0.0.1:1';
const String _part3SupabaseKey = 'sb_publishable_wKR8f4Vlcd5R3o4QCCuA1w_ZsXlVLsS';
const String _blankSandboxBranch = 'PART3_BLANK_SANDBOX';
const String _sandboxTerminal = 'POS-03';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDocDir;
  late PharmacyProvider sharedPharmacy;
  HttpOverrides? originalHttpOverrides;

  setUpAll(() async {
    originalHttpOverrides = HttpOverrides.current;
    GoogleFonts.config.allowRuntimeFetching = false;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDocDir = Directory.systemTemp.createTempSync('pharma_part3_fuzz_');

    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (call) async => tempDocDir.path);

    const filePickerChannel = MethodChannel('miguelruivo.flutter.plugins.filepicker');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(filePickerChannel, (call) async => null);

    SharedPreferences.setMockInitialValues({
      'first_run_setup_v1_completed': true,
      'first_run_setup_v1_completed_MAIN_STORE': true,
      'first_run_setup_v1_completed_PART3_BLANK_SANDBOX': true,
      'server_mode_enabled': false,
      'lan_sync_enabled': false,
      'auto_sync_enabled': false,
      'supabase_server_url': '',
      'supabase_anon_key': '',
      'store_branch_id': _blankSandboxBranch,
      'terminal_id': _sandboxTerminal,
      'app_sync_mode': 0,
    });

    await DbHelper.instance.database;
    await ServerConfigService.instance.init();
    await ServerConfigService.instance.connectServer(
      url: '',
      anonKey: '',
      branchId: _blankSandboxBranch,
      enableMode: false,
      silent: true,
    );
    sharedPharmacy = PharmacyProvider();
    await sharedPharmacy.initFutureForTest;
    await Future.delayed(const Duration(milliseconds: 500));
  });

  tearDownAll(() async {
    HttpOverrides.global = originalHttpOverrides;
    sharedPharmacy.dispose();
    await DbHelper.instance.closeDatabase();
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, null);
    const filePickerChannel = MethodChannel('miguelruivo.flutter.plugins.filepicker');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(filePickerChannel, null);
    if (tempDocDir.existsSync()) {
      try {
        tempDocDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  Widget buildHarness({
    required Widget child,
    bool isDark = false,
  }) {
    final appProvider = AppProvider();
    appProvider.setDarkMode(isDark);
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppProvider>.value(value: appProvider),
        ChangeNotifierProvider<PharmacyProvider>.value(value: sharedPharmacy),
        ChangeNotifierProvider<MasterDataProvider>(create: (_) => MasterDataProvider()),
        ChangeNotifierProvider<InventoryProvider>(create: (_) => InventoryProvider()),
        ChangeNotifierProvider<MdiController>(create: (_) => MdiController()),
        ChangeNotifierProvider<SalesController>(create: (_) => SalesController()),
        ChangeNotifierProvider<GmailAccountProvider>(create: (_) => GmailAccountProvider()),
        ChangeNotifierProvider<GstProvider>(create: (_) => GstProvider()),
        ChangeNotifierProvider<SalesProvider>(create: (_) => SalesProvider()),
        ChangeNotifierProvider<PurchaseProvider>(create: (_) => PurchaseProvider()),
        ChangeNotifierProvider<SupabaseSyncService>.value(value: SupabaseSyncService.instance),
        ChangeNotifierProvider<ServerConfigService>.value(value: ServerConfigService.instance),
      ],
      child: MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
        home: Scaffold(body: child),
      ),
    );
  }

  Future<void> fuzzInteractiveWidget(
    WidgetTester tester, {
    required Widget screen,
    required String label,
    bool isDark = false,
    Size viewport = const Size(1600, 1000),
    Future<void> Function()? customFuzz,
  }) async {
    final List<String> capturedErrors = [];
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      final full = details.toString().split('\n').take(16).join('\n');
      capturedErrors.add(full);
    };

    try {
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1.0;

      await tester.pumpWidget(buildHarness(child: screen, isDark: isDark));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 350)));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump(const Duration(milliseconds: 150));

      // 1. Switch every TabBar tab if present
      final tabBars = find.byType(TabBar);
      final tabBarCount = tester.widgetList<TabBar>(tabBars).length;
      for (int tb = 0; tb < tabBarCount; tb++) {
        final tabFinder = find.descendant(of: tabBars.at(tb), matching: find.byType(Tab));
        final tCount = tester.widgetList<Tab>(tabFinder).length;
        for (int t = 0; t < tCount; t++) {
          await tester.tap(tabFinder.at(t), warnIfMissed: false);
          await tester.pump(const Duration(milliseconds: 120));
        }
        // Rapidly jump back to first tab to test controller churn
        if (tCount > 1) {
          await tester.tap(tabFinder.first, warnIfMissed: false);
          await tester.pump(const Duration(milliseconds: 80));
        }
      }

      // 2. Toggle up to 4 DropdownButtons safely
      final dropdowns = find.byType(DropdownButton<String>);
      final ddCount = tester.widgetList(dropdowns).length;
      for (int i = 0; i < ddCount && i < 3; i++) {
        await tester.tap(dropdowns.at(i), warnIfMissed: false);
        await tester.pump(const Duration(milliseconds: 120));
        final menuItems = find.byType(DropdownMenuItem<String>);
        if (tester.widgetList(menuItems).length > 1) {
          await tester.tap(menuItems.last, warnIfMissed: false);
          await tester.pump(const Duration(milliseconds: 120));
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump(const Duration(milliseconds: 80));
        }
      }

      // 3. Fuzz custom scenario if provided
      if (customFuzz != null) {
        await customFuzz();
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 200)));
        await tester.pump(const Duration(milliseconds: 150));
      }

      // 4. Send Escape to dismiss any open overlays/popups
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 100));

      // 5. Unmount cleanly inside harness to catch dispose/mounted leaks
      await tester.pumpWidget(buildHarness(child: const SizedBox.shrink(), isDark: isDark));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 250)));
      await tester.pump(const Duration(seconds: 11));
    } finally {
      LanSyncService.instance.stopLanListener();
      FlutterError.onError = previousOnError;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    }

    expect(
      capturedErrors,
      isEmpty,
      reason: 'Uncaught UI/Render/State errors on [$label]:\n${capturedErrors.join('\n---\n')}',
    );
  }

  group('Part 3 - Interactive UI, Keyboard Shortcut & Edge-Input Fuzzing', () {
    testWidgets(
      '1. Server Settings & Live Supabase Sandbox (megmcfgqaosmqzvlirbt + blank branch PART3_BLANK_SANDBOX)',
      (WidgetTester tester) async {
        final savedHttpOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final fakeSupabase = (await tester.runAsync(() => FakeSupabaseRest.start()))!;
        _part3SupabaseUrl = fakeSupabase.url;
        final int uniqueInv = 980000000 + (DateTime.now().millisecondsSinceEpoch % 9999999);
        final headers = {
          'apikey': _part3SupabaseKey,
          'Authorization': 'Bearer $_part3SupabaseKey',
          'Content-Type': 'application/json',
          'Prefer': 'return=representation',
        };

        try {
          await fuzzInteractiveWidget(
            tester,
            label: 'ServerSettingsScreen Live Sandbox',
            screen: const ServerSettingsScreen(),
            customFuzz: () async {
              // Ensure Hybrid Cloud mode is selected (enables Supabase Cloud Sync + URL/Key fields)
              final hybridSeg = find.text('Hybrid Cloud');
              if (hybridSeg.evaluate().isNotEmpty) {
                await tester.tap(hybridSeg.first, warnIfMissed: false);
                await tester.pump(const Duration(milliseconds: 120));
              }

              // Scroll to SUPABASE SERVER DETAILS section so ListView builds all 4 TextFields
              final scrollable = find.byType(Scrollable).first;
              await tester.scrollUntilVisible(
                find.text('SUPABASE SERVER DETAILS'),
                300,
                scrollable: scrollable,
              );
              await tester.pump(const Duration(milliseconds: 150));

              final fields = find.byType(TextField);
              expect(tester.widgetList(fields).length, greaterThanOrEqualTo(4));
              await tester.scrollUntilVisible(fields.at(0), 250, scrollable: scrollable);
              await tester.enterText(fields.at(0), _part3SupabaseUrl);
              await tester.enterText(fields.at(1), _part3SupabaseKey);
              await tester.scrollUntilVisible(fields.at(2), 150, scrollable: scrollable);
              await tester.enterText(fields.at(2), _blankSandboxBranch);
              await tester.scrollUntilVisible(fields.at(3), 150, scrollable: scrollable);
              await tester.enterText(fields.at(3), _sandboxTerminal);
              await tester.pump(const Duration(milliseconds: 100));

              // Toggle show/hide API key icon if visible
              final eyeBtn = find.byIcon(Icons.visibility_rounded);
              if (eyeBtn.evaluate().isNotEmpty) {
                await tester.tap(eyeBtn.first, warnIfMissed: false);
                await tester.pump(const Duration(milliseconds: 80));
              }

              // Click "Test Connection Ping" against real Supabase server
              final pingBtn = find.text('Test Connection Ping');
              await tester.scrollUntilVisible(pingBtn, 200, scrollable: scrollable);
              await tester.pump(const Duration(milliseconds: 150));
              await tester.tap(pingBtn);
              for (int w = 0; w < 25; w++) {
                await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
                await tester.pump(const Duration(milliseconds: 300));
                if (find.textContaining('Connection Successful!').evaluate().isNotEmpty) break;
              }
              expect(find.textContaining('Connection Successful!'), findsOneWidget);

              // Click "SAVE & CONNECT TO SERVER"
              final saveBtn = find.text('SAVE & CONNECT TO SERVER');
              await tester.scrollUntilVisible(saveBtn, 200, scrollable: scrollable);
              await tester.pump(const Duration(milliseconds: 150));
              await tester.tap(saveBtn);
              for (int w = 0; w < 25; w++) {
                await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
                await tester.pump(const Duration(milliseconds: 300));
                if (ServerConfigService.instance.isConnected &&
                    ServerConfigService.instance.storeBranchId == _blankSandboxBranch &&
                    ServerConfigService.instance.terminalId == _sandboxTerminal) {
                  break;
                }
              }

              expect(ServerConfigService.instance.isConnected, isTrue);
              expect(ServerConfigService.instance.storeBranchId, _blankSandboxBranch);
              expect(ServerConfigService.instance.terminalId, _sandboxTerminal);

              // Fuzz invalid URL & empty API key pings -> must fail gracefully without exception
              await tester.scrollUntilVisible(find.text('SUPABASE SERVER DETAILS'), -250, scrollable: scrollable);
              await tester.enterText(find.byType(TextField).at(0), 'not a valid url');
              await tester.enterText(find.byType(TextField).at(1), '');
              await tester.scrollUntilVisible(pingBtn, 250, scrollable: scrollable);
              await tester.tap(pingBtn);
              await tester.pump(const Duration(milliseconds: 150));

              // Restore valid sandbox settings
              await tester.scrollUntilVisible(find.text('SUPABASE SERVER DETAILS'), -250, scrollable: scrollable);
              await tester.enterText(find.byType(TextField).at(0), _part3SupabaseUrl);
              await tester.enterText(find.byType(TextField).at(1), _part3SupabaseKey);
              await tester.pump(const Duration(milliseconds: 100));
            },
          );

          // Edit-on-Server verification in BLANK sandbox branch (never touches MAIN_STORE!)
          await tester.runAsync(() async {
            final insertRes = await http.post(
              Uri.parse('$_part3SupabaseUrl/rest/v1/sales_invoices'),
              headers: headers,
              body: jsonEncode({
                'invoice_no': uniqueInv,
                'entry_no': uniqueInv,
                'financial_year': '2026-27',
                'date': DateTime.now().toIso8601String(),
                'customer_name': 'Part3 Sandbox Initial',
                'branch_id': _blankSandboxBranch,
                'terminal_id': _sandboxTerminal,
                'grand_total': 100.0,
                'sub_total': 100.0,
                'payment_mode': 'CASH',
                'is_deleted': 0,
              }),
            );
            expect(insertRes.statusCode, 201, reason: 'Insert into blank sandbox failed: ${insertRes.body}');

            final editRes = await http.patch(
              Uri.parse('$_part3SupabaseUrl/rest/v1/sales_invoices?invoice_no=eq.$uniqueInv&branch_id=eq.$_blankSandboxBranch'),
              headers: headers,
              body: jsonEncode({
                'customer_name': 'Part3 Sandbox Edited',
                'grand_total': 245.50,
                'sub_total': 245.50,
              }),
            );
            expect(editRes.statusCode, inInclusiveRange(200, 204));

            final getRes = await http.get(
              Uri.parse('$_part3SupabaseUrl/rest/v1/sales_invoices?invoice_no=eq.$uniqueInv&branch_id=eq.$_blankSandboxBranch'),
              headers: headers,
            );
            expect(getRes.statusCode, 200);
            final rows = jsonDecode(getRes.body) as List;
            expect(rows.length, 1);
            expect(rows.first['customer_name'], 'Part3 Sandbox Edited');
            expect((rows.first['grand_total'] as num).toDouble(), closeTo(245.50, 0.01));
          });

          // Verify LiveSystemCountsDialog & ServerDiscrepancyDialog connected to blank sandbox
          await fuzzInteractiveWidget(
            tester,
            label: 'LiveSystemCountsDialog (Live Blank Sandbox)',
            screen: const LiveSystemCountsDialog(),
            customFuzz: () async {
              await tester.runAsync(() => Future.delayed(const Duration(seconds: 2)));
              await tester.pump(const Duration(milliseconds: 200));
            },
          );

          await fuzzInteractiveWidget(
            tester,
            label: 'ServerDiscrepancyDialog (Live Blank Sandbox)',
            screen: const ServerDiscrepancyDialog(),
            customFuzz: () async {
              await tester.runAsync(() => Future.delayed(const Duration(seconds: 1)));
              await tester.pump(const Duration(milliseconds: 200));
              final filterChips = find.byType(FilterChip);
              if (filterChips.evaluate().isNotEmpty) {
                await tester.tap(filterChips.first, warnIfMissed: false);
                await tester.pump(const Duration(milliseconds: 120));
              }
            },
          );
        } finally {
          // The discrepancy dialog starts a cloud sync whose HTTP calls carry a 20 s timeout timer.
          // Wait until the fake server has been quiet for 1.5 s so no such timer is still pending
          // when the test ends (this was the cause of the intermittent "Timer is still pending").
          await tester.runAsync(() async {
            var lastCount = -1;
            var quietSince = DateTime.now();
            for (var i = 0; i < 60; i++) {
              await Future.delayed(const Duration(milliseconds: 250));
              final n = fakeSupabase.requestLog.length;
              if (n != lastCount) {
                lastCount = n;
                quietSince = DateTime.now();
              } else if (DateTime.now().difference(quietSince) > const Duration(milliseconds: 1500)) {
                break;
              }
            }
          });
          await tester.pump(const Duration(milliseconds: 200));
          // Clean up blank sandbox test row and return to offline mode for deterministic widget fuzzing
          await tester.runAsync(() async {
            try {
              await http.delete(
                Uri.parse('$_part3SupabaseUrl/rest/v1/sales_invoices?invoice_no=eq.$uniqueInv&branch_id=eq.$_blankSandboxBranch'),
                headers: headers,
              );
            } catch (_) {}
          });
          await ServerConfigService.instance.connectServer(
            url: '',
            anonKey: '',
            branchId: _blankSandboxBranch,
            enableMode: false,
            silent: true,
          );
          SupabaseSyncService.instance.stopRealtimeListeners();
          ServerConfigService.instance.resetHttpClient();
          await tester.pump(const Duration(seconds: 25));
          // A sync that was already running can re-arm its next-run timer (90-120 s) after the
          // pump above; let it finish, then cancel the timers so none is left pending at test end.
          await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 500)));
          DeltaSyncService.instance.stopPeriodicSync();
          SupabaseRealtimeService.instance.disposeAll();
          await tester.runAsync(() => fakeSupabase.close());
          HttpOverrides.global = savedHttpOverrides;
        }
      },
    );

    testWidgets(
      '2. MainShell Tabs, MDI Windows & All F1-F12 Keyboard Shortcuts',
      (WidgetTester tester) async {
        await fuzzInteractiveWidget(
          tester,
          label: 'MainShell Interactive + F1-F12',
          screen: const MainShell(),
          customFuzz: () async {
            final keys = [
              LogicalKeyboardKey.f1,
              LogicalKeyboardKey.f2,
              LogicalKeyboardKey.f3,
              LogicalKeyboardKey.f4,
              LogicalKeyboardKey.f5,
              LogicalKeyboardKey.f6,
              LogicalKeyboardKey.f7,
              LogicalKeyboardKey.f8,
              LogicalKeyboardKey.f9,
              LogicalKeyboardKey.f10,
              LogicalKeyboardKey.f11,
              LogicalKeyboardKey.f12,
              LogicalKeyboardKey.escape,
            ];
            for (final k in keys) {
              await tester.sendKeyEvent(k);
              await tester.pump(const Duration(milliseconds: 80));
            }
          },
        );
      },
    );

    testWidgets(
      '3. Sales, Purchase, Sales Return & Purchase Return Interactive + Edge-Input Fuzzing',
      (WidgetTester tester) async {
        final screens = <(String, Widget)>[
          ('SalesScreen', const SalesScreen()),
          ('LocalPurchaseScreen', const LocalPurchaseScreen()),
          ('SalesReturnScreen', const SalesReturnScreen()),
          ('PurchaseReturnScreen', const PurchaseReturnScreen()),
        ];

        for (final entry in screens) {
          await fuzzInteractiveWidget(
            tester,
            label: '${entry.$1} Interactive Fuzz',
            screen: entry.$2,
            customFuzz: () async {
              // Fuzz visible TextFields with edge inputs (empty, 0, negative, decimal, 120 chars, SQL chars)
              final tfs = find.byType(TextField);
              final count = tester.widgetList(tfs).length;
              final payloads = ['', '0', '-5', '0.001', '9999999', 'A' * 120, "'; DROP TABLE;--"];
              for (int i = 0; i < count && i < payloads.length; i++) {
                await tester.enterText(tfs.at(i), payloads[i]);
                await tester.pump(const Duration(milliseconds: 60));
              }

              // Exercise F-keys & navigation arrows + Enter + Escape
              for (final k in [
                LogicalKeyboardKey.f2,
                LogicalKeyboardKey.f4,
                LogicalKeyboardKey.arrowDown,
                LogicalKeyboardKey.arrowUp,
                LogicalKeyboardKey.escape,
              ]) {
                await tester.sendKeyEvent(k);
                await tester.pump(const Duration(milliseconds: 70));
              }

              // Click Save / Print buttons if visible on empty/edge state (must NOT throw uncaught!)
              for (final btnLabel in ['SAVE', 'Save', 'PRINT', 'Print']) {
                final finder = find.textContaining(btnLabel);
                if (finder.evaluate().isNotEmpty) {
                  await tester.tap(finder.first, warnIfMissed: false);
                  await tester.pump(const Duration(milliseconds: 120));
                  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
                  await tester.pump(const Duration(milliseconds: 80));
                }
              }
            },
          );
        }
      },
    );

    testWidgets(
      '4. Orders, Payments, Ledgers, Adjustments & Master Registration Interactive Fuzzing',
      (WidgetTester tester) async {
        final screens = <(String, Widget)>[
          ('OrderScreen', const OrderScreen()),
          ('OrderConfirmationScreen', const OrderConfirmationScreen()),
          ('PaymentEntryScreen', const PaymentEntryScreen()),
          ('CustomerLedgerScreen', const CustomerLedgerScreen()),
          ('SupplierLedgerScreen', const SupplierLedgerScreen()),
          ('StockAdjustmentBatchScreen', const StockAdjustmentBatchScreen()),
          ('DamageEntryScreen', const DamageEntryScreen()),
          ('DamageExpiryScreen', const DamageExpiryScreen()),
          ('QuickAdjustDialog', const QuickAdjustDialog()),
          ('ProductRegistrationScreen', const ProductRegistrationScreen()),
          ('PatientRegistrationScreen', const PatientRegistrationScreen()),
          ('StaffRegistrationScreen', const StaffRegistrationScreen()),
          ('LedgerRegistrationScreen', const LedgerRegistrationScreen()),
          ('AccountRegistrationScreen', const AccountRegistrationScreen()),
          ('ProductProfileScreen', const ProductProfileScreen()),
          ('ConsolidateStockScreen', const ConsolidateStockScreen()),
          ('FinancialStatementsScreen', const FinancialStatementsScreen()),
          ('SettingsScreen', const SettingsScreen()),
        ];

        for (final entry in screens) {
          await fuzzInteractiveWidget(
            tester,
            label: '${entry.$1} Interactive Fuzz',
            screen: entry.$2,
            customFuzz: () async {
              final tfs = find.byType(TextField);
              final tfCount = tester.widgetList(tfs).length;
              if (tfCount > 0) {
                await tester.enterText(tfs.first, '-99.5');
                await tester.pump(const Duration(milliseconds: 60));
                if (tfCount > 1) {
                  await tester.enterText(tfs.at(1), '0');
                  await tester.pump(const Duration(milliseconds: 60));
                }
                if (tfCount > 2) {
                  await tester.enterText(tfs.at(2), 'EdgeFuzz_${'X' * 110}');
                  await tester.pump(const Duration(milliseconds: 60));
                }
              }
              // Try tapping checkboxes/switches safely
              final cbs = find.byType(Checkbox);
              if (cbs.evaluate().isNotEmpty) {
                await tester.tap(cbs.first, warnIfMissed: false);
                await tester.pump(const Duration(milliseconds: 60));
              }
            },
          );
        }
      },
    );

    testWidgets(
      '5. Reports, Filter Dialogs, Mapping, Split Order, Payment & Dropdown Controls Fuzzing',
      (WidgetTester tester) async {
        final screens = <(String, Widget)>[
          ('SpecialOrdersScreen', const SpecialOrdersScreen()),
          ('ProductRankingScreen', const ProductRankingScreen()),
          ('SalesReportScreen', const SalesReportScreen()),
          ('DailyReportScreen', const DailyReportScreen()),
          ('GstReportScreen', const GstReportScreen()),
          ('PurchaseHistoryScreen', const PurchaseHistoryScreen(productName: 'PARACETAMOL 500MG')),
          ('SalesHistoryScreen', const SalesHistoryScreen(productName: 'PARACETAMOL 500MG')),
          ('StockEnquiriesScreen', const StockEnquiriesScreen()),
          (
            'GmailPurchaseImportScreen',
            GmailPurchaseImportScreen(
              profiles: [PharmacyProfile(id: 'part3_prof', name: 'Part 3 Test Store')],
            ),
          ),
          ('NotificationPanelDialog', const NotificationPanelDialog()),
          ('ValidationRuleManagerWidget', const ValidationRuleManagerWidget(isModal: true)),
          ('TextFilterDialog', const TextFilterDialog(columnName: 'Product', uniqueValues: ['PARA 500', 'AMOX 250', ''])),
          ('NumericFilterDialog', const NumericFilterDialog(columnName: 'MRP', minValue: 0, maxValue: 5000, uniqueValues: ['10', '50', '100'])),
          ('AdvancedFilterDialog', const AdvancedFilterDialog(columnName: 'Rate', columnType: ColumnType.number, uniqueColumnValues: ['10', '20'])),
          ('SplitOrderDrawer', const Stack(children: [SplitOrderDrawer()])),
          ('PaymentReceivedDialog (Customer)', const PaymentReceivedDialog(initialTarget: AccountTarget.customer, initialName: 'Walk-in Patient')),
          ('PaymentReceivedDialog (Wholesaler)', const PaymentReceivedDialog(initialTarget: AccountTarget.wholesaler, initialName: 'MedLife Pharma')),
          (
            'DynamicExcelMappingDialog',
            DynamicExcelMappingDialog(
              excelHeaders: const ['Item', 'Batch', 'Exp', 'Qty', 'Free', 'Rate', 'MRP', 'GST'],
              filePath: 'test_bill.csv',
              provider: sharedPharmacy,
              onImportComplete: (_) {},
            ),
          ),
          (
            'DynamicUpiQrDialog (Edge 0.01)',
            const DynamicUpiQrDialog(
              billAmount: 0.01,
              invoiceNo: 'INV-PART3-1',
              upiVpa: 'pharmacy@upi',
              payeeName: 'Sahakar Pharmacy',
            ),
          ),
          (
            'ClinicalInteractionDialog',
            ClinicalInteractionDialog(
              warnings: [
                ClinicalInteractionWarning(
                  severity: InteractionSeverity.severe,
                  title: 'Test Interaction',
                  clinicalImpact: 'Avoid combining drugs A and B',
                  recommendation: 'Consult physician before dispensing',
                  drugA: 'Drug A',
                  drugB: 'Drug B',
                  genericA: 'Gen A',
                  genericB: 'Gen B',
                ),
              ],
            ),
          ),
          (
            'ScheduleH1ComplianceDialog',
            const ScheduleH1ComplianceDialog(
              initialDoctorName: 'Dr. Mehta',
              initialPatientName: 'Test Patient',
              restrictedItemNames: ['Alprazolam 0.5mg'],
            ),
          ),
          (
            'SmartSearchableDropdown',
            SmartSearchableDropdown(
              options: const ['CASH', 'UPI', 'CARD', 'CREDIT'],
              initialValue: 'CASH',
              onSelected: (_) {},
            ),
          ),
          (
            'TableDropdownCell',
            _TableDropdownCellHost(),
          ),
        ];

        for (final entry in screens) {
          await fuzzInteractiveWidget(
            tester,
            label: '${entry.$1} Dark+Edge Fuzz',
            screen: entry.$2,
            isDark: entry.$1.contains('Filter') || entry.$1.contains('Qr') || entry.$1.contains('Clinical'),
            customFuzz: () async {
              final tfs = find.byType(TextField);
              if (tfs.evaluate().isNotEmpty) {
                await tester.enterText(tfs.first, 'invalid_num_and_long_${'Z' * 90}');
                await tester.pump(const Duration(milliseconds: 80));
              }
              await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
              await tester.pump(const Duration(milliseconds: 60));
              await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
              await tester.pump(const Duration(milliseconds: 60));
            },
          );
        }
      },
    );
  });
}

class _TableDropdownCellHost extends StatefulWidget {
  @override
  State<_TableDropdownCellHost> createState() => _TableDropdownCellHostState();
}

class _TableDropdownCellHostState extends State<_TableDropdownCellHost> {
  final TextEditingController _ctrl = TextEditingController(text: 'Batch-1');
  final FocusNode _focus = FocusNode();

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 240,
      child: TableDropdownCell(
        controller: _ctrl,
        focusNode: _focus,
        onDropdownTrigger: () {},
      ),
    );
  }
}
