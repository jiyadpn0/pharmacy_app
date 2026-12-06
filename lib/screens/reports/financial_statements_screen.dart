import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../database/db_helper.dart';
import '../../services/server_config_service.dart';

class FinancialStatementsScreen extends StatefulWidget {
  const FinancialStatementsScreen({super.key});

  @override
  State<FinancialStatementsScreen> createState() => _FinancialStatementsScreenState();
}

class _FinancialStatementsScreenState extends State<FinancialStatementsScreen> with SingleTickerProviderStateMixin {
  late TabController _tabController;
  bool _isLoading = false;

  double _openingInventoryValue = 0.0;
  double _totalSales = 0.0;
  double _salesReturns = 0.0;
  double _totalPurchases = 0.0;
  double _purchaseReturns = 0.0;
  double _inventoryValue = 0.0;
  double _customerReceivables = 0.0;
  double _supplierPayables = 0.0;
  double _cashBalance = 0.0;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadFinancialData();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadFinancialData() async {
    setState(() => _isLoading = true);
    final db = await DbHelper.instance.database;
    final activeBranch = ServerConfigService.instance.storeBranchId;

    try {
      // 1. Sales Income Total & Verified Cash Inflow
      final salesArgs = <dynamic>[];
      final salesSuffix = await DbHelper.buildScopedFilterSuffix(db, 'sales_invoices', salesArgs, branchId: activeBranch);
      final salesRes = await db.rawQuery("""
        SELECT 
          IFNULL(SUM(grand_total), 0.0) as total,
          IFNULL(SUM(CASE 
            WHEN (is_paid = 1 OR customer_acc IN ('Cash', 'UPI', 'Card')) AND IFNULL(rcvd_amt, 0.0) <= 0 
            THEN grand_total 
            ELSE IFNULL(rcvd_amt, 0.0) 
          END), 0.0) as cash_rcvd 
        FROM sales_invoices 
        WHERE customer_acc != 'Special Order'$salesSuffix
      """, salesArgs);
      _totalSales = (salesRes.first['total'] as num?)?.toDouble() ?? 0.0;
      double actualCashRcvd = (salesRes.first['cash_rcvd'] as num?)?.toDouble() ?? 0.0;

      // 1b. Sales Returns
      final sRetArgs = <dynamic>[];
      final sRetSuffix = await DbHelper.buildScopedFilterSuffix(db, 'sales_return_invoices', sRetArgs, branchId: activeBranch);
      final sRetRes = await db.rawQuery("""
        SELECT
          IFNULL(SUM(grand_total), 0.0) as total,
          IFNULL(SUM(CASE WHEN UPPER(IFNULL(customer_acc, 'CASH')) IN ('CASH', 'UPI', 'CARD') THEN grand_total ELSE 0.0 END), 0.0) as cash_refund
        FROM sales_return_invoices
        WHERE 1 = 1$sRetSuffix
      """, sRetArgs);
      _salesReturns = (sRetRes.first['total'] as num?)?.toDouble() ?? 0.0;
      final double cashRefunds = (sRetRes.first['cash_refund'] as num?)?.toDouble() ?? 0.0;

      // 1c. Direct Patient Payments Received
      final patPayArgs = <dynamic>[];
      final patPaySuffix = await DbHelper.buildScopedFilterSuffix(db, 'patient_payments', patPayArgs, branchId: activeBranch);
      final patPayRes = await db.rawQuery(
        "SELECT IFNULL(SUM(amount), 0.0) as total FROM patient_payments WHERE 1 = 1$patPaySuffix",
        patPayArgs,
      );
      actualCashRcvd += (patPayRes.first['total'] as num?)?.toDouble() ?? 0.0;

      // 2. Purchase Cost Total & Verified Outflows
      final purArgs = <dynamic>[];
      final purSuffix = await DbHelper.buildScopedFilterSuffix(db, 'purchase_entries', purArgs, branchId: activeBranch);
      final purchaseRes = await db.rawQuery("""
        SELECT 
          IFNULL(SUM(grand_total), 0.0) as total,
          IFNULL(SUM(CASE 
            WHEN payment_status = 1 AND IFNULL(paid_amount, 0.0) <= 0 
            THEN grand_total 
            ELSE IFNULL(paid_amount, 0.0) 
          END), 0.0) as cash_paid 
        FROM purchase_entries 
        WHERE 1 = 1$purSuffix
      """, purArgs);
      _totalPurchases = (purchaseRes.first['total'] as num?)?.toDouble() ?? 0.0;
      double actualCashPaid = (purchaseRes.first['cash_paid'] as num?)?.toDouble() ?? 0.0;

      // 2b. Purchase Returns
      final pRetArgs = <dynamic>[];
      final pRetSuffix = await DbHelper.buildScopedFilterSuffix(db, 'purchase_return_entries', pRetArgs, branchId: activeBranch);
      final pRetRes = await db.rawQuery(
        "SELECT IFNULL(SUM(grand_total), 0.0) as total FROM purchase_return_entries WHERE 1 = 1$pRetSuffix",
        pRetArgs,
      );
      _purchaseReturns = (pRetRes.first['total'] as num?)?.toDouble() ?? 0.0;

      // 2c. Direct Supplier Payments Made
      final supPayArgs = <dynamic>[];
      final supPaySuffix = await DbHelper.buildScopedFilterSuffix(db, 'supplier_payments', supPayArgs, branchId: activeBranch);
      final supPayRes = await db.rawQuery(
        "SELECT IFNULL(SUM(amount), 0.0) as total FROM supplier_payments WHERE 1 = 1$supPaySuffix",
        supPayArgs,
      );
      actualCashPaid += (supPayRes.first['total'] as num?)?.toDouble() ?? 0.0;

      // 3. Ending Stock Asset Valuation
      final sbArgs = <dynamic>[];
      final sbSuffix = await DbHelper.buildScopedFilterSuffix(db, 'stock_batches', sbArgs, branchId: activeBranch, filterDeleted: false, tableAlias: 'b');
      final stockRes = await db.rawQuery("""
        SELECT IFNULL(SUM(b.current_stock * (
          CASE 
            WHEN IFNULL(b.landing_cost, 0.0) > 0 THEN b.landing_cost 
            ELSE IFNULL(b.purchase_rate, 0.0) 
          END / CASE WHEN IFNULL(b.packing, 1) > 0 THEN b.packing ELSE 1 END
        )), 0.0) as total 
        FROM stock_batches b 
        WHERE b.current_stock > 0$sbSuffix
      """, sbArgs);
      _inventoryValue = (stockRes.first['total'] as num?)?.toDouble() ?? 0.0;

      // 4. Opening Stock Asset Valuation
      final opArgs = <dynamic>[];
      final opSuffix = await DbHelper.buildScopedFilterSuffix(db, 'stock_ledger', opArgs, branchId: activeBranch, filterDeleted: false);
      final opRes = await db.rawQuery("""
        SELECT IFNULL(SUM(qty_in * (purchase_rate / 1.0)), 0.0) as total 
        FROM stock_ledger 
        WHERE voucher_type = 'OPENING_STOCK'$opSuffix
      """, opArgs);
      _openingInventoryValue = (opRes.first['total'] as num?)?.toDouble() ?? 0.0;

      // 5. Receivables & Payables
      final patArgs = <dynamic>[];
      final patSuffix = await DbHelper.buildScopedFilterSuffix(db, 'patients', patArgs, branchId: activeBranch);
      final recRes = await db.rawQuery(
        "SELECT IFNULL(SUM(current_balance), 0.0) as total FROM patients WHERE current_balance > 0$patSuffix",
        patArgs,
      );
      _customerReceivables = (recRes.first['total'] as num?)?.toDouble() ?? 0.0;

      final supArgs = <dynamic>[];
      final supSuffix = await DbHelper.buildScopedFilterSuffix(db, 'suppliers', supArgs, branchId: activeBranch);
      final payRes = await db.rawQuery(
        "SELECT IFNULL(SUM(current_balance), 0.0) as total FROM suppliers WHERE current_balance > 0$supSuffix",
        supArgs,
      );
      _supplierPayables = (payRes.first['total'] as num?)?.toDouble() ?? 0.0;

      // 6. Net Cash Position (preserve deficit visibility rather than clamping silently)
      _cashBalance = (actualCashRcvd - cashRefunds) - actualCashPaid;
    } catch (e) {
      debugPrint("Error loading financial data: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  double get _netSales => (_totalSales - _salesReturns).clamp(0.0, double.infinity);
  double get _netPurchases => (_totalPurchases - _purchaseReturns).clamp(0.0, double.infinity);

  // Statutory Cost of Goods Sold (COGS)
  double get _cogs {
    double computed = (_openingInventoryValue + _netPurchases) - _inventoryValue;
    return computed < 0 ? 0.0 : computed;
  }

  // True Operating Gross Profit
  double get _grossProfit => _netSales - _cogs;

  double get _cashAsset => _cashBalance > 0 ? _cashBalance : 0.0;
  double get _cashOverdraft => _cashBalance < 0 ? _cashBalance.abs() : 0.0;
  double get _totalAssets => _inventoryValue + _customerReceivables + _cashAsset;
  double get _totalLiabilities => _supplierPayables + _cashOverdraft;
  // Double-entry identity: Assets == Liabilities + Net Equity
  double get _equity => _totalAssets - _totalLiabilities;
  double get _totalLiabilitiesAndEquity => _totalLiabilities + _equity;

  void _printFinancialReportPdf() async {
    final pdf = pw.Document();

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        build: (pw.Context ctx) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text("FINANCIAL STATEMENTS REPORT", style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
              pw.Text("Generated on: ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}", style: const pw.TextStyle(fontSize: 10)),
              pw.Divider(),
              pw.SizedBox(height: 12),
              pw.Text("PROFIT & LOSS STATEMENT", style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
              pw.SizedBox(height: 6),
              pw.TableHelper.fromTextArray(
                headers: ["Account Line", "Amount (₹)"],
                data: [
                  ["Gross Sales Revenue", "₹${_totalSales.toStringAsFixed(2)}"],
                  ["Less: Sales Returns", "(₹${_salesReturns.toStringAsFixed(2)})"],
                  ["Net Sales Revenue", "₹${_netSales.toStringAsFixed(2)}"],
                  ["Opening Inventory", "₹${_openingInventoryValue.toStringAsFixed(2)}"],
                  ["Net Purchases (after Returns)", "₹${_netPurchases.toStringAsFixed(2)}"],
                  ["Less: Ending Inventory", "(₹${_inventoryValue.toStringAsFixed(2)})"],
                  ["Cost of Goods Sold (COGS)", "₹${_cogs.toStringAsFixed(2)}"],
                  ["Gross Operating Profit", "₹${_grossProfit.toStringAsFixed(2)}"],
                ],
              ),
              pw.SizedBox(height: 20),
              pw.Text("BALANCE SHEET SUMMARY", style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
              pw.SizedBox(height: 6),
              pw.TableHelper.fromTextArray(
                headers: ["Assets", "Amount (₹)", "Liabilities & Capital", "Amount (₹)"],
                data: [
                  ["Inventory Stock Value", "₹${_inventoryValue.toStringAsFixed(2)}", "Supplier Accounts Payable", "₹${_supplierPayables.toStringAsFixed(2)}"],
                  ["Accounts Receivable", "₹${_customerReceivables.toStringAsFixed(2)}", "Cash Deficit / Overdraft", "₹${_cashOverdraft.toStringAsFixed(2)}"],
                  ["Cash & Bank", "₹${_cashAsset.toStringAsFixed(2)}", "Net Capital & Reserves", "₹${_equity.toStringAsFixed(2)}"],
                  ["TOTAL ASSETS", "₹${_totalAssets.toStringAsFixed(2)}", "TOTAL LIAB. & EQUITY", "₹${_totalLiabilitiesAndEquity.toStringAsFixed(2)}"],
                ],
              ),
            ],
          );
        },
      ),
    );

    await Printing.layoutPdf(
      onLayout: (format) async => pdf.save(),
      name: "Financial_Statements_${DateFormat('ddMMyyyy').format(DateTime.now())}.pdf",
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF1E2638) : const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text("Financial Statements & Double-Entry Accounting", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        backgroundColor: Colors.indigo.shade900,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.picture_as_pdf_rounded),
            tooltip: "Print Financial Report PDF",
            onPressed: _printFinancialReportPdf,
          ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: "Refresh Data",
            onPressed: _loadFinancialData,
          ),
          const SizedBox(width: 8),
        ],
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: Colors.amberAccent,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.grey.shade300,
          tabs: const [
            Tab(text: "Trial Balance"),
            Tab(text: "Profit & Loss (P&L)"),
            Tab(text: "Balance Sheet"),
          ],
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : TabBarView(
              controller: _tabController,
              children: [
                _buildTrialBalanceTab(isDark),
                _buildProfitAndLossTab(isDark),
                _buildBalanceSheetTab(isDark),
              ],
            ),
    );
  }

  Widget _buildCard(String title, List<Widget> children) {
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
            const Divider(height: 20),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _buildRow(String title, String debit, String credit, {bool isBold = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(child: Text(title, style: TextStyle(fontWeight: isBold ? FontWeight.bold : FontWeight.normal, fontSize: 12, color: color))),
          if (debit.isNotEmpty) Text(debit, style: TextStyle(fontWeight: isBold ? FontWeight.bold : FontWeight.normal, fontSize: 12, color: color)),
          const SizedBox(width: 24),
          if (credit.isNotEmpty) Text(credit, style: TextStyle(fontWeight: isBold ? FontWeight.bold : FontWeight.normal, fontSize: 12, color: color)),
        ],
      ),
    );
  }

  Widget _buildTrialBalanceTab(bool isDark) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildCard("TRIAL BALANCE SUMMARY", [
            _buildRow("Net Sales Revenue Account", "0.00", "₹${_netSales.toStringAsFixed(2)}"),
            _buildRow("Opening Inventory Account", "₹${_openingInventoryValue.toStringAsFixed(2)}", "0.00"),
            _buildRow("Net Purchases Account", "₹${_netPurchases.toStringAsFixed(2)}", "0.00"),
            _buildRow("Ending Inventory Asset Account", "₹${_inventoryValue.toStringAsFixed(2)}", "0.00"),
            _buildRow("Customer Debtors Receivable", "₹${_customerReceivables.toStringAsFixed(2)}", "0.00"),
            _buildRow("Supplier Creditors Payable", "0.00", "₹${_supplierPayables.toStringAsFixed(2)}"),
            if (_cashBalance >= 0)
              _buildRow("Cash & Bank Account", "₹${_cashAsset.toStringAsFixed(2)}", "0.00")
            else
              _buildRow("Cash Deficit / Bank Overdraft", "0.00", "₹${_cashOverdraft.toStringAsFixed(2)}", color: Colors.red),
          ]),
        ],
      ),
    );
  }

  Widget _buildProfitAndLossTab(bool isDark) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildCard("PROFIT & LOSS STATEMENT", [
            _buildRow("1. Gross Sales Revenue", "", "₹${_totalSales.toStringAsFixed(2)}"),
            _buildRow("   Less: Sales Returns", "", "(₹${_salesReturns.toStringAsFixed(2)})"),
            _buildRow("   Net Sales Revenue", "", "₹${_netSales.toStringAsFixed(2)}", isBold: true),
            _buildRow("2. Opening Inventory", "₹${_openingInventoryValue.toStringAsFixed(2)}", ""),
            _buildRow("3. Net Purchases (after Returns)", "₹${_netPurchases.toStringAsFixed(2)}", ""),
            _buildRow("4. Less: Ending Inventory Stock", "(₹${_inventoryValue.toStringAsFixed(2)})", ""),
            const Divider(),
            _buildRow("COST OF GOODS SOLD (COGS)", "", "₹${_cogs.toStringAsFixed(2)}"),
            const Divider(),
            _buildRow(
              "GROSS OPERATING PROFIT",
              "",
              "₹${_grossProfit.toStringAsFixed(2)}",
              isBold: true,
              color: _grossProfit >= 0 ? Colors.green : Colors.red,
            ),
          ]),
        ],
      ),
    );
  }

  Widget _buildBalanceSheetTab(bool isDark) {
    final List<Widget> rows = [
      if (_cashBalance < 0)
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.red.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.red.shade300),
          ),
          child: Row(
            children: [
              const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  "Cash Deficit / Overdraft of ₹${_cashOverdraft.toStringAsFixed(2)} detected (outflows exceed recorded cash inflows — verify opening cash float).",
                  style: const TextStyle(color: Colors.red, fontSize: 11.5, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      _buildRow("ASSETS: Current Inventory Value", "", "₹${_inventoryValue.toStringAsFixed(2)}"),
      _buildRow("ASSETS: Customer Accounts Receivable", "", "₹${_customerReceivables.toStringAsFixed(2)}"),
      _buildRow("ASSETS: Actual Cash & Bank", "", "₹${_cashAsset.toStringAsFixed(2)}"),
      _buildRow("TOTAL ASSETS", "", "₹${_totalAssets.toStringAsFixed(2)}", isBold: true, color: Colors.indigo),
      const Divider(),
      _buildRow("LIABILITIES: Supplier Accounts Payable", "₹${_supplierPayables.toStringAsFixed(2)}", ""),
      if (_cashOverdraft > 0)
        _buildRow("LIABILITIES: Cash Deficit / Overdraft", "₹${_cashOverdraft.toStringAsFixed(2)}", "", color: Colors.red),
      _buildRow("EQUITY: Net Capital & Operating Reserves", "₹${_equity.toStringAsFixed(2)}", ""),
      _buildRow("   (Includes Current Operating Profit)", "₹${_grossProfit.toStringAsFixed(2)}", "", color: Colors.blueGrey),
      _buildRow("TOTAL LIABILITIES & EQUITY", "₹${_totalLiabilitiesAndEquity.toStringAsFixed(2)}", "", isBold: true, color: Colors.indigo),
    ];
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildCard("BALANCE SHEET (ASSETS vs LIABILITIES & EQUITY)", rows),
        ],
      ),
    );
  }
}
