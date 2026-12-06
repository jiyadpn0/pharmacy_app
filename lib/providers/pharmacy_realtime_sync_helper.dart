import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart' as sql;
import '../database/db_helper.dart';
import '../services/sync_event_bus.dart';
import '../utils/app_formatters.dart';
import 'pharmacy_provider.dart';

/// Serialized Realtime SQLite Coordinator for [PharmacyProvider].
///
/// Fixes two critical issues without overloading large monolithic files:
/// 1. Executes all realtime SQLite batches inside [DbHelper.instance.runWriteTransaction]
///    (the single FIFO write queue), eliminating multi-minute `database is locked` UI freezes.
/// 2. Preserves soft-deleted records (`is_deleted = 1`) and their line items in SQLite
///    instead of hard-deleting them, so deleted entries stay visible in Entry Recent lists
///    and Analysis/Report pages with red strikethrough + red glow and remain editable.
class PharmacyRealtimeSyncHelper {
  static Timer? _realtimeInventoryTimer;

  static Future<void> applyRemoteRealtimeUpdate(
    PharmacyProvider pharmacy,
    String tableName,
    String eventType,
    List<dynamic> rows,
  ) async {
    if (rows.isEmpty) return;
    final sw = Stopwatch()..start();
    final isDeleteEvent = eventType.toUpperCase() == 'DELETE';

    final List<Map<String, dynamic>> deleteRows = [];
    final List<Map<String, dynamic>> upsertRows = [];

    for (final row in rows) {
      if (row is Map<String, dynamic>) {
        final rawSanitized = pharmacy.sanitizeRealtimeRowForSqlite(tableName, row);
        if (rawSanitized != null && rawSanitized.isNotEmpty) {
          final Map<String, dynamic> sanitized = (tableName == 'purchase_entries')
              ? pharmacy.sanitizePurchaseEntryForSqlite(rawSanitized)
              : rawSanitized;
          try {
            // Only remove rows on actual Postgres DELETE (e.g. Database Reset/Wipe).
            // Soft-deleted records (is_deleted = 1) remain intact in SQLite!
            if (isDeleteEvent) {
              deleteRows.add(sanitized);
            } else {
              upsertRows.add(sanitized);
            }
          } catch (e) {
            debugPrint("PharmacyRealtimeSyncHelper row parse error ($tableName): $e");
          }
        }
      }
    }

    if (deleteRows.isNotEmpty || upsertRows.isNotEmpty) {
      try {
        await DbHelper.instance.runWriteTransaction((txn) async {
          await txn.execute('PRAGMA foreign_keys = OFF;');
          final batch = txn.batch();

          // 1. Hard deletes (only for true Postgres DELETE events)
          for (final sanitized in deleteRows) {
            if (tableName == 'sales_invoices') {
              final key = sanitized['entry_no'] ?? sanitized['invoice_no'];
              if (key != null) {
                batch.delete('sales_items', where: 'invoice_no = ?', whereArgs: [key]);
                batch.delete('sales_invoices', where: 'entry_no = ?', whereArgs: [key]);
              }
            } else if (tableName == 'purchase_entries') {
              final key = sanitized['entry_no'];
              if (key != null) {
                batch.delete('purchase_items', where: 'entry_no = ?', whereArgs: [key]);
                batch.delete('purchase_entries', where: 'entry_no = ?', whereArgs: [key]);
              }
            } else if (tableName == 'sales_return_invoices') {
              final key = sanitized['entry_no'];
              if (key != null) {
                batch.delete('sales_return_items', where: 'return_no = ?', whereArgs: [key]);
                batch.delete('sales_return_invoices', where: 'entry_no = ?', whereArgs: [key]);
              }
            } else if (tableName == 'purchase_return_entries') {
              final key = sanitized['entry_no'];
              if (key != null) {
                batch.delete('purchase_return_items', where: 'entry_no = ?', whereArgs: [key]);
                batch.delete('purchase_return_entries', where: 'entry_no = ?', whereArgs: [key]);
              }
            } else if (tableName == 'sales_items') {
              final key = sanitized['invoice_no'];
              final pId = sanitized['product_id'];
              final bNo = sanitized['batch_number'];
              if (key != null && pId != null) {
                batch.delete('sales_items', where: 'invoice_no = ? AND product_id = ? AND batch_number = ?', whereArgs: [key, pId, bNo]);
              }
            } else if (tableName == 'purchase_items') {
              final key = sanitized['entry_no'];
              final pId = sanitized['product_id'];
              final bNo = (sanitized['batch'] ?? sanitized['batch_number'])?.toString().trim();
              if (key != null && pId != null) {
                batch.delete('purchase_items', where: 'entry_no = ? AND product_id = ? AND batch = ?', whereArgs: [key, pId, bNo]);
              }
            } else if (tableName == 'product_master') {
              final key = sanitized['id'];
              if (key != null) {
                batch.delete('product_master', where: 'id = ?', whereArgs: [key]);
              }
            } else {
              final pk = sanitized.containsKey('id') ? 'id' : (sanitized.containsKey('entry_no') ? 'entry_no' : '');
              if (pk.isNotEmpty && sanitized[pk] != null) {
                batch.delete(tableName, where: '$pk = ?', whereArgs: [sanitized[pk]]);
              }
            }
          }

          // 2. Batch upserts (includes both active and is_deleted = 1 updates)
          for (final item in upsertRows) {
            if (tableName == 'sales_items') {
              final invNo = item['invoice_no']?.toString() ?? '';
              final pId = item['product_id']?.toString() ?? '';
              final bNo = (item['batch_number'] ?? '').toString().trim();
              if (invNo.isNotEmpty && pId.isNotEmpty) {
                final cleanInv = cleanEntryNo(invNo);
                batch.delete(
                  'sales_items',
                  where: "(invoice_no = ? OR invoice_no = ? OR invoice_no LIKE ?) AND product_id = ? AND IFNULL(TRIM(batch_number), '') = ?",
                  whereArgs: [invNo, cleanInv, "%_$cleanInv", pId, bNo],
                );
              }
            } else if (tableName == 'purchase_items') {
              final entryNo = item['entry_no']?.toString() ?? '';
              final pId = item['product_id']?.toString() ?? '';
              final bNo = (item['batch'] ?? item['batch_number'] ?? '').toString().trim();
              if (entryNo.isNotEmpty && pId.isNotEmpty) {
                final cleanEnt = cleanEntryNo(entryNo);
                batch.delete(
                  'purchase_items',
                  where: "(entry_no = ? OR entry_no = ? OR entry_no LIKE ?) AND product_id = ? AND IFNULL(TRIM(batch), '') = ?",
                  whereArgs: [entryNo, cleanEnt, "%_$cleanEnt", pId, bNo],
                );
              }
            } else if (tableName == 'stock_batches') {
              final pId = item['product_id']?.toString() ?? '';
              final bNo = (item['batch_number'] ?? item['batch'] ?? '').toString().trim();
              if (pId.isNotEmpty && bNo.isNotEmpty) {
                batch.delete(
                  'stock_batches',
                  where: "product_id = ? AND IFNULL(TRIM(batch_number), '') = ? COLLATE NOCASE",
                  whereArgs: [pId, bNo],
                );
              }
            }
            batch.insert(tableName, item, conflictAlgorithm: sql.ConflictAlgorithm.replace);
          }

          await batch.commit(noResult: true);
          await txn.execute('PRAGMA foreign_keys = ON;');
        });
        debugPrint('⏱️ [PERF TIMING] Serialized realtime SQLite batch for $tableName (${deleteRows.length} deletes, ${upsertRows.length} upserts) in ${sw.elapsedMilliseconds}ms');
      } catch (e) {
        debugPrint("PharmacyRealtimeSyncHelper error applying batch for $tableName: $e");
      }
    }

    if (tableName == 'stock_batches' ||
        tableName == 'purchase_items' ||
        tableName == 'sales_items' ||
        tableName == 'sales_return_items' ||
        tableName == 'purchase_return_items' ||
        tableName == 'stock_adjustment_items' ||
        tableName == 'stock_write_offs' ||
        tableName == 'purchase_entries' ||
        tableName == 'sales_invoices' ||
        tableName == 'sales_return_invoices' ||
        tableName == 'purchase_return_entries' ||
        tableName == 'stock_adjustments') {
      _debounceRealtimeInventoryRefresh(pharmacy);
    } else {
      await pharmacy.syncInventoryFromDb();
      await pharmacy.recalculateTodayStatsFromDb();
      pharmacy.scheduleDebouncedInventorySync();
      SyncEventBus.instance.notifyTableChanged(tableName);
    }
  }

  static void cancelPendingRefreshTimer() {
    _realtimeInventoryTimer?.cancel();
    _realtimeInventoryTimer = null;
  }

  static void _debounceRealtimeInventoryRefresh(PharmacyProvider pharmacy) {
    _realtimeInventoryTimer?.cancel();
    _realtimeInventoryTimer = Timer(const Duration(milliseconds: 220), () async {
      if (pharmacy.isDisposed) return;
      if (DbHelper.isBillingActive) {
        _debounceRealtimeInventoryRefresh(pharmacy);
        return;
      }
      final db = await DbHelper.instance.database;
      if (pharmacy.isDisposed) return;
      await pharmacy.recalculateAllStockFromLedgerInternal(db);
      await pharmacy.syncInventoryFromDb();
      pharmacy.invalidateSearchProductsCache();
      await pharmacy.loadRecentDocumentsFromDb(db);
      await pharmacy.recalculateTodayStatsFromDb();
      pharmacy.scheduleDebouncedInventorySync();
      SyncEventBus.instance.notifyTableChanged('stock_batches');
      SyncEventBus.instance.notifyTableChanged('purchase_entries');
      SyncEventBus.instance.notifyTableChanged('sales_invoices');
    });
  }
}
