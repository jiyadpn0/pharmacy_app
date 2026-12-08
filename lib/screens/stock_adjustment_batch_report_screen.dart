import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:file_picker/file_picker.dart';
import '../providers/app_provider.dart';
import '../providers/pharmacy_provider.dart';
import '../providers/pharmacy_convergence_helper.dart';
import '../providers/pharmacy_report_queries.dart';
import '../services/blocking_dependency_service.dart';
import '../widgets/deleted_entry_style.dart';
import '../widgets/erp_tooltip.dart';
import '../utils/app_formatters.dart';
import '../utils/theme_constants.dart';

class StockAdjustmentBatchReportScreen extends StatefulWidget {
  const StockAdjustmentBatchReportScreen({super.key});

  @override
  State<StockAdjustmentBatchReportScreen> createState() => _StockAdjustmentBatchReportScreenState();
}

enum AggregationType { sum, min, max, count, average, none }

class _StockAdjustmentBatchReportScreenState extends State<StockAdjustmentBatchReportScreen> {
  DateTime _startDate = DateTime.now();
  DateTime _endDate = DateTime.now();
  bool _hideDeletedEntries = false;
  bool _isLoading = false;
  int? _lastTapIndex;
  DateTime? _lastTapTime;

  final Map<String, String> _columnFilters = {};
  final Map<String, AggregationType> _columnAggregations = {
    'grandTotal': AggregationType.sum,
    'entryNo': AggregationType.count,
  };

  List<StockAdjustment> _allAdjustments = [];
  List<StockAdjustment> _displayData = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _fetchData());
  }

  Future<void> _fetchData() async {
    setState(() => _isLoading = true);
    final provider = Provider.of<PharmacyProvider>(context, listen: false);
    final rows = await PharmacyReportQueries.fetchStockAdjustmentsInDateRange(
      provider,
      _startDate,
      _endDate,
      includeDeleted: true,
    );
    if (!mounted) return;
    setState(() {
      _allAdjustments = rows;
      _isLoading = false;
      _applyFilters();
    });
  }

  void _applyFilters() {
    setState(() {
      _displayData = _allAdjustments.where((adj) {
        if (_hideDeletedEntries && adj.isDeleted) return false;
        bool match = true;
        _columnFilters.forEach((key, value) {
          if (value.isEmpty) return;
          String fieldVal = "";
          switch (key) {
            case 'date': fieldVal = DateFormat('dd/MM/yy').format(adj.date); break;
            case 'entryNo': fieldVal = formatSaleDisplayNo(adj.entryNo); break;
            case 'terminalId': fieldVal = adj.terminalId; break;
            case 'status': fieldVal = adj.isDeleted ? 'DELETED ENTRY' : 'Active'; break;
            case 'product': fieldVal = adj.items.map((i) => i.product.name).join(", "); break;
            case 'reason': fieldVal = adj.reason; break;
            case 'doneBy': fieldVal = adj.doneBy; break;
          }
          if (!fieldVal.toLowerCase().contains(value.toLowerCase())) match = false;
        });
        return match;
      }).toList();
    });
  }

  int _calculateNetQty(StockAdjustment adj) {
    return adj.items.fold(0, (sum, item) => sum + item.qty);
  }

  /// Damage entries store a positive loss value with negative quantities, stock adjustments store a signed
  /// value. Show every entry with the sign of its net quantity so the two kinds add up consistently.
  double _signedTotal(StockAdjustment adj) {
    final net = _calculateNetQty(adj);
    if (net < 0) return -adj.grandTotal.abs();
    if (net > 0) return adj.grandTotal.abs();
    return adj.grandTotal;
  }

  void _exportCSV() async {
    if (_displayData.isEmpty) return;
    String? outputFile = await FilePicker.saveFile(
      dialogTitle: 'Save Stock Adjustment Report CSV',
      fileName: 'Stock_Adjustment_Report_${DateFormat('ddMMyyyy').format(_startDate)}.csv',
      type: FileType.custom,
      allowedExtensions: ['csv'],
    );

    if (outputFile != null) {
      final buffer = StringBuffer();
      buffer.writeln("Date,Entry No,PC,Status,Products,Reason,Done By,Net Qty,L.Cost Diff");

      for (var adj in _displayData) {
        String prods = adj.items.map((i) => "${i.product.name} (${cleanBatch(i.product.batch)})").join("; ");
        String statusStr = adj.isDeleted ? "DELETED ENTRY" : "Active";
        buffer.writeln('"${DateFormat('dd/MM/yyyy').format(adj.date)}","${formatSaleDisplayNo(adj.entryNo)}","${adj.terminalId}","$statusStr","$prods","${adj.reason}","${adj.doneBy}",${_calculateNetQty(adj)},${_signedTotal(adj).toStringAsFixed(2)}');
      }

      final file = File(outputFile);
      await file.writeAsString(buffer.toString());

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Adjustment Report Exported to CSV!"), backgroundColor: Colors.green),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        backgroundColor: c.cardBg,
        elevation: 0,
        title: Text("STOCK ADJUSTMENT REPORT", style: TextStyle(color: c.primaryText, fontWeight: FontWeight.w900, fontSize: 16)),
        leading: IconButton(icon: Icon(Icons.arrow_back, color: c.secondaryText), onPressed: () => Navigator.pop(context)),
      ),
      body: Column(
        children: [
          _buildFilterBar(),
          _buildReportHeader(),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _buildDataGrid(),
          ),
          _buildGridFooter(),
        ],
      ),
    );
  }

  Widget _buildFilterBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      decoration: BoxDecoration(color: Colors.white, border: Border(bottom: BorderSide(color: Colors.grey.shade300))),
      child: Row(
        children: [
          _dateRangePicker(),
          const SizedBox(width: 16),
          InkWell(
            onTap: () {
              setState(() => _hideDeletedEntries = !_hideDeletedEntries);
              _applyFilters();
            },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Checkbox(
                  value: _hideDeletedEntries,
                  visualDensity: VisualDensity.compact,
                  onChanged: (v) {
                    setState(() => _hideDeletedEntries = v ?? false);
                    _applyFilters();
                  },
                ),
                const Text("Hide Deleted Entries", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.blueGrey)),
              ],
            ),
          ),
          const Spacer(),
          ElevatedButton.icon(
            onPressed: _exportCSV,
            icon: const Icon(Icons.download, size: 16),
            label: const Text("EXPORT CSV", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.blueGrey.shade800, foregroundColor: Colors.white),
          )
        ],
      ),
    );
  }

  Widget _dateRangePicker() {
    return InkWell(
      onTap: () async {
        final picked = await showDateRangePicker(context: context, firstDate: DateTime(2000), lastDate: DateTime(2100), initialDateRange: DateTimeRange(start: _startDate, end: _endDate));
        if (picked != null) {
          setState(() { _startDate = picked.start; _endDate = picked.end; });
          _fetchData();
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(color: Colors.blue.shade50, borderRadius: BorderRadius.circular(8)),
        child: Row(
          children: [
            const Icon(Icons.calendar_month, size: 16, color: Colors.blue),
            const SizedBox(width: 8),
            Text("${DateFormat('dd/MM/yyyy').format(_startDate)} - ${DateFormat('dd/MM/yyyy').format(_endDate)}", style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.blue)),
          ],
        ),
      ),
    );
  }

  Widget _buildReportHeader() {
    return Container(
      width: double.infinity,
      color: const Color(0xFFD1D9E1),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(
        "Report Summary From: ${DateFormat('dd/MM/yyyy').format(_startDate)} To: ${DateFormat('dd/MM/yyyy').format(_endDate)} (Double-click row to Edit / Restore)",
        textAlign: TextAlign.center,
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xFF2C3E50)),
      ),
    );
  }

  List<_ColInfo> _columns() => [
    _ColInfo("date", "Date", flex: 1.0),
    _ColInfo("entryNo", "Entry No", flex: 1.0),
    _ColInfo("terminalId", "PC", flex: 0.7),
    _ColInfo("status", "Status", flex: 1.0),
    _ColInfo("product", "Product", flex: 2.8),
    _ColInfo("reason", "Reason", flex: 1.8),
    _ColInfo("doneBy", "Done By", flex: 1.0),
    _ColInfo("netQty", "Net Qty", flex: 0.9, align: TextAlign.center),
    _ColInfo("grandTotal", "L.Cost Diff", flex: 1.3, align: TextAlign.right),
    _ColInfo("action", "Act", flex: 0.7, align: TextAlign.center),
  ];

  Widget _buildDataGrid() {
    final columns = _columns();

    return Container(
      decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade400)),
      child: Column(
        children: [
          _buildGridHeader(columns),
          _buildFilterRow(columns),
          Expanded(
            child: ListView.builder(
              itemCount: _displayData.length,
              itemBuilder: (ctx, i) => _buildGridRow(_displayData[i], columns, i),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGridHeader(List<_ColInfo> columns) {
    return Container(
      height: 30,
      color: const Color(0xFFF5F5F5),
      child: Row(
        children: columns.map((col) => Expanded(
          flex: (col.flex * 10).toInt(),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade300, width: 0.5)),
            alignment: Alignment.centerLeft,
            child: Text(col.label, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.blueGrey)),
          ),
        )).toList(),
      ),
    );
  }

  Widget _buildFilterRow(List<_ColInfo> columns) {
    return Container(
      height: 25,
      color: Colors.white,
      child: Row(
        children: columns.map((col) => Expanded(
          flex: (col.flex * 10).toInt(),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade300, width: 0.5)),
            child: TextField(
              style: const TextStyle(fontSize: 10),
              decoration: const InputDecoration(isDense: true, border: InputBorder.none, contentPadding: EdgeInsets.zero),
              onChanged: (v) {
                _columnFilters[col.key] = v;
                _applyFilters();
              },
            ),
          ),
        )).toList(),
      ),
    );
  }

  Widget _buildGridRow(StockAdjustment adj, List<_ColInfo> columns, int index) {
    final bool isDeleted = adj.isDeleted;

    return InkWell(
      onTap: () {
        final now = DateTime.now();
        if (_lastTapIndex == index && _lastTapTime != null && now.difference(_lastTapTime!) < const Duration(milliseconds: 350)) {
          _lastTapTime = null;
          _lastTapIndex = null;
          Provider.of<AppProvider>(context, listen: false).openStockAdjustmentBatch(entryNo: adj.entryNo);
        } else {
          _lastTapIndex = index;
          _lastTapTime = now;
        }
      },
      child: DeletedEntryStyle.strikethroughRow(
        isDeleted: isDeleted,
        child: Container(
          height: 30,
          color: isDeleted ? Colors.transparent : (index % 2 == 0 ? Colors.white : const Color(0xFFF9F9F9)),
          child: Row(
            children: columns.map((col) {
              if (col.key == 'action') {
                return Expanded(
                  flex: (col.flex * 10).toInt(),
                  child: Container(
                    decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade100, width: 0.5)),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        InkWell(
                          onTap: () => Provider.of<AppProvider>(context, listen: false).openStockAdjustmentBatch(entryNo: adj.entryNo),
                          child: const Padding(
                            padding: EdgeInsets.all(2),
                            child: Icon(Icons.edit_outlined, color: Colors.blueGrey, size: 14),
                          ),
                        ),
                        if (!isDeleted) ...[
                          const SizedBox(width: 4),
                          InkWell(
                            onTap: () => _confirmDelete(adj),
                            child: const Padding(
                              padding: EdgeInsets.all(2),
                              child: Icon(Icons.close, color: Colors.red, size: 14),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              }

              if (col.key == 'terminalId') {
                return Expanded(
                  flex: (col.flex * 10).toInt(),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade100, width: 0.5)),
                    alignment: Alignment.centerLeft,
                    child: DeletedEntryStyle.terminalBadge(adj.terminalId, isDeleted: isDeleted),
                  ),
                );
              }

              if (col.key == 'status') {
                return Expanded(
                  flex: (col.flex * 10).toInt(),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade100, width: 0.5)),
                    alignment: Alignment.centerLeft,
                    child: isDeleted
                        ? DeletedEntryStyle.deletedBadge()
                        : const Text("Active", style: TextStyle(fontSize: 10, color: Colors.green, fontWeight: FontWeight.bold)),
                  ),
                );
              }

              String text = "";
              Color textColor = Colors.black87;
              switch (col.key) {
                case 'date': text = DateFormat('dd/MM/yy').format(adj.date); break;
                case 'entryNo': text = formatSaleDisplayNo(adj.entryNo); break;
                case 'reason': text = adj.reason; break;
                case 'doneBy': text = adj.doneBy; break;
                case 'netQty':
                  int qty = _calculateNetQty(adj);
                  text = qty > 0 ? "+$qty" : qty.toString();
                  textColor = qty == 0 ? Colors.grey : (qty > 0 ? Colors.green.shade700 : Colors.red.shade700);
                  break;
                case 'grandTotal':
                  text = _signedTotal(adj).toStringAsFixed(2);
                  textColor = _signedTotal(adj) >= 0 ? Colors.green.shade700 : Colors.red.shade700;
                  break;
                case 'product':
                  text = adj.items.map((i) => "${i.product.name} (${cleanBatch(i.product.batch)})").join(", ");
                  break;
              }

              return Expanded(
                flex: (col.flex * 10).toInt(),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade100, width: 0.5)),
                  alignment: col.align == TextAlign.left ? Alignment.centerLeft : Alignment.centerRight,
                  child: Text(
                    text,
                    style: DeletedEntryStyle.textStyle(
                      isDeleted: isDeleted,
                      fontSize: 11,
                      fontWeight: col.key == 'entryNo' ? FontWeight.bold : FontWeight.normal,
                      color: textColor,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }

  void _showAggregationMenu(Offset position, String colKey) {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    final currentAgg = _columnAggregations[colKey] ?? AggregationType.none;
    final resultStr = _calculateAggregation(colKey, currentAgg);

    final List<PopupMenuEntry<dynamic>> items = [
      _buildPopupItem(AggregationType.sum, "Sum", Icons.functions),
      _buildPopupItem(AggregationType.min, "Min", Icons.bar_chart),
      _buildPopupItem(AggregationType.max, "Max", Icons.bar_chart),
      _buildPopupItem(AggregationType.count, "Count", Icons.numbers),
      _buildPopupItem(AggregationType.average, "Average", Icons.abc),
      const PopupMenuDivider(),
      _buildPopupItem(AggregationType.none, "None", Icons.check),
    ];

    if (resultStr.isNotEmpty) {
      items.addAll([
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: "COPY_VALUE",
          height: 32,
          child: Row(
            children: [
              const Icon(Icons.copy, size: 14, color: Colors.blue),
              const SizedBox(width: 8),
              Text("Copy ($resultStr)", style: const TextStyle(fontSize: 11)),
            ],
          ),
        ),
      ]);
    }

    showMenu<dynamic>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(position.dx, position.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: items,
    ).then((selected) {
      if (selected is AggregationType) {
        setState(() => _columnAggregations[colKey] = selected);
      } else if (selected == "COPY_VALUE") {
        Clipboard.setData(ClipboardData(text: resultStr));
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text("Copied $resultStr to clipboard"), duration: const Duration(seconds: 1)),
          );
        }
      }
    });
  }

  PopupMenuItem<AggregationType> _buildPopupItem(AggregationType type, String label, IconData icon) {
    return PopupMenuItem<AggregationType>(
      value: type,
      height: 32,
      child: Row(
        children: [
          Icon(icon, size: 14, color: Colors.blueGrey),
          const SizedBox(width: 8),
          Text(label, style: const TextStyle(fontSize: 11)),
        ],
      ),
    );
  }

  Widget _buildGridFooter() {
    final columns = _columns();

    return Container(
      height: 30,
      decoration: BoxDecoration(color: const Color(0xFFE8EAF6), border: Border.all(color: Colors.grey.shade400)),
      child: Row(
        children: columns.map((col) {
          final agg = _columnAggregations[col.key] ?? AggregationType.none;
          final result = _calculateAggregation(col.key, agg);

          return Expanded(
            flex: (col.flex * 10).toInt(),
            child: GestureDetector(
              onTapDown: (details) => _showAggregationMenu(details.globalPosition, col.key),
              onSecondaryTapDown: (details) => _showAggregationMenu(details.globalPosition, col.key),
              child: ERPTooltip(
                message: result,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade300, width: 0.5)),
                  alignment: col.align == TextAlign.left ? Alignment.centerLeft : Alignment.centerRight,
                  child: Text(result, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.blue)),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  String _calculateAggregation(String colKey, AggregationType type) {
    final activeRows = _displayData.where((adj) => !adj.isDeleted).toList();
    if (type == AggregationType.none || activeRows.isEmpty) return "";
    if (type == AggregationType.count) return "${activeRows.length} records";

    List<double> values = [];
    for (var adj in activeRows) {
      if (colKey == 'grandTotal') values.add(_signedTotal(adj));
      if (colKey == 'netQty') values.add(_calculateNetQty(adj).toDouble());
    }
    if (values.isEmpty) return "";

    switch (type) {
      case AggregationType.sum: return values.fold(0.0, (sum, v) => sum + v).toStringAsFixed(2);
      case AggregationType.min: return values.reduce((a, b) => a < b ? a : b).toStringAsFixed(2);
      case AggregationType.max: return values.reduce((a, b) => a > b ? a : b).toStringAsFixed(2);
      case AggregationType.average: return (values.fold(0.0, (sum, v) => sum + v) / values.length).toStringAsFixed(2);
      default: return "";
    }
  }

  void _confirmDelete(StockAdjustment adj) async {
    if (adj.isDeleted) return;
    if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
    if (!mounted) return;

    final provider = Provider.of<PharmacyProvider>(context, listen: false);
    final displayNo = formatSaleDisplayNo(adj.entryNo);
    final hasPerm = await PharmacyConvergenceHelper.verifyDeletePermission(
      context,
      provider,
      entryDate: adj.date,
      fromAnalysisOrReport: true,
      entryLabel: 'Stock Adjustment #$displayNo',
    );
    if (!hasPerm || !mounted) return;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text("Confirm Soft-Delete"),
        content: Text("Are you sure you want to delete stock adjustment #$displayNo?\nOriginal totals & items stay visible as DELETED ENTRY and physical stock changes will be reverted."),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("CANCEL")),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(ctx);
              try {
                await PharmacyConvergenceHelper.voidDocumentOnlineFirst(
                  context,
                  provider,
                  table: 'stock_adjustments',
                  entryNo: adj.entryNo,
                  expectedUpdatedAt: adj.updatedAt,
                  productNameHint: adj.items.isNotEmpty ? adj.items.first.product.name : '',
                );
                await _fetchData();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Adjustment marked as DELETED ENTRY and stock reverted!")));
                }
              } on BlockingEntriesException catch (blk) {
                if (mounted) {
                  await PharmacyConvergenceHelper.showBlockingEntriesDialog(context, blk);
                }
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Error deleting: $e"), backgroundColor: Colors.red));
                }
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text("DELETE", style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }
}

class _ColInfo {
  final String key; final String label; final double flex; final TextAlign align;
  _ColInfo(this.key, this.label, {this.flex = 1, this.align = TextAlign.left});
}
