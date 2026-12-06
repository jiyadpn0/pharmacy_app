import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import '../database/db_helper.dart';
import '../services/server_config_service.dart';
import '../utils/app_formatters.dart';
import 'pharmacy_provider.dart';

/// Read-only report and history query helpers for Part 7 convergence.
/// Kept separate from `pharmacy_provider.dart` to preserve its buffer and add
/// `includeDeleted`, `terminal_id`, and `updated_at` cleanly across reports.
class PharmacyReportQueries {
  PharmacyReportQueries._();

  static Future<List<PurchaseReturnEntry>> fetchPurchaseReturnsInDateRange(
    PharmacyProvider pharmacy,
    DateTime from,
    DateTime to, {
    bool loadItems = true,
    bool includeDeleted = true,
    int? limit,
    int? offset,
  }) async {
    final db = await DbHelper.instance.database;
    final fromDay = DateFormat('yyyy-MM-dd').format(from);
    final toDay = DateFormat('yyyy-MM-dd').format(to);
    final fromBound = fromDay;
    final toBound = '$toDay\u007f';

    final List<dynamic> queryArgs = [fromBound, toBound, pharmacy.selectedFinancialYear];
    final branchSuffix = await DbHelper.buildScopedFilterSuffix(
      db,
      'purchase_return_entries',
      queryArgs,
      branchId: ServerConfigService.instance.storeBranchId,
      filterDeleted: !includeDeleted,
    );

    final List<Map<String, dynamic>> maps = await db.query(
      'purchase_return_entries',
      where:
          "date >= ? AND date <= ? AND (financial_year = ? OR financial_year IS NULL OR financial_year = '')$branchSuffix",
      whereArgs: queryArgs,
      orderBy: 'date DESC',
      limit: limit ?? (offset != null ? -1 : null),
      offset: offset,
    );

    final Map<String, List<PurchaseItem>> itemsMap = {};
    if (loadItems && maps.isNotEmpty) {
      final List<String> ids = maps.map((m) => m['entry_no'].toString()).toList();
      for (int i = 0; i < ids.length; i += 500) {
        final chunk = ids.sublist(i, min(i + 500, ids.length));
        final String placeholders = List.filled(chunk.length, '?').join(',');
        final List<Map<String, dynamic>> itemsData = await db.rawQuery(
          'SELECT * FROM purchase_return_items WHERE entry_no IN ($placeholders)',
          chunk,
        );

        for (final row in itemsData) {
          final en = row['entry_no'].toString();
          itemsMap.putIfAbsent(en, () => []).add(PurchaseItem(
            id: row['product_id']?.toString() ?? '',
            productName: row['product_name']?.toString() ?? '',
            batch: row['batch']?.toString() ?? '',
            expiry: row['expiry']?.toString() ?? '',
            packin: (row['packin'] as num?)?.toInt() ?? 1,
            qty: (row['qty'] as num?)?.toInt() ?? 0,
            fQty: (row['f_qty'] as num?)?.toInt() ?? 0,
            mrp: (row['mrp'] as num?)?.toDouble() ?? 0.0,
            pRate: (row['p_rate'] as num?)?.toDouble() ?? 0.0,
            total: (row['total'] as num?)?.toDouble() ?? 0.0,
            sRate: (row['s_rate'] as num?)?.toDouble() ?? 0.0,
            gstPercent: (row['gst_percent'] as num?)?.toDouble() ?? 0.0,
            discPercent: (row['disc_percent'] as num?)?.toDouble() ?? 0.0,
            reason: row['reason']?.toString() ?? '',
            supplier: row['supplier']?.toString() ?? '',
            hsnCode: row['hsn_code']?.toString() ?? '',
          ));
        }
      }
    }

    return maps.map((p) {
      final DateTime prDate = DateTime.tryParse(p['date']?.toString() ?? '') ?? DateTime.now();
      final String entryNo = p['entry_no']?.toString() ?? '';
      return PurchaseReturnEntry(
        entryNo: entryNo,
        date: prDate,
        supplierName: p['supplier_name']?.toString() ?? '',
        originalPurchaseNo: p['original_purchase_no']?.toString() ?? '',
        doneBy: p['done_by']?.toString() ?? '',
        gstMode: (p['gst_mode'] as num?)?.toInt() ?? 1,
        items: itemsMap[entryNo] ?? [],
        grandTotal: (p['grand_total'] as num?)?.toDouble() ?? 0.0,
        financialYear: (p['financial_year']?.toString().trim().isNotEmpty == true)
            ? p['financial_year'].toString().trim()
            : pharmacy.getCalculatedFY(prDate),
        isDeleted: (p['is_deleted'] as num?)?.toInt() == 1 || p['is_deleted'] == true,
        terminalId: p['terminal_id']?.toString() ?? '',
        updatedAt: p['updated_at']?.toString() ?? '',
      );
    }).toList();
  }

  static Future<List<SaleReturnInvoice>> fetchSaleReturnsInDateRange(
    PharmacyProvider pharmacy,
    DateTime from,
    DateTime to, {
    bool loadItems = true,
    bool includeDeleted = true,
    int? limit,
    int? offset,
  }) async {
    final db = await DbHelper.instance.database;
    final fromDay = DateFormat('yyyy-MM-dd').format(from);
    final toDay = DateFormat('yyyy-MM-dd').format(to);
    final fromBound = fromDay;
    final toBound = '$toDay\u007f';

    final List<dynamic> queryArgs = [fromBound, toBound, pharmacy.selectedFinancialYear];
    final branchSuffix = await DbHelper.buildScopedFilterSuffix(
      db,
      'sales_return_invoices',
      queryArgs,
      branchId: ServerConfigService.instance.storeBranchId,
      filterDeleted: !includeDeleted,
    );

    final List<Map<String, dynamic>> maps = await db.query(
      'sales_return_invoices',
      where:
          "date >= ? AND date <= ? AND (financial_year = ? OR financial_year IS NULL OR financial_year = '')$branchSuffix",
      whereArgs: queryArgs,
      orderBy: 'date DESC',
      limit: limit ?? (offset != null ? -1 : null),
      offset: offset,
    );

    final Map<String, List<SaleItem>> itemsMap = {};
    if (loadItems && maps.isNotEmpty) {
      final List<String> ids = maps.map((m) => m['entry_no'].toString()).toList();
      for (int i = 0; i < ids.length; i += 500) {
        final chunk = ids.sublist(i, min(i + 500, ids.length));
        final String placeholders = List.filled(chunk.length, '?').join(',');
        final List<Map<String, dynamic>> itemsData = await db.rawQuery(
          'SELECT * FROM sales_return_items WHERE return_no IN ($placeholders)',
          chunk,
        );

        for (final row in itemsData) {
          final en = row['return_no'].toString();
          final pId = row['product_id']?.toString() ?? '';
          final pBatch = row['batch_number']?.toString() ?? '';

          final int qVal = (row['qty'] as num?)?.toInt() ?? (row['quantity'] as num?)?.toInt() ?? 0;
          final int pVal = (row['packing'] as num?)?.toInt() ?? (row['packin'] as num?)?.toInt() ?? 1;
          final double mrpVal = (row['mrp'] as num?)?.toDouble() ?? 0.0;
          final double sRateVal = (row['sale_rate'] as num?)?.toDouble() ?? 0.0;
          final double discPctVal = (row['disc_percent'] as num?)?.toDouble() ?? 0.0;
          final double discAmtVal = (row['disc_amt'] as num?)?.toDouble() ?? 0.0;
          final double gstPctVal = (row['gst_percent'] as num?)?.toDouble() ?? 12.0;

          itemsMap.putIfAbsent(en, () => []).add(SaleItem(
            product: Product(
              id: pId,
              name: row['product_name']?.toString() ?? 'Unknown',
              batch: pBatch,
              expiry: row['expiry_date']?.toString() ?? '',
              mrp: mrpVal,
              salePrice: sRateVal,
              purchaseRate: (row['purchase_rate'] as num?)?.toDouble() ?? 0.0,
              landingCost: (row['landing_cost'] as num?)?.toDouble() ?? 0.0,
              gstPercent: gstPctVal,
              packSize: pVal,
              hsnCode: row['hsn_code']?.toString() ?? '',
            ),
            qty: qVal,
            packin: pVal,
            mrp: mrpVal,
            sRate: sRateVal,
            taxableSP: sRateVal,
            discPercent: discPctVal,
            discAmt: discAmtVal,
            gstPercent: gstPctVal,
            gstAmt: (row['gst_amt'] as num?)?.toDouble() ?? 0.0,
            total: (row['total'] as num?)?.toDouble() ?? 0.0,
          ));
        }
      }
    }

    return maps.map((s) {
      final DateTime srDate = DateTime.tryParse(s['date']?.toString() ?? '') ?? DateTime.now();
      final String entryNo = s['entry_no']?.toString() ?? '';
      return SaleReturnInvoice(
        entryNo: entryNo,
        date: srDate,
        customerAcc: s['customer_acc']?.toString() ?? 'Cash',
        patient: s['patient']?.toString() ?? 'General',
        doctor: s['doctor']?.toString() ?? 'Unknown',
        originalInvoiceNo: s['original_invoice_no']?.toString() ?? '',
        items: itemsMap[entryNo] ?? [],
        subTotal: (s['sub_total'] as num?)?.toDouble() ?? 0.0,
        discount: (s['discount'] as num?)?.toDouble() ?? 0.0,
        roundOff: (s['round_off'] as num?)?.toDouble() ?? 0.0,
        grandTotal: (s['grand_total'] as num?)?.toDouble() ?? 0.0,
        narration: s['narration']?.toString() ?? '',
        gstMode: (s['gst_mode'] as num?)?.toInt() ?? 1,
        financialYear: (s['financial_year']?.toString().trim().isNotEmpty == true)
            ? s['financial_year'].toString().trim()
            : pharmacy.getCalculatedFY(srDate),
        isDeleted: (s['is_deleted'] as num?)?.toInt() == 1 || s['is_deleted'] == true,
        terminalId: s['terminal_id']?.toString() ?? '',
        updatedAt: s['updated_at']?.toString() ?? '',
      );
    }).toList();
  }

  static Future<List<PurchaseEntry>> fetchPurchasesInDateRange(
    PharmacyProvider pharmacy,
    DateTime from,
    DateTime to, {
    bool loadItems = true,
    bool includeDeleted = true,
    int? limit,
    int? offset,
  }) async {
    final db = await DbHelper.instance.database;
    final fromDay = DateFormat('yyyy-MM-dd').format(from);
    final toDay = DateFormat('yyyy-MM-dd').format(to);
    final fromBound = fromDay;
    final toBound = '$toDay\u007f';

    final List<dynamic> queryArgs = [fromBound, toBound, pharmacy.selectedFinancialYear];
    final branchSuffix = await DbHelper.buildScopedFilterSuffix(
      db,
      'purchase_entries',
      queryArgs,
      branchId: ServerConfigService.instance.storeBranchId,
      filterDeleted: !includeDeleted,
    );

    final List<Map<String, dynamic>> maps = await db.query(
      'purchase_entries',
      where:
          "date >= ? AND date <= ? AND (financial_year = ? OR financial_year IS NULL OR financial_year = '')$branchSuffix",
      whereArgs: queryArgs,
      orderBy: 'date DESC',
      limit: limit ?? (offset != null ? -1 : null),
      offset: offset,
    );

    final Map<String, List<PurchaseItem>> itemsMap = {};
    if (loadItems && maps.isNotEmpty) {
      final List<String> ids = maps.map((m) => m['entry_no'].toString()).toList();
      for (int i = 0; i < ids.length; i += 500) {
        final chunk = ids.sublist(i, min(i + 500, ids.length));
        final String placeholders = List.filled(chunk.length, '?').join(',');
        final List<Map<String, dynamic>> itemsData = await db.rawQuery(
          'SELECT * FROM purchase_items WHERE entry_no IN ($placeholders)',
          chunk,
        );

        for (final row in itemsData) {
          final en = row['entry_no'].toString();
          itemsMap.putIfAbsent(en, () => []).add(PurchaseItem(
            id: row['product_id']?.toString() ?? '',
            productName: row['product_name']?.toString() ?? '',
            extra: row['extra']?.toString() ?? '',
            batch: row['batch']?.toString() ?? '',
            expiry: row['expiry']?.toString() ?? '',
            packin: (row['packin'] as num?)?.toInt() ?? 1,
            qty: (row['qty'] as num?)?.toInt() ?? 0,
            fQty: (row['f_qty'] as num?)?.toInt() ?? 0,
            mrp: (row['mrp'] as num?)?.toDouble() ?? 0.0,
            pRate: (row['p_rate'] as num?)?.toDouble() ?? 0.0,
            gross: (row['gross'] as num?)?.toDouble() ?? 0.0,
            discPercent: (row['disc_percent'] as num?)?.toDouble() ?? 0.0,
            discAmt: (row['disc_amt'] as num?)?.toDouble() ?? 0.0,
            net: (row['net'] as num?)?.toDouble() ?? 0.0,
            gstPercent: (row['gst_percent'] as num?)?.toDouble() ?? 0.0,
            gstAmt: (row['gst_amt'] as num?)?.toDouble() ?? 0.0,
            total: (row['total'] as num?)?.toDouble() ?? 0.0,
            sRate: (row['s_rate'] as num?)?.toDouble() ?? 0.0,
            lCost: (row['l_cost'] as num?)?.toDouble() ?? 0.0,
            hsnCode: row['hsn_code']?.toString() ?? '',
          ));
        }
      }
    }

    return maps.map((p) {
      final DateTime purDate = DateTime.tryParse(p['date']?.toString() ?? '') ?? DateTime.now();
      final String entryNo = p['entry_no']?.toString() ?? '';
      return PurchaseEntry(
        entryNo: entryNo,
        date: purDate,
        supplierName: p['supplier_name']?.toString() ?? '',
        supInvNo: cleanInvoiceNo(p['sup_inv_no']),
        supInvDate: p['sup_inv_date'] != null
            ? (DateTime.tryParse(p['sup_inv_date'].toString()) ?? purDate)
            : purDate,
        doneBy: p['done_by']?.toString() ?? '',
        invTotal: (p['inv_total'] as num?)?.toDouble() ?? 0.0,
        remarks: p['remarks']?.toString() ?? '',
        days: (p['days'] as num?)?.toInt() ?? 0,
        items: itemsMap[entryNo] ?? [],
        subTotal: (p['sub_total'] as num?)?.toDouble() ?? 0.0,
        discount: (p['discount'] as num?)?.toDouble() ?? 0.0,
        otherCharge: (p['other_charge'] as num?)?.toDouble() ?? 0.0,
        roundOff: (p['round_off'] as num?)?.toDouble() ?? 0.0,
        grandTotal: (p['grand_total'] as num?)?.toDouble() ?? 0.0,
        financialYear: (p['financial_year']?.toString().trim().isNotEmpty == true)
            ? p['financial_year'].toString().trim()
            : pharmacy.getCalculatedFY(purDate),
        isDeleted: (p['is_deleted'] as num?)?.toInt() == 1 || p['is_deleted'] == true,
        taxType: p['tax_type']?.toString() ?? 'Gst',
        paymentStatus: (p['payment_status'] as num?)?.toInt() ?? 0,
        paymentMode: p['payment_mode']?.toString(),
        paymentRemarks: p['payment_remarks']?.toString(),
        paymentDate: p['payment_date'] != null
            ? DateTime.tryParse(p['payment_date'].toString())
            : null,
        paidAmount: (p['paid_amount'] as num?)?.toDouble() ?? 0.0,
        terminalId: p['terminal_id']?.toString() ?? '',
        updatedAt: p['updated_at']?.toString() ?? '',
      );
    }).toList();
  }

  static Future<List<StockAdjustment>> fetchStockAdjustmentsInDateRange(
    PharmacyProvider pharmacy,
    DateTime from,
    DateTime to, {
    bool includeDeleted = true,
  }) async {
    final db = await DbHelper.instance.database;
    final fromDay = DateFormat('yyyy-MM-dd').format(from);
    final toDay = DateFormat('yyyy-MM-dd').format(to);
    final fromBound = fromDay;
    final toBound = '$toDay\u007f';

    final List<dynamic> queryArgs = [fromBound, toBound, pharmacy.selectedFinancialYear];
    final branchSuffix = await DbHelper.buildScopedFilterSuffix(
      db,
      'stock_adjustments',
      queryArgs,
      branchId: ServerConfigService.instance.storeBranchId,
      filterDeleted: !includeDeleted,
    );

    final List<Map<String, dynamic>> rows = await db.query(
      'stock_adjustments',
      where:
          "date >= ? AND date <= ? AND (financial_year = ? OR financial_year IS NULL OR financial_year = '')$branchSuffix",
      whereArgs: queryArgs,
      orderBy: 'date DESC',
    );

    final Map<String, List<StockAdjustmentItem>> itemsMap = {};
    if (rows.isNotEmpty) {
      final List<String> ids = rows.map((m) => m['entry_no'].toString()).toList();
      final Map<String, Product> batchLookup = {
        for (final prod in pharmacy.products)
          '${prod.id}|${prod.batch.trim().toUpperCase()}': prod,
      };
      final Map<String, Product> idLookup = {
        for (final prod in pharmacy.productMaster) prod.id: prod,
      };

      for (int i = 0; i < ids.length; i += 500) {
        final chunk = ids.sublist(i, min(i + 500, ids.length));
        final String placeholders = List.filled(chunk.length, '?').join(',');
        final List<Map<String, dynamic>> itemRows = await db.rawQuery(
          'SELECT * FROM stock_adjustment_items WHERE adjustment_no IN ($placeholders)',
          chunk,
        );

        for (final row in itemRows) {
          final en = row['adjustment_no']?.toString() ?? '';
          final pId = row['product_id']?.toString() ?? '';
          final bNo = (row['batch_number'] ?? '').toString().trim();
          final prod = batchLookup['$pId|${bNo.toUpperCase()}'] ??
              idLookup[pId] ??
              Product(id: pId, name: pId, batch: bNo);
          itemsMap.putIfAbsent(en, () => []).add(StockAdjustmentItem(
            product: Product(
              id: prod.id,
              name: prod.name,
              batch: bNo,
              expiry: prod.expiry,
              mrp: prod.mrp,
              salePrice: prod.salePrice,
              purchaseRate: (row['purchase_rate'] as num?)?.toDouble() ?? prod.purchaseRate,
              packSize: prod.packSize,
              stock: prod.stock,
              hsnCode: prod.hsnCode,
              gstPercent: prod.gstPercent,
            ),
            qty: (row['qty'] as num?)?.toInt() ?? 0,
            purchaseRate: (row['purchase_rate'] as num?)?.toDouble() ?? 0.0,
            total: (row['total'] as num?)?.toDouble() ?? 0.0,
          ));
        }
      }
    }

    return rows.map((a) {
      final DateTime dt = DateTime.tryParse(a['date']?.toString() ?? '') ?? DateTime.now();
      final String rawEn = a['entry_no']?.toString() ?? '';
      return StockAdjustment(
        entryNo: rawEn,
        date: dt,
        doneBy: a['done_by']?.toString() ?? '',
        reason: a['reason']?.toString() ?? '',
        items: itemsMap[rawEn] ?? [],
        grandTotal: (a['grand_total'] as num?)?.toDouble() ?? 0.0,
        financialYear: (a['financial_year']?.toString().trim().isNotEmpty == true)
            ? a['financial_year'].toString().trim()
            : pharmacy.getCalculatedFY(dt),
        isDeleted: (a['is_deleted'] as num?)?.toInt() == 1 || a['is_deleted'] == true,
        terminalId: a['terminal_id']?.toString() ?? '',
        updatedAt: a['updated_at']?.toString() ?? '',
      );
    }).toList();
  }

  /// Fetches terminal_id and updated_at metadata for sales invoices in a date range,
  /// keyed by both raw entry_no and cleanEntryNo(entry_no).
  static Future<Map<String, Map<String, String>>> fetchSaleTerminalMetadataInDateRange(
    DateTime from,
    DateTime to,
  ) async {
    final Map<String, Map<String, String>> result = {};
    try {
      final db = await DbHelper.instance.database;
      final fromDay = DateFormat('yyyy-MM-dd').format(from);
      final toDay = DateFormat('yyyy-MM-dd').format(to);
      final List<dynamic> metaArgs = [fromDay, '$toDay\u007f'];
      final branchSuffix = await DbHelper.buildScopedFilterSuffix(
        db,
        'sales_invoices',
        metaArgs,
        branchId: ServerConfigService.instance.storeBranchId,
        filterDeleted: false,
      );
      final rows = await db.rawQuery(
        'SELECT entry_no, terminal_id, updated_at FROM sales_invoices WHERE date >= ? AND date <= ?$branchSuffix',
        metaArgs,
      );
      for (final r in rows) {
        final rawNo = r['entry_no']?.toString().trim() ?? '';
        if (rawNo.isEmpty) continue;
        final meta = {
          'terminal_id': r['terminal_id']?.toString() ?? '',
          'updated_at': r['updated_at']?.toString() ?? '',
        };
        result[rawNo] = meta;
        final clean = cleanEntryNo(rawNo);
        if (clean.isNotEmpty) {
          result[clean] = meta;
        }
      }
    } catch (e) {
      debugPrint('fetchSaleTerminalMetadataInDateRange error: $e');
    }
    return result;
  }

  static Future<List<Map<String, dynamic>>> getProductPurchaseHistoryWithTerminal(
    String productName, {
    String? productId,
  }) async {
    final db = await DbHelper.instance.database;
    final cleanName = productName.trim();
    final cleanId = productId?.trim() ?? '';
    final hasId = cleanId.isNotEmpty;

    final String whereClause = hasId
        ? '(i.product_id = ? OR (i.product_name IS NOT NULL AND i.product_name = ? COLLATE NOCASE))'
        : 'TRIM(i.product_name) = ? COLLATE NOCASE';
    final List<dynamic> whereArgs = hasId ? [cleanId, cleanName] : [cleanName];
    final branchSuffix = await DbHelper.buildScopedFilterSuffix(
      db,
      'purchase_entries',
      whereArgs,
      branchId: ServerConfigService.instance.storeBranchId,
      tableAlias: 'e',
    );

    return await db.rawQuery('''
      SELECT e.entry_no,
             IFNULL(e.terminal_id, '') as terminal_id,
             e.date,
             e.supplier_name,
             e.financial_year,
             i.qty,
             i.f_qty,
             i.p_rate, i.mrp, i.s_rate, i.batch, i.expiry,
             i.l_cost, i.disc_percent, i.packin
      FROM purchase_items i
      JOIN purchase_entries e ON i.entry_no = e.entry_no
      WHERE $whereClause$branchSuffix
      ORDER BY e.date DESC, CAST(SUBSTR(SUBSTR(e.entry_no, INSTR(e.entry_no, '_') + 1), INSTR(SUBSTR(e.entry_no, INSTR(e.entry_no, '_') + 1), '-') + 1) AS INTEGER) DESC
      LIMIT 30
    ''', whereArgs);
  }

  static Future<List<Map<String, dynamic>>> getProductSaleHistoryWithTerminal(
    String productName, {
    String? productId,
  }) async {
    final db = await DbHelper.instance.database;
    try {
      final cleanName = productName.trim();
      final cleanId = productId?.trim() ?? '';
      final hasId = cleanId.isNotEmpty;

      String whereClause;
      List<dynamic> whereArgs;

      if (hasId) {
        whereClause =
            'WHERE (i.product_id = ? OR (p.name = ? COLLATE NOCASE OR i.product_name = ? COLLATE NOCASE))';
        whereArgs = [cleanId, cleanName, cleanName];
      } else {
        whereClause =
            'WHERE (p.name = ? COLLATE NOCASE OR i.product_name = ? COLLATE NOCASE)';
        whereArgs = [cleanName, cleanName];
      }
      final branchSuffix = await DbHelper.buildScopedFilterSuffix(
        db,
        'sales_invoices',
        whereArgs,
        branchId: ServerConfigService.instance.storeBranchId,
        tableAlias: 'e',
      );

      return await db.rawQuery('''
        SELECT i.invoice_no as entry_no,
               IFNULL(e.terminal_id, '') as terminal_id,
               e.date, e.financial_year, i.batch_number as batch, i.expiry_date as expiry,
               i.qty, 0 as f_qty, i.mrp, i.s_rate, i.supplier_name, e.doctor, e.patient, i.disc_percent
        FROM sales_items i
        JOIN sales_invoices e ON i.invoice_no = e.entry_no
        LEFT JOIN product_master p ON i.product_id = p.id
        $whereClause$branchSuffix
        ORDER BY e.date DESC, CAST(SUBSTR(SUBSTR(e.entry_no, INSTR(e.entry_no, '_') + 1), INSTR(SUBSTR(e.entry_no, INSTR(e.entry_no, '_') + 1), '-') + 1) AS INTEGER) DESC
        LIMIT 30
      ''', whereArgs);
    } catch (e) {
      debugPrint('Error fetching sales history with terminal: $e');
      return [];
    }
  }
}
