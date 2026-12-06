import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../database/db_helper.dart';
import '../services/server_config_service.dart';
import '../services/supabase_sync_service.dart';
import '../utils/app_logger.dart';

/// Provider handling purchase invoices, inward goods receipts (GRN), purchase returns, and supplier purchase records.
class PurchaseProvider extends ChangeNotifier {
  bool _isLoading = false;
  bool get isLoading => _isLoading;

  /// Generates the next sequential Purchase Entry Number (e.g., 1, 2, 3...)
  Future<String> getNextPurchaseEntryNo() async {
    final db = await DbHelper.instance.database;

    final result = await db.rawQuery('''
      SELECT entry_no FROM purchase_entries 
      WHERE (IFNULL(is_deleted, 0) = 0)
      ORDER BY CAST(CASE WHEN entry_no LIKE '%_%' THEN SUBSTR(entry_no, INSTR(entry_no, '_') + 1) ELSE entry_no END AS INTEGER) DESC, id DESC LIMIT 1
    ''');

    if (result.isEmpty) {
      return "1";
    }

    final lastNo = result.first['entry_no'].toString().trim();
    final match = RegExp(r'(\d+)$').firstMatch(lastNo);
    if (match != null) {
      final seq = int.tryParse(match.group(1)!) ?? 0;
      if (seq < 1000000) {
        return "${seq + 1}";
      }
    }

    return "1";
  }

  /// Generates the next sequential Purchase Return Entry Number (e.g., 1, 2, 3...)
  Future<String> getNextPurchaseReturnEntryNo() async {
    final db = await DbHelper.instance.database;

    final result = await db.rawQuery('''
      SELECT entry_no FROM purchase_return_entries 
      WHERE (IFNULL(is_deleted, 0) = 0)
      ORDER BY CAST(CASE WHEN entry_no LIKE '%_%' THEN SUBSTR(entry_no, INSTR(entry_no, '_') + 1) ELSE entry_no END AS INTEGER) DESC, id DESC LIMIT 1
    ''');

    if (result.isEmpty) {
      return "1";
    }

    final lastNo = result.first['entry_no'].toString().trim();
    final match = RegExp(r'(\d+)$').firstMatch(lastNo);
    if (match != null) {
      final seq = int.tryParse(match.group(1)!) ?? 0;
      if (seq < 1000000) {
        return "${seq + 1}";
      }
    }

    return "1";
  }

  /// Fetches Purchase Entries within a given date range
  Future<List<Map<String, dynamic>>> fetchPurchasesInDateRange(
    DateTime from,
    DateTime to, {
    bool loadItems = true,
    int limit = 100,
    int offset = 0,
  }) async {
    final db = await DbHelper.instance.database;
    String fromStr = DateFormat('yyyy-MM-dd 00:00:00').format(from);
    String toStr = DateFormat('yyyy-MM-dd 23:59:59').format(to);

    final rows = await db.query(
      'purchase_entries',
      where: 'date BETWEEN ? AND ?',
      whereArgs: [fromStr, toStr],
      orderBy: 'date DESC',
      limit: limit,
      offset: offset,
    );

    List<Map<String, dynamic>> list = [];
    for (var r in rows) {
      final map = Map<String, dynamic>.from(r);
      if (loadItems) {
        final itemRows = await db.query(
          'purchase_items',
          where: 'entry_no = ?',
          whereArgs: [map['entry_no']],
        );
        map['items'] = itemRows;
      }
      list.add(map);
    }

    return list;
  }

  /// Fetches Purchase Returns within a given date range
  Future<List<Map<String, dynamic>>> fetchPurchaseReturnsInDateRange(
    DateTime from,
    DateTime to, {
    bool loadItems = true,
    int limit = 100,
    int offset = 0,
  }) async {
    final db = await DbHelper.instance.database;
    String fromStr = DateFormat('yyyy-MM-dd 00:00:00').format(from);
    String toStr = DateFormat('yyyy-MM-dd 23:59:59').format(to);

    final rows = await db.query(
      'purchase_returns',
      where: 'date BETWEEN ? AND ?',
      whereArgs: [fromStr, toStr],
      orderBy: 'date DESC',
      limit: limit,
      offset: offset,
    );

    List<Map<String, dynamic>> list = [];
    for (var r in rows) {
      final map = Map<String, dynamic>.from(r);
      if (loadItems) {
        final itemRows = await db.query(
          'purchase_return_items',
          where: 'entry_no = ?',
          whereArgs: [map['entry_no']],
        );
        map['items'] = itemRows;
      }
      list.add(map);
    }

    return list;
  }

  /// Saves a purchase inward invoice with atomic database transaction & concurrency lock
  Future<String> savePurchase(Map<String, dynamic> purchaseData, List<Map<String, dynamic>> items, {bool isEditMode = false}) async {
    _isLoading = true;
    notifyListeners();

    try {
      final db = await DbHelper.instance.database;
      String fy = purchaseData['financial_year']?.toString() ?? '2026-27';

      // Pre-save Cloud Atomic Sequence Lock for new purchases (Online-First Central Model):
      if (!isEditMode) {
        if (ServerConfigService.instance.isConnected) {
          try {
            final allocated = await SupabaseSyncService.instance
                .allocateRemoteAtomicSequence('purchase_entries', fy)
                .timeout(const Duration(seconds: 3), onTimeout: () => null);
            if (allocated != null && allocated > 0) {
              purchaseData['entry_no'] = allocated.toString();
            }
          } catch (e) {
            debugPrint('PurchaseProvider pre-save cloud sequence check error: $e');
          }
        }
      }

      return await db.transaction((txn) async {
        String entryNo = purchaseData['entry_no']?.toString() ?? '';
        if (entryNo.isEmpty) {
          entryNo = await getNextPurchaseEntryNo();
          purchaseData['entry_no'] = entryNo;
        }

        // Strict Collision Guard (Auto-fill x -> x + 1 if x is already taken):
        if (!isEditMode) {
          int curSeq = int.tryParse(entryNo) ?? 1;
          while (true) {
            final existing = await txn.query(
              'purchase_entries',
              columns: ['entry_no'],
              where: 'entry_no = ? AND IFNULL(is_deleted, 0) = 0',
              whereArgs: [curSeq.toString()],
              limit: 1,
            );
            if (existing.isEmpty) {
              entryNo = curSeq.toString();
              purchaseData['entry_no'] = entryNo;
              break;
            }
            curSeq++; // Automatically advance x -> x + 1
          }
        }

        if (isEditMode) {
          await txn.update(
            'purchase_entries',
            purchaseData,
            where: 'entry_no = ?',
            whereArgs: [entryNo],
          );
          await txn.delete(
            'purchase_items',
            where: 'entry_no = ?',
            whereArgs: [entryNo],
          );
        } else {
          await txn.insert('purchase_entries', purchaseData);
        }

        final updatedItems = <Map<String, dynamic>>[];
        for (var item in items) {
          final itemMap = Map<String, dynamic>.from(item);
          itemMap['entry_no'] = entryNo;
          await txn.insert('purchase_items', itemMap);
          updatedItems.add(itemMap);
        }

        // Update voucher_sequences tracking table locally
        try {
          final match = RegExp(r'(\d+)$').firstMatch(entryNo);
          if (match != null) {
            final seq = int.tryParse(match.group(1)!) ?? 0;
            if (seq > 0 && seq < 1000000) {
              await txn.rawInsert('''
                INSERT INTO voucher_sequences (voucher_type, financial_year, last_sequence)
                VALUES (?, ?, ?)
                ON CONFLICT(voucher_type, financial_year) DO UPDATE SET
                last_sequence = MAX(last_sequence, excluded.last_sequence)
              ''', ['purchase_entries', fy, seq]);
            }
          }
        } catch (_) {}

        AppLogger.instance.info('PURCHASE', 'Purchase invoice $entryNo saved successfully');
        try {
          SupabaseSyncService.instance.pushPurchaseEntry(
            purchaseData,
            updatedItems,
          );
        } catch (_) {}
        return entryNo;
      });
    } catch (e, stack) {
      AppLogger.instance.error('PURCHASE', 'Failed to save purchase entry', error: e, stackTrace: stack);
      rethrow;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }
}
