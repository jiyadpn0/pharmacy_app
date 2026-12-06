import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../database/db_helper.dart';
import 'server_config_service.dart';

class BlockingEntryItem {
  final String entryType; // 'Sales', 'Purchase Return', 'Stock Adjustment', 'Damage / Write-Off'
  final String entryNo;
  final String date;
  final String partyName;
  final String batchNumber;
  final int qtyConsumed;
  final String terminalId;

  const BlockingEntryItem({
    required this.entryType,
    required this.entryNo,
    required this.date,
    required this.partyName,
    required this.batchNumber,
    required this.qtyConsumed,
    this.terminalId = '',
  });

  String get formattedDate {
    final dt = DateTime.tryParse(date);
    if (dt != null) {
      final d = dt.day.toString().padLeft(2, '0');
      final m = dt.month.toString().padLeft(2, '0');
      final y = dt.year.toString();
      return '$d/$m/$y';
    }
    return date.length >= 10 ? date.substring(0, 10) : date;
  }

  String toLineString() {
    final pcPart = terminalId.trim().isNotEmpty ? ' | PC: $terminalId' : '';
    final partyPart = partyName.trim().isNotEmpty ? ' | $partyName' : '';
    return '$entryType #$entryNo | $formattedDate | -$qtyConsumed units$partyPart$pcPart';
  }
}

class BlockingEntriesException implements Exception {
  final String title;
  final String message;
  final String productName;
  final String batchNumber;
  final int availableQty;
  final int requiredQty;
  final List<BlockingEntryItem> entries;

  const BlockingEntriesException({
    this.title = 'Action Blocked — Stock Already Consumed',
    required this.message,
    this.productName = '',
    this.batchNumber = '',
    this.availableQty = 0,
    this.requiredQty = 0,
    this.entries = const [],
  });

  String formattedList() {
    if (entries.isEmpty) return '';
    final buf = StringBuffer();
    for (int i = 0; i < entries.length; i++) {
      buf.writeln('${i + 1}. ${entries[i].toLineString()}');
    }
    return buf.toString().trimRight();
  }

  @override
  String toString() {
    final listText = formattedList();
    if (listText.isEmpty) return message;
    return '$message\n\nDependent Entries (${entries.length}):\n$listText';
  }
}

/// Inspects both local SQLite and live Supabase Cloud to list EVERY active downstream
/// entry (Sales, Purchase Return, Negative Stock Adjustment, Damage/Write-Off)
/// 1-by-1 whenever a Delete or Edit stock reduction is blocked.
class BlockingDependencyService {
  static final BlockingDependencyService instance = BlockingDependencyService._internal();
  BlockingDependencyService._internal();

  Future<List<BlockingEntryItem>> findBlockingEntriesForBatch({
    required String productId,
    String productName = '',
    required String batchNumber,
    String? excludeEntryType,
    String? excludeEntryNo,
  }) async {
    final Map<String, BlockingEntryItem> deduped = {};
    final cleanProdId = productId.trim();
    final cleanProdName = productName.trim();
    final cleanBatch = batchNumber.trim().toLowerCase();
    final cleanExclType = (excludeEntryType ?? '').trim().toLowerCase();
    final cleanExclNo = (excludeEntryNo ?? '').trim().toLowerCase();

    void addItem(BlockingEntryItem item) {
      if (cleanExclNo.isNotEmpty &&
          item.entryNo.trim().toLowerCase() == cleanExclNo &&
          (cleanExclType.isEmpty || item.entryType.toLowerCase().contains(cleanExclType))) {
        return;
      }
      final key = '${item.entryType}|${item.entryNo.trim()}|${item.batchNumber.trim().toLowerCase()}';
      if (!deduped.containsKey(key)) {
        deduped[key] = item;
      } else {
        final prev = deduped[key]!;
        deduped[key] = BlockingEntryItem(
          entryType: prev.entryType,
          entryNo: prev.entryNo,
          date: prev.date.isNotEmpty ? prev.date : item.date,
          partyName: prev.partyName.isNotEmpty ? prev.partyName : item.partyName,
          batchNumber: prev.batchNumber,
          qtyConsumed: prev.qtyConsumed > item.qtyConsumed ? prev.qtyConsumed : item.qtyConsumed,
          terminalId: prev.terminalId.isNotEmpty ? prev.terminalId : item.terminalId,
        );
      }
    }

    // 1. Query Local SQLite first
    if (!kIsWeb) {
      try {
        final db = await DbHelper.instance.database;

        // 1a. Active Sales Invoices
        final salesRows = await db.rawQuery('''
          SELECT s.entry_no, s.date, s.patient, IFNULL(s.terminal_id, '') AS terminal_id,
                 si.batch_number, SUM(IFNULL(si.qty, 0) + IFNULL(si.f_qty, 0)) AS consumed_qty
          FROM sales_items si
          JOIN sales_invoices s ON (si.invoice_no = s.entry_no OR si.invoice_no = s.invoice_no)
          WHERE IFNULL(s.is_deleted, 0) = 0
            AND (si.product_id = ? OR (? != '' AND LOWER(TRIM(si.product_name)) = LOWER(?)))
            AND LOWER(TRIM(si.batch_number)) = ?
          GROUP BY s.entry_no, s.date, s.patient, s.terminal_id, si.batch_number
          ORDER BY s.date DESC, CAST(s.entry_no AS INTEGER) DESC
        ''', [cleanProdId, cleanProdName, cleanProdName, cleanBatch]);

        for (final r in salesRows) {
          final qty = (r['consumed_qty'] as num?)?.toInt() ?? 0;
          if (qty <= 0) continue;
          addItem(BlockingEntryItem(
            entryType: 'Sales',
            entryNo: r['entry_no']?.toString() ?? '',
            date: r['date']?.toString() ?? '',
            partyName: (r['patient']?.toString().trim().isNotEmpty == true)
                ? 'Patient: ${r['patient']}'
                : '',
            batchNumber: r['batch_number']?.toString() ?? batchNumber,
            qtyConsumed: qty,
            terminalId: r['terminal_id']?.toString() ?? '',
          ));
        }

        // 1b. Active Purchase Returns
        final prRows = await db.rawQuery('''
          SELECT pr.entry_no, pr.date, pr.supplier_name, IFNULL(pr.terminal_id, '') AS terminal_id,
                 pri.batch,
                 SUM(((IFNULL(pri.qty, 0) + IFNULL(pri.f_qty, 0)) * CASE WHEN IFNULL(pri.packin, 1) > 0 THEN IFNULL(pri.packin, 1) ELSE 1 END) + IFNULL(pri.loose_qty, 0)) AS consumed_qty
          FROM purchase_return_items pri
          JOIN purchase_return_entries pr ON pri.entry_no = pr.entry_no
          WHERE IFNULL(pr.is_deleted, 0) = 0
            AND (IFNULL(pri.product_id, '') = ? OR (? != '' AND LOWER(TRIM(pri.product_name)) = LOWER(?)))
            AND LOWER(TRIM(pri.batch)) = ?
          GROUP BY pr.entry_no, pr.date, pr.supplier_name, pr.terminal_id, pri.batch
          ORDER BY pr.date DESC
        ''', [cleanProdId, cleanProdName, cleanProdName, cleanBatch]);

        for (final r in prRows) {
          final qty = (r['consumed_qty'] as num?)?.toInt() ?? 0;
          if (qty <= 0) continue;
          addItem(BlockingEntryItem(
            entryType: 'Purchase Return',
            entryNo: r['entry_no']?.toString() ?? '',
            date: r['date']?.toString() ?? '',
            partyName: (r['supplier_name']?.toString().trim().isNotEmpty == true)
                ? 'Supplier: ${r['supplier_name']}'
                : '',
            batchNumber: r['batch']?.toString() ?? batchNumber,
            qtyConsumed: qty,
            terminalId: r['terminal_id']?.toString() ?? '',
          ));
        }

        // 1c. Active Negative Stock Adjustments
        final adjRows = await db.rawQuery('''
          SELECT sa.entry_no, sa.date, sa.reason, IFNULL(sa.terminal_id, '') AS terminal_id,
                 sai.batch_number, SUM(ABS(sai.qty)) AS consumed_qty
          FROM stock_adjustment_items sai
          JOIN stock_adjustments sa ON sai.adjustment_no = sa.entry_no
          WHERE IFNULL(sa.is_deleted, 0) = 0
            AND sai.qty < 0
            AND sai.product_id = ?
            AND LOWER(TRIM(sai.batch_number)) = ?
          GROUP BY sa.entry_no, sa.date, sa.reason, sa.terminal_id, sai.batch_number
          ORDER BY sa.date DESC
        ''', [cleanProdId, cleanBatch]);

        for (final r in adjRows) {
          final qty = (r['consumed_qty'] as num?)?.toInt() ?? 0;
          if (qty <= 0) continue;
          addItem(BlockingEntryItem(
            entryType: 'Stock Adjustment',
            entryNo: r['entry_no']?.toString() ?? '',
            date: r['date']?.toString() ?? '',
            partyName: (r['reason']?.toString().trim().isNotEmpty == true)
                ? 'Reason: ${r['reason']}'
                : '',
            batchNumber: r['batch_number']?.toString() ?? batchNumber,
            qtyConsumed: qty,
            terminalId: r['terminal_id']?.toString() ?? '',
          ));
        }

        // 1d. Active Damage / Expiry Write-Offs
        final woRows = await db.rawQuery('''
          SELECT id, date, reason, IFNULL(terminal_id, '') AS terminal_id,
                 batch_number, IFNULL(quantity, 0) AS consumed_qty
          FROM stock_write_offs
          WHERE IFNULL(is_deleted, 0) = 0
            AND product_id = ?
            AND LOWER(TRIM(batch_number)) = ?
          ORDER BY date DESC
        ''', [cleanProdId, cleanBatch]);

        for (final r in woRows) {
          final qty = (r['consumed_qty'] as num?)?.toInt() ?? 0;
          if (qty <= 0) continue;
          addItem(BlockingEntryItem(
            entryType: 'Damage / Write-Off',
            entryNo: r['id']?.toString() ?? '',
            date: r['date']?.toString() ?? '',
            partyName: (r['reason']?.toString().trim().isNotEmpty == true)
                ? 'Reason: ${r['reason']}'
                : '',
            batchNumber: r['batch_number']?.toString() ?? batchNumber,
            qtyConsumed: qty,
            terminalId: r['terminal_id']?.toString() ?? '',
          ));
        }
      } catch (e) {
        debugPrint('BlockingDependencyService local query error: $e');
      }
    }

    // 2. Also query Live Supabase Cloud so cross-PC consumptions are listed immediately
    final config = ServerConfigService.instance;
    if (!config.isOfflineModeSelected &&
        config.supabaseUrl.isNotEmpty &&
        config.supabaseAnonKey.isNotEmpty &&
        cleanProdId.isNotEmpty) {
      final cleanUrl = ServerConfigService.cleanServerUrl(config.supabaseUrl);
      try {
        final salesItemsUri = Uri.parse(
          '$cleanUrl/rest/v1/sales_items?product_id=eq.${Uri.encodeComponent(cleanProdId)}&select=invoice_no,batch_number,qty,quantity,f_qty&limit=200',
        );
        final sRes = await config.httpClient
            .get(salesItemsUri, headers: config.restHeaders)
            .timeout(const Duration(seconds: 4));
        if (sRes.statusCode == 200) {
          final List items = jsonDecode(sRes.body) as List;
          final matching = items.where((it) =>
              (it['batch_number'] ?? '').toString().trim().toLowerCase() == cleanBatch).toList();
          if (matching.isNotEmpty) {
            final invNos = matching
                .map((it) => it['invoice_no']?.toString().trim() ?? '')
                .where((n) => n.isNotEmpty)
                .toSet()
                .toList();
            if (invNos.isNotEmpty) {
              final inVal = invNos.map(Uri.encodeComponent).join(',');
              final invUri = Uri.parse(
                '$cleanUrl/rest/v1/sales_invoices?entry_no=in.($inVal)&or=(is_deleted.eq.0,is_deleted.is.null)&select=entry_no,date,patient,terminal_id',
              );
              final invRes = await config.httpClient
                  .get(invUri, headers: config.restHeaders)
                  .timeout(const Duration(seconds: 4));
              if (invRes.statusCode == 200) {
                final List headers = jsonDecode(invRes.body) as List;
                final Map<String, Map<String, dynamic>> activeMap = {
                  for (final h in headers)
                    if (h is Map && h['entry_no'] != null)
                      h['entry_no'].toString(): Map<String, dynamic>.from(h),
                };
                final Map<String, int> qtyByInv = {};
                for (final it in matching) {
                  final invNo = it['invoice_no']?.toString().trim() ?? '';
                  if (!activeMap.containsKey(invNo)) continue;
                  final q = ((it['qty'] ?? it['quantity'] ?? 0) as num).toInt() +
                      ((it['f_qty'] ?? 0) as num).toInt();
                  qtyByInv[invNo] = (qtyByInv[invNo] ?? 0) + q;
                }
                for (final e in qtyByInv.entries) {
                  final hdr = activeMap[e.key]!;
                  addItem(BlockingEntryItem(
                    entryType: 'Sales',
                    entryNo: e.key,
                    date: hdr['date']?.toString() ?? '',
                    partyName: (hdr['patient']?.toString().trim().isNotEmpty == true)
                        ? 'Patient: ${hdr['patient']}'
                        : '',
                    batchNumber: batchNumber,
                    qtyConsumed: e.value,
                    terminalId: hdr['terminal_id']?.toString() ?? '',
                  ));
                }
              }
            }
          }
        }
      } catch (_) {}

      try {
        final woUri = Uri.parse(
          '$cleanUrl/rest/v1/stock_write_offs?product_id=eq.${Uri.encodeComponent(cleanProdId)}&or=(is_deleted.eq.0,is_deleted.is.null)&select=id,date,reason,terminal_id,batch_number,quantity&limit=100',
        );
        final woRes = await config.httpClient
            .get(woUri, headers: config.restHeaders)
            .timeout(const Duration(seconds: 4));
        if (woRes.statusCode == 200) {
          final List rows = jsonDecode(woRes.body) as List;
          for (final r in rows) {
            if ((r['batch_number'] ?? '').toString().trim().toLowerCase() != cleanBatch) continue;
            final qty = (r['quantity'] as num?)?.toInt() ?? 0;
            if (qty <= 0) continue;
            addItem(BlockingEntryItem(
              entryType: 'Damage / Write-Off',
              entryNo: r['id']?.toString() ?? '',
              date: r['date']?.toString() ?? '',
              partyName: (r['reason']?.toString().trim().isNotEmpty == true)
                  ? 'Reason: ${r['reason']}'
                  : '',
              batchNumber: r['batch_number']?.toString() ?? batchNumber,
              qtyConsumed: qty,
              terminalId: r['terminal_id']?.toString() ?? '',
            ));
          }
        }
      } catch (_) {}
    }

    final result = deduped.values.toList();
    result.sort((a, b) {
      final cmpDate = b.date.compareTo(a.date);
      if (cmpDate != 0) return cmpDate;
      final na = int.tryParse(a.entryNo) ?? 0;
      final nb = int.tryParse(b.entryNo) ?? 0;
      if (na != nb) return nb.compareTo(na);
      return b.entryNo.compareTo(a.entryNo);
    });
    return result;
  }

  Future<BlockingEntriesException> buildBlockingException({
    required String actionLabel,
    required String productId,
    String productName = '',
    required String batchNumber,
    required int availableQty,
    required int requiredQty,
    String? excludeEntryType,
    String? excludeEntryNo,
  }) async {
    String resolvedName = productName.trim();
    if (resolvedName.isEmpty && productId.isNotEmpty && !kIsWeb) {
      try {
        final db = await DbHelper.instance.database;
        final res = await db.query(
          'product_master',
          columns: ['name'],
          where: 'id = ?',
          whereArgs: [productId],
          limit: 1,
        );
        if (res.isNotEmpty) {
          resolvedName = res.first['name']?.toString() ?? productId;
        }
      } catch (_) {}
    }
    if (resolvedName.isEmpty) resolvedName = productId;

    final entries = await findBlockingEntriesForBatch(
      productId: productId,
      productName: resolvedName,
      batchNumber: batchNumber,
      excludeEntryType: excludeEntryType,
      excludeEntryNo: excludeEntryNo,
    );

    final shortfall = requiredQty - availableQty;
    final msg =
        "Cannot $actionLabel: '$resolvedName' (Batch: $batchNumber) needs $requiredQty units reversed/deducted, but only $availableQty units are left in stock"
        "${shortfall > 0 ? ' ($shortfall units already consumed)' : ''}.";

    return BlockingEntriesException(
      title: 'Action Blocked — Dependent Entries Found',
      message: msg,
      productName: resolvedName,
      batchNumber: batchNumber,
      availableQty: availableQty,
      requiredQty: requiredQty,
      entries: entries,
    );
  }
}
