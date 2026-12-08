import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart' as sql;
import '../database/db_helper.dart';
import '../services/blocking_dependency_service.dart';
import '../services/lan_sync_service.dart';
import '../services/pure_cloud_service.dart';
import '../services/report_cache_service.dart';
import '../services/server_config_service.dart';
import '../services/stock_outbox_service.dart';
import '../services/supabase_sync_service.dart';
import '../services/sync_event_bus.dart';
import '../utils/app_formatters.dart';
import '../widgets/pin_unlock_dialog.dart';
import 'pharmacy_provider.dart';

/// Part 4: Multi-Terminal Authoritative Cloud-First & Convergence Engine.
/// Guarantees:
/// - Strict Offline Read-Only guard ("You're in offline") before any Save/Edit/Delete.
/// - Pure global integer entry_no (PC / Terminal stored in separate terminal_id column).
/// - Net-delta stock math on Edit (never doubles stock) & optimistic updated_at locking.
/// - Re-editing a deleted entry requires NO PIN, restores is_deleted = 1 -> 0, and logs "RESTORED FROM DELETED".
/// - Soft-void Delete preserves header, line items, and original totals (sets is_deleted = 1).
/// - Any blocked Delete/Edit due to consumed stock throws BlockingEntriesException with a 1-by-1 list.
class PharmacyConvergenceHelper {
  PharmacyConvergenceHelper._();

  static final Set<String> _inFlightOps = {};

  static bool isOpInFlight(String opKey) => _inFlightOps.contains(opKey);

  /// Blocks offline mutations with "You're in offline" and verifies live server reachability.
  static Future<bool> guardOnlineMutation(
    BuildContext context, {
    String? opKey,
  }) async {
    if (opKey != null && _inFlightOps.contains(opKey)) {
      return false;
    }
    final online = await ServerConfigService.instance.verifyLiveConnectionOrWarn(context);
    return online;
  }

  /// Enforces user delete PIN policy:
  /// - Analysis / Report pages: ALWAYS require Master PIN.
  /// - Entry pages: Same server IST calendar day = direct (NO PIN); earlier day = Master PIN.
  static Future<bool> verifyDeletePermission(
    BuildContext context,
    PharmacyProvider pharmacy, {
    required DateTime entryDate,
    bool fromAnalysisOrReport = false,
    String entryLabel = 'this entry',
  }) async {
    if (fromAnalysisOrReport) {
      return await PinUnlockDialog.show(
        context,
        pharmacy,
        title: 'Master Password Required',
        message: 'Deleting $entryLabel from Analysis / Report requires Master Password.',
      );
    }

    final serverNow = ServerConfigService.instance.serverIstNow;
    final bool isSameServerDay = entryDate.year == serverNow.year &&
        entryDate.month == serverNow.month &&
        entryDate.day == serverNow.day;

    if (isSameServerDay) {
      return true;
    }

    return await PinUnlockDialog.show(
      context,
      pharmacy,
      title: 'Master Password Required',
      message: 'Deleting a prior-day entry ($entryLabel) requires Master Password.',
    );
  }

  /// Displays every dependent blocking entry 1-by-1 in a clear scrollable dialog.
  static Future<void> showBlockingEntriesDialog(
    BuildContext context,
    BlockingEntriesException err,
  ) async {
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Row(
          children: [
            const Icon(Icons.block_rounded, color: Colors.redAccent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                err.title,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  err.message,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                if (err.entries.isNotEmpty) ...[
                  Text(
                    'Affected / Dependent Entries (${err.entries.length}):',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: Colors.red.shade800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.red.shade200),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: List.generate(err.entries.length, (i) {
                        final item = err.entries[i];
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: SelectableText(
                            '${i + 1}. ${item.toLineString()}',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Colors.red.shade900,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        );
                      }),
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Reverse or delete the dependent entries listed above first, then retry.',
                    style: TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                ] else
                  const Text(
                    'This stock has already been sold, returned, or adjusted. Check the Sales / Return reports for this batch.',
                    style: TextStyle(fontSize: 12.5, color: Colors.black54),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            child: const Text('OK', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  static Future<Map<String, dynamic>> _postRpc(
    String rpcName,
    Map<String, dynamic> body, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final config = ServerConfigService.instance;
    if (config.isOfflineModeSelected || config.supabaseUrl.isEmpty || config.supabaseAnonKey.isEmpty) {
      throw Exception("You're in offline");
    }
    final cleanUrl = ServerConfigService.cleanServerUrl(config.supabaseUrl);
    final uri = Uri.parse('$cleanUrl/rest/v1/rpc/$rpcName');
    final res = await config.httpClient
        .post(uri, headers: config.restHeaders, body: jsonEncode(body))
        .timeout(timeout);

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Server RPC $rpcName failed (${res.statusCode}): ${res.body}');
    }
    final decoded = jsonDecode(res.body);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    return {'success': true};
  }

  static String _calcFinancialYear(DateTime date) {
    int startYear = date.year;
    if (date.month < 4) startYear -= 1;
    return '$startYear-${(startYear + 1).toString().substring(2)}';
  }

  static String _cleanIntEntry(String raw) {
    final clean = cleanEntryNo(raw.trim());
    final match = RegExp(r'(\d+)$').firstMatch(clean);
    return match != null ? match.group(1)! : clean;
  }

  static Future<String> _resolveStoredEntryNo(String table, String candidate) async {
    final raw = candidate.trim();
    final clean = _cleanIntEntry(raw);
    if (kIsWeb || raw.isEmpty) return clean.isNotEmpty ? clean : raw;
    try {
      final db = await DbHelper.instance.database;
      final pk = table == 'stock_write_offs' ? 'id' : 'entry_no';
      final res = await db.query(
        table,
        columns: [pk],
        where: '$pk = ? OR $pk = ?',
        whereArgs: [raw, clean],
        limit: 1,
      );
      if (res.isNotEmpty) {
        return res.first[pk]?.toString() ?? raw;
      }
    } catch (_) {}
    return raw.toUpperCase().startsWith('SRET-') || raw.toUpperCase().startsWith('PRET-')
        ? raw
        : (clean.isNotEmpty ? clean : raw);
  }

  /// True when a purchase line may overwrite the product master rate/MRP/
  /// pack/HSN: always for a new purchase; for an edit only when no other
  /// (non-deleted) purchase of the product has a later date.
  @visibleForTesting
  static Future<bool> shouldUpdateProductMasterFromPurchase(
    sql.DatabaseExecutor txn, {
    required String productId,
    required String entryNo,
    required DateTime purchaseDate,
    required bool isEditMode,
  }) async {
    if (!isEditMode) return true;
    final newer = await txn.rawQuery(
      'SELECT 1 FROM purchase_items pi JOIN purchase_entries pe ON pe.entry_no = pi.entry_no '
      'WHERE pi.product_id = ? AND pe.entry_no != ? AND IFNULL(pe.is_deleted, 0) = 0 '
      'AND pe.date > ? LIMIT 1',
      [productId, entryNo, purchaseDate.toIso8601String()],
    );
    return newer.isEmpty;
  }

  static Future<String> _ensureLocalProductInTxn(
    sql.Transaction txn,
    PharmacyProvider pharmacy, {
    required String rawId,
    required String name,
    required int packing,
    required String hsn,
    required double mrp,
    required double purchaseRate,
    required double saleRate,
    required double gstPercent,
  }) async {
    String productId = rawId.trim();
    if (productId.isNotEmpty && productId != 'UNKNOWN') {
      final res = await txn.query('product_master', columns: ['id'], where: 'id = ?', whereArgs: [productId], limit: 1);
      if (res.isNotEmpty) return productId;
    }
    final byName = await txn.query(
      'product_master',
      columns: ['id'],
      where: 'name = ? COLLATE NOCASE',
      whereArgs: [name.trim()],
      limit: 1,
    );
    if (byName.isNotEmpty) {
      return byName.first['id'].toString();
    }
    if (productId.isEmpty || productId == 'UNKNOWN') {
      productId = pharmacy.generateUniqueId();
    }
    await txn.insert(
      'product_master',
      {
        'id': productId,
        'name': name.trim(),
        'packing': packing > 0 ? packing : 1,
        'hsn_code': hsn,
        'mrp': mrp,
        'purchase_rate': purchaseRate,
        'sale_rate': saleRate,
        'gst_percent': gstPercent,
        'is_active': 1,
        'is_synced': 1,
      },
      conflictAlgorithm: sql.ConflictAlgorithm.replace,
    );
    return productId;
  }

  static Future<void> _adjustLocalBatchDeltaInTxn(
    sql.Transaction txn, {
    required String productId,
    required String batchNumber,
    required int delta,
    double mrp = 0.0,
    double purchaseRate = 0.0,
    double landingCost = 0.0,
    double saleRate = 0.0,
    String expiryDate = '',
    int packing = 1,
    double gstPercent = 12.0,
    String supplierName = '',
    String rack = '',
    bool updateRates = false,
  }) async {
    final cleanBatch = batchNumber.trim();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final rows = await txn.rawQuery(
      'SELECT rowid, current_stock FROM stock_batches WHERE product_id = ? AND LOWER(TRIM(batch_number)) = LOWER(?) ORDER BY rowid ASC',
      [productId, cleanBatch],
    );

    if (delta == 0) {
      if (updateRates && rows.isNotEmpty) {
        await txn.rawUpdate(
          '''
          UPDATE stock_batches
          SET purchase_rate = ?, landing_cost = ?, mrp = ?, sale_rate = ?,
              expiry_date = CASE WHEN ? != '' THEN ? ELSE expiry_date END,
              rack = CASE WHEN ? != '' THEN ? ELSE rack END,
              updated_at = ?
          WHERE rowid = ?
          ''',
          [
            purchaseRate,
            landingCost > 0 ? landingCost : purchaseRate,
            mrp,
            saleRate,
            expiryDate,
            expiryDate,
            rack,
            rack,
            nowIso,
            (rows.first['rowid'] as num).toInt(),
          ],
        );
      }
      return;
    }

    if (delta > 0) {
      if (rows.isNotEmpty) {
        final targetRowId = (rows.first['rowid'] as num).toInt();
        await txn.rawUpdate(
          updateRates
              ? '''
                UPDATE stock_batches
                SET current_stock = current_stock + ?,
                    purchase_rate = ?, landing_cost = ?, mrp = ?, sale_rate = ?,
                    expiry_date = CASE WHEN ? != '' THEN ? ELSE expiry_date END,
                    rack = CASE WHEN ? != '' THEN ? ELSE rack END,
                    is_active = 1, is_synced = 1, updated_at = ?
                WHERE rowid = ?
                '''
              : '''
                UPDATE stock_batches
                SET current_stock = current_stock + ?, is_active = 1, is_synced = 1, updated_at = ?
                WHERE rowid = ?
                ''',
          updateRates
              ? [
                  delta,
                  purchaseRate,
                  landingCost > 0 ? landingCost : purchaseRate,
                  mrp,
                  saleRate,
                  expiryDate,
                  expiryDate,
                  rack,
                  rack,
                  nowIso,
                  targetRowId,
                ]
              : [delta, nowIso, targetRowId],
        );
      } else {
        await txn.insert('stock_batches', {
          'product_id': productId,
          'batch_number': cleanBatch,
          'expiry_date': expiryDate.isNotEmpty ? expiryDate : '--/--',
          'current_stock': delta,
          'purchase_rate': purchaseRate,
          'landing_cost': landingCost > 0 ? landingCost : purchaseRate,
          'mrp': mrp,
          'sale_rate': saleRate > 0 ? saleRate : mrp,
          'packing': packing > 0 ? packing : 1,
          'supplier_name': supplierName,
          'gst_percent': gstPercent,
          'rack': rack,
          'is_active': 1,
          'is_synced': 1,
          'updated_at': nowIso,
        });
      }
      return;
    }

    // Negative delta: deduct across matching batch rows safely
    int remaining = delta.abs();
    for (final r in rows) {
      if (remaining <= 0) break;
      final rowid = (r['rowid'] as num).toInt();
      final avail = (r['current_stock'] as num?)?.toInt() ?? 0;
      if (avail <= 0) continue;
      final take = remaining <= avail ? remaining : avail;
      await txn.rawUpdate(
        'UPDATE stock_batches SET current_stock = current_stock - ?, is_synced = 1, updated_at = ? WHERE rowid = ?',
        [take, nowIso, rowid],
      );
      remaining -= take;
    }
    if (remaining > 0 && rows.isNotEmpty) {
      final firstRowId = (rows.first['rowid'] as num).toInt();
      await txn.rawUpdate(
        'UPDATE stock_batches SET current_stock = MAX(0, current_stock - ?), is_synced = 1, updated_at = ? WHERE rowid = ?',
        [remaining, nowIso, firstRowId],
      );
    }
  }

  // =========================================================================
  // 1. SALES: SAVE / EDIT / RESTORE DELETED (ONLINE-FIRST)
  // =========================================================================
  static Future<Map<String, dynamic>> saveOrEditSale(
    BuildContext context,
    PharmacyProvider pharmacy,
    SaleInvoice sale, {
    required bool isEditMode,
    String? expectedUpdatedAt,
    String editReason = '',
  }) async {
    const opKey = 'save_sale';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      throw Exception("You're in offline");
    }
    _inFlightOps.add(opKey);
    try {
      final config = ServerConfigService.instance;
      final branchId = config.storeBranchId;
      final terminalId = config.terminalId;
      final fy = sale.financialYear.isNotEmpty ? sale.financialYear : pharmacy.selectedFinancialYear;
      // New sale: send NO number. The server assigns it atomically (row-locked counter),
      // so two PCs saving at the same time can never receive the same entry number.
      final reqEntryNo = isEditMode ? _cleanIntEntry(sale.entryNo) : '';

      final idempKey = StockOutboxService.generateIdempotencyKey(
        branchId: branchId,
        terminalId: terminalId,
        operationType: isEditMode ? 'SALE_EDIT' : 'SALE_SAVE',
        referenceNo: reqEntryNo.isNotEmpty ? reqEntryNo : 'NEW',
        timestampMicros: DateTime.now().microsecondsSinceEpoch,
      );

      final pInvoice = {
        'entry_no': reqEntryNo,
        'invoice_no': reqEntryNo,
        'financial_year': fy,
        'date': sale.date.toIso8601String(),
        'customer_acc': sale.customerAcc,
        'customer_name': sale.patient,
        'patient': sale.patient,
        'customer_phone': sale.mobile,
        'mobile': sale.mobile,
        'doctor': sale.doctor,
        'doctor_reg_no': sale.doctorRegNo,
        'done_by': sale.agent,
        'agent': sale.agent,
        'terminal_id': terminalId,
        'branch_id': branchId,
        'sub_total': sale.subTotal.asCurrency,
        'subtotal': sale.subTotal.asCurrency,
        'discount_percent': sale.discountPercent.asCurrency,
        'discount': sale.discount.asCurrency,
        'discount_amount': sale.discount.asCurrency,
        'additional_discount': sale.additionalDiscount.asCurrency,
        'other_charge': sale.otherCharge.asCurrency,
        'round_off': sale.roundOff.asCurrency,
        'grand_total': sale.grandTotal.asCurrency,
        'net_amount': sale.grandTotal.asCurrency,
        'total_amount': sale.grandTotal.asCurrency,
        'rcvd_amt': sale.rcvdAmt.asCurrency,
        'payment_mode': sale.customerAcc,
        'payment_remarks': sale.paymentRemarks,
        'tax_type': sale.taxType,
        'days': sale.days,
        'is_paid': sale.isPaid ? 1 : 0,
        'is_deleted': 0,
        'is_edit': isEditMode,
        if (isEditMode && expectedUpdatedAt != null && expectedUpdatedAt.isNotEmpty)
          'expected_updated_at': expectedUpdatedAt,
      };

      final pItems = sale.items.map((item) => {
        'product_id': item.product.id,
        'product_name': item.product.name,
        'batch_number': item.product.batch.trim(),
        'expiry_date': item.product.expiry,
        'quantity': item.qty,
        'qty': item.qty,
        'f_qty': item.fQty,
        'packing': item.packin,
        'packin': item.packin,
        'mrp': item.product.mrp.asCurrency,
        'purchase_rate': item.purchaseRate.asCurrency,
        'landing_cost': item.landingCost.asCurrency,
        'taxable_sp': item.taxableSP.asCurrency,
        'unit_price': item.sRate.asCurrency,
        's_rate': item.sRate.asCurrency,
        'disc_percent': item.discPercent.asCurrency,
        'disc_amt': item.discAmt.asCurrency,
        'gst_percent': item.gstPercent.asCurrency,
        'gst_amt': item.gstAmt.asCurrency,
        'total': item.total.asCurrency,
        'total_amount': item.total.asCurrency,
        'profit': item.profit.asCurrency,
      }).toList();

      final rpcRes = await _postRpc('fn_process_sale_atomic', {
        'p_invoice': pInvoice,
        'p_items': pItems,
        'p_idempotency_key': idempKey,
      });

      if (rpcRes['success'] != true) {
        final reason = rpcRes['reason']?.toString() ?? 'RPC_ERROR';
        final msg = rpcRes['message']?.toString() ?? 'Sale save failed on server ($reason).';
        throw Exception(msg);
      }

      final String finalEntryNo = _cleanIntEntry(rpcRes['entry_no']?.toString() ?? reqEntryNo);
      if (finalEntryNo.isEmpty) {
        throw Exception('Server did not return an entry number. Nothing was saved locally; please retry.');
      }
      final String serverUpdatedAt = rpcRes['updated_at']?.toString() ?? DateTime.now().toUtc().toIso8601String();
      final bool restoredFromDeleted = rpcRes['restored_from_deleted'] == true;

      String oldItemsJson = '[]';
      double oldGrandTotal = 0.0;

      // Persist authoritatively in local SQLite inside serialized write transaction
      await DbHelper.instance.runWriteTransaction((txn) async {
        final existingHdr = await txn.query(
          'sales_invoices',
          where: 'entry_no = ?',
          whereArgs: [finalEntryNo],
          limit: 1,
        );

        final int wasDeleted = existingHdr.isNotEmpty
            ? ((existingHdr.first['is_deleted'] as num?)?.toInt() ?? 0)
            : 0;

        if (isEditMode && existingHdr.isNotEmpty) {
          oldGrandTotal = (existingHdr.first['grand_total'] as num?)?.toDouble() ?? 0.0;
          final oldItems = await txn.query('sales_items', where: 'invoice_no = ?', whereArgs: [finalEntryNo]);
          oldItemsJson = jsonEncode(oldItems);

          // Reverse previous stock & party balance ONLY if previously active
          if (wasDeleted == 0) {
            final String oldAcc = existingHdr.first['customer_acc']?.toString() ?? 'Cash';
            final String oldPatient = existingHdr.first['patient']?.toString() ?? '';
            final double oldRcvd = (existingHdr.first['rcvd_amt'] as num?)?.toDouble() ?? 0.0;
            final double oldCredit = oldGrandTotal - oldRcvd;
            if (oldAcc.toUpperCase() != 'CASH' && oldCredit > 0 && oldPatient.isNotEmpty) {
              await txn.rawUpdate(
                'UPDATE patients SET current_balance = current_balance - ? WHERE name = ? COLLATE NOCASE',
                [oldCredit, oldPatient],
              );
            }
            for (final old in oldItems) {
              final pId = old['product_id']?.toString() ?? '';
              final bNo = old['batch_number']?.toString() ?? '';
              final q = ((old['qty'] as num?)?.toInt() ?? 0) + ((old['f_qty'] as num?)?.toInt() ?? 0);
              if (pId.isNotEmpty && q > 0) {
                await _adjustLocalBatchDeltaInTxn(txn, productId: pId, batchNumber: bNo, delta: q);
              }
            }
          }
          await txn.delete('sales_items', where: 'invoice_no = ?', whereArgs: [finalEntryNo]);
        }

        await txn.insert(
          'sales_invoices',
          {
            'entry_no': finalEntryNo,
            'invoice_no': finalEntryNo,
            'date': sale.date.toIso8601String(),
            'customer_acc': sale.customerAcc,
            'patient': sale.patient,
            'mobile': sale.mobile,
            'doctor': sale.doctor,
            'doctor_reg_no': sale.doctorRegNo,
            'special_order_json': sale.specialOrderJson,
            'tax_type': sale.taxType,
            'days': sale.days,
            'sub_total': sale.subTotal.asCurrency,
            'total_amount': sale.grandTotal.asCurrency,
            'discount_percent': sale.discountPercent.asCurrency,
            'discount': sale.discount.asCurrency,
            'additional_discount': sale.additionalDiscount.asCurrency,
            'other_charge': sale.otherCharge.asCurrency,
            'round_off': sale.roundOff.asCurrency,
            'grand_total': sale.grandTotal.asCurrency,
            'rcvd_amt': sale.rcvdAmt.asCurrency,
            'payment_mode': sale.customerAcc,
            'payment_remarks': sale.paymentRemarks,
            'secondary_acc': sale.secondaryAcc,
            'secondary_amt': sale.secondaryAmt.asCurrency,
            'agent': sale.agent,
            'expecting_date': sale.expectingDate,
            'special_customer_name': sale.specialCustomerName,
            'special_customer_phone': sale.specialCustomerPhone,
            'financial_year': fy,
            'sales_return_amt': sale.salesReturn.asCurrency,
            'order_type': sale.orderType,
            'is_paid': sale.isPaid ? 1 : 0,
            'is_deleted': 0,
            'is_synced': 1,
            'terminal_id': terminalId,
            'updated_at': serverUpdatedAt,
          },
          conflictAlgorithm: sql.ConflictAlgorithm.replace,
        );

        for (final item in sale.items) {
          final pId = await _ensureLocalProductInTxn(
            txn,
            pharmacy,
            rawId: item.product.id,
            name: item.product.name,
            packing: item.packin,
            hsn: item.product.hsnCode,
            mrp: item.product.mrp,
            purchaseRate: item.purchaseRate,
            saleRate: item.sRate,
            gstPercent: item.gstPercent,
          );

          await txn.insert('sales_items', {
            'invoice_no': finalEntryNo,
            'product_id': pId,
            'product_name': item.product.name,
            'batch_number': item.product.batch.trim(),
            'expiry_date': item.product.expiry,
            'qty': item.qty,
            'quantity': item.qty,
            'f_qty': item.fQty,
            'packin': item.packin,
            'packing': item.packin,
            'mrp': item.product.mrp.asCurrency,
            'purchase_rate': item.purchaseRate.asCurrency,
            'landing_cost': item.landingCost.asCurrency,
            'taxable_sp': item.taxableSP.asCurrency,
            's_rate': item.sRate.asCurrency,
            'sale_rate': item.sRate.asCurrency,
            'disc_percent': item.discPercent.asCurrency,
            'disc_amt': item.discAmt.asCurrency,
            'gst_percent': item.gstPercent.asCurrency,
            'tax_percent': item.gstPercent.asCurrency,
            'gst_amt': item.gstAmt.asCurrency,
            'cgst_amt': (sale.taxType == 'Interstate' ? 0.0 : item.cgstAmt).asCurrency,
            'sgst_amt': (sale.taxType == 'Interstate' ? 0.0 : item.sgstAmt).asCurrency,
            'igst_amt': (sale.taxType == 'Interstate' ? item.gstAmt : 0.0).asCurrency,
            'total': item.total.asCurrency,
            'profit': item.profit.asCurrency,
            'supplier_name': item.supplier,
            'terminal_id': terminalId,
          });

          await _adjustLocalBatchDeltaInTxn(
            txn,
            productId: pId,
            batchNumber: item.product.batch.trim(),
            delta: -(item.qty + item.fQty),
          );

          await DbHelper.instance.recordStockLedgerEntryInTxn(
            txn,
            entryType: restoredFromDeleted ? 'SALE_RESTORE_EDIT' : (isEditMode ? 'SALE_EDIT' : 'SALE'),
            referenceNo: finalEntryNo,
            productId: pId,
            batchNumber: item.product.batch.trim(),
            quantityDelta: -(item.qty + item.fQty),
            branchId: branchId,
            terminalId: terminalId,
            idempotencyKey: idempKey,
          );
        }

        final bool isPaid = sale.isPaid ||
            sale.customerAcc == 'Cash' ||
            sale.customerAcc == 'UPI' ||
            sale.customerAcc == 'Card';
        final double newCredit = isPaid ? 0.0 : ((sale.grandTotal - sale.rcvdAmt) > 0 ? (sale.grandTotal - sale.rcvdAmt) : 0.0);
        if (sale.patient.isNotEmpty && newCredit > 0) {
          final updated = await txn.rawUpdate(
            'UPDATE patients SET current_balance = current_balance + ? WHERE name = ? COLLATE NOCASE',
            [newCredit, sale.patient],
          );
          if (updated == 0) {
            await txn.insert('patients', {
              'id': 'PAT_${DateTime.now().millisecondsSinceEpoch}',
              'name': sale.patient,
              'mobile': sale.mobile,
              'current_balance': newCredit,
              'address': '',
            });
          }
        }
      });

      if (restoredFromDeleted) {
        final desc = editReason.isNotEmpty ? 'RESTORED FROM DELETED: $editReason' : 'RESTORED FROM DELETED';
        await pharmacy.logEditHistory(
          entryNo: finalEntryNo,
          oldTotal: oldGrandTotal,
          oldItemsJson: oldItemsJson,
          newItemsJson: jsonEncode(pItems),
          reason: desc,
        );
        await pharmacy.logAudit('RESTORE_SALE', 'Restored deleted Sales #$finalEntryNo via Edit ($terminalId)');
      } else if (isEditMode) {
        await pharmacy.logEditHistory(
          entryNo: finalEntryNo,
          oldTotal: oldGrandTotal,
          oldItemsJson: oldItemsJson,
          newItemsJson: jsonEncode(pItems),
          reason: editReason.isNotEmpty ? editReason : 'Edited on $terminalId',
        );
      }

      PureCloudService.recordSavedSequence('sales_invoices', finalEntryNo, fy: fy);
      pharmacy.invalidateNavCache('sales_invoices');
      ReportCacheService.instance.invalidate();
      await pharmacy.syncInventoryFromDb();
      await pharmacy.recalculateTodayStatsFromDb();

      try {
        LanSyncService.instance.broadcastEvent('SALE_SAVED', {
          'event_id': 'SALE_SAVED_${finalEntryNo}_${DateTime.now().microsecondsSinceEpoch}',
          'entry_no': finalEntryNo,
          'terminal_id': terminalId,
        });
      } catch (_) {}

      return {
        'entry_no': finalEntryNo,
        'updated_at': serverUpdatedAt,
        'terminal_id': terminalId,
        'restored_from_deleted': restoredFromDeleted,
      };
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  // =========================================================================
  // 2. PURCHASE: SAVE / EDIT (NET-DELTA) / RESTORE DELETED (ONLINE-FIRST)
  // =========================================================================
  static Future<Map<String, dynamic>> saveOrEditPurchase(
    BuildContext context,
    PharmacyProvider pharmacy,
    PurchaseEntry purchase, {
    required bool isEditMode,
    String? expectedUpdatedAt,
    String editReason = '',
    String? stockEffect, // 'on' / 'off' = the owner's explicit "affect stock?" answer; null = use the rules
  }) async {
    const opKey = 'save_purchase';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      throw Exception("You're in offline");
    }
    _inFlightOps.add(opKey);
    try {
      final config = ServerConfigService.instance;
      final branchId = config.storeBranchId;
      final terminalId = config.terminalId;
      final fy = purchase.financialYear.isNotEmpty ? purchase.financialYear : pharmacy.selectedFinancialYear;
      // New purchase: server assigns the number atomically (see saveOrEditSale).
      final reqEntryNo = isEditMode ? _cleanIntEntry(purchase.entryNo) : '';

      final idempKey = StockOutboxService.generateIdempotencyKey(
        branchId: branchId,
        terminalId: terminalId,
        operationType: isEditMode ? 'PURCHASE_EDIT' : 'PURCHASE_SAVE',
        referenceNo: reqEntryNo.isNotEmpty ? reqEntryNo : 'NEW',
        timestampMicros: DateTime.now().microsecondsSinceEpoch,
      );

      final pPurchase = {
        'entry_no': reqEntryNo,
        'date': purchase.date.toIso8601String(),
        'supplier_name': purchase.supplierName,
        'sup_inv_no': cleanInvoiceNo(purchase.supInvNo),
        'sup_inv_date': purchase.supInvDate.toIso8601String(),
        'done_by': purchase.doneBy,
        'inv_total': purchase.invTotal.asCurrency,
        'remarks': purchase.remarks,
        'days': purchase.days,
        'sub_total': purchase.subTotal.asCurrency,
        'discount': purchase.discount.asCurrency,
        'other_charge': purchase.otherCharge.asCurrency,
        'other_charges': purchase.otherCharge.asCurrency,
        'round_off': purchase.roundOff.asCurrency,
        'grand_total': purchase.grandTotal.asCurrency,
        'total_amount': purchase.grandTotal.asCurrency,
        'financial_year': fy,
        'tax_type': purchase.taxType,
        'payment_status': purchase.paymentStatus,
        'paid_amount': purchase.paidAmount.asCurrency,
        'branch_id': branchId,
        'terminal_id': terminalId,
        'is_deleted': 0,
        'is_edit': isEditMode,
        if (stockEffect == 'on' || stockEffect == 'off') 'stock_effect': stockEffect,
        if (isEditMode && expectedUpdatedAt != null && expectedUpdatedAt.isNotEmpty)
          'expected_updated_at': expectedUpdatedAt,
      };

      final pItems = purchase.items.map((item) {
        final strips = (item.qty + item.fQty).toDouble();
        double lCost = item.lCost > 0
            ? item.lCost
            : (strips > 0 ? item.total / strips : item.pRate);
        if (lCost <= 0) lCost = item.pRate;
        return {
          'product_id': item.id,
          'id': item.id,
          'product_name': item.productName,
          'extra': item.extra,
          'batch': item.batch.trim(),
          'batch_number': item.batch.trim(),
          'expiry': item.expiry,
          'expiry_date': item.expiry,
          'packin': item.packin > 0 ? item.packin : 1,
          'packing': item.packin > 0 ? item.packin : 1,
          'qty': item.qty,
          'quantity': item.qty,
          'loose_qty': item.looseQty,
          'f_qty': item.fQty,
          'mrp': item.mrp.asCurrency,
          'p_rate': item.pRate.asCurrency,
          'purchase_rate': item.pRate.asCurrency,
          'l_cost': lCost,
          'landing_cost': lCost,
          's_rate': item.sRate.asCurrency,
          'selling_rate': item.sRate.asCurrency,
          'gross': item.gross.asCurrency,
          'disc_percent': item.discPercent.asCurrency,
          'disc_amt': item.discAmt.asCurrency,
          'net': item.net.asCurrency,
          'gst_percent': item.gstPercent.asCurrency,
          'gst_amt': item.gstAmt.asCurrency,
          'total': item.total.asCurrency,
          'rack': item.rack,
          'hsn_code': item.hsnCode,
          's_disc_percent': item.sDiscPercent.asCurrency,
          'supplier': purchase.supplierName,
        };
      }).toList();

      final rpcRes = await _postRpc('fn_process_purchase_atomic', {
        'p_purchase': pPurchase,
        'p_items': pItems,
        'p_idempotency_key': idempKey,
      });

      if (rpcRes['success'] != true) {
        final reason = rpcRes['reason']?.toString() ?? 'RPC_ERROR';
        if (reason == 'STOCK_ALREADY_CONSUMED' || reason == 'INSUFFICIENT_STOCK') {
          final pId = rpcRes['product_id']?.toString() ?? '';
          final bNo = rpcRes['batch_number']?.toString() ?? '';
          final avail = (rpcRes['available_stock'] as num?)?.toInt() ?? 0;
          final req = (rpcRes['required_deduct'] as num?)?.toInt() ?? 0;
          final matchedItem = purchase.items.where((i) =>
              i.id == pId || i.batch.trim().toLowerCase() == bNo.trim().toLowerCase()).firstOrNull;
          throw await BlockingDependencyService.instance.buildBlockingException(
            actionLabel: 'reduce stock on Purchase #$reqEntryNo',
            productId: pId,
            productName: matchedItem?.productName ?? '',
            batchNumber: bNo,
            availableQty: avail,
            requiredQty: req,
          );
        }
        throw Exception(rpcRes['message']?.toString() ?? 'Purchase save failed ($reason).');
      }

      final String finalEntryNo = _cleanIntEntry(rpcRes['entry_no']?.toString() ?? reqEntryNo);
      if (finalEntryNo.isEmpty) {
        throw Exception('Server did not return an entry number. Nothing was saved locally; please retry.');
      }
      final String serverUpdatedAt = rpcRes['updated_at']?.toString() ?? DateTime.now().toUtc().toIso8601String();
      final bool restoredFromDeleted = rpcRes['restored_from_deleted'] == true;

      String oldItemsJson = '[]';
      double oldGrandTotal = 0.0;

      // Net-delta local SQLite persistence inside serialized write transaction
      await DbHelper.instance.runWriteTransaction((txn) async {
        final existingHdr = await txn.query(
          'purchase_entries',
          where: 'entry_no = ?',
          whereArgs: [finalEntryNo],
          limit: 1,
        );
        final int wasDeleted = existingHdr.isNotEmpty
            ? ((existingHdr.first['is_deleted'] as num?)?.toInt() ?? 0)
            : 0;

        final Map<String, int> netDeltaMap = {};
        if (isEditMode && existingHdr.isNotEmpty) {
          oldGrandTotal = (existingHdr.first['grand_total'] as num?)?.toDouble() ?? 0.0;
          final oldItems = await txn.query('purchase_items', where: 'entry_no = ?', whereArgs: [finalEntryNo]);
          oldItemsJson = jsonEncode(oldItems);

          if (wasDeleted == 0) {
            final int oldStatus = (existingHdr.first['payment_status'] as num?)?.toInt() ?? 0;
            final double oldPaid = (existingHdr.first['paid_amount'] as num?)?.toDouble() ?? 0.0;
            final double oldUnpaid = oldStatus == 1 ? 0.0 : ((oldGrandTotal - oldPaid) > 0 ? (oldGrandTotal - oldPaid) : 0.0);
            final String oldSup = existingHdr.first['supplier_name']?.toString() ?? '';
            if (oldSup.isNotEmpty && oldUnpaid > 0) {
              await txn.rawUpdate(
                'UPDATE suppliers SET current_balance = current_balance - ? WHERE name = ? COLLATE NOCASE',
                [oldUnpaid, oldSup],
              );
            }

            for (final old in oldItems) {
              final oldPId = old['product_id']?.toString().trim() ?? '';
              final oldBatch = (old['batch'] ?? '').toString().trim().toLowerCase();
              final pack = (old['packin'] as num?)?.toInt() ?? 1;
              final effPack = pack > 0 ? pack : 1;
              final oldUnits = (((old['qty'] as num?)?.toInt() ?? 0) + ((old['f_qty'] as num?)?.toInt() ?? 0)) * effPack +
                  ((old['loose_qty'] as num?)?.toInt() ?? 0);
              if (oldPId.isNotEmpty && oldUnits > 0) {
                final key = '$oldPId|$oldBatch';
                netDeltaMap[key] = (netDeltaMap[key] ?? 0) - oldUnits;
              }
            }
          }
          await txn.delete('purchase_items', where: 'entry_no = ?', whereArgs: [finalEntryNo]);
        }

        await txn.insert(
          'purchase_entries',
          {
            'entry_no': finalEntryNo,
            'date': purchase.date.toIso8601String(),
            'supplier_name': purchase.supplierName,
            'sup_inv_no': cleanInvoiceNo(purchase.supInvNo),
            'sup_inv_date': purchase.supInvDate.toIso8601String(),
            'done_by': purchase.doneBy,
            'inv_total': purchase.invTotal.asCurrency,
            'remarks': purchase.remarks,
            'sub_total': purchase.subTotal.asCurrency,
            'discount': purchase.discount.asCurrency,
            'other_charge': purchase.otherCharge.asCurrency,
            'round_off': purchase.roundOff.asCurrency,
            'grand_total': purchase.grandTotal.asCurrency,
            'payment_status': purchase.paymentStatus,
            'payment_mode': purchase.paymentMode,
            'payment_remarks': purchase.paymentRemarks,
            'payment_date': purchase.paymentDate?.toIso8601String(),
            'paid_amount': purchase.paidAmount.asCurrency,
            'days': purchase.days,
            'financial_year': fy,
            'tax_type': purchase.taxType,
            'is_deleted': 0,
            'is_synced': 1,
            'terminal_id': terminalId,
            'updated_at': serverUpdatedAt,
          },
          conflictAlgorithm: sql.ConflictAlgorithm.replace,
        );

        final Map<String, PurchaseItem> repItemByKey = {};
        for (final item in purchase.items) {
          final double strips = (item.qty + item.fQty).toDouble();
          double trueLanding = item.lCost > 0
              ? item.lCost
              : (strips > 0 ? (item.total / strips) : item.pRate);
          if (trueLanding <= 0) trueLanding = item.pRate;

          final pId = await _ensureLocalProductInTxn(
            txn,
            pharmacy,
            rawId: item.id,
            name: item.productName,
            packing: item.packin,
            hsn: item.hsnCode,
            mrp: item.mrp,
            purchaseRate: item.pRate,
            saleRate: item.sRate,
            gstPercent: item.gstPercent,
          );

          await txn.insert('purchase_items', {
            'entry_no': finalEntryNo,
            'product_id': pId,
            'product_name': item.productName,
            'extra': item.extra,
            'batch': item.batch.trim(),
            'expiry': item.expiry,
            'packin': item.packin > 0 ? item.packin : 1,
            'qty': item.qty,
            'f_qty': item.fQty,
            if (item.looseQty != 0) 'loose_qty': item.looseQty,
            'mrp': item.mrp.asCurrency,
            'p_rate': item.pRate.asCurrency,
            'gross': item.gross.asCurrency,
            'disc_percent': item.discPercent.asCurrency,
            'disc_amt': item.discAmt.asCurrency,
            'net': item.net.asCurrency,
            'gst_percent': item.gstPercent.asCurrency,
            'gst_amt': item.gstAmt.asCurrency,
            'total': item.total.asCurrency,
            'rack': item.rack,
            'hsn_code': item.hsnCode,
            's_disc_percent': item.sDiscPercent.asCurrency,
            's_rate': item.sRate.asCurrency,
            'l_cost': trueLanding,
            'terminal_id': terminalId,
          });

          // Bug 3.8: editing an old bill must not pull the product's current
          // rate/MRP/pack/HSN back to that bill's old values.
          if (await shouldUpdateProductMasterFromPurchase(
            txn,
            productId: pId,
            entryNo: finalEntryNo,
            purchaseDate: purchase.date,
            isEditMode: isEditMode,
          )) {
            await txn.rawUpdate(
              'UPDATE product_master SET purchase_rate = ?, mrp = ?, sale_rate = ?, packing = ?, hsn_code = ? WHERE id = ?',
              [item.pRate, item.mrp, item.sRate, item.packin > 0 ? item.packin : 1, item.hsnCode, pId],
            );
          }

          final effPack = item.packin > 0 ? item.packin : 1;
          final int addedUnits = ((item.qty + item.fQty) * effPack) + item.looseQty;
          final key = '$pId|${item.batch.trim().toLowerCase()}';
          netDeltaMap[key] = (netDeltaMap[key] ?? 0) + addedUnits;
          repItemByKey[key] = item;
        }

        // Apply each unique (product_id, batch) net delta ONCE (zero chance of doubling)
        for (final entry in netDeltaMap.entries) {
          final parts = entry.key.split('|');
          final pId = parts[0];
          final bNorm = parts.length > 1 ? parts[1] : '';
          final rep = repItemByKey[entry.key];
          final delta = entry.value;
          final double lCost = rep != null
              ? (rep.lCost > 0 ? rep.lCost : rep.pRate)
              : 0.0;

          await _adjustLocalBatchDeltaInTxn(
            txn,
            productId: pId,
            batchNumber: rep?.batch.trim() ?? bNorm,
            delta: delta,
            mrp: rep?.mrp ?? 0.0,
            purchaseRate: rep?.pRate ?? 0.0,
            landingCost: lCost,
            saleRate: rep?.sRate ?? 0.0,
            expiryDate: rep?.expiry ?? '',
            packing: rep?.packin ?? 1,
            gstPercent: rep?.gstPercent ?? 12.0,
            supplierName: purchase.supplierName,
            rack: rep?.rack ?? '',
            updateRates: rep != null,
          );

          if (delta != 0) {
            await DbHelper.instance.recordStockLedgerEntryInTxn(
              txn,
              entryType: restoredFromDeleted
                  ? 'PURCHASE_RESTORE_EDIT'
                  : (isEditMode ? 'PURCHASE_EDIT_NET' : 'PURCHASE'),
              referenceNo: finalEntryNo,
              productId: pId,
              batchNumber: rep?.batch.trim() ?? bNorm,
              quantityDelta: delta,
              branchId: branchId,
              terminalId: terminalId,
              idempotencyKey: idempKey,
            );
          }
        }

        final double newUnpaid = purchase.paymentStatus == 1
            ? 0.0
            : ((purchase.grandTotal - purchase.paidAmount) > 0 ? (purchase.grandTotal - purchase.paidAmount) : 0.0);
        if (newUnpaid > 0 && purchase.supplierName.isNotEmpty) {
          final updated = await txn.rawUpdate(
            'UPDATE suppliers SET current_balance = current_balance + ? WHERE name = ? COLLATE NOCASE',
            [newUnpaid, purchase.supplierName],
          );
          if (updated == 0) {
            await txn.insert('suppliers', {
              'id': 'SUP_${DateTime.now().millisecondsSinceEpoch}',
              'name': purchase.supplierName,
              'current_balance': newUnpaid,
              'phone': '',
              'address': '',
              'gst_in': '',
              'dl_number': '',
            });
          }
        }
      });

      if (restoredFromDeleted) {
        final desc = editReason.isNotEmpty ? 'RESTORED FROM DELETED: $editReason' : 'RESTORED FROM DELETED';
        await pharmacy.logEditHistory(
          entryNo: finalEntryNo,
          oldTotal: oldGrandTotal,
          oldItemsJson: oldItemsJson,
          newItemsJson: jsonEncode(pItems),
          reason: desc,
        );
        await pharmacy.logAudit('RESTORE_PURCHASE', 'Restored deleted Purchase #$finalEntryNo via Edit ($terminalId)');
      } else if (isEditMode) {
        await pharmacy.logEditHistory(
          entryNo: finalEntryNo,
          oldTotal: oldGrandTotal,
          oldItemsJson: oldItemsJson,
          newItemsJson: jsonEncode(pItems),
          reason: editReason.isNotEmpty ? editReason : 'Edited on $terminalId',
        );
      }

      PureCloudService.recordSavedSequence('purchase_entries', finalEntryNo, fy: fy);
      pharmacy.invalidateNavCache('purchase_entries');
      ReportCacheService.instance.invalidate();
      await pharmacy.syncInventoryFromDb();
      await pharmacy.fetchAccounts();
      await pharmacy.recalculateTodayStatsFromDb();

      try {
        LanSyncService.instance.broadcastEvent('PURCHASE_SAVED', {
          'event_id': 'PURCHASE_SAVED_${finalEntryNo}_${DateTime.now().microsecondsSinceEpoch}',
          'entry_no': finalEntryNo,
          'terminal_id': terminalId,
        });
      } catch (_) {}

      return {
        'entry_no': finalEntryNo,
        'updated_at': serverUpdatedAt,
        'terminal_id': terminalId,
        'restored_from_deleted': restoredFromDeleted,
      };
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  // =========================================================================
  // 3. SALES RETURN: SAVE / EDIT / RESTORE DELETED (ONLINE-FIRST)
  // =========================================================================
  static Future<Map<String, dynamic>> saveOrEditSaleReturn(
    BuildContext context,
    PharmacyProvider pharmacy,
    SaleReturnInvoice ret, {
    required bool isEditMode,
    String? expectedUpdatedAt,
    String editReason = '',
  }) async {
    const opKey = 'save_sales_return';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      throw Exception("You're in offline");
    }
    _inFlightOps.add(opKey);
    try {
      final config = ServerConfigService.instance;
      final branchId = config.storeBranchId;
      final terminalId = config.terminalId;
      final fy = ret.financialYear.isNotEmpty ? ret.financialYear : pharmacy.selectedFinancialYear;
      final reqEntryNo = isEditMode
          ? await _resolveStoredEntryNo('sales_return_invoices', ret.entryNo)
          : ''; // new entry: server assigns the number atomically

      final idempKey = StockOutboxService.generateIdempotencyKey(
        branchId: branchId,
        terminalId: terminalId,
        operationType: isEditMode ? 'SRET_EDIT' : 'SRET_SAVE',
        referenceNo: reqEntryNo.isNotEmpty ? reqEntryNo : 'NEW',
        timestampMicros: DateTime.now().microsecondsSinceEpoch,
      );

      final pReturn = {
        'entry_no': reqEntryNo,
        'date': ret.date.toIso8601String(),
        'customer_acc': ret.customerAcc,
        'patient': ret.patient,
        'doctor': ret.doctor,
        'original_invoice_no': ret.originalInvoiceNo,
        'sub_total': ret.subTotal.asCurrency,
        'discount': ret.discount.asCurrency,
        'round_off': ret.roundOff.asCurrency,
        'grand_total': ret.grandTotal.asCurrency,
        'narration': ret.narration,
        'gst_mode': ret.gstMode,
        'financial_year': fy,
        'branch_id': branchId,
        'terminal_id': terminalId,
        'done_by': 'Cashier',
        'is_edit': isEditMode,
        if (isEditMode && expectedUpdatedAt != null && expectedUpdatedAt.isNotEmpty)
          'expected_updated_at': expectedUpdatedAt,
      };

      final pItems = ret.items.map((item) => {
        'product_id': item.product.id,
        'product_name': item.product.name,
        'batch_number': item.product.batch.trim(),
        'expiry_date': item.product.expiry,
        'quantity': item.qty + item.fQty,
        'qty': item.qty,
        'packing': item.packin,
        'mrp': item.product.mrp.asCurrency,
        'sale_rate': item.sRate.asCurrency,
        'disc_percent': item.discPercent.asCurrency,
        'disc_amt': item.discAmt.asCurrency,
        'hsn_code': item.product.hsnCode,
        'total': item.total.asCurrency,
        'purchase_rate': item.purchaseRate.asCurrency,
        'landing_cost': item.landingCost.asCurrency,
        'supplier_name': item.supplier,
        'gst_percent': item.gstPercent.asCurrency,
      }).toList();

      final rpcRes = await _postRpc('fn_process_sales_return_atomic', {
        'p_return': pReturn,
        'p_items': pItems,
        'p_idempotency_key': idempKey,
      });

      if (rpcRes['success'] != true) {
        final reason = rpcRes['reason']?.toString() ?? 'RPC_ERROR';
        if (reason == 'STOCK_ALREADY_CONSUMED' || reason == 'INSUFFICIENT_STOCK') {
          final pId = rpcRes['product_id']?.toString() ?? '';
          final bNo = rpcRes['batch_number']?.toString() ?? '';
          final avail = (rpcRes['available_stock'] as num?)?.toInt() ?? 0;
          final req = (rpcRes['required_deduct'] as num?)?.toInt() ?? 0;
          throw await BlockingDependencyService.instance.buildBlockingException(
            actionLabel: 'modify Sales Return #$reqEntryNo',
            productId: pId,
            batchNumber: bNo,
            availableQty: avail,
            requiredQty: req,
          );
        }
        throw Exception(rpcRes['message']?.toString() ?? 'Sales Return save failed ($reason).');
      }

      final String finalEntryNo = _cleanIntEntry(rpcRes['entry_no']?.toString() ?? reqEntryNo);
      if (finalEntryNo.isEmpty) {
        throw Exception('Server did not return an entry number. Nothing was saved locally; please retry.');
      }
      final String serverUpdatedAt = rpcRes['updated_at']?.toString() ?? DateTime.now().toUtc().toIso8601String();
      final bool restoredFromDeleted = rpcRes['restored_from_deleted'] == true;

      String oldItemsJson = '[]';
      double oldGrandTotal = 0.0;

      await DbHelper.instance.runWriteTransaction((txn) async {
        final existingHdr = await txn.query(
          'sales_return_invoices',
          where: 'entry_no = ? OR entry_no = ?',
          whereArgs: [finalEntryNo, 'SRET-$finalEntryNo'],
          limit: 1,
        );
        final int wasDeleted = existingHdr.isNotEmpty
            ? ((existingHdr.first['is_deleted'] as num?)?.toInt() ?? 0)
            : 0;
        final String oldKey = existingHdr.isNotEmpty ? existingHdr.first['entry_no'].toString() : finalEntryNo;

        final Map<String, int> netDeltaMap = {};
        if (isEditMode && existingHdr.isNotEmpty) {
          oldGrandTotal = (existingHdr.first['grand_total'] as num?)?.toDouble() ?? 0.0;
          final oldItems = await txn.query('sales_return_items', where: 'return_no = ?', whereArgs: [oldKey]);
          oldItemsJson = jsonEncode(oldItems);

          if (wasDeleted == 0) {
            final oldPat = existingHdr.first['patient']?.toString() ?? '';
            if (oldPat.isNotEmpty && oldGrandTotal > 0) {
              await txn.rawUpdate(
                'UPDATE patients SET current_balance = current_balance + ? WHERE name = ? COLLATE NOCASE',
                [oldGrandTotal, oldPat],
              );
            }
            for (final old in oldItems) {
              final pId = old['product_id']?.toString().trim() ?? '';
              final bNo = (old['batch_number'] ?? '').toString().trim().toLowerCase();
              final q = (old['quantity'] as num?)?.toInt() ?? (old['qty'] as num?)?.toInt() ?? 0;
              if (pId.isNotEmpty && q > 0) {
                final k = '$pId|$bNo';
                netDeltaMap[k] = (netDeltaMap[k] ?? 0) - q;
              }
            }
          }
          await txn.delete('sales_return_items', where: 'return_no = ? OR return_no = ?', whereArgs: [oldKey, finalEntryNo]);
        }

        await txn.insert(
          'sales_return_invoices',
          {
            'entry_no': finalEntryNo,
            'date': ret.date.toIso8601String(),
            'customer_acc': ret.customerAcc,
            'patient': ret.patient,
            'doctor': ret.doctor,
            'original_invoice_no': ret.originalInvoiceNo,
            'sub_total': ret.subTotal.asCurrency,
            'discount': ret.discount.asCurrency,
            'round_off': ret.roundOff.asCurrency,
            'grand_total': ret.grandTotal.asCurrency,
            'narration': ret.narration,
            'gst_mode': ret.gstMode,
            'financial_year': fy,
            'is_deleted': 0,
            'is_synced': 1,
            'terminal_id': terminalId,
            'updated_at': serverUpdatedAt,
          },
          conflictAlgorithm: sql.ConflictAlgorithm.replace,
        );

        final Map<String, SaleItem> repByKey = {};
        for (final item in ret.items) {
          final pId = await _ensureLocalProductInTxn(
            txn,
            pharmacy,
            rawId: item.product.id,
            name: item.product.name,
            packing: item.packin,
            hsn: item.product.hsnCode,
            mrp: item.product.mrp,
            purchaseRate: item.purchaseRate,
            saleRate: item.sRate,
            gstPercent: item.gstPercent,
          );
          final retQty = item.qty + item.fQty;
          await txn.insert('sales_return_items', {
            'return_no': finalEntryNo,
            'product_id': pId,
            'product_name': item.product.name,
            'batch_number': item.product.batch.trim(),
            'expiry_date': item.product.expiry,
            'quantity': retQty,
            'mrp': item.product.mrp.asCurrency,
            'sale_rate': item.sRate.asCurrency,
            'disc_percent': item.discPercent.asCurrency,
            'disc_amt': item.discAmt.asCurrency,
            'hsn_code': item.product.hsnCode,
            'total': item.total.asCurrency,
            'purchase_rate': item.purchaseRate.asCurrency,
            'landing_cost': item.landingCost.asCurrency,
            'supplier_name': item.supplier,
            'packing': item.packin,
            'gst_percent': item.gstPercent.asCurrency,
            'terminal_id': terminalId,
          });

          final k = '$pId|${item.product.batch.trim().toLowerCase()}';
          netDeltaMap[k] = (netDeltaMap[k] ?? 0) + retQty;
          repByKey[k] = item;
        }

        for (final entry in netDeltaMap.entries) {
          final parts = entry.key.split('|');
          final pId = parts[0];
          final bNorm = parts.length > 1 ? parts[1] : '';
          final rep = repByKey[entry.key];
          final delta = entry.value;
          await _adjustLocalBatchDeltaInTxn(
            txn,
            productId: pId,
            batchNumber: rep?.product.batch.trim() ?? bNorm,
            delta: delta,
            mrp: rep?.product.mrp ?? 0.0,
            purchaseRate: rep?.purchaseRate ?? 0.0,
            landingCost: rep?.landingCost ?? 0.0,
            saleRate: rep?.sRate ?? 0.0,
            expiryDate: rep?.product.expiry ?? '',
            packing: rep?.packin ?? 1,
          );
          if (delta != 0) {
            await DbHelper.instance.recordStockLedgerEntryInTxn(
              txn,
              entryType: restoredFromDeleted ? 'SRET_RESTORE_EDIT' : (isEditMode ? 'SRET_EDIT_NET' : 'SALES_RETURN'),
              referenceNo: finalEntryNo,
              productId: pId,
              batchNumber: rep?.product.batch.trim() ?? bNorm,
              quantityDelta: delta,
              branchId: branchId,
              terminalId: terminalId,
              idempotencyKey: idempKey,
            );
          }
        }

        if (ret.patient.isNotEmpty) {
          final updated = await txn.rawUpdate(
            'UPDATE patients SET current_balance = current_balance - ? WHERE name = ? COLLATE NOCASE',
            [ret.grandTotal, ret.patient],
          );
          if (updated == 0) {
            await txn.insert('patients', {
              'id': 'PAT_${DateTime.now().millisecondsSinceEpoch}',
              'name': ret.patient,
              'mobile': '',
              'current_balance': -ret.grandTotal,
              'address': '',
            });
          }
        }
      });

      if (restoredFromDeleted) {
        await pharmacy.logEditHistory(
          entryNo: finalEntryNo,
          oldTotal: oldGrandTotal,
          oldItemsJson: oldItemsJson,
          newItemsJson: jsonEncode(pItems),
          reason: editReason.isNotEmpty ? 'RESTORED FROM DELETED: $editReason' : 'RESTORED FROM DELETED',
        );
        await pharmacy.logAudit('RESTORE_SALES_RETURN', 'Restored deleted Sales Return #$finalEntryNo via Edit ($terminalId)');
      }

      PureCloudService.recordSavedSequence('sales_return_invoices', finalEntryNo, fy: fy);
      pharmacy.invalidateNavCache('sales_return_invoices');
      ReportCacheService.instance.invalidate();
      await pharmacy.syncInventoryFromDb();

      return {
        'entry_no': finalEntryNo,
        'updated_at': serverUpdatedAt,
        'terminal_id': terminalId,
        'restored_from_deleted': restoredFromDeleted,
      };
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  // =========================================================================
  // 4. PURCHASE RETURN: SAVE / EDIT / RESTORE DELETED (ONLINE-FIRST)
  // =========================================================================
  static Future<Map<String, dynamic>> saveOrEditPurchaseReturn(
    BuildContext context,
    PharmacyProvider pharmacy,
    PurchaseReturnEntry ret, {
    required bool isEditMode,
    String? expectedUpdatedAt,
    String editReason = '',
  }) async {
    const opKey = 'save_purchase_return';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      throw Exception("You're in offline");
    }
    _inFlightOps.add(opKey);
    try {
      final config = ServerConfigService.instance;
      final branchId = config.storeBranchId;
      final terminalId = config.terminalId;
      final fy = ret.financialYear.isNotEmpty ? ret.financialYear : pharmacy.selectedFinancialYear;
      final reqEntryNo = isEditMode
          ? await _resolveStoredEntryNo('purchase_return_entries', ret.entryNo)
          : ''; // new entry: server assigns the number atomically

      final idempKey = StockOutboxService.generateIdempotencyKey(
        branchId: branchId,
        terminalId: terminalId,
        operationType: isEditMode ? 'PRET_EDIT' : 'PRET_SAVE',
        referenceNo: reqEntryNo.isNotEmpty ? reqEntryNo : 'NEW',
        timestampMicros: DateTime.now().microsecondsSinceEpoch,
      );

      final pReturn = {
        'entry_no': reqEntryNo,
        'date': ret.date.toIso8601String(),
        'supplier_name': ret.supplierName,
        'original_purchase_no': ret.originalPurchaseNo,
        'done_by': ret.doneBy,
        'gst_mode': ret.gstMode,
        'grand_total': ret.grandTotal.asCurrency,
        'financial_year': fy,
        'branch_id': branchId,
        'terminal_id': terminalId,
        'is_edit': isEditMode,
        if (isEditMode && expectedUpdatedAt != null && expectedUpdatedAt.isNotEmpty)
          'expected_updated_at': expectedUpdatedAt,
      };

      final pItems = ret.items.map((item) => {
        'product_id': item.id,
        'product_name': item.productName,
        'batch': item.batch.trim(),
        'batch_number': item.batch.trim(),
        'expiry': item.expiry,
        'qty': item.qty,
        'loose_qty': item.looseQty,
        'f_qty': item.fQty,
        'unit': item.unit,
        'packin': item.packin > 0 ? item.packin : 1,
        'mrp': item.mrp.asCurrency,
        'p_rate': item.pRate.asCurrency,
        's_rate': item.sRate.asCurrency,
        'disc_percent': item.discPercent.asCurrency,
        'gst_percent': item.gstPercent.asCurrency,
        'total': item.total.asCurrency,
        'reason': item.reason,
        'supplier': item.supplier.isNotEmpty ? item.supplier : ret.supplierName,
        'hsn_code': item.hsnCode,
        'sup_inv_no': cleanInvoiceNo(item.supInvNo),
      }).toList();

      final rpcRes = await _postRpc('fn_process_purchase_return_atomic', {
        'p_return': pReturn,
        'p_items': pItems,
        'p_idempotency_key': idempKey,
      });

      if (rpcRes['success'] != true) {
        final reason = rpcRes['reason']?.toString() ?? 'RPC_ERROR';
        if (reason == 'INSUFFICIENT_STOCK' || reason == 'STOCK_ALREADY_CONSUMED') {
          final pId = rpcRes['product_id']?.toString() ?? '';
          final bNo = rpcRes['batch_number']?.toString() ?? '';
          final avail = (rpcRes['available_stock'] as num?)?.toInt() ?? 0;
          final req = (rpcRes['required_deduct'] as num?)?.toInt() ?? 0;
          final matched = ret.items.where((i) => i.id == pId).firstOrNull;
          throw await BlockingDependencyService.instance.buildBlockingException(
            actionLabel: 'save Purchase Return #$reqEntryNo',
            productId: pId,
            productName: matched?.productName ?? '',
            batchNumber: bNo,
            availableQty: avail,
            requiredQty: req,
          );
        }
        throw Exception(rpcRes['message']?.toString() ?? 'Purchase Return failed ($reason).');
      }

      final String finalEntryNo = _cleanIntEntry(rpcRes['entry_no']?.toString() ?? reqEntryNo);
      if (finalEntryNo.isEmpty) {
        throw Exception('Server did not return an entry number. Nothing was saved locally; please retry.');
      }
      final String serverUpdatedAt = rpcRes['updated_at']?.toString() ?? DateTime.now().toUtc().toIso8601String();
      final bool restoredFromDeleted = rpcRes['restored_from_deleted'] == true;

      String oldItemsJson = '[]';
      double oldGrandTotal = 0.0;

      await DbHelper.instance.runWriteTransaction((txn) async {
        final existingHdr = await txn.query(
          'purchase_return_entries',
          where: 'entry_no = ? OR entry_no = ?',
          whereArgs: [finalEntryNo, 'PRET-$finalEntryNo'],
          limit: 1,
        );
        final int wasDeleted = existingHdr.isNotEmpty
            ? ((existingHdr.first['is_deleted'] as num?)?.toInt() ?? 0)
            : 0;
        final String oldKey = existingHdr.isNotEmpty ? existingHdr.first['entry_no'].toString() : finalEntryNo;

        final Map<String, int> netDeltaMap = {};
        if (isEditMode && existingHdr.isNotEmpty) {
          oldGrandTotal = (existingHdr.first['grand_total'] as num?)?.toDouble() ?? 0.0;
          final oldItems = await txn.query('purchase_return_items', where: 'entry_no = ?', whereArgs: [oldKey]);
          oldItemsJson = jsonEncode(oldItems);

          if (wasDeleted == 0) {
            final oldSup = existingHdr.first['supplier_name']?.toString() ?? '';
            if (oldSup.isNotEmpty && oldGrandTotal > 0) {
              await txn.rawUpdate(
                'UPDATE suppliers SET current_balance = current_balance + ? WHERE name = ? COLLATE NOCASE',
                [oldGrandTotal, oldSup],
              );
            }
            for (final old in oldItems) {
              String pId = old['product_id']?.toString().trim() ?? '';
              if (pId.isEmpty) {
                final m = await txn.query('product_master', columns: ['id'], where: 'name = ? COLLATE NOCASE', whereArgs: [old['product_name']], limit: 1);
                if (m.isNotEmpty) pId = m.first['id'].toString();
              }
              final pack = (old['packin'] as num?)?.toInt() ?? 1;
              final effPack = pack > 0 ? pack : 1;
              final int restoreUnits = (((old['qty'] as num?)?.toInt() ?? 0) + ((old['f_qty'] as num?)?.toInt() ?? 0)) * effPack +
                  ((old['loose_qty'] as num?)?.toInt() ?? 0);
              final bNorm = (old['batch'] ?? '').toString().trim().toLowerCase();
              if (pId.isNotEmpty && restoreUnits > 0) {
                final k = '$pId|$bNorm';
                netDeltaMap[k] = (netDeltaMap[k] ?? 0) + restoreUnits;
              }
            }
          }
          await txn.delete('purchase_return_items', where: 'entry_no = ? OR entry_no = ?', whereArgs: [oldKey, finalEntryNo]);
        }

        await txn.insert(
          'purchase_return_entries',
          {
            'entry_no': finalEntryNo,
            'date': ret.date.toIso8601String(),
            'supplier_name': ret.supplierName,
            'original_purchase_no': ret.originalPurchaseNo,
            'done_by': ret.doneBy,
            'gst_mode': ret.gstMode,
            'grand_total': ret.grandTotal.asCurrency,
            'financial_year': fy,
            'is_deleted': 0,
            'is_synced': 1,
            'terminal_id': terminalId,
            'updated_at': serverUpdatedAt,
          },
          conflictAlgorithm: sql.ConflictAlgorithm.replace,
        );

        final Map<String, PurchaseItem> repByKey = {};
        for (final item in ret.items) {
          final pId = await _ensureLocalProductInTxn(
            txn,
            pharmacy,
            rawId: item.id,
            name: item.productName,
            packing: item.packin,
            hsn: item.hsnCode,
            mrp: item.mrp,
            purchaseRate: item.pRate,
            saleRate: item.sRate,
            gstPercent: item.gstPercent,
          );
          final effPack = item.packin > 0 ? item.packin : 1;
          final int deductUnits = ((item.qty + item.fQty) * effPack) + item.looseQty;

          await txn.insert('purchase_return_items', {
            'entry_no': finalEntryNo,
            'product_id': pId,
            'product_name': item.productName,
            'batch': item.batch.trim(),
            'expiry': item.expiry,
            'qty': item.qty,
            'loose_qty': item.looseQty,
            'f_qty': item.fQty,
            'unit': item.unit,
            'packin': effPack,
            'mrp': item.mrp.asCurrency,
            'p_rate': item.pRate.asCurrency,
            's_rate': item.sRate.asCurrency,
            'disc_percent': item.discPercent.asCurrency,
            'gst_percent': item.gstPercent.asCurrency,
            'total': item.total.asCurrency,
            'reason': item.reason,
            'supplier': item.supplier,
            'sup_inv_no': cleanInvoiceNo(item.supInvNo),
            'hsn_code': item.hsnCode,
            'terminal_id': terminalId,
          });

          final k = '$pId|${item.batch.trim().toLowerCase()}';
          netDeltaMap[k] = (netDeltaMap[k] ?? 0) - deductUnits;
          repByKey[k] = item;
        }

        for (final entry in netDeltaMap.entries) {
          final parts = entry.key.split('|');
          final pId = parts[0];
          final bNorm = parts.length > 1 ? parts[1] : '';
          final rep = repByKey[entry.key];
          final delta = entry.value;
          await _adjustLocalBatchDeltaInTxn(
            txn,
            productId: pId,
            batchNumber: rep?.batch.trim() ?? bNorm,
            delta: delta,
          );
          if (delta != 0) {
            await DbHelper.instance.recordStockLedgerEntryInTxn(
              txn,
              entryType: restoredFromDeleted ? 'PRET_RESTORE_EDIT' : (isEditMode ? 'PRET_EDIT_NET' : 'PURCHASE_RETURN'),
              referenceNo: finalEntryNo,
              productId: pId,
              batchNumber: rep?.batch.trim() ?? bNorm,
              quantityDelta: delta,
              branchId: branchId,
              terminalId: terminalId,
              idempotencyKey: idempKey,
            );
          }
        }

        if (ret.supplierName.isNotEmpty && ret.grandTotal > 0) {
          await txn.rawUpdate(
            'UPDATE suppliers SET current_balance = current_balance - ? WHERE name = ? COLLATE NOCASE',
            [ret.grandTotal, ret.supplierName],
          );
        }
      });

      if (restoredFromDeleted) {
        await pharmacy.logEditHistory(
          entryNo: finalEntryNo,
          oldTotal: oldGrandTotal,
          oldItemsJson: oldItemsJson,
          newItemsJson: jsonEncode(pItems),
          reason: editReason.isNotEmpty ? 'RESTORED FROM DELETED: $editReason' : 'RESTORED FROM DELETED',
        );
        await pharmacy.logAudit('RESTORE_PURCHASE_RETURN', 'Restored deleted Purchase Return #$finalEntryNo via Edit ($terminalId)');
      }

      PureCloudService.recordSavedSequence('purchase_return_entries', finalEntryNo, fy: fy);
      pharmacy.invalidateNavCache('purchase_return_entries');
      ReportCacheService.instance.invalidate();
      await pharmacy.syncInventoryFromDb();
      await pharmacy.fetchAccounts();

      return {
        'entry_no': finalEntryNo,
        'updated_at': serverUpdatedAt,
        'terminal_id': terminalId,
        'restored_from_deleted': restoredFromDeleted,
      };
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  // =========================================================================
  // 5. STOCK ADJUSTMENT (BATCH / QUICK): SAVE / EDIT / RESTORE DELETED
  // =========================================================================
  static Future<Map<String, dynamic>> saveOrEditStockAdjustment(
    BuildContext context,
    PharmacyProvider pharmacy,
    StockAdjustment adj, {
    required bool isEditMode,
    String? expectedUpdatedAt,
    String editReason = '',
  }) async {
    const opKey = 'save_stock_adjustment';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      throw Exception("You're in offline");
    }
    _inFlightOps.add(opKey);
    try {
      final config = ServerConfigService.instance;
      final branchId = config.storeBranchId;
      final terminalId = config.terminalId;
      final fy = adj.financialYear.isNotEmpty ? adj.financialYear : pharmacy.selectedFinancialYear;
      final reqEntryNo = isEditMode
          ? await _resolveStoredEntryNo('stock_adjustments', adj.entryNo)
          : ''; // new entry: server assigns the number atomically

      final idempKey = StockOutboxService.generateIdempotencyKey(
        branchId: branchId,
        terminalId: terminalId,
        operationType: isEditMode ? 'ADJ_EDIT' : 'ADJ_SAVE',
        referenceNo: reqEntryNo.isNotEmpty ? reqEntryNo : 'NEW',
        timestampMicros: DateTime.now().microsecondsSinceEpoch,
      );

      final pAdjustment = {
        'entry_no': reqEntryNo,
        'date': adj.date.toIso8601String(),
        'done_by': adj.doneBy.isNotEmpty ? adj.doneBy : 'Admin',
        'reason': adj.reason,
        'grand_total': adj.grandTotal.asCurrency,
        'financial_year': fy,
        'branch_id': branchId,
        'terminal_id': terminalId,
        'is_edit': isEditMode,
        if (isEditMode && expectedUpdatedAt != null && expectedUpdatedAt.isNotEmpty)
          'expected_updated_at': expectedUpdatedAt,
      };

      final pItems = adj.items.map((it) => {
        'product_id': it.product.id,
        'batch_number': it.product.batch.trim(),
        'qty': it.qty,
        'purchase_rate': it.purchaseRate.asCurrency,
        'total': it.total.asCurrency,
      }).toList();

      final rpcRes = await _postRpc('fn_process_stock_adjustment_atomic', {
        'p_adjustment': pAdjustment,
        'p_items': pItems,
        'p_idempotency_key': idempKey,
      });

      if (rpcRes['success'] != true) {
        final reason = rpcRes['reason']?.toString() ?? 'RPC_ERROR';
        if (reason == 'STOCK_ALREADY_CONSUMED' || reason == 'INSUFFICIENT_STOCK') {
          final pId = rpcRes['product_id']?.toString() ?? '';
          final bNo = rpcRes['batch_number']?.toString() ?? '';
          final avail = (rpcRes['available_stock'] as num?)?.toInt() ?? 0;
          final req = (rpcRes['required_deduct'] as num?)?.toInt() ?? 0;
          final matched = adj.items.where((i) => i.product.id == pId).firstOrNull;
          throw await BlockingDependencyService.instance.buildBlockingException(
            actionLabel: 'save Stock Adjustment #$reqEntryNo',
            productId: pId,
            productName: matched?.product.name ?? '',
            batchNumber: bNo,
            availableQty: avail,
            requiredQty: req,
          );
        }
        throw Exception(rpcRes['message']?.toString() ?? 'Stock Adjustment failed ($reason).');
      }

      final String finalEntryNo = _cleanIntEntry(rpcRes['entry_no']?.toString() ?? reqEntryNo);
      if (finalEntryNo.isEmpty) {
        throw Exception('Server did not return an entry number. Nothing was saved locally; please retry.');
      }
      final String serverUpdatedAt = rpcRes['updated_at']?.toString() ?? DateTime.now().toUtc().toIso8601String();
      final bool restoredFromDeleted = rpcRes['restored_from_deleted'] == true;

      String oldItemsJson = '[]';
      double oldGrandTotal = 0.0;

      await DbHelper.instance.runWriteTransaction((txn) async {
        final existingHdr = await txn.query(
          'stock_adjustments',
          where: 'entry_no = ?',
          whereArgs: [finalEntryNo],
          limit: 1,
        );
        final int wasDeleted = existingHdr.isNotEmpty
            ? ((existingHdr.first['is_deleted'] as num?)?.toInt() ?? 0)
            : 0;

        final Map<String, int> netDeltaMap = {};
        if (isEditMode && existingHdr.isNotEmpty) {
          oldGrandTotal = (existingHdr.first['grand_total'] as num?)?.toDouble() ?? 0.0;
          final oldItems = await txn.query('stock_adjustment_items', where: 'adjustment_no = ?', whereArgs: [finalEntryNo]);
          oldItemsJson = jsonEncode(oldItems);

          if (wasDeleted == 0) {
            for (final old in oldItems) {
              final pId = old['product_id']?.toString().trim() ?? '';
              final bNorm = (old['batch_number'] ?? '').toString().trim().toLowerCase();
              final q = (old['qty'] as num?)?.toInt() ?? 0;
              if (pId.isNotEmpty && q != 0) {
                final k = '$pId|$bNorm';
                netDeltaMap[k] = (netDeltaMap[k] ?? 0) - q;
              }
            }
          }
          await txn.delete('stock_adjustment_items', where: 'adjustment_no = ?', whereArgs: [finalEntryNo]);
        }

        await txn.insert(
          'stock_adjustments',
          {
            'entry_no': finalEntryNo,
            'date': adj.date.toIso8601String(),
            'done_by': adj.doneBy,
            'reason': adj.reason,
            'grand_total': adj.grandTotal.asCurrency,
            'financial_year': fy,
            'is_deleted': 0,
            'is_synced': 1,
            'terminal_id': terminalId,
            'updated_at': serverUpdatedAt,
          },
          conflictAlgorithm: sql.ConflictAlgorithm.replace,
        );

        final Map<String, StockAdjustmentItem> repByKey = {};
        for (final item in adj.items) {
          final pId = await _ensureLocalProductInTxn(
            txn,
            pharmacy,
            rawId: item.product.id,
            name: item.product.name,
            packing: item.product.packSize,
            hsn: item.product.hsnCode,
            mrp: item.product.mrp,
            purchaseRate: item.purchaseRate,
            saleRate: item.product.salePrice,
            gstPercent: item.product.gstPercent,
          );
          await txn.insert('stock_adjustment_items', {
            'adjustment_no': finalEntryNo,
            'product_id': pId,
            'batch_number': item.product.batch.trim(),
            'qty': item.qty,
            'purchase_rate': item.purchaseRate.asCurrency,
            'total': item.total.asCurrency,
            'terminal_id': terminalId,
          });
          final k = '$pId|${item.product.batch.trim().toLowerCase()}';
          netDeltaMap[k] = (netDeltaMap[k] ?? 0) + item.qty;
          repByKey[k] = item;
        }

        for (final entry in netDeltaMap.entries) {
          final parts = entry.key.split('|');
          final pId = parts[0];
          final bNorm = parts.length > 1 ? parts[1] : '';
          final rep = repByKey[entry.key];
          final delta = entry.value;
          await _adjustLocalBatchDeltaInTxn(
            txn,
            productId: pId,
            batchNumber: rep?.product.batch.trim() ?? bNorm,
            delta: delta,
            mrp: rep?.product.mrp ?? 0.0,
            purchaseRate: rep?.purchaseRate ?? 0.0,
            saleRate: rep?.product.salePrice ?? 0.0,
            expiryDate: rep?.product.expiry ?? '',
            packing: rep?.product.packSize ?? 1,
          );
          if (delta != 0) {
            await DbHelper.instance.recordStockLedgerEntryInTxn(
              txn,
              entryType: restoredFromDeleted ? 'ADJ_RESTORE_EDIT' : (isEditMode ? 'ADJ_EDIT_NET' : 'ADJUSTMENT'),
              referenceNo: finalEntryNo,
              productId: pId,
              batchNumber: rep?.product.batch.trim() ?? bNorm,
              quantityDelta: delta,
              branchId: branchId,
              terminalId: terminalId,
              idempotencyKey: idempKey,
            );
          }
        }
      });

      if (restoredFromDeleted) {
        await pharmacy.logEditHistory(
          entryNo: finalEntryNo,
          oldTotal: oldGrandTotal,
          oldItemsJson: oldItemsJson,
          newItemsJson: jsonEncode(pItems),
          reason: editReason.isNotEmpty ? 'RESTORED FROM DELETED: $editReason' : 'RESTORED FROM DELETED',
        );
        await pharmacy.logAudit('RESTORE_ADJUSTMENT', 'Restored deleted Stock Adjustment #$finalEntryNo via Edit ($terminalId)');
      }

      PureCloudService.recordSavedSequence('stock_adjustments', finalEntryNo, fy: fy);
      pharmacy.invalidateNavCache('stock_adjustments');
      ReportCacheService.instance.invalidate();
      await pharmacy.syncInventoryFromDb();

      return {
        'entry_no': finalEntryNo,
        'updated_at': serverUpdatedAt,
        'terminal_id': terminalId,
        'restored_from_deleted': restoredFromDeleted,
      };
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  // =========================================================================
  // 6. DAMAGE / EXPIRY WRITE-OFF (ONLINE-FIRST)
  // =========================================================================
  static Future<Map<String, dynamic>> saveStockWriteOffOnlineFirst(
    BuildContext context,
    PharmacyProvider pharmacy,
    StockWriteOff writeOff,
  ) async {
    const opKey = 'save_write_off';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      throw Exception("You're in offline");
    }
    _inFlightOps.add(opKey);
    try {
      final config = ServerConfigService.instance;
      final branchId = config.storeBranchId;
      final terminalId = config.terminalId;
      final fy = writeOff.financialYear.isNotEmpty ? writeOff.financialYear : pharmacy.selectedFinancialYear;
      final idempKey = StockOutboxService.generateIdempotencyKey(
        branchId: branchId,
        terminalId: terminalId,
        operationType: 'WRITE_OFF',
        referenceNo: writeOff.id,
        timestampMicros: DateTime.now().microsecondsSinceEpoch,
      );

      final rpcRes = await _postRpc('fn_process_stock_write_off_atomic', {
        'p_write_off': {
          'id': writeOff.id,
          'date': writeOff.date.toIso8601String(),
          'product_id': writeOff.product.id,
          'batch_number': writeOff.product.batch.trim(),
          'quantity': writeOff.quantity,
          'reason': writeOff.reason,
          'loss_value': writeOff.lossValue.asCurrency,
          'financial_year': fy,
          'branch_id': branchId,
          'terminal_id': terminalId,
          'user_id': 'Admin',
        },
        'p_idempotency_key': idempKey,
      });

      if (rpcRes['success'] != true) {
        final reason = rpcRes['reason']?.toString() ?? 'RPC_ERROR';
        throw Exception(rpcRes['message']?.toString() ?? 'Damage / Write-Off failed ($reason).');
      }

      final nowIso = DateTime.now().toUtc().toIso8601String();
      await DbHelper.instance.runWriteTransaction((txn) async {
        await txn.insert(
          'stock_write_offs',
          {
            'id': writeOff.id,
            'date': writeOff.date.toIso8601String(),
            'product_id': writeOff.product.id,
            'batch_number': writeOff.product.batch.trim(),
            'quantity': writeOff.quantity,
            'reason': writeOff.reason,
            'loss_value': writeOff.lossValue.asCurrency,
            'financial_year': fy,
            'is_deleted': 0,
            'is_synced': 1,
            'terminal_id': terminalId,
            'updated_at': nowIso,
          },
          conflictAlgorithm: sql.ConflictAlgorithm.replace,
        );

        await _adjustLocalBatchDeltaInTxn(
          txn,
          productId: writeOff.product.id,
          batchNumber: writeOff.product.batch.trim(),
          delta: -writeOff.quantity,
        );

        await DbHelper.instance.recordStockLedgerEntryInTxn(
          txn,
          entryType: 'WRITE_OFF',
          referenceNo: writeOff.id,
          productId: writeOff.product.id,
          batchNumber: writeOff.product.batch.trim(),
          quantityDelta: -writeOff.quantity,
          branchId: branchId,
          terminalId: terminalId,
          idempotencyKey: idempKey,
        );
      });

      await pharmacy.syncInventoryFromDb();

      return {
        'id': writeOff.id,
        'updated_at': nowIso,
        'terminal_id': terminalId,
      };
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  // =========================================================================
  // 7. UNIFIED SOFT-VOID DELETE (PRESERVES HEADER + ITEMS + TOTALS)
  // =========================================================================
  static Future<void> voidDocumentOnlineFirst(
    BuildContext context,
    PharmacyProvider pharmacy, {
    required String table,
    required String entryNo,
    String? expectedUpdatedAt,
    String productNameHint = '',
  }) async {
    final opKey = 'void_${table}_$entryNo';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      throw Exception("You're in offline");
    }
    _inFlightOps.add(opKey);
    try {
      final cleanNo = (table == 'stock_write_offs')
          ? entryNo.trim()
          : await _resolveStoredEntryNo(table, entryNo);
      final config = ServerConfigService.instance;
      final branchId = config.storeBranchId;
      final terminalId = config.terminalId;

      final res = await PureCloudService.instance.voidDocument(
        table: table,
        entryNo: cleanNo,
        expectedUpdatedAt: expectedUpdatedAt,
      );

      if (res['success'] != true) {
        final reason = res['reason']?.toString() ?? 'VOID_ERROR';
        if (reason == 'STOCK_ALREADY_CONSUMED' || reason == 'INSUFFICIENT_STOCK') {
          final pId = res['product_id']?.toString() ?? '';
          final bNo = res['batch_number']?.toString() ?? '';
          final avail = (res['available_stock'] as num?)?.toInt() ?? 0;
          final req = (res['required_deduct'] as num?)?.toInt() ?? 0;
          throw await BlockingDependencyService.instance.buildBlockingException(
            actionLabel: 'delete #$cleanNo',
            productId: pId,
            productName: productNameHint,
            batchNumber: bNo,
            availableQty: avail,
            requiredQty: req,
            excludeEntryType: table,
            excludeEntryNo: cleanNo,
          );
        }
        throw Exception(res['message']?.toString() ?? 'Delete blocked by server ($reason).');
      }

      final serverUpdatedAt = res['updated_at']?.toString() ?? DateTime.now().toUtc().toIso8601String();

      await DbHelper.instance.runWriteTransaction((txn) async {
        await _applyLocalVoidInTxn(
          txn,
          table: table,
          entryNo: cleanNo,
          rawEntryNo: entryNo,
          serverUpdatedAt: serverUpdatedAt,
          branchId: branchId,
          terminalId: terminalId,
        );
      });

      PureCloudService.invalidateNavCache();
      pharmacy.invalidateNavCache(table);
      ReportCacheService.instance.invalidate();
      await pharmacy.syncInventoryFromDb();
      await pharmacy.fetchAccounts();
      await pharmacy.recalculateTodayStatsFromDb();

      try {
        LanSyncService.instance.broadcastEvent('DOC_VOIDED', {
          'event_id': 'DOC_VOIDED_${table}_${cleanNo}_${DateTime.now().microsecondsSinceEpoch}',
          'table': table,
          'entry_no': cleanNo,
          'terminal_id': terminalId,
        });
      } catch (_) {}

      await pharmacy.logAudit(
        'SOFT_DELETE_${table.toUpperCase()}',
        'Voided $table #$cleanNo ($terminalId)',
      );
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  @visibleForTesting
  static Future<void> applyLocalVoidInTxnForTest(
    sql.Transaction txn, {
    required String table,
    required String entryNo,
    String? rawEntryNo,
    String? serverUpdatedAt,
    String branchId = 'MAIN_STORE',
    String terminalId = 'POS-01',
  }) {
    return _applyLocalVoidInTxn(
      txn,
      table: table,
      entryNo: entryNo,
      rawEntryNo: rawEntryNo ?? entryNo,
      serverUpdatedAt: serverUpdatedAt ?? DateTime.now().toUtc().toIso8601String(),
      branchId: branchId,
      terminalId: terminalId,
    );
  }

  static Future<void> _applyLocalVoidInTxn(
    sql.Transaction txn, {
    required String table,
    required String entryNo,
    required String rawEntryNo,
    required String serverUpdatedAt,
    required String branchId,
    required String terminalId,
  }) async {
    final idempKey = StockOutboxService.generateIdempotencyKey(
      branchId: branchId,
      terminalId: terminalId,
      operationType: 'VOID_${table.toUpperCase()}',
      referenceNo: entryNo,
      timestampMicros: DateTime.now().microsecondsSinceEpoch,
    );

    if (table == 'sales_invoices') {
      final hdr = await txn.query(
        'sales_invoices',
        where: 'entry_no = ? OR entry_no = ?',
        whereArgs: [entryNo, rawEntryNo],
        limit: 1,
      );
      if (hdr.isEmpty || (hdr.first['is_deleted'] as num?)?.toInt() == 1) return;
      final row = hdr.first;
      final actualKey = row['entry_no'].toString();
      final String customerAcc = row['customer_acc']?.toString() ?? 'Cash';
      final String accUpper = customerAcc.trim().toUpperCase();
      final bool wasPaid = (row['is_paid'] as num?)?.toInt() == 1 ||
          accUpper == 'CASH' ||
          accUpper == 'UPI' ||
          accUpper == 'CARD';
      final String patient = row['patient']?.toString() ?? '';
      final double rawUnpaid = ((row['grand_total'] as num?)?.toDouble() ?? 0.0) -
          ((row['rcvd_amt'] as num?)?.toDouble() ?? 0.0);
      final double unpaid = wasPaid ? 0.0 : (rawUnpaid > 0 ? rawUnpaid : 0.0);
      if (unpaid > 0 && patient.isNotEmpty) {
        await txn.rawUpdate(
          'UPDATE patients SET current_balance = current_balance - ? WHERE name = ? COLLATE NOCASE',
          [unpaid, patient],
        );
      }
      final items = await txn.query('sales_items', where: 'invoice_no = ?', whereArgs: [actualKey]);
      for (final item in items) {
        final pId = item['product_id']?.toString() ?? '';
        final bNo = item['batch_number']?.toString() ?? '';
        final q = ((item['qty'] as num?)?.toInt() ?? 0) + ((item['f_qty'] as num?)?.toInt() ?? 0);
        if (pId.isNotEmpty && q > 0) {
          await _adjustLocalBatchDeltaInTxn(txn, productId: pId, batchNumber: bNo, delta: q);
          await DbHelper.instance.recordStockLedgerEntryInTxn(
            txn,
            entryType: 'VOID_SALE',
            referenceNo: actualKey,
            productId: pId,
            batchNumber: bNo,
            quantityDelta: q,
            branchId: branchId,
            terminalId: terminalId,
            idempotencyKey: idempKey,
          );
        }
      }
      await txn.update(
        'sales_invoices',
        {'is_deleted': 1, 'is_synced': 1, 'updated_at': serverUpdatedAt},
        where: 'entry_no = ?',
        whereArgs: [actualKey],
      );
    } else if (table == 'purchase_entries') {
      final hdr = await txn.query(
        'purchase_entries',
        where: 'entry_no = ? OR entry_no = ?',
        whereArgs: [entryNo, rawEntryNo],
        limit: 1,
      );
      if (hdr.isEmpty || (hdr.first['is_deleted'] as num?)?.toInt() == 1) return;
      final row = hdr.first;
      final actualKey = row['entry_no'].toString();
      final sup = row['supplier_name']?.toString() ?? '';
      final grand = (row['grand_total'] as num?)?.toDouble() ?? 0.0;
      final paid = (row['paid_amount'] as num?)?.toDouble() ?? 0.0;
      final pStatus = (row['payment_status'] as num?)?.toInt() ?? 0;
      final unpaid = pStatus == 1 ? 0.0 : ((grand - paid) > 0 ? (grand - paid) : 0.0);
      if (sup.isNotEmpty && unpaid > 0) {
        await txn.rawUpdate(
          'UPDATE suppliers SET current_balance = current_balance - ? WHERE name = ? COLLATE NOCASE',
          [unpaid, sup],
        );
      }
      final items = await txn.query('purchase_items', where: 'entry_no = ?', whereArgs: [actualKey]);
      for (final item in items) {
        final pId = item['product_id']?.toString() ?? '';
        final bNo = item['batch']?.toString() ?? '';
        final pack = (item['packin'] as num?)?.toInt() ?? 1;
        final effPack = pack > 0 ? pack : 1;
        final q = (((item['qty'] as num?)?.toInt() ?? 0) + ((item['f_qty'] as num?)?.toInt() ?? 0)) * effPack +
            ((item['loose_qty'] as num?)?.toInt() ?? 0);
        if (pId.isNotEmpty && q > 0) {
          await _adjustLocalBatchDeltaInTxn(txn, productId: pId, batchNumber: bNo, delta: -q);
          await DbHelper.instance.recordStockLedgerEntryInTxn(
            txn,
            entryType: 'VOID_PURCHASE',
            referenceNo: actualKey,
            productId: pId,
            batchNumber: bNo,
            quantityDelta: -q,
            branchId: branchId,
            terminalId: terminalId,
            idempotencyKey: idempKey,
          );
        }
      }
      await txn.update(
        'purchase_entries',
        {'is_deleted': 1, 'is_synced': 1, 'updated_at': serverUpdatedAt},
        where: 'entry_no = ?',
        whereArgs: [actualKey],
      );
    } else if (table == 'sales_return_invoices') {
      final hdr = await txn.query(
        'sales_return_invoices',
        where: 'entry_no = ? OR entry_no = ? OR entry_no = ?',
        whereArgs: [entryNo, rawEntryNo, 'SRET-$entryNo'],
        limit: 1,
      );
      if (hdr.isEmpty || (hdr.first['is_deleted'] as num?)?.toInt() == 1) return;
      final row = hdr.first;
      final actualKey = row['entry_no'].toString();
      final pat = row['patient']?.toString() ?? '';
      final grand = (row['grand_total'] as num?)?.toDouble() ?? 0.0;
      if (pat.isNotEmpty && grand > 0) {
        await txn.rawUpdate(
          'UPDATE patients SET current_balance = current_balance + ? WHERE name = ? COLLATE NOCASE',
          [grand, pat],
        );
      }
      final items = await txn.query('sales_return_items', where: 'return_no = ?', whereArgs: [actualKey]);
      for (final item in items) {
        final pId = item['product_id']?.toString() ?? '';
        final bNo = item['batch_number']?.toString() ?? '';
        final q = (item['quantity'] as num?)?.toInt() ?? (item['qty'] as num?)?.toInt() ?? 0;
        if (pId.isNotEmpty && q > 0) {
          await _adjustLocalBatchDeltaInTxn(txn, productId: pId, batchNumber: bNo, delta: -q);
          await DbHelper.instance.recordStockLedgerEntryInTxn(
            txn,
            entryType: 'VOID_SALES_RETURN',
            referenceNo: actualKey,
            productId: pId,
            batchNumber: bNo,
            quantityDelta: -q,
            branchId: branchId,
            terminalId: terminalId,
            idempotencyKey: idempKey,
          );
        }
      }
      await txn.update(
        'sales_return_invoices',
        {'is_deleted': 1, 'is_synced': 1, 'updated_at': serverUpdatedAt},
        where: 'entry_no = ?',
        whereArgs: [actualKey],
      );
    } else if (table == 'purchase_return_entries') {
      final hdr = await txn.query(
        'purchase_return_entries',
        where: 'entry_no = ? OR entry_no = ? OR entry_no = ?',
        whereArgs: [entryNo, rawEntryNo, 'PRET-$entryNo'],
        limit: 1,
      );
      if (hdr.isEmpty || (hdr.first['is_deleted'] as num?)?.toInt() == 1) return;
      final row = hdr.first;
      final actualKey = row['entry_no'].toString();
      final sup = row['supplier_name']?.toString() ?? '';
      final grand = (row['grand_total'] as num?)?.toDouble() ?? 0.0;
      if (sup.isNotEmpty && grand > 0) {
        await txn.rawUpdate(
          'UPDATE suppliers SET current_balance = current_balance + ? WHERE name = ? COLLATE NOCASE',
          [grand, sup],
        );
      }
      final items = await txn.query('purchase_return_items', where: 'entry_no = ?', whereArgs: [actualKey]);
      for (final item in items) {
        String pId = item['product_id']?.toString().trim() ?? '';
        if (pId.isEmpty) {
          final m = await txn.query('product_master', columns: ['id'], where: 'name = ? COLLATE NOCASE', whereArgs: [item['product_name']], limit: 1);
          if (m.isNotEmpty) pId = m.first['id'].toString();
        }
        final bNo = item['batch']?.toString() ?? '';
        final pack = (item['packin'] as num?)?.toInt() ?? 1;
        final effPack = pack > 0 ? pack : 1;
        final q = (((item['qty'] as num?)?.toInt() ?? 0) + ((item['f_qty'] as num?)?.toInt() ?? 0)) * effPack +
            ((item['loose_qty'] as num?)?.toInt() ?? 0);
        if (pId.isNotEmpty && q > 0) {
          await _adjustLocalBatchDeltaInTxn(txn, productId: pId, batchNumber: bNo, delta: q);
          await DbHelper.instance.recordStockLedgerEntryInTxn(
            txn,
            entryType: 'VOID_PURCHASE_RETURN',
            referenceNo: actualKey,
            productId: pId,
            batchNumber: bNo,
            quantityDelta: q,
            branchId: branchId,
            terminalId: terminalId,
            idempotencyKey: idempKey,
          );
        }
      }
      await txn.update(
        'purchase_return_entries',
        {'is_deleted': 1, 'is_synced': 1, 'updated_at': serverUpdatedAt},
        where: 'entry_no = ?',
        whereArgs: [actualKey],
      );
    } else if (table == 'stock_adjustments') {
      final hdr = await txn.query(
        'stock_adjustments',
        where: 'entry_no = ? OR entry_no = ?',
        whereArgs: [entryNo, rawEntryNo],
        limit: 1,
      );
      if (hdr.isEmpty || (hdr.first['is_deleted'] as num?)?.toInt() == 1) return;
      final actualKey = hdr.first['entry_no'].toString();
      final items = await txn.query('stock_adjustment_items', where: 'adjustment_no = ?', whereArgs: [actualKey]);
      for (final item in items) {
        final pId = item['product_id']?.toString() ?? '';
        final bNo = item['batch_number']?.toString() ?? '';
        final q = (item['qty'] as num?)?.toInt() ?? 0;
        if (pId.isNotEmpty && q != 0) {
          await _adjustLocalBatchDeltaInTxn(txn, productId: pId, batchNumber: bNo, delta: -q);
          await DbHelper.instance.recordStockLedgerEntryInTxn(
            txn,
            entryType: 'VOID_ADJUSTMENT',
            referenceNo: actualKey,
            productId: pId,
            batchNumber: bNo,
            quantityDelta: -q,
            branchId: branchId,
            terminalId: terminalId,
            idempotencyKey: idempKey,
          );
        }
      }
      await txn.update(
        'stock_adjustments',
        {'is_deleted': 1, 'is_synced': 1, 'updated_at': serverUpdatedAt},
        where: 'entry_no = ?',
        whereArgs: [actualKey],
      );
    } else if (table == 'stock_write_offs') {
      final hdr = await txn.query(
        'stock_write_offs',
        where: 'id = ?',
        whereArgs: [rawEntryNo],
        limit: 1,
      );
      if (hdr.isEmpty || (hdr.first['is_deleted'] as num?)?.toInt() == 1) return;
      final row = hdr.first;
      final pId = row['product_id']?.toString() ?? '';
      final bNo = row['batch_number']?.toString() ?? '';
      final q = (row['quantity'] as num?)?.toInt() ?? 0;
      if (pId.isNotEmpty && q > 0) {
        await _adjustLocalBatchDeltaInTxn(txn, productId: pId, batchNumber: bNo, delta: q);
        await DbHelper.instance.recordStockLedgerEntryInTxn(
          txn,
          entryType: 'VOID_WRITE_OFF',
          referenceNo: rawEntryNo,
          productId: pId,
          batchNumber: bNo,
          quantityDelta: q,
          branchId: branchId,
          terminalId: terminalId,
          idempotencyKey: idempKey,
        );
      }
      await txn.update(
        'stock_write_offs',
        {'is_deleted': 1, 'is_synced': 1, 'updated_at': serverUpdatedAt},
        where: 'id = ?',
        whereArgs: [rawEntryNo],
      );
    }
  }

  // =========================================================================
  // 8. RECENT & ANALYSIS LOADERS (INCLUDING DELETED + SEPARATE TERMINAL_ID)
  // =========================================================================
  static Future<List<SaleInvoice>> loadRecentSalesIncludingDeleted(
    String financialYear, {
    int limit = 80,
  }) async {
    if (kIsWeb) return [];
    final db = await DbHelper.instance.database;
    final rows = await db.query(
      'sales_invoices',
      where: "financial_year = ? OR financial_year IS NULL OR financial_year = ''",
      whereArgs: [financialYear],
      orderBy: "CAST(CASE WHEN entry_no NOT GLOB '*[^0-9]*' THEN entry_no WHEN entry_no GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]_[0-9]*' THEN SUBSTR(entry_no, INSTR(entry_no, '_') + 1) ELSE '0' END AS INTEGER) DESC, date DESC",
      limit: limit,
    );

    final List<SaleInvoice> out = [];
    for (final s in rows) {
      final dt = DateTime.tryParse(s['date']?.toString() ?? '') ?? DateTime.now();
      final fy = (s['financial_year']?.toString().trim().isNotEmpty == true)
          ? s['financial_year'].toString().trim()
          : _calcFinancialYear(dt);
      if (financialYear.isNotEmpty && fy != financialYear) continue;

      out.add(SaleInvoice(
        entryNo: _cleanIntEntry(s['entry_no']?.toString() ?? ''),
        date: dt,
        customerAcc: s['customer_acc']?.toString() ?? 'Cash',
        patient: s['patient']?.toString() ?? '',
        mobile: s['mobile']?.toString() ?? '',
        doctor: s['doctor']?.toString() ?? '',
        doctorRegNo: s['doctor_reg_no']?.toString() ?? '',
        specialOrderJson: s['special_order_json']?.toString() ?? '[]',
        taxType: s['tax_type']?.toString() ?? 'Non Gst',
        days: (s['days'] as num?)?.toInt() ?? 0,
        items: const [],
        subTotal: (s['sub_total'] as num?)?.toDouble() ?? 0.0,
        discountPercent: (s['discount_percent'] as num?)?.toDouble() ?? 0.0,
        discount: (s['discount'] as num?)?.toDouble() ?? 0.0,
        additionalDiscount: (s['additional_discount'] as num?)?.toDouble() ?? 0.0,
        otherCharge: (s['other_charge'] as num?)?.toDouble() ?? 0.0,
        rcvdAmt: (s['rcvd_amt'] as num?)?.toDouble() ?? 0.0,
        roundOff: (s['round_off'] as num?)?.toDouble() ?? 0.0,
        grandTotal: (s['grand_total'] as num?)?.toDouble() ?? (s['total_amount'] as num?)?.toDouble() ?? 0.0,
        agent: s['agent']?.toString() ?? 'Admin',
        expectingDate: s['expecting_date']?.toString() ?? '',
        specialCustomerName: s['special_customer_name']?.toString() ?? '',
        specialCustomerPhone: s['special_customer_phone']?.toString() ?? '',
        paymentRemarks: s['payment_remarks']?.toString() ?? '',
        secondaryAcc: s['secondary_acc']?.toString() ?? '',
        secondaryAmt: (s['secondary_amt'] as num?)?.toDouble() ?? 0.0,
        financialYear: fy,
        isDeleted: (s['is_deleted'] as num?)?.toInt() == 1,
        isPaid: (s['is_paid'] as num?)?.toInt() == 1,
        terminalId: s['terminal_id']?.toString() ?? '',
        updatedAt: s['updated_at']?.toString() ?? '',
      ));
    }
    return out;
  }

  static Future<List<PurchaseEntry>> loadRecentPurchasesIncludingDeleted(
    String financialYear, {
    int limit = 80,
  }) async {
    if (kIsWeb) return [];
    final db = await DbHelper.instance.database;
    final rows = await db.query(
      'purchase_entries',
      where: "financial_year = ? OR financial_year IS NULL OR financial_year = ''",
      whereArgs: [financialYear],
      orderBy: "CAST(CASE WHEN entry_no NOT GLOB '*[^0-9]*' THEN entry_no WHEN entry_no GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]_[0-9]*' THEN SUBSTR(entry_no, INSTR(entry_no, '_') + 1) ELSE '0' END AS INTEGER) DESC, date DESC",
      limit: limit,
    );

    final entryNos = rows.map((m) => m['entry_no'].toString()).toList();
    final Map<String, List<PurchaseItem>> itemsMap = {};
    if (entryNos.isNotEmpty) {
      final placeholders = List.filled(entryNos.length, '?').join(',');
      final itemRows = await db.rawQuery(
        'SELECT * FROM purchase_items WHERE entry_no IN ($placeholders)',
        entryNos,
      );
      for (final i in itemRows) {
        final en = i['entry_no']?.toString() ?? '';
        itemsMap.putIfAbsent(en, () => []).add(PurchaseItem(
          id: i['product_id']?.toString() ?? '',
          productName: i['product_name']?.toString() ?? '',
          extra: i['extra']?.toString() ?? '',
          batch: i['batch']?.toString() ?? '',
          expiry: i['expiry']?.toString() ?? '',
          packin: (i['packin'] as num?)?.toInt() ?? 1,
          qty: (i['qty'] as num?)?.toInt() ?? 0,
          fQty: (i['f_qty'] as num?)?.toInt() ?? 0,
          mrp: (i['mrp'] as num?)?.toDouble() ?? 0.0,
          pRate: (i['p_rate'] as num?)?.toDouble() ?? 0.0,
          gross: (i['gross'] as num?)?.toDouble() ?? 0.0,
          discPercent: (i['disc_percent'] as num?)?.toDouble() ?? 0.0,
          discAmt: (i['disc_amt'] as num?)?.toDouble() ?? 0.0,
          net: (i['net'] as num?)?.toDouble() ?? 0.0,
          gstPercent: (i['gst_percent'] as num?)?.toDouble() ?? 0.0,
          gstAmt: (i['gst_amt'] as num?)?.toDouble() ?? 0.0,
          total: (i['total'] as num?)?.toDouble() ?? 0.0,
          rack: i['rack']?.toString() ?? '',
          hsnCode: i['hsn_code']?.toString() ?? '',
          sDiscPercent: (i['s_disc_percent'] as num?)?.toDouble() ?? 0.0,
          sRate: (i['s_rate'] as num?)?.toDouble() ?? 0.0,
          lCost: (i['l_cost'] as num?)?.toDouble() ?? 0.0,
        ));
      }
    }

    final List<PurchaseEntry> out = [];
    for (final p in rows) {
      final dt = DateTime.tryParse(p['date']?.toString() ?? '') ?? DateTime.now();
      final fy = (p['financial_year']?.toString().trim().isNotEmpty == true)
          ? p['financial_year'].toString().trim()
          : _calcFinancialYear(dt);
      if (financialYear.isNotEmpty && fy != financialYear) continue;

      final rawEn = p['entry_no']?.toString() ?? '';
      out.add(PurchaseEntry(
        entryNo: _cleanIntEntry(rawEn),
        date: dt,
        supplierName: p['supplier_name']?.toString() ?? '',
        supInvNo: cleanInvoiceNo(p['sup_inv_no']),
        supInvDate: p['sup_inv_date'] != null ? (DateTime.tryParse(p['sup_inv_date'].toString()) ?? dt) : dt,
        doneBy: p['done_by']?.toString() ?? '',
        invTotal: (p['inv_total'] as num?)?.toDouble() ?? 0.0,
        remarks: p['remarks']?.toString() ?? '',
        days: (p['days'] as num?)?.toInt() ?? 0,
        items: itemsMap[rawEn] ?? [],
        subTotal: (p['sub_total'] as num?)?.toDouble() ?? 0.0,
        discount: (p['discount'] as num?)?.toDouble() ?? 0.0,
        otherCharge: (p['other_charge'] as num?)?.toDouble() ?? 0.0,
        roundOff: (p['round_off'] as num?)?.toDouble() ?? 0.0,
        grandTotal: (p['grand_total'] as num?)?.toDouble() ?? 0.0,
        financialYear: fy,
        isDeleted: (p['is_deleted'] as num?)?.toInt() == 1,
        taxType: p['tax_type']?.toString() ?? 'Gst',
        paymentStatus: (p['payment_status'] as num?)?.toInt() ?? 0,
        paymentMode: p['payment_mode']?.toString(),
        paymentRemarks: p['payment_remarks']?.toString(),
        paymentDate: p['payment_date'] != null ? DateTime.tryParse(p['payment_date'].toString()) : null,
        paidAmount: (p['paid_amount'] as num?)?.toDouble() ?? 0.0,
        terminalId: p['terminal_id']?.toString() ?? '',
        updatedAt: p['updated_at']?.toString() ?? '',
      ));
    }
    return out;
  }

  static Future<List<SaleReturnInvoice>> loadRecentSaleReturnsIncludingDeleted(
    PharmacyProvider pharmacy,
    String financialYear, {
    int limit = 80,
  }) async {
    if (kIsWeb) return [];
    final db = await DbHelper.instance.database;
    final rows = await db.query(
      'sales_return_invoices',
      where: "financial_year = ? OR financial_year IS NULL OR financial_year = ''",
      whereArgs: [financialYear],
      orderBy: "CAST(CASE WHEN entry_no NOT GLOB '*[^0-9]*' THEN entry_no WHEN entry_no GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]_[0-9]*' THEN SUBSTR(entry_no, INSTR(entry_no, '_') + 1) ELSE '0' END AS INTEGER) DESC, date DESC",
      limit: limit,
    );

    final entryNos = rows.map((m) => m['entry_no'].toString()).toList();
    final Map<String, List<SaleItem>> itemsMap = {};
    if (entryNos.isNotEmpty) {
      final placeholders = List.filled(entryNos.length, '?').join(',');
      final itemRows = await db.rawQuery(
        'SELECT * FROM sales_return_items WHERE return_no IN ($placeholders)',
        entryNos,
      );
      final Map<String, Product> batchLookup = {
        for (final prod in pharmacy.products)
          '${prod.id}|${prod.batch.trim().toUpperCase()}': prod,
      };
      for (final i in itemRows) {
        final en = i['return_no']?.toString() ?? '';
        final pId = i['product_id']?.toString() ?? '';
        final bNo = (i['batch_number'] ?? '').toString().trim();
        final qVal = (i['qty'] as num?)?.toInt() ?? (i['quantity'] as num?)?.toInt() ?? 0;
        final pVal = (i['packing'] as num?)?.toInt() ?? 1;
        final mrpVal = (i['mrp'] as num?)?.toDouble() ?? 0.0;
        final sRateVal = (i['sale_rate'] as num?)?.toDouble() ?? 0.0;
        final gstVal = (i['gst_percent'] as num?)?.toDouble() ?? 12.0;

        final prod = batchLookup['$pId|${bNo.toUpperCase()}'] ??
            Product(
              id: pId,
              name: i['product_name']?.toString() ?? 'Unknown',
              batch: bNo,
              expiry: i['expiry_date']?.toString() ?? '',
              mrp: mrpVal,
              salePrice: sRateVal,
              purchaseRate: (i['purchase_rate'] as num?)?.toDouble() ?? 0.0,
              landingCost: (i['landing_cost'] as num?)?.toDouble() ?? 0.0,
              gstPercent: gstVal,
              packSize: pVal,
              hsnCode: i['hsn_code']?.toString() ?? '',
            );

        itemsMap.putIfAbsent(en, () => []).add(SaleItem(
          product: prod,
          qty: qVal,
          packin: pVal,
          mrp: mrpVal,
          sRate: sRateVal,
          taxableSP: sRateVal,
          discPercent: (i['disc_percent'] as num?)?.toDouble() ?? 0.0,
          discAmt: (i['disc_amt'] as num?)?.toDouble() ?? 0.0,
          gstPercent: gstVal,
          total: (i['total'] as num?)?.toDouble() ?? 0.0,
          purchaseRate: (i['purchase_rate'] as num?)?.toDouble() ?? 0.0,
          landingCost: (i['landing_cost'] as num?)?.toDouble() ?? 0.0,
          supplier: i['supplier_name']?.toString() ?? '',
        ));
      }
    }

    final List<SaleReturnInvoice> out = [];
    for (final s in rows) {
      final dt = DateTime.tryParse(s['date']?.toString() ?? '') ?? DateTime.now();
      final fy = (s['financial_year']?.toString().trim().isNotEmpty == true)
          ? s['financial_year'].toString().trim()
          : _calcFinancialYear(dt);
      if (financialYear.isNotEmpty && fy != financialYear) continue;
      final rawEn = s['entry_no']?.toString() ?? '';
      out.add(SaleReturnInvoice(
        entryNo: _cleanIntEntry(rawEn),
        date: dt,
        customerAcc: s['customer_acc']?.toString() ?? 'Cash',
        patient: s['patient']?.toString() ?? '',
        doctor: s['doctor']?.toString() ?? '',
        originalInvoiceNo: s['original_invoice_no']?.toString() ?? '',
        items: itemsMap[rawEn] ?? [],
        subTotal: (s['sub_total'] as num?)?.toDouble() ?? 0.0,
        discount: (s['discount'] as num?)?.toDouble() ?? 0.0,
        roundOff: (s['round_off'] as num?)?.toDouble() ?? 0.0,
        grandTotal: (s['grand_total'] as num?)?.toDouble() ?? 0.0,
        narration: s['narration']?.toString() ?? '',
        gstMode: (s['gst_mode'] as num?)?.toInt() ?? 1,
        financialYear: fy,
        isDeleted: (s['is_deleted'] as num?)?.toInt() == 1,
        terminalId: s['terminal_id']?.toString() ?? '',
        updatedAt: s['updated_at']?.toString() ?? '',
      ));
    }
    return out;
  }

  static Future<List<PurchaseReturnEntry>> loadRecentPurchaseReturnsIncludingDeleted(
    String financialYear, {
    int limit = 80,
  }) async {
    if (kIsWeb) return [];
    final db = await DbHelper.instance.database;
    final rows = await db.query(
      'purchase_return_entries',
      where: "financial_year = ? OR financial_year IS NULL OR financial_year = ''",
      whereArgs: [financialYear],
      orderBy: "CAST(CASE WHEN entry_no NOT GLOB '*[^0-9]*' THEN entry_no WHEN entry_no GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]_[0-9]*' THEN SUBSTR(entry_no, INSTR(entry_no, '_') + 1) ELSE '0' END AS INTEGER) DESC, date DESC",
      limit: limit,
    );

    final entryNos = rows.map((m) => m['entry_no'].toString()).toList();
    final Map<String, List<PurchaseItem>> itemsMap = {};
    if (entryNos.isNotEmpty) {
      final placeholders = List.filled(entryNos.length, '?').join(',');
      final itemRows = await db.rawQuery(
        'SELECT * FROM purchase_return_items WHERE entry_no IN ($placeholders)',
        entryNos,
      );
      for (final i in itemRows) {
        final en = i['entry_no']?.toString() ?? '';
        itemsMap.putIfAbsent(en, () => []).add(PurchaseItem(
          id: i['product_id']?.toString() ?? '',
          productName: i['product_name']?.toString() ?? '',
          batch: i['batch']?.toString() ?? '',
          expiry: i['expiry']?.toString() ?? '',
          qty: (i['qty'] as num?)?.toInt() ?? 0,
          looseQty: (i['loose_qty'] as num?)?.toInt() ?? 0,
          fQty: (i['f_qty'] as num?)?.toInt() ?? 0,
          unit: i['unit']?.toString() ?? 'BULK',
          packin: (i['packin'] as num?)?.toInt() ?? 1,
          mrp: (i['mrp'] as num?)?.toDouble() ?? 0.0,
          pRate: (i['p_rate'] as num?)?.toDouble() ?? 0.0,
          sRate: (i['s_rate'] as num?)?.toDouble() ?? 0.0,
          discPercent: (i['disc_percent'] as num?)?.toDouble() ?? 0.0,
          gstPercent: (i['gst_percent'] as num?)?.toDouble() ?? 0.0,
          total: (i['total'] as num?)?.toDouble() ?? 0.0,
          reason: i['reason']?.toString() ?? '',
          supplier: i['supplier']?.toString() ?? '',
          hsnCode: i['hsn_code']?.toString() ?? '',
        ));
      }
    }

    final List<PurchaseReturnEntry> out = [];
    for (final p in rows) {
      final dt = DateTime.tryParse(p['date']?.toString() ?? '') ?? DateTime.now();
      final fy = (p['financial_year']?.toString().trim().isNotEmpty == true)
          ? p['financial_year'].toString().trim()
          : _calcFinancialYear(dt);
      if (financialYear.isNotEmpty && fy != financialYear) continue;
      final rawEn = p['entry_no']?.toString() ?? '';
      out.add(PurchaseReturnEntry(
        entryNo: _cleanIntEntry(rawEn),
        date: dt,
        supplierName: p['supplier_name']?.toString() ?? '',
        originalPurchaseNo: p['original_purchase_no']?.toString() ?? '',
        doneBy: p['done_by']?.toString() ?? '',
        gstMode: (p['gst_mode'] as num?)?.toInt() ?? 1,
        items: itemsMap[rawEn] ?? [],
        grandTotal: (p['grand_total'] as num?)?.toDouble() ?? 0.0,
        financialYear: fy,
        isDeleted: (p['is_deleted'] as num?)?.toInt() == 1,
        terminalId: p['terminal_id']?.toString() ?? '',
        updatedAt: p['updated_at']?.toString() ?? '',
      ));
    }
    return out;
  }

  static Future<List<StockAdjustment>> loadRecentStockAdjustmentsIncludingDeleted(
    PharmacyProvider pharmacy,
    String financialYear, {
    int limit = 80,
  }) async {
    if (kIsWeb) return [];
    final db = await DbHelper.instance.database;
    final rows = await db.query(
      'stock_adjustments',
      where: "financial_year = ? OR financial_year IS NULL OR financial_year = ''",
      whereArgs: [financialYear],
      orderBy: "CAST(CASE WHEN entry_no NOT GLOB '*[^0-9]*' THEN entry_no WHEN entry_no GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]_[0-9]*' THEN SUBSTR(entry_no, INSTR(entry_no, '_') + 1) ELSE '0' END AS INTEGER) DESC, date DESC",
      limit: limit,
    );

    final entryNos = rows.map((m) => m['entry_no'].toString()).toList();
    final Map<String, List<StockAdjustmentItem>> itemsMap = {};
    if (entryNos.isNotEmpty) {
      final placeholders = List.filled(entryNos.length, '?').join(',');
      final itemRows = await db.rawQuery(
        'SELECT * FROM stock_adjustment_items WHERE adjustment_no IN ($placeholders)',
        entryNos,
      );
      final Map<String, Product> batchLookup = {
        for (final prod in pharmacy.products)
          '${prod.id}|${prod.batch.trim().toUpperCase()}': prod,
      };
      final Map<String, Product> idLookup = {
        for (final prod in pharmacy.productMaster) prod.id: prod,
      };

      for (final i in itemRows) {
        final en = i['adjustment_no']?.toString() ?? '';
        final pId = i['product_id']?.toString() ?? '';
        final bNo = (i['batch_number'] ?? '').toString().trim();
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
            purchaseRate: (i['purchase_rate'] as num?)?.toDouble() ?? prod.purchaseRate,
            packSize: prod.packSize,
            stock: prod.stock,
            hsnCode: prod.hsnCode,
            gstPercent: prod.gstPercent,
          ),
          qty: (i['qty'] as num?)?.toInt() ?? 0,
          purchaseRate: (i['purchase_rate'] as num?)?.toDouble() ?? 0.0,
          total: (i['total'] as num?)?.toDouble() ?? 0.0,
        ));
      }
    }

    final List<StockAdjustment> out = [];
    for (final a in rows) {
      final dt = DateTime.tryParse(a['date']?.toString() ?? '') ?? DateTime.now();
      final fy = (a['financial_year']?.toString().trim().isNotEmpty == true)
          ? a['financial_year'].toString().trim()
          : _calcFinancialYear(dt);
      if (financialYear.isNotEmpty && fy != financialYear) continue;
      final rawEn = a['entry_no']?.toString() ?? '';
      out.add(StockAdjustment(
        entryNo: _cleanIntEntry(rawEn),
        date: dt,
        doneBy: a['done_by']?.toString() ?? '',
        reason: a['reason']?.toString() ?? '',
        items: itemsMap[rawEn] ?? [],
        grandTotal: (a['grand_total'] as num?)?.toDouble() ?? 0.0,
        financialYear: fy,
        isDeleted: (a['is_deleted'] as num?)?.toInt() == 1,
        terminalId: a['terminal_id']?.toString() ?? '',
        updatedAt: a['updated_at']?.toString() ?? '',
      ));
    }
    return out;
  }

  /// Fetches full header + line items (including soft-deleted entries, terminal_id, and updated_at)
  /// from local SQLite or Supabase Cloud for Edit / View / Navigation.
  static Future<Map<String, dynamic>?> fetchDocumentWithItems({
    required String table,
    required String itemsTable,
    required String foreignKey,
    required String entryNo,
    String? fy,
  }) async {
    final doc = await PureCloudService.instance.findDocument(
      table,
      entryNo,
      fy: fy,
      includeDeleted: true,
    );
    if (doc == null) return null;
    final actualKey = doc['entry_no']?.toString() ?? entryNo;
    final items = await PureCloudService.instance.findDocumentItems(itemsTable, foreignKey, actualKey);
    return {
      'header': doc,
      'items': items,
    };
  }

  /// Searches sales invoices including soft-deleted entries, with terminal_id preserved.
  static Future<List<Map<String, dynamic>>> searchSalesIncludingDeleted({
    String? patient,
    String? doctor,
    String? mobile,
    String? billValue,
    String? entryNo,
    int limit = 40,
  }) async {
    if (kIsWeb) return [];
    final db = await DbHelper.instance.database;
    final List<String> conditions = [];
    final List<dynamic> args = [];

    if (entryNo != null && entryNo.trim().isNotEmpty) {
      final clean = _cleanIntEntry(entryNo);
      conditions.add('(entry_no = ? OR entry_no LIKE ?)');
      args.add(clean);
      args.add('%$clean%');
    }
    if (patient != null && patient.trim().isNotEmpty) {
      conditions.add('patient LIKE ?');
      args.add('%${patient.trim()}%');
    }
    if (doctor != null && doctor.trim().isNotEmpty) {
      conditions.add('doctor LIKE ?');
      args.add('%${doctor.trim()}%');
    }
    if (mobile != null && mobile.trim().isNotEmpty) {
      conditions.add('mobile LIKE ?');
      args.add('%${mobile.trim()}%');
    }
    if (billValue != null && billValue.trim().isNotEmpty) {
      final v = double.tryParse(billValue.trim());
      if (v != null) {
        conditions.add('(grand_total BETWEEN ? AND ?)');
        args.add(v - 1.0);
        args.add(v + 1.0);
      }
    }

    return await db.query(
      'sales_invoices',
      where: conditions.isEmpty ? null : conditions.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: "CAST(CASE WHEN entry_no NOT GLOB '*[^0-9]*' THEN entry_no WHEN entry_no GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]_[0-9]*' THEN SUBSTR(entry_no, INSTR(entry_no, '_') + 1) ELSE '0' END AS INTEGER) DESC, date DESC",
      limit: limit,
    );
  }

  /// Searches purchase entries including soft-deleted entries, with terminal_id preserved.
  static Future<List<Map<String, dynamic>>> searchPurchasesIncludingDeleted({
    String? supplier,
    String? supInvNo,
    String? entryNo,
    int limit = 40,
  }) async {
    if (kIsWeb) return [];
    final db = await DbHelper.instance.database;
    final List<String> conditions = [];
    final List<dynamic> args = [];

    if (entryNo != null && entryNo.trim().isNotEmpty) {
      final clean = _cleanIntEntry(entryNo);
      conditions.add('(entry_no = ? OR entry_no LIKE ?)');
      args.add(clean);
      args.add('%$clean%');
    }
    if (supplier != null && supplier.trim().isNotEmpty) {
      conditions.add('supplier_name LIKE ?');
      args.add('%${supplier.trim()}%');
    }
    if (supInvNo != null && supInvNo.trim().isNotEmpty) {
      conditions.add('sup_inv_no LIKE ?');
      args.add('%${supInvNo.trim()}%');
    }

    return await db.query(
      'purchase_entries',
      where: conditions.isEmpty ? null : conditions.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: "CAST(CASE WHEN entry_no NOT GLOB '*[^0-9]*' THEN entry_no WHEN entry_no GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]_[0-9]*' THEN SUBSTR(entry_no, INSTR(entry_no, '_') + 1) ELSE '0' END AS INTEGER) DESC, date DESC",
      limit: limit,
    );
  }

  /// Searches sales returns including soft-deleted entries, with terminal_id preserved.
  static Future<List<Map<String, dynamic>>> searchSaleReturnsIncludingDeleted({
    String? patient,
    String? origInvNo,
    String? entryNo,
    int limit = 40,
  }) async {
    if (kIsWeb) return [];
    final db = await DbHelper.instance.database;
    final List<String> conditions = [];
    final List<dynamic> args = [];

    if (entryNo != null && entryNo.trim().isNotEmpty) {
      final clean = _cleanIntEntry(entryNo);
      conditions.add('(entry_no = ? OR entry_no = ? OR entry_no LIKE ?)');
      args.add(clean);
      args.add('SRET-$clean');
      args.add('%$clean%');
    }
    if (patient != null && patient.trim().isNotEmpty) {
      conditions.add('patient LIKE ?');
      args.add('%${patient.trim()}%');
    }
    if (origInvNo != null && origInvNo.trim().isNotEmpty) {
      conditions.add('original_invoice_no LIKE ?');
      args.add('%${origInvNo.trim()}%');
    }

    return await db.query(
      'sales_return_invoices',
      where: conditions.isEmpty ? null : conditions.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: "CAST(CASE WHEN REPLACE(entry_no, 'SRET-', '') GLOB '[0-9]*' THEN REPLACE(entry_no, 'SRET-', '') ELSE '0' END AS INTEGER) DESC, date DESC",
      limit: limit,
    );
  }

  /// Searches purchase returns including soft-deleted entries, with terminal_id preserved.
  static Future<List<Map<String, dynamic>>> searchPurchaseReturnsIncludingDeleted({
    String? supplier,
    String? origInvNo,
    String? entryNo,
    int limit = 40,
  }) async {
    if (kIsWeb) return [];
    final db = await DbHelper.instance.database;
    final List<String> conditions = [];
    final List<dynamic> args = [];

    if (entryNo != null && entryNo.trim().isNotEmpty) {
      final clean = _cleanIntEntry(entryNo);
      conditions.add('(entry_no = ? OR entry_no = ? OR entry_no LIKE ?)');
      args.add(clean);
      args.add('PRET-$clean');
      args.add('%$clean%');
    }
    if (supplier != null && supplier.trim().isNotEmpty) {
      conditions.add('supplier_name LIKE ?');
      args.add('%${supplier.trim()}%');
    }
    if (origInvNo != null && origInvNo.trim().isNotEmpty) {
      conditions.add('original_purchase_no LIKE ?');
      args.add('%${origInvNo.trim()}%');
    }

    return await db.query(
      'purchase_return_entries',
      where: conditions.isEmpty ? null : conditions.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: "CAST(CASE WHEN REPLACE(entry_no, 'PRET-', '') GLOB '[0-9]*' THEN REPLACE(entry_no, 'PRET-', '') ELSE '0' END AS INTEGER) DESC, date DESC",
      limit: limit,
    );
  }

  /// Searches stock adjustments & damage entries including soft-deleted entries, with terminal_id preserved.
  static Future<List<Map<String, dynamic>>> searchStockAdjustmentsIncludingDeleted({
    String? reason,
    String? doneBy,
    String? entryNo,
    int limit = 40,
  }) async {
    if (kIsWeb) return [];
    final db = await DbHelper.instance.database;
    final List<String> conditions = [];
    final List<dynamic> args = [];

    if (entryNo != null && entryNo.trim().isNotEmpty) {
      final clean = _cleanIntEntry(entryNo);
      conditions.add('(entry_no = ? OR entry_no LIKE ?)');
      args.add(clean);
      args.add('%$clean%');
    }
    if (reason != null && reason.trim().isNotEmpty) {
      conditions.add('reason LIKE ?');
      args.add('%${reason.trim()}%');
    }
    if (doneBy != null && doneBy.trim().isNotEmpty) {
      conditions.add('done_by LIKE ?');
      args.add('%${doneBy.trim()}%');
    }

    return await db.query(
      'stock_adjustments',
      where: conditions.isEmpty ? null : conditions.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: "CAST(CASE WHEN entry_no NOT GLOB '*[^0-9]*' THEN entry_no WHEN entry_no GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]_[0-9]*' THEN SUBSTR(entry_no, INSTR(entry_no, '_') + 1) ELSE '0' END AS INTEGER) DESC, date DESC",
      limit: limit,
    );
  }

  /// Resolves line items for a StockAdjustment / Damage entry (including soft-deleted & cloud entries).
  static Future<List<StockAdjustmentItem>> loadStockAdjustmentItemsForDisplay(
    PharmacyProvider pharmacy,
    String entryNo,
  ) async {
    final cleanNo = _cleanIntEntry(entryNo);
    List<Map<String, dynamic>> rawRows = [];

    if (!kIsWeb) {
      final db = await DbHelper.instance.database;
      rawRows = await db.query(
        'stock_adjustment_items',
        where: 'adjustment_no = ? OR adjustment_no = ?',
        whereArgs: [entryNo.trim(), cleanNo],
      );
    }

    if (rawRows.isEmpty && PureCloudService.instance.isActive) {
      try {
        rawRows = await PureCloudService.instance.findDocumentItems(
          'stock_adjustment_items',
          'adjustment_no',
          cleanNo.isNotEmpty ? cleanNo : entryNo.trim(),
        );
      } catch (_) {}
    }

    final List<StockAdjustmentItem> out = [];
    for (final r in rawRows) {
      final pId = r['product_id']?.toString().trim() ?? '';
      final bNo = r['batch_number']?.toString().trim() ?? '';
      final bNorm = bNo.toLowerCase();

      Product? matched = pharmacy.products
          .where((p) => p.id == pId && p.batch.trim().toLowerCase() == bNorm)
          .firstOrNull;
      matched ??= pharmacy.products
          .where((p) => p.id == pId)
          .firstOrNull;
      if (matched == null && pId.isNotEmpty) {
        final master = pharmacy.getProductById(pId);
        if (master != null) {
          matched = master.clone()..batch = bNo;
        }
      }
      matched ??= Product(
        id: pId,
        name: r['product_name']?.toString() ?? 'Product $pId',
        batch: bNo,
        purchaseRate: (r['purchase_rate'] as num?)?.toDouble() ?? 0.0,
        landingCost: (r['purchase_rate'] as num?)?.toDouble() ?? 0.0,
      );

      out.add(StockAdjustmentItem(
        product: matched.clone(),
        qty: (r['qty'] as num?)?.toInt() ?? 0,
        purchaseRate: (r['purchase_rate'] as num?)?.toDouble() ?? matched.purchaseRate,
        total: (r['total'] as num?)?.toDouble() ?? 0.0,
      ));
    }
    return out;
  }

  // =========================================================================
  // PART 9: LIVE STOCK, PRODUCT MERGE, BULK IMPORT & ADMIN/BACKUP CONVERGENCE
  // =========================================================================

  /// Merges [deleteProductId] into [keepProductId] atomically on Supabase via
  /// `fn_merge_products`, then converges local SQLite, clears report/search
  /// caches, and notifies sibling terminals.
  static Future<Map<String, dynamic>> mergeProductsOnlineFirst(
    BuildContext context,
    PharmacyProvider pharmacy, {
    required String keepProductId,
    required String deleteProductId,
  }) async {
    const opKey = 'merge_products';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      return {'success': false, 'message': "You're in offline"};
    }
    _inFlightOps.add(opKey);
    try {
      final config = ServerConfigService.instance;
      if (config.isServerModeEnabled) {
        final rpcRes = await _postRpc(
          'fn_merge_products',
          {
            'p_keep_product_id': keepProductId.trim(),
            'p_delete_product_id': deleteProductId.trim(),
            'p_branch_id': config.storeBranchId,
            'p_terminal_id': config.terminalId,
          },
          timeout: const Duration(seconds: 25),
        );
        if (rpcRes['success'] != true) {
          final msg = rpcRes['message']?.toString() ?? 'Server product merge failed.';
          return {'success': false, 'message': msg};
        }
      }

      await pharmacy.mergeProducts(
        keepProductId: keepProductId,
        deleteProductId: deleteProductId,
      );
      if (pharmacy.errorMessage.isNotEmpty) {
        return {'success': false, 'message': pharmacy.errorMessage};
      }

      ReportCacheService.instance.invalidate();
      pharmacy.invalidateSearchProductsCache();
      SyncEventBus.instance.notifyTableChanged('product_master');
      SyncEventBus.instance.notifyTableChanged('stock_batches');
      LanSyncService.instance.broadcastEvent(
        'PRODUCT_MERGED',
        {
          'event_id': 'PRODUCT_MERGED_${keepProductId}_${deleteProductId}_${DateTime.now().microsecondsSinceEpoch}',
          'keep_product_id': keepProductId,
          'delete_product_id': deleteProductId,
        },
      );
      return {'success': true, 'message': 'Products successfully merged!'};
    } catch (e) {
      return {'success': false, 'message': 'Merge failed: $e'};
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  /// Reconciles live branch stock from the immutable `stock_ledger` on Supabase
  /// via `fn_reconcile_branch_stock_from_ledger`, then converges local SQLite
  /// and invalidates caches across views.
  static Future<String> reconcileBranchStockOnlineFirst(
    BuildContext context,
    PharmacyProvider pharmacy,
  ) async {
    const opKey = 'reconcile_stock';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      return "You're in offline";
    }
    _inFlightOps.add(opKey);
    try {
      final config = ServerConfigService.instance;
      int serverReconciled = 0;
      if (config.isServerModeEnabled) {
        final rpcRes = await _postRpc(
          'fn_reconcile_branch_stock_from_ledger',
          {'p_branch_id': config.storeBranchId},
          timeout: const Duration(seconds: 30),
        );
        if (rpcRes['success'] != true) {
          throw Exception(rpcRes['message'] ?? 'Server stock reconciliation failed.');
        }
        serverReconciled = (rpcRes['batches_reconciled'] as num?)?.toInt() ?? 0;

        // Pull fresh stock_batches from cloud so local SQLite converges with server truth
        try {
          final remoteBatches = await SupabaseSyncService.instance.fetchAllRows('stock_batches');
          if (!kIsWeb && remoteBatches.isNotEmpty) {
            final db = await DbHelper.instance.database;
            await db.transaction((txn) async {
              final batch = txn.batch();
              for (final raw in remoteBatches) {
                if (raw is! Map) continue;
                final pid = raw['product_id']?.toString().trim() ?? '';
                final bno = raw['batch_number']?.toString().trim() ?? '';
                if (pid.isEmpty || bno.isEmpty) continue;
                final qty = (raw['current_quantity'] ?? raw['current_stock'] ?? 0) as num;
                batch.rawUpdate(
                  'UPDATE stock_batches SET current_stock = ?, is_synced = 1, updated_at = ? '
                  'WHERE product_id = ? AND LOWER(TRIM(batch_number)) = LOWER(TRIM(?))',
                  [
                    qty.toInt(),
                    raw['updated_at']?.toString() ?? DateTime.now().toIso8601String(),
                    pid,
                    bno,
                  ],
                );
              }
              await batch.commit(noResult: true);
            });
          }
        } catch (e) {
          debugPrint('reconcileBranchStockOnlineFirst pull note: $e');
        }
      }

      final localMsg = await pharmacy.recalculateAllStockFromLedger();
      ReportCacheService.instance.invalidate();
      pharmacy.invalidateSearchProductsCache();
      SyncEventBus.instance.notifyTableChanged('stock_batches');
      LanSyncService.instance.broadcastEvent(
        'STOCK_RECONCILED',
        {
          'event_id': 'STOCK_RECONCILED_${config.storeBranchId}_${DateTime.now().microsecondsSinceEpoch}',
          'branch_id': config.storeBranchId,
          'batches_reconciled': serverReconciled,
        },
      );
      if (config.isServerModeEnabled) {
        return '$localMsg (Server batches reconciled: $serverReconciled)';
      }
      return localMsg;
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  /// Online-first single stock batch deletion:
  /// 1. Blocks offline mutations.
  /// 2. Checks local SQLite + live Supabase Cloud dependencies 1-by-1.
  /// 3. Deletes batch on Supabase first, then deletes locally & invalidates caches.
  static Future<Map<String, dynamic>> deleteStockBatchOnlineFirst(
    BuildContext context,
    PharmacyProvider pharmacy, {
    required String productId,
    required String productName,
    required String batchNumber,
  }) async {
    final opKey = 'delete_batch_${productId}_${batchNumber.trim()}';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      return {'success': false, 'message': "You're in offline"};
    }
    _inFlightOps.add(opKey);
    try {
      final blocking = await BlockingDependencyService.instance.findBlockingEntriesForBatch(
        productId: productId,
        productName: productName,
        batchNumber: batchNumber,
      );
      if (blocking.isNotEmpty) {
        throw BlockingEntriesException(
          title: 'Cannot Delete Batch — Stock Already Consumed',
          message:
              "Batch '$batchNumber' of '${productName.isNotEmpty ? productName : productId}' cannot be deleted because it is referenced by ${blocking.length} downstream transaction(s).",
          productName: productName,
          batchNumber: batchNumber,
          entries: blocking,
        );
      }

      final config = ServerConfigService.instance;
      if (config.isServerModeEnabled) {
        final cleanUrl = ServerConfigService.cleanServerUrl(config.supabaseUrl);
        final branchFilter = config.storeBranchId.trim().isNotEmpty
            ? '&or=(branch_id.eq.${Uri.encodeComponent(config.storeBranchId.trim())},branch_id.is.null)'
            : '';
        final delUri = Uri.parse(
          '$cleanUrl/rest/v1/stock_batches'
          '?product_id=eq.${Uri.encodeComponent(productId.trim())}'
          '&batch_number=ilike.${Uri.encodeComponent(batchNumber.trim())}'
          '$branchFilter',
        );
        final res = await config.httpClient
            .delete(delUri, headers: config.restHeaders)
            .timeout(const Duration(seconds: 12));
        if (res.statusCode >= 400) {
          return {
            'success': false,
            'message': 'Cloud batch delete failed (${res.statusCode}): ${res.body}',
          };
        }
      }

      final localRes = await pharmacy.deleteStockBatch(productId, batchNumber);
      if (localRes['success'] == true) {
        ReportCacheService.instance.invalidate();
        pharmacy.invalidateSearchProductsCache();
        SyncEventBus.instance.notifyTableChanged('stock_batches');
        LanSyncService.instance.broadcastEvent(
          'BATCH_DELETED',
          {
            'event_id': 'BATCH_DELETED_${productId}_${batchNumber}_${DateTime.now().microsecondsSinceEpoch}',
            'product_id': productId,
            'batch_number': batchNumber,
          },
        );
      }
      return localRes;
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  /// Online-first product deactivation/deletion with immediate tombstone push & cache invalidation.
  static Future<void> deleteProductOnlineFirst(
    BuildContext context,
    PharmacyProvider pharmacy,
    String productId,
  ) async {
    final opKey = 'delete_product_$productId';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      throw Exception("You're in offline");
    }
    _inFlightOps.add(opKey);
    try {
      await pharmacy.deleteProduct(productId);
      if (ServerConfigService.instance.isServerModeEnabled &&
          ServerConfigService.instance.isConnected) {
        await SupabaseSyncService.instance.processPendingDeletions();
      }
      ReportCacheService.instance.invalidate();
      pharmacy.invalidateSearchProductsCache();
      SyncEventBus.instance.notifyTableChanged('product_master');
      SyncEventBus.instance.notifyTableChanged('stock_batches');
      LanSyncService.instance.broadcastEvent(
        'PRODUCT_DELETED',
        {
          'event_id': 'PRODUCT_DELETED_${productId}_${DateTime.now().microsecondsSinceEpoch}',
          'product_id': productId,
        },
      );
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  /// Cleans invalid numeric/junk products both locally and on Supabase when online.
  static Future<Map<String, dynamic>> cleanupInvalidProductsOnlineFirst(
    BuildContext context,
    PharmacyProvider pharmacy,
  ) async {
    const opKey = 'cleanup_invalid_products';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      return {'success': false, 'message': "You're in offline"};
    }
    _inFlightOps.add(opKey);
    try {
      final db = await DbHelper.instance.database;
      final beforeRows = await db.query('product_master', columns: ['id']);
      final beforeIds = beforeRows.map((r) => r['id'].toString()).toSet();

      final res = await pharmacy.cleanupInvalidProductsAndStock();
      if (res['success'] == true) {
        final afterRows = await db.query('product_master', columns: ['id']);
        final afterIds = afterRows.map((r) => r['id'].toString()).toSet();
        final deletedIds = beforeIds.difference(afterIds).toList();
        final config = ServerConfigService.instance;
        if (deletedIds.isNotEmpty && config.isServerModeEnabled && config.isConnected) {
          final cleanUrl = ServerConfigService.cleanServerUrl(config.supabaseUrl);
          for (int i = 0; i < deletedIds.length; i += 200) {
            final chunk = deletedIds.sublist(i, i + 200 > deletedIds.length ? deletedIds.length : i + 200);
            final inClause = chunk.map(Uri.encodeComponent).join(',');
            try {
              await config.httpClient.delete(
                Uri.parse('$cleanUrl/rest/v1/stock_batches?product_id=in.($inClause)'),
                headers: config.restHeaders,
              ).timeout(const Duration(seconds: 12));
              await config.httpClient.delete(
                Uri.parse('$cleanUrl/rest/v1/product_master?id=in.($inClause)'),
                headers: config.restHeaders,
              ).timeout(const Duration(seconds: 12));
            } catch (e) {
              debugPrint('Cloud cleanupInvalidProducts chunk warning: $e');
            }
          }
        }
        ReportCacheService.instance.invalidate();
        pharmacy.invalidateSearchProductsCache();
        SyncEventBus.instance.notifyTableChanged('product_master');
        SyncEventBus.instance.notifyTableChanged('stock_batches');
        LanSyncService.instance.broadcastEvent(
          'CLEANUP_INVALID_PRODUCTS',
          {
            'event_id': 'CLEANUP_INVALID_PRODUCTS_${DateTime.now().microsecondsSinceEpoch}',
            'deleted_count': deletedIds.length,
          },
        );
      }
      return res;
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  /// Propagates a Settings -> Bulk Utility Delete (either All Years or scoped FY)
  /// to Supabase Cloud when server mode is active, then invalidates caches.
  static Future<Map<String, dynamic>> deleteBulkCategoryOnlineFirst(
    PharmacyProvider pharmacy, {
    required String title,
    required Future<dynamic> Function(PharmacyProvider p, String? fy) deleteAction,
    String? financialYear,
  }) async {
    final bool isAllYears =
        financialYear == null || financialYear.trim().isEmpty || financialYear.trim() == 'All Years';
    final config = ServerConfigService.instance;
    final lowerTitle = title.toLowerCase();

    if (config.isServerModeEnabled && config.isConnected && config.supabaseUrl.isNotEmpty) {
      final cleanUrl = ServerConfigService.cleanServerUrl(config.supabaseUrl);
      final headers = Map<String, String>.from(config.restHeaders)..['Prefer'] = 'return=minimal';

      if (lowerTitle.contains('product master')) {
        await SupabaseSyncService.instance.wipeCloudTable(
          endpoint: 'stock_batches',
          baseHeaders: config.restHeaders,
          supabaseUrl: config.supabaseUrl,
        );
        await SupabaseSyncService.instance.wipeCloudTable(
          endpoint: 'product_master',
          baseHeaders: config.restHeaders,
          supabaseUrl: config.supabaseUrl,
        );
      } else if (lowerTitle.contains('inventory')) {
        await SupabaseSyncService.instance.wipeCloudTable(
          endpoint: 'stock_batches',
          baseHeaders: config.restHeaders,
          supabaseUrl: config.supabaseUrl,
        );
      } else if (isAllYears) {
        final List<String> endpoints = _cloudEndpointsForUtilityTitle(lowerTitle);
        for (final ep in endpoints) {
          await SupabaseSyncService.instance.wipeCloudTable(
            endpoint: ep,
            baseHeaders: config.restHeaders,
            supabaseUrl: config.supabaseUrl,
          );
        }
      } else {
        // Financial-year scoped cloud deletion
        final fyEnc = Uri.encodeComponent(financialYear.trim());
        String? headerTable;
        String? itemsTable;
        String itemsFk = 'invoice_no';
        if (lowerTitle.contains('sales return')) {
          headerTable = 'sales_return_invoices';
          itemsTable = 'sales_return_items';
          itemsFk = 'return_no';
        } else if (lowerTitle.contains('purchase return')) {
          headerTable = 'purchase_return_entries';
          itemsTable = 'purchase_return_items';
          itemsFk = 'entry_no';
        } else if (lowerTitle.contains('sales')) {
          headerTable = 'sales_invoices';
          itemsTable = 'sales_items';
          itemsFk = 'invoice_no';
        } else if (lowerTitle.contains('purchase')) {
          headerTable = 'purchase_entries';
          itemsTable = 'purchase_items';
          itemsFk = 'entry_no';
        } else if (lowerTitle.contains('damage')) {
          headerTable = 'stock_write_offs';
        }

        if (headerTable != null) {
          if (itemsTable != null) {
            final keyCol = headerTable == 'stock_write_offs' ? 'id' : 'entry_no';
            final hdrRes = await config.httpClient
                .get(
                  Uri.parse('$cleanUrl/rest/v1/$headerTable?financial_year=eq.$fyEnc&select=$keyCol&limit=5000'),
                  headers: config.restHeaders,
                )
                .timeout(const Duration(seconds: 15));
            if (hdrRes.statusCode == 200) {
              final rows = jsonDecode(hdrRes.body) as List;
              final nos = rows
                  .map((r) => r[keyCol]?.toString().trim() ?? '')
                  .where((s) => s.isNotEmpty)
                  .toList();
              for (int i = 0; i < nos.length; i += 200) {
                final chunk = nos.sublist(i, i + 200 > nos.length ? nos.length : i + 200);
                final inClause = chunk.map(Uri.encodeComponent).join(',');
                await config.httpClient
                    .delete(
                      Uri.parse('$cleanUrl/rest/v1/$itemsTable?$itemsFk=in.($inClause)'),
                      headers: headers,
                    )
                    .timeout(const Duration(seconds: 15));
              }
            }
          }
          await config.httpClient
              .delete(
                Uri.parse('$cleanUrl/rest/v1/$headerTable?financial_year=eq.$fyEnc'),
                headers: headers,
              )
              .timeout(const Duration(seconds: 15));
        }
      }
    }

    final rawRes = await deleteAction(pharmacy, financialYear);
    ReportCacheService.instance.invalidate();
    pharmacy.invalidateSearchProductsCache();
    for (final ep in _cloudEndpointsForUtilityTitle(lowerTitle)) {
      SyncEventBus.instance.notifyTableChanged(ep);
    }
    LanSyncService.instance.broadcastEvent(
      'BULK_DELETE',
      {
        'event_id': 'BULK_DELETE_${DateTime.now().microsecondsSinceEpoch}',
        'title': title,
        'financial_year': financialYear ?? 'All Years',
      },
    );
    if (rawRes is Map<String, dynamic>) return rawRes;
    return {'success': true, 'message': '$title deleted successfully.'};
  }

  static List<String> _cloudEndpointsForUtilityTitle(String lowerTitle) {
    if (lowerTitle.contains('product master')) return ['stock_batches', 'product_master'];
    if (lowerTitle.contains('inventory')) return ['stock_batches'];
    if (lowerTitle.contains('sales return')) return ['sales_return_items', 'sales_return_invoices'];
    if (lowerTitle.contains('purchase return')) return ['purchase_return_items', 'purchase_return_entries'];
    if (lowerTitle.contains('sales')) return ['sales_items', 'sales_invoices'];
    if (lowerTitle.contains('purchase')) return ['purchase_items', 'purchase_entries'];
    if (lowerTitle.contains('damage')) return ['stock_write_offs'];
    return [];
  }

  /// Consolidates duplicate local stock batches, removes redundant duplicate
  /// batch rows from Supabase, force-pushes consolidated batches, and
  /// invalidates report/search caches across terminals.
  static Future<String> consolidateStockBatchesOnlineFirst(
    BuildContext context,
    PharmacyProvider pharmacy,
  ) async {
    const opKey = 'consolidate_batches';
    if (!await guardOnlineMutation(context, opKey: opKey)) {
      return "You're in offline";
    }
    _inFlightOps.add(opKey);
    try {
      final db = await DbHelper.instance.database;
      final dupPairs = await db.rawQuery('''
        SELECT product_id, batch_number, COUNT(*) as cnt
        FROM stock_batches
        GROUP BY product_id, batch_number
        HAVING cnt > 1
      ''');
      final List<Map<String, dynamic>> duplicateRowSnapshots = [];
      for (final pair in dupPairs) {
        final pId = pair['product_id'].toString();
        final bNo = pair['batch_number'].toString();
        final rows = await db.query(
          'stock_batches',
          columns: ['id', 'rowid'],
          where: 'product_id = ? AND batch_number = ?',
          whereArgs: [pId, bNo],
          orderBy: 'rowid ASC',
        );
        if (rows.length > 1) {
          duplicateRowSnapshots.add({
            'product_id': pId,
            'batch_number': bNo,
            'remove_ids': rows
                .skip(1)
                .map((r) => r['id']?.toString() ?? '')
                .where((s) => s.isNotEmpty)
                .toList(),
          });
        }
      }

      final resultMsg = await pharmacy.auditAndConsolidateStockBatches();

      final nowIso = DateTime.now().toUtc().toIso8601String();
      for (final snap in duplicateRowSnapshots) {
        await db.update(
          'stock_batches',
          {'is_synced': 0, 'updated_at': nowIso},
          where: 'product_id = ? AND batch_number = ?',
          whereArgs: [snap['product_id'], snap['batch_number']],
        );
      }

      final config = ServerConfigService.instance;
      if (config.isServerModeEnabled && config.isConnected) {
        final cleanUrl = ServerConfigService.cleanServerUrl(config.supabaseUrl);
        final removeIds = duplicateRowSnapshots
            .expand((s) => (s['remove_ids'] as List<String>))
            .where((id) => id.isNotEmpty)
            .toList();
        for (int i = 0; i < removeIds.length; i += 200) {
          final chunk = removeIds.sublist(i, i + 200 > removeIds.length ? removeIds.length : i + 200);
          final inClause = chunk.map(Uri.encodeComponent).join(',');
          try {
            await config.httpClient
                .delete(
                  Uri.parse('$cleanUrl/rest/v1/stock_batches?id=in.($inClause)'),
                  headers: config.restHeaders,
                )
                .timeout(const Duration(seconds: 12));
          } catch (e) {
            debugPrint('Cloud consolidate duplicate cleanup warning: $e');
          }
        }
        await SupabaseSyncService.instance.forcePushAllData(
          selectedCategories: {'batches'},
        );
      }
      ReportCacheService.instance.invalidate();
      pharmacy.invalidateSearchProductsCache();
      SyncEventBus.instance.notifyTableChanged('stock_batches');
      LanSyncService.instance.broadcastEvent('BATCHES_CONSOLIDATED', {
        'event_id': 'BATCHES_CONSOLIDATED_${DateTime.now().microsecondsSinceEpoch}',
      });
      return resultMsg;
    } finally {
      _inFlightOps.remove(opKey);
    }
  }

  /// Invalidates caches, emits local event bus notifications, and triggers a
  /// targeted force-push to Supabase after a bulk Excel/catalog import (waiting
  /// for PharmacyProvider's bulk-import lock to release first if queued).
  static void notifyBulkImportCompleted(
    PharmacyProvider pharmacy, {
    Set<String>? categories,
    bool triggerCloudPush = true,
  }) {
    ReportCacheService.instance.invalidate();
    pharmacy.invalidateSearchProductsCache();
    final cats = categories ?? {'products', 'batches'};
    if (cats.contains('products')) SyncEventBus.instance.notifyTableChanged('product_master');
    if (cats.contains('batches')) SyncEventBus.instance.notifyTableChanged('stock_batches');
    if (cats.contains('sales')) SyncEventBus.instance.notifyTableChanged('sales_invoices');
    if (cats.contains('purchases')) SyncEventBus.instance.notifyTableChanged('purchase_entries');
    if (cats.contains('sales_returns')) SyncEventBus.instance.notifyTableChanged('sales_return_invoices');
    if (cats.contains('purchase_returns')) SyncEventBus.instance.notifyTableChanged('purchase_return_entries');
    if (cats.contains('prescriptions_adjustments')) {
      SyncEventBus.instance.notifyTableChanged('stock_write_offs');
    }
    if (triggerCloudPush &&
        ServerConfigService.instance.isServerModeEnabled &&
        ServerConfigService.instance.isConnected) {
      unawaited(() async {
        for (int i = 0; i < 40; i++) {
          if (!SupabaseSyncService.instance.isBulkImportActive &&
              !SupabaseSyncService.instance.isSyncPaused) {
            break;
          }
          await Future.delayed(const Duration(milliseconds: 250));
        }
        if (categories != null && categories.isNotEmpty) {
          await SupabaseSyncService.instance.forcePushAllData(
            selectedCategories: categories,
          );
        } else {
          SupabaseSyncService.instance.triggerInstantSync(isSilent: true);
        }
      }());
      LanSyncService.instance.broadcastEvent(
        'BULK_IMPORT',
        {
          'event_id': 'BULK_IMPORT_${DateTime.now().microsecondsSinceEpoch}',
          'categories': cats.toList(),
        },
      );
    }
  }

  /// Invalidates report/search caches and notifies local/LAN subscribers after
  /// database restore, system wipe, or auto-healing.
  static void invalidateCachesAfterRestore(PharmacyProvider pharmacy) {
    ReportCacheService.instance.invalidate();
    pharmacy.invalidateSearchProductsCache();
    SyncEventBus.instance.notifyTableChanged('product_master');
    SyncEventBus.instance.notifyTableChanged('stock_batches');
    SyncEventBus.instance.notifyTableChanged('sales_invoices');
    SyncEventBus.instance.notifyTableChanged('purchase_entries');
    LanSyncService.instance.broadcastEvent('DB_REFRESHED', {
      'event_id': 'DB_REFRESHED_${DateTime.now().microsecondsSinceEpoch}',
    });
  }
}
