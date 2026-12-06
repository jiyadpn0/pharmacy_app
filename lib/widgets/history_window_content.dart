import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:sqflite/sqflite.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import '../utils/app_formatters.dart';
import '../utils/theme_constants.dart';
import '../database/db_helper.dart';
import 'deleted_entry_style.dart';

class HistoryWindowContent extends StatefulWidget {
  final String productName;
  final String? productId;
  final bool isSales;

  const HistoryWindowContent({
    super.key,
    required this.productName,
    this.productId,
    this.isSales = true,
  });

  static Future<List<Map<String, dynamic>>> querySalesHistoryDirect(
      Database db, String productName, String? productId) async {
    final cleanName = productName.trim();
    final cleanId = productId?.trim() ?? '';
    final List<dynamic> whereArgs = [cleanName, cleanName];
    String productCondition =
        "(p.name = ? COLLATE NOCASE OR TRIM(i.product_name) = ? COLLATE NOCASE)";

    if (cleanId.isNotEmpty) {
      productCondition = "($productCondition OR (p.id = ? OR i.product_id = ?))";
      whereArgs.add(cleanId);
      whereArgs.add(cleanId);
    }

    return await db.rawQuery('''
      SELECT i.invoice_no as entry_no, IFNULL(e.terminal_id, '') as terminal_id,
             e.date, i.batch_number as batch, i.expiry_date as expiry, 
             i.qty, 0 as f_qty, i.mrp, i.s_rate, i.supplier_name, e.doctor, e.patient, i.disc_percent
      FROM sales_items i
      JOIN sales_invoices e ON i.invoice_no = e.entry_no
      LEFT JOIN product_master p ON i.product_id = p.id
      WHERE $productCondition
        AND IFNULL(e.is_deleted, 0) = 0
      ORDER BY e.date DESC, CAST(SUBSTR(SUBSTR(e.entry_no, INSTR(e.entry_no, '_') + 1), INSTR(SUBSTR(e.entry_no, INSTR(e.entry_no, '_') + 1), '-') + 1) AS INTEGER) DESC
      LIMIT 50
    ''', whereArgs);
  }

  static Future<List<Map<String, dynamic>>> queryPurchaseHistoryDirect(
      Database db, String productName, String? productId) async {
    final cleanName = productName.trim();
    final cleanId = productId?.trim() ?? '';
    final List<dynamic> whereArgs = [cleanName, cleanName];
    String productCondition =
        "(p.name = ? COLLATE NOCASE OR TRIM(i.product_name) = ? COLLATE NOCASE)";

    if (cleanId.isNotEmpty) {
      productCondition = "($productCondition OR (p.id = ? OR i.product_id = ?))";
      whereArgs.add(cleanId);
      whereArgs.add(cleanId);
    }

    return await db.rawQuery('''
      SELECT e.entry_no, 
             IFNULL(e.terminal_id, '') as terminal_id,
             e.date,
             e.supplier_name, 
             i.qty, 
             i.f_qty,
             i.p_rate, i.mrp, i.s_rate, i.batch, i.expiry, 
             i.l_cost, i.disc_percent, i.packin
      FROM purchase_items i
      JOIN purchase_entries e ON i.entry_no = e.entry_no
      LEFT JOIN product_master p ON i.product_id = p.id
      WHERE $productCondition
        AND IFNULL(e.is_deleted, 0) = 0
      ORDER BY e.date DESC, CAST(SUBSTR(SUBSTR(e.entry_no, INSTR(e.entry_no, '_') + 1), INSTR(SUBSTR(e.entry_no, INSTR(e.entry_no, '_') + 1), '-') + 1) AS INTEGER) DESC
      LIMIT 50
    ''', whereArgs);
  }

  @override
  State<HistoryWindowContent> createState() => _HistoryWindowContentState();
}

class _HistoryWindowContentState extends State<HistoryWindowContent> {
  late Future<List<Map<String, dynamic>>> _historyFuture;

  @override
  void initState() {
    super.initState();
    _historyFuture = _fetchHistory();
  }

  Future<List<Map<String, dynamic>>> _fetchHistory() async {
    final method = widget.isSales ? 'query_sales_history' : 'query_purchase_history';
    final payload = {
      'productName': widget.productName,
      if (widget.productId != null && widget.productId!.isNotEmpty)
        'productId': widget.productId,
    };

    // 1. Try IPC call to main window with a 2-second timeout
    try {
      final res = await DesktopMultiWindow.invokeMethod(0, method, payload)
          .timeout(const Duration(seconds: 2));
      if (res is List && res.isNotEmpty) {
        return res.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
    } catch (e) {
      debugPrint("IPC fetchHistory failed or timed out: $e");
    }

    // 2. Direct Database Query Fallback (Safe in sub-window)
    try {
      final db = await DbHelper.instance.database;
      if (widget.isSales) {
        return await HistoryWindowContent.querySalesHistoryDirect(db, widget.productName, widget.productId);
      } else {
        return await HistoryWindowContent.queryPurchaseHistoryDirect(db, widget.productName, widget.productId);
      }
    } catch (e) {
      debugPrint("Direct database fetch failed: $e");
    }

    return [];
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return Scaffold(
      backgroundColor: c.background,
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _historyFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError || !snapshot.hasData || snapshot.data!.isEmpty) {
            return Center(child: Text("No records found.", style: TextStyle(color: c.secondaryText)));
          }

          final history = snapshot.data!;
          return ListView.builder(
            itemCount: history.length + 1,
            itemBuilder: (ctx, i) {
              if (i == 0) {
                return Container(
                  height: 35,
                  color: c.tableHeaderBg,
                  child: _buildRow(
                    context,
                    "Entry No", "PC", "Date", "Batch", "Expiry", "Qty", "MRP",
                    "Rate", widget.isSales ? "Doctor" : "Supplier",
                    widget.isSales ? "Patient" : "L.Cost",
                    widget.isSales ? "" : "Profit%(Rate)",
                    isHeader: true,
                  ),
                );
              }

              final item = history[i - 1];
              String dateStr = "";
              if (item['date'] != null) {
                final String rawDate = item['date'].toString().trim();
                try {
                  dateStr = DateFormat('dd/MM/yyyy').format(DateTime.parse(rawDate));
                } catch (_) {
                  try {
                    dateStr = DateFormat('dd/MM/yyyy').format(DateTime.parse(rawDate.replaceAll('/', '-')));
                  } catch (_) {
                    dateStr = rawDate;
                  }
                }
              }

              double mrp = double.tryParse(item['mrp']?.toString() ?? "0") ?? 0.0;
              double rate = double.tryParse(item['s_rate']?.toString() ?? item['p_rate']?.toString() ?? "0") ?? 0.0;
              double pRate = double.tryParse(item['p_rate']?.toString() ?? "0") ?? 0.0;
              double lCost = double.tryParse(item['l_cost']?.toString() ?? "0") ?? 0.0;
              double profitRatePct = pRate > 0 ? ((mrp - pRate) / pRate) * 100.0 : 0.0;

              return Container(
                height: 35,
                decoration: BoxDecoration(
                  color: i % 2 == 0 ? c.tableRowEvenBg : c.tableRowOddBg,
                  border: Border(bottom: BorderSide(color: c.border)),
                ),
                child: _buildRow(
                  context,
                  formatSaleDisplayNo(item['entry_no']?.toString() ?? ""),
                  item['terminal_id']?.toString() ?? "",
                  dateStr,
                  cleanBatch(item['batch']?.toString() ?? ""),
                  item['expiry']?.toString() ?? "",
                  item['qty']?.toString() ?? "0",
                  mrp.toStringAsFixed(2),
                  rate.toStringAsFixed(2),
                  widget.isSales ? (item['doctor']?.toString() ?? "N/A") : (item['supplier_name']?.toString() ?? "N/A"),
                  widget.isSales ? (item['patient']?.toString() ?? "N/A") : lCost.toStringAsFixed(2),
                  widget.isSales ? "" : "${profitRatePct.toStringAsFixed(1)}%",
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildRow(BuildContext context, String c1, String cPc, String c2, String c3, String c4, String c5, String c6, String c7, String c8, String c9, String c10, {bool isHeader = false}) {
    final c = AppColors.of(context);
    final style = TextStyle(fontSize: 12.5, fontWeight: isHeader ? FontWeight.bold : FontWeight.w600, color: isHeader ? c.primaryText : c.primaryText.withValues(alpha: 0.95));
    return Row(
      children: [
        Expanded(flex: 2, child: Padding(padding: const EdgeInsets.only(left: 12), child: Text(c1, style: style))),
        Expanded(
          flex: 2,
          child: isHeader
              ? Text(cPc, style: style)
              : Align(
                  alignment: Alignment.centerLeft,
                  child: DeletedEntryStyle.terminalBadge(cPc),
                ),
        ),
        Expanded(flex: 3, child: Text(c2, style: style)),
        Expanded(flex: 3, child: Text(c3, style: style)),
        Expanded(flex: 2, child: Text(c4, style: style)),
        Expanded(flex: 1, child: Text(c5, style: style, textAlign: TextAlign.right)),
        Expanded(flex: 2, child: Text(c6, style: style, textAlign: TextAlign.right)),
        Expanded(flex: 2, child: Text(c7, style: style, textAlign: TextAlign.right)),
        Expanded(flex: 4, child: Padding(padding: const EdgeInsets.only(left: 16), child: Text(c8, style: style, overflow: TextOverflow.ellipsis))),
        Expanded(flex: 3, child: Text(c9, style: style, overflow: TextOverflow.ellipsis)),
        if (c10.isNotEmpty)
          Expanded(flex: 2, child: Text(c10, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: isHeader ? c.primaryText : Colors.teal.shade700), textAlign: TextAlign.right)),
      ],
    );
  }
}
