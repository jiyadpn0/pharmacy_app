import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_app/services/supabase_sync_service.dart';
import 'package:pharmacy_app/widgets/advanced_recovery_gate.dart';

void main() {
  group('exportSafetyMessage', () {
    test('no warning when this PC holds about as much as the cloud', () {
      expect(SupabaseSyncService.exportSafetyMessage({'product_master': 50000}, {'product_master': 50810}), isNull);
    });

    test('warns when this PC is empty or far smaller than the cloud', () {
      final empty = SupabaseSyncService.exportSafetyMessage({'purchase_entries': 0}, {'purchase_entries': 17});
      expect(empty, isNull, reason: 'cloud has fewer than 20 rows: too small to judge');

      final fresh = SupabaseSyncService.exportSafetyMessage({'stock_batches': 0}, {'stock_batches': 4000});
      expect(fresh, contains('stock_batches: this PC has 0, the cloud has 4000'));

      final half = SupabaseSyncService.exportSafetyMessage({'sales_invoices': 40}, {'sales_invoices': 100});
      expect(half, contains('sales_invoices'));
    });

    test('exactly half is accepted, just under half is not', () {
      expect(SupabaseSyncService.exportSafetyMessage({'t': 50}, {'t': 100}), isNull);
      expect(SupabaseSyncService.exportSafetyMessage({'t': 49}, {'t': 100}), isNotNull);
    });

    test('a category missing locally counts as zero', () {
      expect(SupabaseSyncService.exportSafetyMessage({}, {'product_master': 500}), contains('has 0'));
    });
  });

  testWidgets('AdvancedRecoveryGate hides its tools until unlocked', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: AdvancedRecoveryGate(child: Text('FULL EXPORT TOOLS'))),
    ));
    expect(find.text('FULL EXPORT TOOLS'), findsNothing);
    expect(find.text('SHOW (PIN)'), findsOneWidget);
  });
}
