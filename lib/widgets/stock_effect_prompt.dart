import 'package:flutter/material.dart';
import '../database/db_helper.dart';
import '../services/supabase_sync_service.dart';

/// "Should these imported entries change stock?" for bulk (Excel) imports of history.
class StockEffectPrompt {
  /// Returns 'on' / 'off', or null when the owner cancels.
  static Future<String?> ask(BuildContext context, String kind) {
    final start = SupabaseSyncService.stockStartDate.value;
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Imported $kind: change stock?'),
        content: Text(
          'Should the imported $kind change your stock quantities?\n\n'
          'Choose NO for old history whose goods are already counted in your stock (they stay in accounts and reports).'
          '${start.isEmpty ? '' : '\n\nStock start date: $start. Entries dated before it are accounts-only unless you choose YES.'}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('CANCEL')),
          TextButton(onPressed: () => Navigator.pop(ctx, 'off'), child: const Text('NO - ACCOUNTS ONLY')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, 'on'), child: const Text('YES - CHANGE STOCK')),
        ],
      ),
    );
  }

  /// Runs an import, then records the answer for every entry that import added.
  /// Returns the import's own result; [onProblem] gets a message when the answer could not be saved.
  static Future<T> withChoice<T>(String choice, String table, String keyCol, Future<T> Function() run,
      {void Function(String message, bool isError)? onNote}) async {
    final db = await DbHelper.instance.database;
    Future<Set<String>> keys() async =>
        (await db.rawQuery('SELECT $keyCol AS k FROM $table')).map((r) => r['k'].toString()).toSet();
    final before = await keys();
    final res = await run();
    try {
      final added = (await keys()).difference(before);
      if (added.isNotEmpty) {
        final ok = await SupabaseSyncService.instance.setEntryStockEffect(table, added, choice);
        if (!ok) {
          onNote?.call('Imported, but the stock choice could not be saved to the cloud. Check the connection and that fix_stock_entry_rules.sql has been run.', true);
        } else if (choice == 'on') {
          onNote?.call('Imported entries change stock only after they finish syncing: then use Security > Stock Start Date > REBUILD STOCK.', false);
        }
      }
    } catch (e) {
      debugPrint('stock choice after import failed: $e');
    }
    return res;
  }
}
