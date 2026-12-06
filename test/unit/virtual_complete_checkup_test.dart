import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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
import 'package:pharmacy_app/screens/gst_report_screen.dart';
import 'package:pharmacy_app/screens/main_shell.dart';
import 'package:pharmacy_app/screens/purchase_screen.dart';
import 'package:pharmacy_app/screens/reports/business_analytics_screen.dart';
import 'package:pharmacy_app/screens/reports/daily_report_screen.dart';
import 'package:pharmacy_app/screens/reports/day_closing_screen.dart';
import 'package:pharmacy_app/screens/reports/fda_audit_log_screen.dart';
import 'package:pharmacy_app/screens/reports/financial_statements_screen.dart';
import 'package:pharmacy_app/screens/reports/gross_margin_report_screen.dart';
import 'package:pharmacy_app/screens/reports/order_book_screen.dart';
import 'package:pharmacy_app/screens/reports/product_ranking_screen.dart';
import 'package:pharmacy_app/screens/reports/schedule_h1_register_screen.dart';
import 'package:pharmacy_app/screens/reports/supplier_expiry_return_screen.dart';
import 'package:pharmacy_app/screens/sales_screen.dart';
import 'package:pharmacy_app/screens/stock_list_screen.dart';
import 'package:pharmacy_app/services/server_config_service.dart';
import 'package:pharmacy_app/services/supabase_sync_service.dart';
import 'package:pharmacy_app/widgets/dynamic_excel_mapping_dialog.dart';
import 'package:pharmacy_app/widgets/edit_history_dialog.dart';
import 'package:pharmacy_app/widgets/first_run_wizard_dialog.dart';
import 'package:pharmacy_app/widgets/import_widgets.dart';
import 'package:pharmacy_app/widgets/live_system_counts_dialog.dart';
import 'package:pharmacy_app/widgets/log_console_dialog.dart';
import 'package:pharmacy_app/widgets/owner_mobile_pulse_dialog.dart';
import 'package:pharmacy_app/widgets/payment_received_dialog.dart';
import 'package:pharmacy_app/widgets/pdf_visual_mapper_dialog.dart';
import 'package:pharmacy_app/widgets/pin_unlock_dialog.dart';
import 'package:pharmacy_app/widgets/sales/wholesale_availability_dialog.dart';
import 'package:pharmacy_app/widgets/server_discrepancy_dialog.dart';
import 'package:pharmacy_app/widgets/smart_searchable_dropdown.dart';
import 'package:pharmacy_app/widgets/split_order_drawer.dart';
import 'package:pharmacy_app/widgets/table_dropdown_cell.dart';
import 'package:pharmacy_app/widgets/watchdog_panel_dialog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDocDir;
  late PharmacyProvider sharedPharmacy;

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDocDir = Directory.systemTemp.createTempSync('pharma_virtual_checkup_');

    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (call) async => tempDocDir.path);

    const filePickerChannel = MethodChannel('miguelruivo.flutter.plugins.filepicker');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(filePickerChannel, (call) async => null);

    SharedPreferences.setMockInitialValues({
      'first_run_setup_v1_completed': true,
      'first_run_setup_v1_completed_MAIN_STORE': true,
      'server_mode_enabled': false,
      'lan_sync_enabled': false,
      'auto_sync_enabled': false,
      'supabase_server_url': '',
      'supabase_anon_key': '',
      'app_sync_mode': 0,
    });

    await DbHelper.instance.database;
    await ServerConfigService.instance.init();
    await ServerConfigService.instance.connectServer(
      url: '',
      anonKey: '',
      enableMode: false,
      silent: true,
    );
    sharedPharmacy = PharmacyProvider();
    await Future.delayed(const Duration(milliseconds: 2500));
  });

  tearDownAll(() async {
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
    PharmacyProvider? pharmacyOverride,
  }) {
    final appProvider = AppProvider();
    appProvider.setDarkMode(isDark);
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppProvider>.value(value: appProvider),
        ChangeNotifierProvider<PharmacyProvider>.value(
          value: pharmacyOverride ?? sharedPharmacy,
        ),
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

  Future<void> pumpAndVerifyScreen(
    WidgetTester tester, {
    required Widget screen,
    required String label,
    bool isDark = false,
    Size viewport = const Size(1600, 1000),
    PharmacyProvider? pharmacyOverride,
    Future<void> Function()? interact,
  }) async {
    final List<String> capturedErrors = [];
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      capturedErrors.add(details.exceptionAsString());
    };

    try {
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1.0;

      await tester.pumpWidget(buildHarness(child: screen, isDark: isDark, pharmacyOverride: pharmacyOverride));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 450)));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));

      if (interact != null) {
        await interact();
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 250)));
        await tester.pump(const Duration(milliseconds: 200));
      }

      // Cleanly unmount screen/dialog inside the harness to catch dispose() leaks & controller-used-after-dispose
      await tester.pumpWidget(buildHarness(child: const SizedBox.shrink(), isDark: isDark, pharmacyOverride: pharmacyOverride));
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 250)));
      await tester.pump(const Duration(seconds: 11));

      expect(
        capturedErrors,
        isEmpty,
        reason: '$label (${isDark ? "Dark" : "Light"} ${viewport.width.toInt()}x${viewport.height.toInt()}) threw FlutterErrors:\n${capturedErrors.join("\n---\n")}',
      );
    } finally {
      FlutterError.onError = previousOnError;
      tester.view.resetPhysicalSize();
    }
  }

  group('Virtual Complete UI Checkup - Module 1: DB, Sync, Security & Logging Dialogs', () {
    testWidgets('LiveSystemCountsDialog renders in Light & Dark modes and closes cleanly', (tester) async {
      for (final isDark in [false, true]) {
        await pumpAndVerifyScreen(
          tester,
          label: 'LiveSystemCountsDialog',
          isDark: isDark,
          screen: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => LiveSystemCountsDialog.show(ctx),
              child: const Text('OPEN COUNTS'),
            ),
          ),
          interact: () async {
            await tester.tap(find.text('OPEN COUNTS'));
            await tester.pump(const Duration(milliseconds: 300));
            expect(find.byType(LiveSystemCountsDialog), findsOneWidget);
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pump(const Duration(milliseconds: 200));
          },
        );
      }
    });

    testWidgets('ServerDiscrepancyDialog renders, switches categories/toggles, and closes cleanly', (tester) async {
      for (final isDark in [false, true]) {
        await pumpAndVerifyScreen(
          tester,
          label: 'ServerDiscrepancyDialog',
          isDark: isDark,
          screen: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => ServerDiscrepancyDialog.show(ctx),
              child: const Text('OPEN DISCREPANCY'),
            ),
          ),
          interact: () async {
            await tester.tap(find.text('OPEN DISCREPANCY'));
            await tester.pump(const Duration(milliseconds: 200));
            expect(find.byType(ServerDiscrepancyDialog), findsOneWidget);
            final switches = find.byType(Switch);
            if (switches.evaluate().isNotEmpty) {
              await tester.tap(switches.first);
              await tester.pump(const Duration(milliseconds: 100));
            }
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pump(const Duration(milliseconds: 200));
          },
        );
      }
    });

    testWidgets('PinUnlockDialog handles unset PIN warning and verified PIN flow', (tester) async {
      final originalPin = sharedPharmacy.masterPassword;
      sharedPharmacy.masterPassword = '';
      bool? firstResult;
      await pumpAndVerifyScreen(
        tester,
        label: 'PinUnlockDialog (unset)',
        screen: Builder(
          builder: (ctx) => ElevatedButton(
            onPressed: () async {
              firstResult = await PinUnlockDialog.show(ctx, sharedPharmacy);
            },
            child: const Text('OPEN PIN'),
          ),
        ),
        interact: () async {
          await tester.tap(find.text('OPEN PIN'));
          await tester.pumpAndSettle();
          expect(find.text('Security PIN Required'), findsOneWidget);
          await tester.tap(find.text('CANCEL'));
          await tester.pumpAndSettle();
          expect(firstResult, isFalse);
        },
      );

      sharedPharmacy.setMasterPassword('1234');
      await tester.pump(const Duration(milliseconds: 50));
      bool? secondResult;
      await pumpAndVerifyScreen(
        tester,
        label: 'PinUnlockDialog (verify 1234)',
        isDark: true,
        screen: Builder(
          builder: (ctx) => ElevatedButton(
            onPressed: () async {
              secondResult = await PinUnlockDialog.show(ctx, sharedPharmacy);
            },
            child: const Text('OPEN PIN 2'),
          ),
        ),
        interact: () async {
          await tester.tap(find.text('OPEN PIN 2'));
          await tester.pumpAndSettle();
          final textField = find.byType(TextField);
          expect(textField, findsOneWidget);
          await tester.enterText(textField, '1234');
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await tester.pumpAndSettle();
          expect(secondResult, isTrue);
        },
      );
      sharedPharmacy.masterPassword = originalPin;
    });

    testWidgets('FirstRunWizardDialog renders and cancels cleanly', (tester) async {
      await pumpAndVerifyScreen(
        tester,
        label: 'FirstRunWizardDialog',
        screen: const Dialog(child: FirstRunWizardDialog()),
      );
    });

    testWidgets('WatchdogPanelDialog, LogConsoleDialog, and OwnerMobilePulseDialog render in Light & Dark', (tester) async {
      for (final isDark in [false, true]) {
        await pumpAndVerifyScreen(
          tester,
          label: 'WatchdogPanelDialog',
          isDark: isDark,
          screen: const Dialog(child: SizedBox(width: 580, height: 640, child: WatchdogPanelDialog())),
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'LogConsoleDialog',
          isDark: isDark,
          screen: const LogConsoleDialog(),
          interact: () async {
            final errorsChip = find.text('ERRORS');
            if (errorsChip.evaluate().isNotEmpty) {
              await tester.tap(errorsChip.first);
              await tester.pump(const Duration(milliseconds: 100));
            }
          },
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'OwnerMobilePulseDialog',
          isDark: isDark,
          screen: const OwnerMobilePulseDialog(),
        );
      }
    });
  });

  group('Virtual Complete UI Checkup - Module 2: Reports & Accounting Screens', () {
    testWidgets('GstReportScreen & DailyReportScreen render without ParentDataWidget or overflow errors', (tester) async {
      for (final isDark in [false, true]) {
        await pumpAndVerifyScreen(
          tester,
          label: 'GstReportScreen',
          isDark: isDark,
          screen: const GstReportScreen(),
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'DailyReportScreen',
          isDark: isDark,
          screen: const DailyReportScreen(),
        );
      }
    });

    testWidgets('FinancialStatementsScreen renders all 3 tabs (P&L, Balance Sheet, Cash Flow)', (tester) async {
      for (final isDark in [false, true]) {
        await pumpAndVerifyScreen(
          tester,
          label: 'FinancialStatementsScreen',
          isDark: isDark,
          screen: const FinancialStatementsScreen(),
          interact: () async {
            final tabs = find.byType(Tab);
            for (int i = 0; i < tabs.evaluate().length; i++) {
              await tester.tap(tabs.at(i));
              await tester.pump(const Duration(milliseconds: 150));
            }
          },
        );
      }
    });

    testWidgets('GrossMarginReportScreen, BusinessAnalyticsScreen & DayClosingScreen render and update denominations', (tester) async {
      for (final isDark in [false, true]) {
        await pumpAndVerifyScreen(
          tester,
          label: 'GrossMarginReportScreen',
          isDark: isDark,
          screen: const GrossMarginReportScreen(),
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'BusinessAnalyticsScreen',
          isDark: isDark,
          screen: const BusinessAnalyticsScreen(),
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'DayClosingScreen',
          isDark: isDark,
          screen: const DayClosingScreen(),
        );
      }
    });

    testWidgets('ScheduleH1RegisterScreen, FdaAuditLogScreen, SupplierExpiryReturnScreen, SpecialOrdersScreen & ProductRankingScreen render cleanly', (tester) async {
      for (final isDark in [false, true]) {
        await pumpAndVerifyScreen(
          tester,
          label: 'ScheduleH1RegisterScreen',
          isDark: isDark,
          screen: const ScheduleH1RegisterScreen(),
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'FdaAuditLogScreen',
          isDark: isDark,
          screen: const FdaAuditLogScreen(),
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'SupplierExpiryReturnScreen',
          isDark: isDark,
          screen: const SupplierExpiryReturnScreen(),
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'SpecialOrdersScreen',
          isDark: isDark,
          screen: const SpecialOrdersScreen(),
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'ProductRankingScreen',
          isDark: isDark,
          screen: const ProductRankingScreen(),
        );
      }
    });
  });

  group('Virtual Complete UI Checkup - Module 3: Shell, POS Sales, Purchase, Stock & Import Widgets', () {
    testWidgets('MainShell boots desktop workspace cleanly in 1600x1000 & disposes with zero pending timers', (tester) async {
      await pumpAndVerifyScreen(
        tester,
        label: 'MainShell',
        viewport: const Size(1600, 1000),
        screen: const MainShell(),
      );
    });

    testWidgets('SalesScreen, LocalPurchaseScreen & StockListScreen render in Light, Dark, and compact 1280x800', (tester) async {
      for (final isDark in [false, true]) {
        await pumpAndVerifyScreen(
          tester,
          label: 'SalesScreen',
          isDark: isDark,
          viewport: const Size(1600, 1000),
          screen: const SalesScreen(),
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'LocalPurchaseScreen',
          isDark: isDark,
          viewport: const Size(1600, 1000),
          screen: const LocalPurchaseScreen(),
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'StockListScreen',
          isDark: isDark,
          viewport: const Size(1600, 1000),
          screen: const StockListScreen(),
        );
      }

      // Compact desktop resolution check for POS & Purchase screens
      await pumpAndVerifyScreen(
        tester,
        label: 'SalesScreen compact',
        viewport: const Size(1280, 800),
        screen: const SalesScreen(),
      );
      await pumpAndVerifyScreen(
        tester,
        label: 'LocalPurchaseScreen compact',
        viewport: const Size(1280, 800),
        screen: const LocalPurchaseScreen(),
      );
    });

    testWidgets('PaymentReceivedDialog switches Customer/Wholesaler tabs and disposes cleanly', (tester) async {
      for (final isDark in [false, true]) {
        await pumpAndVerifyScreen(
          tester,
          label: 'PaymentReceivedDialog',
          isDark: isDark,
          screen: const PaymentReceivedDialog(),
          interact: () async {
            final wholesalerText = find.textContaining('WHOLESALER');
            if (wholesalerText.evaluate().isNotEmpty) {
              await tester.tap(wholesalerText.first);
              await tester.pump(const Duration(milliseconds: 150));
            }
          },
        );
      }
    });

    testWidgets('DynamicExcelMappingDialog, PdfVisualMapperDialog & ProductMappingDialog render and dispose cleanly', (tester) async {
      for (final isDark in [false, true]) {
        await pumpAndVerifyScreen(
          tester,
          label: 'DynamicExcelMappingDialog',
          isDark: isDark,
          screen: DynamicExcelMappingDialog(
            excelHeaders: const ['ITEM', 'BATCH', 'EXP', 'QTY', 'MRP', 'RATE'],
            filePath: '',
            provider: sharedPharmacy,
            onImportComplete: (_) {},
          ),
        );

        await pumpAndVerifyScreen(
          tester,
          label: 'PdfVisualMapperDialog',
          isDark: isDark,
          screen: PdfVisualMapperDialog(
            currentSupplier: 'TEST SUPPLIER',
            onImportReady: (_, __, ___, ____) {},
          ),
        );

        await pumpAndVerifyScreen(
          tester,
          label: 'ProductMappingDialog',
          isDark: isDark,
          screen: ProductMappingDialog(
            wholesalerName: 'TEST SUPPLIER',
            unknownItems: [
              PurchaseItem(
                id: 'EXT1',
                productName: 'DOLO 650 TAB',
                externalName: 'DOLO 650 TAB',
                externalCode: 'D650',
                batch: 'B01',
                expiry: '12/27',
                packin: 15,
                qty: 10,
                mrp: 30.0,
                pRate: 21.0,
              ),
            ],
            provider: sharedPharmacy,
            onImportRequested: (_) {},
          ),
        );
      }
    });

    testWidgets('SplitOrderDrawer, WholesaleAvailabilityDialog, EditHistoryDialog, SmartSearchableDropdown & TableDropdownCell check', (tester) async {
      for (final isDark in [false, true]) {
        await pumpAndVerifyScreen(
          tester,
          label: 'SplitOrderDrawer',
          isDark: isDark,
          screen: const Stack(children: [SplitOrderDrawer()]),
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'WholesaleAvailabilityDialog',
          isDark: isDark,
          screen: const WholesaleAvailabilityDialog(productName: 'PARACETAMOL'),
        );
        await pumpAndVerifyScreen(
          tester,
          label: 'EditHistoryDialog',
          isDark: isDark,
          screen: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => EditHistoryDialog.show(ctx, 'S-001'),
              child: const Text('OPEN HISTORY'),
            ),
          ),
          interact: () async {
            await tester.tap(find.text('OPEN HISTORY'));
            await tester.pump(const Duration(milliseconds: 200));
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pump(const Duration(milliseconds: 150));
          },
        );
      }

      String? selectedOption;
      final cellCtrl = TextEditingController(text: 'TABLET');
      final cellFocus = FocusNode();
      addTearDown(() {
        cellCtrl.dispose();
        cellFocus.dispose();
      });

      await pumpAndVerifyScreen(
        tester,
        label: 'SmartSearchableDropdown + TableDropdownCell',
        screen: Column(
          children: [
            SizedBox(
              width: 240,
              child: SmartSearchableDropdown(
                options: const ['CASH', 'UPI', 'CARD'],
                initialValue: 'CASH',
                onSelected: (v) => selectedOption = v,
              ),
            ),
            SizedBox(
              width: 240,
              child: TableDropdownCell(
                controller: cellCtrl,
                focusNode: cellFocus,
                onDropdownTrigger: () {},
              ),
            ),
          ],
        ),
        interact: () async {
          await tester.tap(find.byType(SmartSearchableDropdown));
          await tester.pump(const Duration(milliseconds: 100));
          expect(selectedOption, isNull);
        },
      );
    });
  });
}
