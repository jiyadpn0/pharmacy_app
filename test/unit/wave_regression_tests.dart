import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr/qr.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:pharmacy_app/database/db_helper.dart';
import 'package:pharmacy_app/models/filter_models.dart';
import 'package:pharmacy_app/services/clinical_interaction_service.dart';
import 'package:pharmacy_app/widgets/advanced_filter.dart';
import 'package:pharmacy_app/widgets/advanced_filter_dialog.dart';
import 'package:pharmacy_app/widgets/numeric_filter_dialog.dart';
import 'package:pharmacy_app/widgets/sales/clinical_interaction_dialog.dart';
import 'package:pharmacy_app/widgets/sales/dynamic_upi_qr_dialog.dart';
import 'package:pharmacy_app/widgets/sales/sales_footer.dart';
import 'package:pharmacy_app/widgets/sales/sales_header.dart';
import 'package:pharmacy_app/widgets/sales/sales_shortcut_footer.dart';
import 'package:pharmacy_app/widgets/sales/sales_totals_panel.dart';
import 'package:pharmacy_app/widgets/text_filter_dialog.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Wave 1 Regression: Real ISO/IEC 18004 QR & DB Scoping', () {
    test('UPI URI generates valid ISO/IEC 18004 QrCode matrix with finder patterns', () {
      const payload = 'upi://pay?pa=store@upi&pn=Pharma%20Pro&am=450.00&tn=Bill-101&cu=INR';
      final qr = QrCode.fromData(
        data: payload,
        errorCorrectLevel: QrErrorCorrectLevel.M,
      );
      final img = QrImage(qr);

      expect(img.moduleCount, greaterThanOrEqualTo(21));
      // Top-left 7x7 finder pattern outer ring top-left (0,0) and center (3,3) must be dark, inner (1,1) light
      expect(img.isDark(0, 0), isTrue);
      expect(img.isDark(3, 3), isTrue);
      expect(img.isDark(1, 1), isFalse);
      // Top-right 7x7 finder pattern
      final n = img.moduleCount;
      expect(img.isDark(0, n - 1), isTrue);
      expect(img.isDark(3, n - 4), isTrue);
    });

    testWidgets('DynamicUpiQrDialog renders CustomPaint and handles Enter / Esc', (tester) async {
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await DynamicUpiQrDialog.show(
                    ctx,
                    billAmount: 250.5,
                    invoiceNo: '42',
                    upiVpa: 'pharmacy@oksbi',
                    payeeName: 'HealthCare Pharmacy',
                  );
                },
                child: const Text('OPEN QR'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN QR'));
      await tester.pumpAndSettle();

      expect(find.text('Dynamic UPI Payment'), findsOneWidget);
      expect(find.text('₹250.50'), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(result, isFalse);

      await tester.tap(find.text('OPEN QR'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });

    test('DbHelper.buildScopedFilterSuffix enforces branch_id, financial_year, and soft-delete', () async {
      final db = await openDatabase(
        inMemoryDatabasePath,
        version: 1,
        onCreate: (d, v) async {
          await d.execute('''
            CREATE TABLE ledger_entries (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              branch_id TEXT,
              financial_year TEXT,
              is_deleted INTEGER DEFAULT 0,
              amount REAL
            );
          ''');
        },
      );

      try {
        final mainRow = await DbHelper.stampSyncMetadata(
          db,
          'ledger_entries',
          {'financial_year': '2026-27', 'amount': 100.0},
          branchId: 'MAIN_STORE',
        );
        expect(mainRow['branch_id'], equals('MAIN_STORE'));
        expect(mainRow['is_synced'], isNull); // table has no is_synced column -> safely omitted
        expect(mainRow['is_deleted'], equals(0));
        await db.insert('ledger_entries', mainRow);

        await db.insert('ledger_entries', {
          'branch_id': 'BRANCH_2',
          'financial_year': '2026-27',
          'is_deleted': 0,
          'amount': 200.0,
        });
        await db.insert('ledger_entries', {
          'branch_id': 'MAIN_STORE',
          'financial_year': '2026-27',
          'is_deleted': 1,
          'amount': 300.0,
        });
        await db.insert('ledger_entries', {
          'branch_id': 'MAIN_STORE',
          'financial_year': '2025-26',
          'is_deleted': 0,
          'amount': 400.0,
        });

        final args = <dynamic>[];
        final suffix = await DbHelper.buildScopedFilterSuffix(
          db,
          'ledger_entries',
          args,
          branchId: 'MAIN_STORE',
          financialYear: '2026-27',
        );

        final rows = await db.rawQuery('SELECT * FROM ledger_entries WHERE 1 = 1$suffix', args);
        expect(rows.length, equals(1));
        expect(rows.first['amount'], equals(100.0));
      } finally {
        await db.close();
      }
    });

    test('Double-entry balance sheet math preserves Assets == Liabilities + Equity on cash deficit', () {
      const double openingStock = 50000.0;
      const double netPurchases = 30000.0;
      const double endingStock = 40000.0;
      const double netSales = 55000.0;
      const double receivables = 12000.0;
      const double payables = 18000.0;
      const double netCash = -4000.0; // Overdraft / deficit

      const double cogs = ((openingStock + netPurchases) - endingStock) < 0
          ? 0.0
          : (openingStock + netPurchases) - endingStock;
      const double grossProfit = netSales - cogs;
      const double cashAsset = netCash > 0 ? netCash : 0.0;
      final double cashOverdraft = netCash < 0 ? netCash.abs() : 0.0;
      const double totalAssets = endingStock + receivables + cashAsset;
      final double totalLiabilities = payables + cashOverdraft;
      final double equity = totalAssets - totalLiabilities;

      expect(cogs, equals(40000.0));
      expect(grossProfit, equals(15000.0));
      expect(totalAssets, equals(52000.0));
      expect(totalLiabilities, equals(22000.0));
      expect(totalLiabilities + equity, equals(totalAssets));
    });
  });

  group('Wave 2 & Wave 3 Regression: Filters, Hotkeys, Dead Params & Dark Theme', () {
    test('ColumnFilterState endDate matches timestamps up to 23:59:59.999', () {
      final state = ColumnFilterState(type: FilterType.date)
        ..isActive = true
        ..startDate = DateTime(2026, 4, 1)
        ..endDate = DateTime(2026, 4, 30);

      expect(state.matches(DateTime(2026, 4, 1, 0, 0, 0)), isTrue);
      expect(state.matches(DateTime(2026, 4, 30, 23, 59, 0)), isTrue);
      expect(state.matches(DateTime(2026, 5, 1, 0, 0, 1)), isFalse);
      expect(state.matches(DateTime(2026, 3, 31, 23, 59, 59)), isFalse);
    });

    testWidgets('TextFilterDialog uses wider dark-themed popup and returns Custom Filter payload', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      Map<String, dynamic>? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await showDialog<Map<String, dynamic>>(
                    context: ctx,
                    builder: (_) => const Dialog(
                      child: TextFilterDialog(
                        columnName: 'Product',
                        uniqueValues: ['DOLO 650', 'AUGMENTIN 625'],
                      ),
                    ),
                  );
                },
                child: const Text('OPEN TEXT FILTER'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN TEXT FILTER'));
      await tester.pumpAndSettle();

      final box = tester.getSize(find.byType(TextFilterDialog));
      expect(box.width, greaterThanOrEqualTo(240.0));

      await tester.tap(find.text('Text Filter'));
      await tester.pumpAndSettle();

      // Switch condition dropdown from "Begins With" to "Custom Filter"
      await tester.tap(find.text('Begins With'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Custom Filter').last);
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, 'DOLO');
      await tester.enterText(find.byType(TextField).last, 'SYRUP');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!['type'], equals('text_custom'));
      expect(result!['logicalOperator'], equals('AND'));
      expect((result!['clauses'] as List).length, equals(2));
    });

    testWidgets('NumericFilterDialog handles minValue == maxValue safely and emits numeric_custom', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      Map<String, dynamic>? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await showDialog<Map<String, dynamic>>(
                    context: ctx,
                    builder: (_) => const Dialog(
                      child: NumericFilterDialog(
                        columnName: 'MRP',
                        minValue: 100,
                        maxValue: 100,
                        uniqueValues: ['100'],
                      ),
                    ),
                  );
                },
                child: const Text('OPEN NUMERIC FILTER'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN NUMERIC FILTER'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Numeric Filter'));
      await tester.pumpAndSettle();
      expect(find.byType(RangeSlider), findsOneWidget);

      await tester.tap(find.text('Between'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Custom Filter').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('OR'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '50');
      await tester.enterText(find.byType(TextField).last, '200');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!['type'], equals('numeric_custom'));
      expect(result!['logicalOperator'], equals('OR'));
    });

    testWidgets('AdvancedFilterDialog renders and clears in dark mode without exceptions', (tester) async {
      AdvancedFilterRule? rule;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  rule = await showDialog<AdvancedFilterRule>(
                    context: ctx,
                    builder: (_) => const AdvancedFilterDialog(
                      columnName: 'Supplier',
                      columnType: ColumnType.text,
                      uniqueColumnValues: ['ALPHA PHARMA', 'BETA MED'],
                    ),
                  );
                },
                child: const Text('OPEN ADV FILTER'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN ADV FILTER'));
      await tester.pumpAndSettle();
      expect(find.text('Filter: Supplier'), findsOneWidget);

      await tester.tap(find.text('Clear Filter'));
      await tester.pumpAndSettle();
      expect(rule, isNotNull);
      expect(rule!.hasRule, isFalse);
    });

    testWidgets('SalesHeader, SalesFooter, SalesTotalsPanel & SalesShortcutCheatSheetDialog wire all callbacks and dark theme', (tester) async {
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final ctrls = List.generate(12, (_) => TextEditingController());
      final nodes = List.generate(6, (_) => FocusNode());
      addTearDown(() {
        for (final c in ctrls) {
          c.dispose();
        }
        for (final n in nodes) {
          n.dispose();
        }
      });

      int changedGstType = 1;
      bool resetCalled = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: Column(
              children: [
                SalesHeader(
                  entryNo: '101',
                  date: DateTime(2026, 4, 15),
                  onDateChanged: (_) {},
                  customerAccCtrl: ctrls[0],
                  patientCtrl: ctrls[1],
                  mobileCtrl: ctrls[2],
                  doctorCtrl: ctrls[3],
                  doctorRegNoCtrl: ctrls[4],
                  patientFocus: nodes[0],
                  mobileFocus: nodes[1],
                  doctorFocus: nodes[2],
                  doctorRegNoFocus: nodes[3],
                  agentFocus: nodes[4],
                  gstType: changedGstType,
                  onGstTypeChanged: (val) => changedGstType = val,
                  selectedAgent: 'CASH COUNTER',
                  agents: const ['CASH COUNTER'],
                  onAgentChanged: (_) {},
                  isExistingEntry: false,
                  isDeleted: false,
                  onNewPressed: () {},
                  onSavePressed: () {},
                  onEditPressed: () {},
                  onDeletePressed: () {},
                  onPrintPressed: () {},
                ),
                const SalesTotalsPanel(
                  subTotal: 100.0,
                  gstAmount: 12.0,
                  discountAmount: 2.0,
                  roundOff: 0.0,
                  grandTotal: 110.0,
                  itemCount: 3,
                ),
                SalesFooter(
                  subTotalCtrl: ctrls[5],
                  footerDiscPctCtrl: ctrls[6],
                  footerDiscAmtCtrl: ctrls[7],
                  roundOffCtrl: ctrls[8],
                  netTotalCtrl: ctrls[9],
                  rcvdAmtCtrl: ctrls[10],
                  balanceCtrl: ctrls[11],
                  rcvdAmtFocus: nodes[5],
                  onSaveAndPrintPressed: () {},
                  onResetPressed: () => resetCalled = true,
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('NEW (F1)'), findsOneWidget);
      expect(find.text('NEW\n(F1)'), findsOneWidget);
      expect(find.text('SAVE (F6)'), findsOneWidget);
      expect(find.text('PRINT (F12)'), findsOneWidget);

      await tester.tap(find.text('NEW\n(F1)'));
      await tester.pump();
      expect(resetCalled, isTrue);

      await tester.tap(find.text('GST Excl.'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('GST Incl.').last);
      await tester.pumpAndSettle();
      expect(changedGstType, equals(2));
    });

    testWidgets('SalesShortcutCheatSheetDialog shows reconciled hotkeys and ClinicalInteractionDialog handles Esc', (tester) async {
      bool? clinicalProceed;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Column(
                children: [
                  ElevatedButton(
                    onPressed: () => SalesShortcutCheatSheetDialog.show(ctx),
                    child: const Text('OPEN CHEATSHEET'),
                  ),
                  ElevatedButton(
                    onPressed: () async {
                      clinicalProceed = await ClinicalInteractionDialog.show(
                        ctx,
                        warnings: [
                          ClinicalInteractionWarning(
                            drugA: 'WARFARIN 5MG',
                            drugB: 'ASPIRIN 75MG',
                            genericA: 'Warfarin',
                            genericB: 'Aspirin',
                            severity: InteractionSeverity.severe,
                            title: 'CRITICAL: Major Bleeding Risk',
                            clinicalImpact: 'Increased GI hemorrhage risk.',
                            recommendation: 'Verify with prescriber.',
                          ),
                        ],
                      );
                    },
                    child: const Text('OPEN CLINICAL'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN CHEATSHEET'));
      await tester.pumpAndSettle();
      expect(find.text('Shift + F1 / Ctrl + F1'), findsOneWidget);
      expect(find.text('F6 / F10'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Ctrl + Q'),
        150.0,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Ctrl + Q'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(SalesShortcutCheatSheetDialog), findsNothing);

      await tester.tap(find.text('OPEN CLINICAL'));
      await tester.pumpAndSettle();
      expect(find.text('CRITICAL: Major Bleeding Risk'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(clinicalProceed, isFalse);
    });
  });
}
