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
import 'package:pharmacy_app/services/clinical_interaction_service.dart';
import 'package:pharmacy_app/services/server_config_service.dart';
import 'package:pharmacy_app/services/supabase_sync_service.dart';

// Dashboards & Settings
import 'package:pharmacy_app/screens/dashboard_screen.dart';
import 'package:pharmacy_app/screens/gmail_inbox_screen.dart';
import 'package:pharmacy_app/screens/main_dashboard.dart';
import 'package:pharmacy_app/screens/printer_customization_screen.dart';
import 'package:pharmacy_app/screens/reports/gmail_purchase_import_screen.dart';
import 'package:pharmacy_app/screens/security_settings_screen.dart';
import 'package:pharmacy_app/screens/server_settings_screen.dart';
import 'package:pharmacy_app/screens/settings_screen.dart';

// Transactions, Orders & Ledgers
import 'package:pharmacy_app/screens/customer_ledger_screen.dart';
import 'package:pharmacy_app/screens/edited_invoices_screen.dart';
import 'package:pharmacy_app/screens/order_confirmation_screen.dart';
import 'package:pharmacy_app/screens/order_list_screen.dart';
import 'package:pharmacy_app/screens/order_screen.dart';
import 'package:pharmacy_app/screens/payment_entry_screen.dart';
import 'package:pharmacy_app/screens/purchase_return_screen.dart';
import 'package:pharmacy_app/screens/sales_return_screen.dart';
import 'package:pharmacy_app/screens/supplier_ledger_screen.dart';

// Stock, Inventory, Expiry & Adjustments
import 'package:pharmacy_app/screens/consolidate_stock_screen.dart';
import 'package:pharmacy_app/screens/current_stock_screen.dart';
import 'package:pharmacy_app/screens/damage_entry_screen.dart';
import 'package:pharmacy_app/screens/damage_expiry_screen.dart';
import 'package:pharmacy_app/screens/expiry_check_screen.dart';
import 'package:pharmacy_app/screens/inventory_screen.dart';
import 'package:pharmacy_app/screens/opening_stock_screen.dart';
import 'package:pharmacy_app/screens/product_merge_screen.dart';
import 'package:pharmacy_app/screens/product_profile_screen.dart';
import 'package:pharmacy_app/screens/quick_adjust_dialog.dart';
import 'package:pharmacy_app/screens/realtime_stock_screen.dart';
import 'package:pharmacy_app/screens/stock_adjustment_batch_report_screen.dart';
import 'package:pharmacy_app/screens/stock_adjustment_batch_screen.dart';
import 'package:pharmacy_app/screens/stock_checking_screen.dart';
import 'package:pharmacy_app/screens/stock_geo_heatmap_screen.dart';
import 'package:pharmacy_app/screens/wholesale_stock_directory_screen.dart';

// Reports & Lists
import 'package:pharmacy_app/screens/lists/patient_list_screen.dart';
import 'package:pharmacy_app/screens/lists/stock_list_report_screen.dart';
import 'package:pharmacy_app/screens/lists/supplier_list_screen.dart';
import 'package:pharmacy_app/screens/purchase_report_screen.dart';
import 'package:pharmacy_app/screens/purchase_return_report_screen.dart';
import 'package:pharmacy_app/screens/reports/inventory_reconciliation_screen.dart';
import 'package:pharmacy_app/screens/reports/product_mapping_report_screen.dart';
import 'package:pharmacy_app/screens/reports/purchase_history_screen.dart';
import 'package:pharmacy_app/screens/reports/reorder_assistant_screen.dart';
import 'package:pharmacy_app/screens/reports/sales_history_screen.dart';
import 'package:pharmacy_app/screens/reports/schedule_h1_report_screen.dart';
import 'package:pharmacy_app/screens/reports/stock_enquiries_screen.dart';
import 'package:pharmacy_app/screens/reports/stock_ledger_screen.dart';
import 'package:pharmacy_app/screens/reports/supplier_payment_calendar_screen.dart';
import 'package:pharmacy_app/screens/sales_report_screen.dart';
import 'package:pharmacy_app/screens/sales_return_report_screen.dart';

// Master Registrations
import 'package:pharmacy_app/screens/master/account_registration_screen.dart';
import 'package:pharmacy_app/screens/master/category_registration_screen.dart';
import 'package:pharmacy_app/screens/master/doctor_registration_screen.dart';
import 'package:pharmacy_app/screens/master/generic_registration_screen.dart';
import 'package:pharmacy_app/screens/master/ledger_registration_screen.dart';
import 'package:pharmacy_app/screens/master/manufacturer_registration_screen.dart';
import 'package:pharmacy_app/screens/master/patient_registration_screen.dart';
import 'package:pharmacy_app/screens/master/prescription_registration_screen.dart';
import 'package:pharmacy_app/screens/master/product_import_screen.dart';
import 'package:pharmacy_app/screens/master/product_registration_screen.dart';
import 'package:pharmacy_app/screens/master/rack_registration_screen.dart';
import 'package:pharmacy_app/screens/master/staff_registration_screen.dart';
import 'package:pharmacy_app/screens/master/tax_registration_screen.dart';

// Remaining Dialogs
import 'package:pharmacy_app/widgets/lan_terminal_discovery_dialog.dart';
import 'package:pharmacy_app/widgets/notification_panel_dialog.dart';
import 'package:pharmacy_app/widgets/purchase_rule_config_dialog.dart';
import 'package:pharmacy_app/widgets/sales/clinical_interaction_dialog.dart';
import 'package:pharmacy_app/widgets/sales/dynamic_upi_qr_dialog.dart';
import 'package:pharmacy_app/widgets/sales/substitute_medicine_dialog.dart';
import 'package:pharmacy_app/widgets/schedule_h1_compliance_dialog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDocDir;
  late PharmacyProvider sharedPharmacy;

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDocDir = Directory.systemTemp.createTempSync('pharma_virtual_all_screens_');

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

  Future<void> verifyWidgetMatrix(
    WidgetTester tester,
    List<MapEntry<String, Widget Function()>> specs, {
    Size viewport = const Size(1600, 1000),
    List<bool> themes = const [false, true],
  }) async {
    final List<String> failures = [];

    for (final spec in specs) {
      for (final isDark in themes) {
        final List<String> capturedErrors = [];
        final previousOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          final relevant = details.toString().split('\n').take(12).join('\n');
          capturedErrors.add(relevant);
        };

        try {
          tester.view.physicalSize = viewport;
          tester.view.devicePixelRatio = 1.0;

          await tester.pumpWidget(buildHarness(child: spec.value(), isDark: isDark));
          await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 200)));
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pump(const Duration(milliseconds: 200));

          await tester.pumpWidget(buildHarness(child: const SizedBox.shrink(), isDark: isDark));
          await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 120)));
          await tester.pump(const Duration(seconds: 11));

          if (capturedErrors.isNotEmpty) {
            failures.add(
              '[${spec.key} - ${isDark ? "Dark" : "Light"} ${viewport.width.toInt()}x${viewport.height.toInt()}]:\n${capturedErrors.join("\n  | ")}',
            );
          }
        } catch (e, st) {
          failures.add('[${spec.key} - ${isDark ? "Dark" : "Light"}] EXCEPTION: $e\n$st');
        } finally {
          FlutterError.onError = previousOnError;
          tester.view.resetPhysicalSize();
        }
      }
    }

    expect(failures, isEmpty, reason: failures.join('\n\n====================\n\n'));
  }

  testWidgets('Module 4A: Dashboards, Settings, Security, Printer & Gmail Screens', (tester) async {
    await verifyWidgetMatrix(tester, [
      MapEntry('DashboardScreen', () => const DashboardScreen()),
      MapEntry('MainDashboard', () => const MainDashboard()),
      MapEntry('SecuritySettingsScreen', () => const SecuritySettingsScreen()),
      MapEntry('ServerSettingsScreen', () => const ServerSettingsScreen()),
      MapEntry('SettingsScreen', () => const SettingsScreen()),
      MapEntry('PrinterCustomizationScreen', () => const PrinterCustomizationScreen()),
      MapEntry('GmailInboxScreen', () => const GmailInboxScreen()),
      MapEntry('GmailPurchaseImportScreen', () => const GmailPurchaseImportScreen(profiles: [])),
    ]);
  });

  testWidgets('Module 4B: Returns, Payments, Orders, Edited Invoices & Ledgers', (tester) async {
    await verifyWidgetMatrix(tester, [
      MapEntry('SalesReturnScreen', () => const SalesReturnScreen()),
      MapEntry('PurchaseReturnScreen', () => const PurchaseReturnScreen()),
      MapEntry('PaymentEntryScreen', () => const PaymentEntryScreen()),
      MapEntry('OrderScreen', () => const OrderScreen()),
      MapEntry('OrderListScreen', () => const OrderListScreen()),
      MapEntry('OrderConfirmationScreen', () => const OrderConfirmationScreen()),
      MapEntry('EditedInvoicesScreen', () => const EditedInvoicesScreen()),
      MapEntry('CustomerLedgerScreen', () => const CustomerLedgerScreen()),
      MapEntry('SupplierLedgerScreen', () => const SupplierLedgerScreen()),
    ]);
  });

  testWidgets('Module 4C: Stock, Inventory, Expiry, Damage & Adjustments', (tester) async {
    await verifyWidgetMatrix(tester, [
      MapEntry('InventoryScreen', () => const InventoryScreen()),
      MapEntry('CurrentStockScreen', () => const CurrentStockScreen()),
      MapEntry('RealtimeStockScreen', () => const RealtimeStockScreen()),
      MapEntry('ConsolidateStockScreen', () => const ConsolidateStockScreen()),
      MapEntry('OpeningStockScreen', () => const OpeningStockScreen()),
      MapEntry('StockCheckingScreen', () => const StockCheckingScreen()),
      MapEntry('StockAdjustmentBatchScreen', () => const StockAdjustmentBatchScreen()),
      MapEntry('StockAdjustmentBatchReportScreen', () => const StockAdjustmentBatchReportScreen()),
      MapEntry('StockGeoHeatmapScreen', () => const StockGeoHeatmapScreen()),
      MapEntry('WholesaleStockDirectoryScreen', () => const WholesaleStockDirectoryScreen()),
      MapEntry('DamageEntryScreen', () => const DamageEntryScreen()),
      MapEntry('DamageExpiryScreen', () => const DamageExpiryScreen()),
      MapEntry('ExpiryCheckScreen', () => const ExpiryCheckScreen()),
      MapEntry('ProductMergeScreen', () => const ProductMergeScreen()),
      MapEntry('ProductProfileScreen', () => const ProductProfileScreen()),
      MapEntry('QuickAdjustDialog', () => const QuickAdjustDialog()),
    ]);
  });

  testWidgets('Module 4D: Remaining Reports & List Screens', (tester) async {
    await verifyWidgetMatrix(tester, [
      MapEntry('SalesReportScreen', () => const SalesReportScreen()),
      MapEntry('SalesReturnReportScreen', () => const SalesReturnReportScreen()),
      MapEntry('PurchaseReportScreen', () => const PurchaseReportScreen()),
      MapEntry('PurchaseReturnReportScreen', () => const PurchaseReturnReportScreen()),
      MapEntry('PurchaseHistoryScreen', () => const PurchaseHistoryScreen(productName: 'PARACETAMOL', productId: '1')),
      MapEntry('SalesHistoryScreen', () => const SalesHistoryScreen(productName: 'PARACETAMOL', productId: '1')),
      MapEntry('ScheduleH1ReportScreen', () => const ScheduleH1ReportScreen()),
      MapEntry('InventoryReconciliationScreen', () => const InventoryReconciliationScreen()),
      MapEntry('ProductMappingReportScreen', () => const ProductMappingReportScreen()),
      MapEntry('ReorderAssistantScreen', () => const ReorderAssistantScreen()),
      MapEntry('StockEnquiriesScreen', () => const StockEnquiriesScreen()),
      MapEntry('StockLedgerScreen', () => const StockLedgerScreen()),
      MapEntry('SupplierPaymentCalendarScreen', () => const SupplierPaymentCalendarScreen()),
      MapEntry('PatientListScreen', () => const PatientListScreen()),
      MapEntry('StockListReportScreen', () => const StockListReportScreen()),
      MapEntry('SupplierListScreen', () => const SupplierListScreen()),
    ]);
  });

  testWidgets('Module 4E: Master Registration Screens & Clinical/Utility Dialogs', (tester) async {
    await verifyWidgetMatrix(tester, [
      MapEntry('AccountRegistrationScreen', () => const AccountRegistrationScreen()),
      MapEntry('CategoryRegistrationScreen', () => const CategoryRegistrationScreen()),
      MapEntry('DoctorRegistrationScreen', () => const DoctorRegistrationScreen()),
      MapEntry('GenericRegistrationScreen', () => const GenericRegistrationScreen()),
      MapEntry('LedgerRegistrationScreen', () => const LedgerRegistrationScreen()),
      MapEntry('ManufacturerRegistrationScreen', () => const ManufacturerRegistrationScreen()),
      MapEntry('PatientRegistrationScreen', () => const PatientRegistrationScreen()),
      MapEntry('PrescriptionRegistrationScreen', () => const PrescriptionRegistrationScreen()),
      MapEntry('StockManagementScreen', () => const StockManagementScreen()),
      MapEntry('ProductRegistrationScreen', () => const ProductRegistrationScreen()),
      MapEntry('RackRegistrationScreen', () => const RackRegistrationScreen()),
      MapEntry('StaffRegistrationScreen', () => const StaffRegistrationScreen()),
      MapEntry('TaxRegistrationScreen', () => const TaxRegistrationScreen()),
      MapEntry('LanTerminalDiscoveryDialog', () => const LanTerminalDiscoveryDialog()),
      MapEntry('NotificationPanelDialog', () => const NotificationPanelDialog()),
      MapEntry('ValidationRuleManagerWidget', () => const Dialog(child: ValidationRuleManagerWidget(isModal: true))),
      MapEntry(
        'ClinicalInteractionDialog',
        () => ClinicalInteractionDialog(
          warnings: [
            ClinicalInteractionWarning(
              drugA: 'WARFARIN 5MG',
              drugB: 'ASPIRIN 75MG',
              genericA: 'Warfarin',
              genericB: 'Aspirin',
              severity: InteractionSeverity.severe,
              title: 'Increased Bleeding Risk',
              clinicalImpact: 'Concurrent anticoagulant and antiplatelet use increases risk of GI bleeding.',
              recommendation: 'Verify INR and confirm physician instructions.',
            ),
          ],
        ),
      ),
      MapEntry(
        'DynamicUpiQrDialog',
        () => const DynamicUpiQrDialog(
          billAmount: 450.0,
          invoiceNo: 'INV-101',
          upiVpa: 'pharmacy@upi',
          payeeName: 'Pharmacy ERP',
        ),
      ),
      MapEntry(
        'SubstituteMedicineDialog',
        () => const SubstituteMedicineDialog(
          originalProductName: 'DOLO 650',
          genericName: 'Paracetamol',
        ),
      ),
      MapEntry(
        'ScheduleH1ComplianceDialog',
        () => const ScheduleH1ComplianceDialog(
          initialDoctorName: 'Dr. Sharma',
          initialPatientName: 'Test Patient',
          restrictedItemNames: ['AZITHROMYCIN 500MG'],
        ),
      ),
    ]);
  });

  testWidgets('Module 4F: Compact Desktop Viewport (1280x800) Spot-Check', (tester) async {
    await verifyWidgetMatrix(
      tester,
      [
        MapEntry('DashboardScreen', () => const DashboardScreen()),
        MapEntry('SalesReturnScreen', () => const SalesReturnScreen()),
        MapEntry('PurchaseReturnScreen', () => const PurchaseReturnScreen()),
        MapEntry('SettingsScreen', () => const SettingsScreen()),
        MapEntry('OrderScreen', () => const OrderScreen()),
        MapEntry('QuickAdjustDialog', () => const QuickAdjustDialog()),
      ],
      viewport: const Size(1280, 800),
    );
  });
}
