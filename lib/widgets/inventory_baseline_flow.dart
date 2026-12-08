import 'package:flutter/material.dart';
import '../database/db_helper.dart';
import '../providers/pharmacy_provider.dart';
import '../services/supabase_sync_service.dart';
import 'pin_unlock_dialog.dart';

/// "Use the stock in the system now as the baseline" flow, offered after an inventory import
/// and from the Stock Start Date card.
///
/// The baseline makes the counted shelf stock the starting point: the stock start date becomes the
/// chosen date, entries that already exist on/after it are marked as accounts-only (the count already
/// includes them), and only entries made afterwards change stock.
class InventoryBaselineFlow {
  static String _fmt(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Returns true when the baseline was set.
  static Future<bool> offer(BuildContext context, PharmacyProvider provider, {bool afterImport = true}) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    DateTime date = DateTime.now();
    final choice = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(afterImport ? 'Use this import as the stock baseline?' : 'Use current stock as the baseline?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'The stock in the system now becomes your counted starting stock.\n\n'
                '- The stock start date is set to the date below.\n'
                '- Entries that already exist on or after that date are treated as already counted (accounts only).\n'
                '- From now on only new entries change stock. A new entry dated before the date stays accounts-only unless you choose otherwise.\n\n'
                'Do this only when the imported quantities are your real shelf count.',
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                icon: const Icon(Icons.event, size: 16),
                label: Text('Count date: ${_fmt(date)}'),
                onPressed: () async {
                  final d = await showDatePicker(context: ctx, initialDate: date, firstDate: DateTime(2000), lastDate: DateTime(2100));
                  if (d != null) setS(() => date = d);
                },
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('NOT NOW')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('SET BASELINE')),
          ],
        ),
      ),
    );
    if (choice != true || !context.mounted) return false;
    final unlocked = await PinUnlockDialog.show(
      context,
      provider,
      title: 'Owner PIN required',
      message: 'Setting the stock baseline changes how stock is calculated.',
    );
    if (!unlocked || !context.mounted) return false;

    final svc = SupabaseSyncService.instance;
    final dateStr = _fmt(date);
    final db = await DbHelper.instance.database;
    Future<int> localUnits() async {
      final r = await db.rawQuery('SELECT IFNULL(SUM(current_stock), 0) AS u FROM stock_batches');
      return (r.first['u'] as num?)?.toInt() ?? 0;
    }

    void say(String m, {bool error = false}) => messenger?.showSnackBar(SnackBar(content: Text(m), backgroundColor: error ? Colors.red.shade700 : null));

    // Wait (up to ~90 s) until the cloud holds the same stock as this PC.
    say('Waiting for the imported stock to reach the cloud...');
    final expected = await localUnits();
    Map<String, dynamic> prev = {};
    for (var i = 0; i < 30; i++) {
      svc.triggerInstantSync();
      prev = await svc.stockStartDateRpcRaw('fn_baseline_preview', {'p_date': dateStr});
      if (prev['success'] == true && (prev['cloud_units'] as num?)?.toInt() == expected) break;
      await Future.delayed(const Duration(seconds: 3));
    }
    if (prev['success'] != true) {
      say('Could not check the cloud: ${prev['error']}. Run fix_stock_entry_rules.sql in Supabase first.', error: true);
      return false;
    }
    if ((prev['cloud_units'] as num?)?.toInt() != expected) {
      say('The cloud still holds ${prev['cloud_units']} units but this PC holds $expected. Wait for sync to finish, then use Security > Stock Start Date > USE CURRENT STOCK AS BASELINE.', error: true);
      return false;
    }
    if (!context.mounted) return false;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Set baseline on $dateStr?'),
        content: Text(
          'Stock units: ${prev['cloud_units']} in ${prev['cloud_batches']} batches.\n'
          'Existing entries dated on/after $dateStr that become accounts-only: ${prev['entries_marked']}.\n\n'
          'This is logged and cannot be undone except by clearing the start date.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('CANCEL')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('APPLY')),
        ],
      ),
    );
    if (go != true) return false;
    final res = await svc.stockStartDateRpcRaw('fn_apply_inventory_baseline', {'p_date': dateStr, 'p_by': 'owner', 'p_expected_units': expected});
    if (res['success'] == true) {
      provider.logAudit('STOCK_BASELINE', 'Inventory baseline set on $dateStr (${res['units']} units, ${res['entries_marked']} existing entries marked accounts-only, run ${res['run_id']})');
      await svc.refreshStockStartDate();
      say('Baseline set. Only new entries change stock from now on.');
      return true;
    }
    say('Baseline not set: ${res['error']}', error: true);
    return false;
  }
}
