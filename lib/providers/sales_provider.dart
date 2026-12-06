import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';
import '../database/db_helper.dart';
import '../models/erp_models.dart';
import '../services/server_config_service.dart';
import '../services/supabase_sync_service.dart';
import '../utils/app_logger.dart';

/// Provider handling sales invoice processing, draft saving, sale returns, and sales transactions.
class SalesProvider extends ChangeNotifier {
  bool _isLoading = false;
  bool get isLoading => _isLoading;

  final String _searchQuery = '';
  String get searchQuery => _searchQuery;

  final List<SaleInvoice> _recentSales = [];
  List<SaleInvoice> get recentSales => List.unmodifiable(_recentSales);

  /// Generates the next sequential Sales Entry Number (e.g., 1, 2, 3...)
  Future<String> getNextSaleEntryNo() async {
    final db = await DbHelper.instance.database;

    final result = await db.rawQuery('''
      SELECT entry_no FROM sales_invoices 
      WHERE (IFNULL(is_deleted, 0) = 0)
      ORDER BY CAST(CASE WHEN entry_no LIKE '%_%' THEN SUBSTR(entry_no, INSTR(entry_no, '_') + 1) ELSE entry_no END AS INTEGER) DESC, id DESC LIMIT 1
    ''');

    int localMax = 0;
    if (result.isNotEmpty) {
      final lastNo = result.first['entry_no'].toString().trim();
      final match = RegExp(r'(\d+)$').firstMatch(lastNo);
      if (match != null) {
        localMax = int.tryParse(match.group(1)!) ?? 0;
      }
    }
    if (localMax >= 1000000) localMax = 0;

    // Check voucher_sequences table as well to prevent sequence regression across terminals
    try {
      final seqRes = await db.query(
        'voucher_sequences',
        where: "voucher_type LIKE 'sales_invoices%'",
        limit: 1,
      );
      if (seqRes.isNotEmpty) {
        final lastSeq = (seqRes.first['last_sequence'] as num?)?.toInt() ?? 0;
        if (lastSeq > localMax && lastSeq < 1000000) {
          localMax = lastSeq;
        }
      }
    } catch (_) {}

    return "${localMax + 1}";
  }

  /// Generates the next sequential Sale Return Entry Number (e.g., 1, 2, 3...)
  Future<String> getNextSaleReturnEntryNo() async {
    final db = await DbHelper.instance.database;

    final result = await db.rawQuery('''
      SELECT entry_no FROM sales_return_invoices 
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

  /// Fetches a specific Sales Invoice by ID/EntryNo
  Future<SaleInvoice?> getSaleInvoiceById(String invoiceNo) async {
    final db = await DbHelper.instance.database;
    final rows = await db.query(
      'sales_invoices',
      where: 'entry_no = ? AND is_deleted = 0',
      whereArgs: [invoiceNo],
    );

    if (rows.isEmpty) return null;
    final invoiceMap = Map<String, dynamic>.from(rows.first);

    final itemRows = await db.query(
      'sales_items',
      where: 'invoice_no = ?',
      whereArgs: [invoiceNo],
    );

    List<SaleItem> items = [];
    for (var r in itemRows) {
      final itemMap = Map<String, dynamic>.from(r);
      items.add(SaleItem.fromMap(itemMap));
    }

    invoiceMap['items'] = items;
    return SaleInvoice.fromMap(invoiceMap);
  }

  /// Fetches Sales Invoices within a given date range
  Future<List<SaleInvoice>> fetchSalesInDateRange(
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
      'sales_invoices',
      where: 'date BETWEEN ? AND ? AND is_deleted = 0',
      whereArgs: [fromStr, toStr],
      orderBy: 'date DESC',
      limit: limit,
      offset: offset,
    );

    List<SaleInvoice> list = [];
    for (var r in rows) {
      final map = Map<String, dynamic>.from(r);
      if (loadItems) {
        final itemRows = await db.query(
          'sales_items',
          where: 'invoice_no = ?',
          whereArgs: [map['entry_no']],
        );
        map['items'] = itemRows.map((ir) => SaleItem.fromMap(ir)).toList();
      }
      list.add(SaleInvoice.fromMap(map));
    }

    return list;
  }

  /// Fetches Sale Returns within a given date range
  Future<List<SaleReturnInvoice>> fetchSaleReturnsInDateRange(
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
      'sales_returns',
      where: 'date BETWEEN ? AND ?',
      whereArgs: [fromStr, toStr],
      orderBy: 'date DESC',
      limit: limit,
      offset: offset,
    );

    List<SaleReturnInvoice> list = [];
    for (var r in rows) {
      final map = Map<String, dynamic>.from(r);
      if (loadItems) {
        final itemRows = await db.query(
          'sales_return_items',
          where: 'return_no = ?',
          whereArgs: [map['return_no']],
        );
        map['items'] = itemRows.map((ir) => SaleItem.fromMap(ir)).toList();
      }
      list.add(SaleReturnInvoice.fromMap(map));
    }

    return list;
  }

  /// Saves a sale invoice locally with atomic transaction locking & retry support
  Future<String> saveSale(SaleInvoice sale, {bool isEditMode = false}) async {
    _isLoading = true;
    notifyListeners();

    // Pre-save Cloud Atomic Sequence Lock for new sales (Online-First Central Model):
    if (!isEditMode && ServerConfigService.instance.isConnected) {
      try {
        final fy = sale.financialYear.isNotEmpty ? sale.financialYear : '2026-27';
        final allocated = await SupabaseSyncService.instance
            .allocateRemoteAtomicSequence('sales_invoices', fy)
            .timeout(const Duration(seconds: 3), onTimeout: () => null);
        if (allocated != null && allocated > 0) {
          sale.entryNo = allocated.toString();
        }
      } catch (e) {
        debugPrint('SalesProvider pre-save cloud sequence check error: $e');
      }
    }

    int attempts = 0;
    const maxAttempts = 5;

    while (attempts < maxAttempts) {
      attempts++;
      try {
        final db = await DbHelper.instance.database;
        return await db.transaction((txn) async {
          if (sale.entryNo.isEmpty) {
            sale.entryNo = await getNextSaleEntryNo();
          }

          // If not edit mode, verify if this entry_no is already taken by another terminal write (Auto-fill x -> x + 1)
          if (!isEditMode) {
            int curSeq = int.tryParse(sale.entryNo) ?? 1;
            while (true) {
              final existing = await txn.rawQuery(
                'SELECT 1 FROM sales_invoices WHERE entry_no = ? AND (IFNULL(is_deleted, 0) = 0) LIMIT 1',
                [curSeq.toString()],
              );
              if (existing.isEmpty) {
                sale.entryNo = curSeq.toString();
                break;
              }
              curSeq++; // Automatically advance to x + 1
            }
          }

          final invoiceMap = sale.toMap();
          if (isEditMode) {
            await txn.update(
              'sales_invoices',
              invoiceMap,
              where: 'entry_no = ?',
              whereArgs: [sale.entryNo],
            );
            await txn.delete(
              'sales_items',
              where: 'invoice_no = ?',
              whereArgs: [sale.entryNo],
            );
          } else {
            await txn.insert('sales_invoices', invoiceMap);
          }

          for (var item in sale.items) {
            final itemMap = item.toMap();
            itemMap['invoice_no'] = sale.entryNo;
            await txn.insert('sales_items', itemMap);
          }

          // Update voucher_sequences tracking table atomically
          try {
            final match = RegExp(r'(\d+)$').firstMatch(sale.entryNo);
            if (match != null) {
              final seq = int.tryParse(match.group(1)!) ?? 0;
              if (seq > 0 && seq < 1000000) {
                final fy = sale.financialYear.isNotEmpty ? sale.financialYear : '2026-27';
                await txn.rawInsert('''
                  INSERT INTO voucher_sequences (voucher_type, financial_year, last_sequence)
                  VALUES (?, ?, ?)
                  ON CONFLICT(voucher_type, financial_year) DO UPDATE SET
                  last_sequence = MAX(last_sequence, excluded.last_sequence)
                ''', ['sales_invoices', fy, seq]);
              }
            }
          } catch (_) {}

          AppLogger.instance.info('SALES', 'Sale ${sale.entryNo} saved successfully (Edit: $isEditMode)');
          return sale.entryNo;
        });
      } catch (e, stack) {
        final errStr = e.toString().toLowerCase();
        if ((errStr.contains('locked') || errStr.contains('busy')) && attempts < maxAttempts) {
          AppLogger.instance.warn('SALES', 'Database locked on save sale, retrying attempt $attempts/$maxAttempts...');
          await Future.delayed(Duration(milliseconds: 100 * attempts));
          continue;
        }
        AppLogger.instance.error('SALES', 'Failed to save sale ${sale.entryNo}', error: e, stackTrace: stack);
        rethrow;
      } finally {
        _isLoading = false;
        notifyListeners();
      }
    }

    throw Exception('Failed to save sale invoice after maximum retry attempts');
  }

  /// Online-first save for sales invoices (syncs to Supabase if connected)
  Future<String> saveSaleOnlineFirst(SaleInvoice sale, {bool isEditMode = false}) async {
    final entryNo = await saveSale(sale, isEditMode: isEditMode);
    try {
      final invoiceMap = sale.toMap();
      final itemMaps = sale.items.map((i) => i.toMap()).toList();
      SupabaseSyncService.instance.pushSalesInvoice(
        invoiceMap,
        itemMaps,
      );
    } catch (e) {
      AppLogger.instance.warn('SALES_SYNC', 'Background sync trigger deferred: $e');
    }
    return entryNo;
  }

  /// Soft deletes a sales invoice
  Future<void> deleteSale(String entryNo) async {
    final db = await DbHelper.instance.database;
    await db.update(
      'sales_invoices',
      {'is_deleted': 1},
      where: 'entry_no = ?',
      whereArgs: [entryNo],
    );
    notifyListeners();
  }

  /// Settles payment status on a sales invoice
  Future<void> settleSalePayment(String entryNo, String paymentMode, String remarks) async {
    final db = await DbHelper.instance.database;
    await db.update(
      'sales_invoices',
      {
        'payment_mode': paymentMode,
        'remarks': remarks,
        'payment_status': 'PAID',
      },
      where: 'entry_no = ?',
      whereArgs: [entryNo],
    );
    notifyListeners();
  }

  /// Saves or updates a sale draft in local storage
  Future<void> saveSaleDraft(Map<String, dynamic> data) async {
    final db = await DbHelper.instance.database;
    await db.insert(
      'sale_drafts',
      {
        'id': 'current_draft',
        'data': jsonEncode(data),
        'updated_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Loads current sale draft if exists
  Future<Map<String, dynamic>?> loadSaleDraft() async {
    final db = await DbHelper.instance.database;
    final rows = await db.query('sale_drafts', where: 'id = ?', whereArgs: ['current_draft']);
    if (rows.isNotEmpty && rows.first['data'] != null) {
      try {
        return jsonDecode(rows.first['data'].toString()) as Map<String, dynamic>;
      } catch (_) {}
    }
    return null;
  }

  /// Clears active sale draft
  Future<void> clearSaleDraft() async {
    final db = await DbHelper.instance.database;
    await db.delete('sale_drafts', where: 'id = ?', whereArgs: ['current_draft']);
  }
}
