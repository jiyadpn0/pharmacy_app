import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../database/db_helper.dart';
import '../../providers/pharmacy_provider.dart';
import '../../services/server_config_service.dart';

class _CategoryMarginStat {
  final String category;
  int productCount = 0;
  double stockValue = 0.0;
  double netSales = 0.0;
  double cogs = 0.0;

  _CategoryMarginStat(this.category);

  double get grossProfit => netSales - cogs;
  double get marginPercent => netSales > 0 ? (grossProfit / netSales) * 100.0 : 0.0;
}

class GrossMarginReportScreen extends StatefulWidget {
  const GrossMarginReportScreen({super.key});

  @override
  State<GrossMarginReportScreen> createState() => _GrossMarginReportScreenState();
}

class _GrossMarginReportScreenState extends State<GrossMarginReportScreen> {
  bool _isLoading = true;
  List<_CategoryMarginStat> _stats = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadCategoryMargins());
  }

  Future<void> _loadCategoryMargins() async {
    if (!mounted) return;
    setState(() => _isLoading = true);
    final pharma = Provider.of<PharmacyProvider>(context, listen: false);
    final activeBranch = ServerConfigService.instance.storeBranchId;
    final activeFy = pharma.selectedFinancialYear;

    final Map<String, _CategoryMarginStat> statsMap = {};
    final Map<String, String> productCatById = {};
    final Map<String, String> productCatByName = {};

    for (final p in pharma.productMaster) {
      final cat = p.category.trim().isEmpty ? 'UNCATEGORIZED' : p.category.trim().toUpperCase();
      if (p.id.isNotEmpty) productCatById[p.id] = cat;
      if (p.name.trim().isNotEmpty) productCatByName[p.name.trim().toLowerCase()] = cat;

      final stat = statsMap.putIfAbsent(cat, () => _CategoryMarginStat(cat));
      stat.productCount += 1;
      stat.stockValue += p.stock * p.mrp;
    }

    try {
      final db = await DbHelper.instance.database;
      final List<dynamic> args = [];
      final scopedSuffix = await DbHelper.buildScopedFilterSuffix(
        db,
        'sales_invoices',
        args,
        branchId: activeBranch,
        financialYear: activeFy,
        tableAlias: 's',
      );

      final rows = await db.rawQuery('''
        SELECT
          si.product_id,
          si.product_name,
          pm.category_id AS master_category,
          (CASE WHEN IFNULL(si.total, 0.0) > IFNULL(si.gst_amt, 0.0)
                THEN si.total - IFNULL(si.gst_amt, 0.0)
                ELSE IFNULL(si.total, 0.0) END) AS net_sales,
          (CASE
            WHEN IFNULL(si.landing_cost, 0.0) > 0
              THEN si.landing_cost * (IFNULL(si.qty, 0) + IFNULL(si.f_qty, 0))
            WHEN IFNULL(si.purchase_rate, 0.0) > 0
              THEN si.purchase_rate * (IFNULL(si.qty, 0) + IFNULL(si.f_qty, 0))
            WHEN IFNULL(pm.purchase_rate, 0.0) > 0
              THEN (pm.purchase_rate / CASE WHEN IFNULL(pm.packing, 1) > 0 THEN pm.packing ELSE 1 END)
                   * (IFNULL(si.qty, 0) + IFNULL(si.f_qty, 0))
            ELSE 0.0
          END) AS line_cogs
        FROM sales_items si
        JOIN sales_invoices s ON si.invoice_no = s.entry_no
        LEFT JOIN product_master pm ON si.product_id = pm.id
        WHERE s.customer_acc != 'Special Order'$scopedSuffix
      ''', args);

      for (final row in rows) {
        final pid = row['product_id']?.toString() ?? '';
        final pName = row['product_name']?.toString().trim().toLowerCase() ?? '';
        final masterCat = row['master_category']?.toString().trim() ?? '';
        final resolvedCat = (masterCat.isNotEmpty
                ? masterCat.toUpperCase()
                : (productCatById[pid] ?? productCatByName[pName] ?? 'UNCATEGORIZED'))
            .trim();
        final catKey = resolvedCat.isEmpty ? 'UNCATEGORIZED' : resolvedCat;
        final stat = statsMap.putIfAbsent(catKey, () => _CategoryMarginStat(catKey));
        stat.netSales += (row['net_sales'] as num?)?.toDouble() ?? 0.0;
        stat.cogs += (row['line_cogs'] as num?)?.toDouble() ?? 0.0;
      }
    } catch (e) {
      debugPrint('Error loading gross margin stats: $e');
    }

    final list = statsMap.values.toList()
      ..sort((a, b) {
        final revCmp = b.netSales.compareTo(a.netSales);
        return revCmp != 0 ? revCmp : a.category.compareTo(b.category);
      });

    if (mounted) {
      setState(() {
        _stats = list;
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalNetSales = _stats.fold<double>(0.0, (sum, s) => sum + s.netSales);
    final totalCogs = _stats.fold<double>(0.0, (sum, s) => sum + s.cogs);
    final overallMargin = totalNetSales > 0 ? ((totalNetSales - totalCogs) / totalNetSales) * 100.0 : 0.0;

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text("Gross Margin & Category Profitability Report", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        backgroundColor: Colors.purple.shade900,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: "Refresh Margins",
            onPressed: _loadCategoryMargins,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildHeader(_stats.length, totalNetSales, overallMargin),
                  const SizedBox(height: 16),
                  Expanded(
                    child: _stats.isEmpty
                        ? const Center(child: Text("No product categories found in inventory.", style: TextStyle(color: Colors.grey, fontWeight: FontWeight.bold)))
                        : ListView.builder(
                            itemCount: _stats.length,
                            itemBuilder: (ctx, i) {
                              final stat = _stats[i];
                              final marginText = stat.netSales > 0
                                  ? "${stat.marginPercent.toStringAsFixed(1)}% Margin (₹${stat.grossProfit.toStringAsFixed(2)})"
                                  : "No Sales Yet";

                              return Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: _marginCard(
                                  stat.category,
                                  "${stat.productCount} Products • Stock Val: ₹${stat.stockValue.toStringAsFixed(2)} • Net Sales: ₹${stat.netSales.toStringAsFixed(2)} • COGS: ₹${stat.cogs.toStringAsFixed(2)}",
                                  marginText,
                                  stat.netSales > 0
                                      ? (stat.marginPercent >= 0 ? Colors.purple.shade800 : Colors.red.shade700)
                                      : Colors.blueGrey,
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _buildHeader(int totalCats, double totalNetSales, double overallMargin) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade300),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 6, offset: const Offset(0, 3)),
        ],
      ),
      child: Row(
        children: [
          const Icon(Icons.pie_chart_outline_rounded, color: Colors.purple, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text("Actual Gross Margin % Breakdown by Drug Category", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Color(0xFF0F172A))),
                Text(
                  "Total Active Categories: $totalCats • Net Sales: ₹${totalNetSales.toStringAsFixed(2)} • Overall Margin: ${overallMargin.toStringAsFixed(1)}%",
                  style: const TextStyle(fontSize: 11, color: Colors.blueGrey, fontWeight: FontWeight.bold),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _marginCard(String category, String subtitle, String margin, Color color) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade300),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 6, offset: const Offset(0, 3)),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(category, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xFF0F172A))),
                const SizedBox(height: 4),
                Text(subtitle, style: const TextStyle(fontSize: 11, color: Colors.blueGrey, fontWeight: FontWeight.bold)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text(margin, style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14, color: color)),
        ],
      ),
    );
  }
}
