import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:excel/excel.dart' as ex;
import '../providers/pharmacy_provider.dart';
import '../providers/pharmacy_convergence_helper.dart';
import '../providers/pharmacy_report_queries.dart';
import '../providers/app_provider.dart';
import '../services/app_notification_service.dart';
import '../services/blocking_dependency_service.dart';
import '../widgets/app_date_picker.dart';
import 'package:intl/intl.dart';
import '../widgets/erp_tooltip.dart';
import '../widgets/deleted_entry_style.dart';
import '../utils/report_pdf_generator.dart';
import '../utils/printer_service.dart';
import '../utils/app_formatters.dart';
import '../utils/theme_constants.dart';
import '../utils/pack_unit_converter.dart';
import '../widgets/server_discrepancy_dialog.dart';
import '../services/sync_event_bus.dart';
import '../services/report_cache_service.dart';

enum PurchaseReportType { detailed, summary, supplierWise, categoryWise }
enum AggregationType { sum, min, max, count, average, none }

class PurchaseReportScreen extends StatefulWidget {
  const PurchaseReportScreen({super.key});

  @override
  State<PurchaseReportScreen> createState() => _PurchaseReportScreenState();
}

class _PurchaseReportScreenState extends State<PurchaseReportScreen> {
  DateTime _from = DateTime.now();
  DateTime _to = DateTime.now();
  PurchaseReportType _reportType = PurchaseReportType.detailed;
  final Map<String, Map<String, dynamic>> _activeFilters = {};
  final Map<String, AggregationType> _columnAggregations = {};
  double _headerHeight = 52.0;
  bool _hideDeletedEntries = false;

  // Column header sorting
  String? _sortColumnKey;
  bool _isAscending = true;

  // CODE MASTER FIX: RAM Cache variables to stop the UI freeze
  List<Map<String, dynamic>> _masterData = [];
  List<Map<String, dynamic>> _displayData = [];
  bool _isLoading = false;

  // Pagination Variables
  int _offset = 0;
  final int _pageSize = 50;
  bool _hasMore = true;
  int _selectedIndex = 0;
  int _lastTapIndex = -1;
  DateTime? _lastTapTime;
  final ScrollController _scrollController = ScrollController();
  final ScrollController _horizontalScrollController = ScrollController();

  final Map<String, double> _colWidths = {
    'entry_no': 80, 'terminal_id': 70, 'date': 90, 'supplier': 150, 'supplier_acc': 120, 'inv_no': 100, 'po_no': 80,
    'gross': 80, 'disc': 80, 'net': 80, 'gst': 80, 'cgst': 70, 'sgst': 70, 'igst': 70,
    'subtotal': 100, 'other_disc': 90, 'other_charge': 90, 'credit_note': 90, 'total': 110, 'status': 85, 'entry_status': 85, 'tax_type': 80,
    'name': 180, 'rack': 70, 'category': 100, 'sub_category': 100, 'hsn': 80, 'batch': 90, 'expiry': 80,
    'qty': 60, 'packing': 70, 'f_qty': 60, 'total_loose': 90, 'p_rate': 80, 'gst_amt': 80, 'l_cost': 80, 's_rate': 80, 'mrp': 80, 'mrp_total': 100,
    'inv_count': 100, 'strip_qty': 80, 'loose_qty': 80, 'actions': 55
  };

  List<Map<String, String>> _getColumns() {
    switch (_reportType) {
      case PurchaseReportType.summary:
        return [
          {'key': 'entry_no', 'title': 'Entry No'}, {'key': 'terminal_id', 'title': 'PC'}, {'key': 'date', 'title': 'Date'}, {'key': 'supplier', 'title': 'Supplier'},
          {'key': 'supplier_acc', 'title': 'Supplier Acc'}, {'key': 'inv_no', 'title': 'Sup Inv No'}, {'key': 'po_no', 'title': 'Po.No'},
          {'key': 'gross', 'title': 'Gross', 'type': 'numeric'}, {'key': 'disc', 'title': 'Disc', 'type': 'numeric'},
          {'key': 'net', 'title': 'Net', 'type': 'numeric'},
          {'key': 'gst', 'title': 'gst', 'type': 'numeric'}, {'key': 'cgst', 'title': 'cgst', 'type': 'numeric'},
          {'key': 'sgst', 'title': 'sgst', 'type': 'numeric'}, {'key': 'igst', 'title': 'igst', 'type': 'numeric'},
          {'key': 'subtotal', 'title': 'Sub Total', 'type': 'numeric'}, {'key': 'other_disc', 'title': 'Other Disc', 'type': 'numeric'},
          {'key': 'other_charge', 'title': 'Other Ch...', 'type': 'numeric'}, {'key': 'credit_note', 'title': 'Credit Note', 'type': 'numeric'},
          {'key': 'total', 'title': 'Grand Total', 'type': 'numeric'}, {'key': 'status', 'title': 'Status'}, {'key': 'tax_type', 'title': 'Tax Type'},
          {'key': 'actions', 'title': 'Act'},
        ];
      case PurchaseReportType.detailed:
        return [
          {'key': 'entry_no', 'title': 'Entry No'}, {'key': 'terminal_id', 'title': 'PC'}, {'key': 'date', 'title': 'Date'}, {'key': 'supplier', 'title': 'Supplier'},
          {'key': 'name', 'title': 'Name'}, {'key': 'rack', 'title': 'Rack'}, {'key': 'category', 'title': 'Category'},
          {'key': 'sub_category', 'title': 'Sub Ca...'}, {'key': 'hsn', 'title': 'hsncode'}, {'key': 'batch', 'title': 'Batch'},
          {'key': 'expiry', 'title': 'Expiry'}, {'key': 'qty', 'title': 'Qty', 'type': 'numeric'}, {'key': 'packing', 'title': 'packing', 'type': 'numeric'},
          {'key': 'f_qty', 'title': 'F.Qty', 'type': 'numeric'}, {'key': 'total_loose', 'title': 'Total Loose Qty', 'type': 'numeric'}, {'key': 'p_rate', 'title': 'P.Rate', 'type': 'numeric'},
          {'key': 'gross', 'title': 'Gross', 'type': 'numeric'}, {'key': 'disc', 'title': 'Disc', 'type': 'numeric'},
          {'key': 'net', 'title': 'Net', 'type': 'numeric'},
          {'key': 'cgst', 'title': 'cgst', 'type': 'numeric'}, {'key': 'igst', 'title': 'igst', 'type': 'numeric'},
          {'key': 'sgst', 'title': 'sgst', 'type': 'numeric'}, {'key': 'gst_amt', 'title': 'gst_amt', 'type': 'numeric'},
          {'key': 'total', 'title': 'Total', 'type': 'numeric'}, {'key': 'l_cost', 'title': 'L.Cost', 'type': 'numeric'},
          {'key': 's_rate', 'title': 'S.Rate', 'type': 'numeric'}, {'key': 'mrp', 'title': 'MRP', 'type': 'numeric'}, {'key': 'mrp_total', 'title': 'Mrp Total', 'type': 'numeric'},
          {'key': 'entry_status', 'title': 'Status'},
        ];
      case PurchaseReportType.supplierWise:
        return [
          {'key': 'supplier', 'title': 'Supplier'}, {'key': 'total', 'title': 'Grand Total', 'type': 'numeric'}, {'key': 'inv_count', 'title': 'Number Of Invoices', 'type': 'numeric'},
        ];
      case PurchaseReportType.categoryWise:
        return [
          {'key': 'name', 'title': 'Product Name'}, {'key': 'strip_qty', 'title': 'Strip Qty', 'type': 'numeric'}, {'key': 'loose_qty', 'title': 'Loose Qty', 'type': 'numeric'},
        ];
    }
  }

  StreamSubscription<AppNotification>? _watchdogSub;
  StreamSubscription<dynamic>? _syncBusSub;
  Timer? _watchdogDebounceTimer;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _search());

    _syncBusSub = SyncEventBus.instance.stream.listen((event) {
      if (!mounted) return;
      _watchdogDebounceTimer?.cancel();
      _watchdogDebounceTimer = Timer(const Duration(milliseconds: 300), () {
        if (mounted) {
          ReportCacheService.instance.invalidate();
          _search();
        }
      });
    });

    _watchdogSub = AppNotificationService.instance.watchdogStream.listen((notif) {
      if (!mounted) return;
      final cat = notif.detectedCategory;
      if (cat == 'PURCHASES') {
        _watchdogDebounceTimer?.cancel();
        _watchdogDebounceTimer = Timer(const Duration(milliseconds: 500), () {
          if (mounted) {
            ReportCacheService.instance.invalidate();
            _search();
          }
        });
      }
    });
  }

  @override
  void dispose() {
    _watchdogDebounceTimer?.cancel();
    _watchdogSub?.cancel();
    _syncBusSub?.cancel();
    _scrollController.dispose();
    _horizontalScrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >= _scrollController.position.maxScrollExtent - 200) {
      if (!_isLoading && _hasMore && _activeFilters.isEmpty) {
        _loadMore();
      }
    }
  }

  void _search() async {
    final cacheKey = "PURCHASE_V2_${_reportType.name}_${_from.toIso8601String()}_${_to.toIso8601String()}";
    final cached = ReportCacheService.instance.get(cacheKey);
    if (cached != null) {
      _masterData = List.from(cached);
      _applyFilters();
      return;
    }

    setState(() {
      _masterData = [];
      _displayData = [];
      _offset = 0;
      _hasMore = true;
      _isLoading = true;
    });

    try {
      final provider = Provider.of<PharmacyProvider>(context, listen: false);
      final dateFiltered = await PharmacyReportQueries.fetchPurchasesInDateRange(
        provider,
        _from,
        _to,
        loadItems: true,
        includeDeleted: true,
        limit: _pageSize,
        offset: 0,
      );

      if (!mounted) return;
      final processed = _processRawData(dateFiltered, provider);
      ReportCacheService.instance.put(cacheKey, processed);

      _masterData = processed;
      _offset = dateFiltered.length;
      _hasMore = dateFiltered.length == _pageSize;
      _applyFilters();
    } catch (e) {
      debugPrint("PurchaseReportScreen _search error: $e");
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  void _loadMore() async {
    if (_isLoading || !_hasMore) return;
    setState(() => _isLoading = true);

    try {
      final provider = Provider.of<PharmacyProvider>(context, listen: false);
      final nextPurchases = await PharmacyReportQueries.fetchPurchasesInDateRange(
        provider,
        _from,
        _to,
        loadItems: true,
        includeDeleted: true,
        limit: _pageSize,
        offset: _offset,
      );

      if (!mounted) return;
      final processed = _processRawData(nextPurchases, provider);
      _masterData.addAll(processed);
      _offset += nextPurchases.length;
      _hasMore = nextPurchases.length == _pageSize;
      _applyFilters();
    } catch (e) {
      debugPrint("PurchaseReportScreen _loadMore error: $e");
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  void _processData() {
    _search();
  }

  void _exportExcel() async {
    if (_displayData.isEmpty) return;
    String? outputFile = await FilePicker.saveFile(
      dialogTitle: 'Save Purchase Report Excel',
      fileName: 'Purchase_Report_${_reportType.name}_${DateFormat('ddMMyyyy').format(_from)}.xlsx',
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
    );

    if (outputFile != null) {
      final excel = ex.Excel.createExcel();
      final sheet = excel['Purchase Report'];
      excel.delete('Sheet1');

      final columns = _getColumns().where((c) => c['key'] != 'actions').toList();
      sheet.appendRow(columns.map((c) => ex.TextCellValue(c['title'] ?? '')).toList());

      for (var row in _displayData) {
        sheet.appendRow(columns.map((col) {
          final val = row[col['key']];
          if (val is double) return ex.DoubleCellValue(val);
          if (val is int) return ex.IntCellValue(val);
          return ex.TextCellValue(val?.toString() ?? '');
        }).toList());
      }

      final bytes = excel.encode();
      if (bytes != null) {
        await File(outputFile).writeAsBytes(bytes);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text("Purchase Report Exported to Excel!"), backgroundColor: Colors.green),
          );
        }
      }
    }
  }

  bool checkIfDuplicate(PurchaseEntry current, List<PurchaseEntry> allPurchases, PharmacyProvider provider) {
    if (current.isDeleted) return false;
    final currentCleanNo = cleanEntryNo(current.entryNo);
    final currentSupplier = current.supplierName.trim().toLowerCase();
    final currentInvNo = cleanInvoiceNo(current.supInvNo).trim().toLowerCase();

    final currentFY = current.financialYear.isNotEmpty
        ? current.financialYear
        : provider.getCalculatedFY(current.date);

    return allPurchases.any((other) {
      if (identical(other, current) || other.isDeleted) {
        return false;
      }

      final otherCleanNo = cleanEntryNo(other.entryNo);
      final otherSupplier = other.supplierName.trim().toLowerCase();
      final otherInvNo = cleanInvoiceNo(other.supInvNo).trim().toLowerCase();

      final otherFY = other.financialYear.isNotEmpty
          ? other.financialYear
          : provider.getCalculatedFY(other.date);

      if (otherFY != currentFY) {
        return false;
      }

      // If clean entry number matches and supplier matches (or is blank),
      // it's the exact same entry instance (RAM copy "1" vs SQLite copy "2026-27_1"), NOT a duplicate entry!
      if ((other.entryNo == current.entryNo || (currentCleanNo.isNotEmpty && otherCleanNo == currentCleanNo)) &&
          (otherSupplier == currentSupplier || currentSupplier.isEmpty || otherSupplier.isEmpty)) {
        return false;
      }

      bool sameCleanEntry = currentCleanNo.isNotEmpty && otherCleanNo == currentCleanNo;
      bool sameSupplierInv = currentSupplier.isNotEmpty && currentInvNo.isNotEmpty &&
          otherSupplier == currentSupplier && otherInvNo == currentInvNo;

      return sameCleanEntry || sameSupplierInv;
    });
  }

  List<Map<String, dynamic>> _processRawData(List<PurchaseEntry> rawFiltered, PharmacyProvider provider) {
    List<Map<String, dynamic>> reportData = [];

    // Deduplicate dateFiltered entries so SQLite DB copy + RAM copy don't duplicate rows in report grid
    final Map<String, PurchaseEntry> uniqueFilteredMap = {};
    for (var p in rawFiltered) {
      final key = "${cleanEntryNo(p.entryNo)}_${p.supplierName.trim().toLowerCase()}_${cleanInvoiceNo(p.supInvNo).trim().toLowerCase()}";
      uniqueFilteredMap[key] = p;
    }
    final dateFiltered = uniqueFilteredMap.values.toList();

    // Build deduplicated comparison list
    final Map<String, PurchaseEntry> uniqueCompareMap = Map.from(uniqueFilteredMap);
    for (var p in provider.purchases) {
      final key = "${cleanEntryNo(p.entryNo)}_${p.supplierName.trim().toLowerCase()}_${cleanInvoiceNo(p.supInvNo).trim().toLowerCase()}";
      uniqueCompareMap.putIfAbsent(key, () => p);
    }
    final allPurchasesToCompare = uniqueCompareMap.values.toList();

    // Fast O(1) product map lookup tables to avoid 50,000x linear scans on 50,810 master products
    final Map<String, Product> prodById = {
      for (var prod in provider.productMaster) if (prod.id.isNotEmpty) prod.id: prod
    };
    final Map<String, Product> prodByName = {
      for (var prod in provider.productMaster) if (prod.name.isNotEmpty) prod.name.trim().toLowerCase(): prod
    };

    switch (_reportType) {
      case PurchaseReportType.summary:
        reportData = dateFiltered.map((p) {
          double totalGst = p.items.fold(0.0, (sum, item) => sum + item.gstAmt);
          bool isDup = checkIfDuplicate(p, allPurchasesToCompare, provider);
          bool isInterstate = p.taxType == 'Interstate';
          return {
            'raw_entry_no': p.entryNo,
            'entry_no': formatSaleDisplayNo(p.entryNo),
            'terminal_id': p.terminalId,
            'raw_date': p.date,
            'updated_at': p.updatedAt,
            'product_name_hint': p.items.isNotEmpty ? p.items.first.productName : '',
            'date': DateFormat('dd/MM/yyyy').format(p.date),
            'supplier': p.supplierName, 'supplier_acc': p.supplierName, 'inv_no': cleanInvoiceNo(p.supInvNo),
            'po_no': "", 'gross': p.subTotal, 'disc': p.discount,
            'net': p.subTotal - p.discount, 'gst': totalGst,
            'cgst': isInterstate ? 0.0 : totalGst / 2,
            'sgst': isInterstate ? 0.0 : totalGst / 2,
            'igst': isInterstate ? totalGst : 0.0,
            'subtotal': p.subTotal, 'other_disc': 0.0, 'other_charge': p.otherCharge,
            'credit_note': 0.0, 'total': p.grandTotal,
            'status': p.isDeleted ? 'DELETED ENTRY' : (p.paymentStatus == 1 ? "Paid" : "Saved"),
            'entry_status': p.isDeleted ? 'DELETED ENTRY' : 'Active',
            'is_deleted': p.isDeleted,
            'tax_type': p.taxType,
            'is_duplicate': isDup,
          };
        }).toList();
        break;

      case PurchaseReportType.detailed:
        for (var p in dateFiltered) {
          bool isDup = checkIfDuplicate(p, allPurchasesToCompare, provider);
          bool isInterstate = p.taxType == 'Interstate';
          for (var item in p.items) {
            final pNameClean = item.productName.trim().toLowerCase();
            final prod = prodById[item.id] ?? prodByName[pNameClean] ?? Product(id: "", name: item.productName);
            final int packSize = item.packin > 0 ? item.packin : 1;
            final int totalLoose = PackUnitConverter.toTotalLooseUnits(
              fullPacks: item.qty,
              looseUnits: item.looseQty,
              freePacks: item.fQty,
              packing: packSize,
            );
            reportData.add({
              'raw_entry_no': p.entryNo,
              'entry_no': formatSaleDisplayNo(p.entryNo),
              'terminal_id': p.terminalId,
              'date': DateFormat('dd/MM/yyyy').format(p.date), 'supplier': p.supplierName,
              'name': item.productName, 'rack': item.rack.isNotEmpty ? item.rack : prod.rack,
              'category': prod.category, 'sub_category': prod.subCategory, 'hsn': item.hsnCode.isNotEmpty ? item.hsnCode : prod.hsnCode,
              'batch': item.batch, 'expiry': item.expiry, 'qty': item.qty, 'packing': item.packin, 'f_qty': item.fQty,
              'total_loose': totalLoose,
              'p_rate': item.pRate, 'gross': item.gross, 'disc': item.discAmt, 'net': item.net,
              'cgst': isInterstate ? 0.0 : item.gstAmt / 2,
              'igst': isInterstate ? item.gstAmt : 0.0,
              'sgst': isInterstate ? 0.0 : item.gstAmt / 2,
              'gst_amt': item.gstAmt, 'total': item.total,
              'l_cost': item.lCost, 's_rate': item.sRate, 'mrp': item.mrp, 'mrp_total': item.mrp * (item.qty + item.fQty),
              'entry_status': p.isDeleted ? 'DELETED ENTRY' : 'Active',
              'is_deleted': p.isDeleted,
              'is_duplicate': isDup,
            });
          }
        }
        break;

      case PurchaseReportType.supplierWise:
        Map<String, Map<String, dynamic>> grouped = {};
        for (var p in dateFiltered) {
          if (p.isDeleted) continue;
          if (!grouped.containsKey(p.supplierName)) {
            grouped[p.supplierName] = {'supplier': p.supplierName, 'total': 0.0, 'inv_count': 0};
          }
          grouped[p.supplierName]!['total'] += p.grandTotal;
          grouped[p.supplierName]!['inv_count'] += 1;
        }
        reportData = grouped.values.toList();
        break;

      case PurchaseReportType.categoryWise:
        Map<String, Map<String, dynamic>> catGrouped = {};
        for (var p in dateFiltered) {
          if (p.isDeleted) continue;
          for (var item in p.items) {
            if (!catGrouped.containsKey(item.productName)) {
              catGrouped[item.productName] = {'name': item.productName, 'strip_qty': 0, 'loose_qty': 0};
            }
            final int packSize = item.packin > 0 ? item.packin : 1;
            final int totalLoose = PackUnitConverter.toTotalLooseUnits(
              fullPacks: item.qty,
              looseUnits: item.looseQty,
              freePacks: item.fQty,
              packing: packSize,
            );
            catGrouped[item.productName]!['loose_qty'] += totalLoose;
            catGrouped[item.productName]!['strip_qty'] += (item.qty + item.fQty);
          }
        }
        reportData = catGrouped.values.toList();
        break;
    }
    return reportData;
  }

  bool _isRowDeleted(Map<String, dynamic> row) {
    return row['is_deleted'] == true ||
        row['entry_status'] == 'DELETED ENTRY' ||
        row['status'] == 'DELETED ENTRY';
  }

  void _applyFilters() {
    setState(() {
      var filtered = _masterData.where((data) {
        if (_hideDeletedEntries && _isRowDeleted(data)) {
          return false;
        }
        bool matches = true;
        _activeFilters.forEach((key, filter) {
          if (!_matchesFilter(data[key], key)) matches = false;
        });
        return matches;
      }).toList();

      if (_sortColumnKey != null) {
        filtered.sort((a, b) {
          dynamic valA = a[_sortColumnKey];
          dynamic valB = b[_sortColumnKey];

          int comp = 0;
          if (valA is num && valB is num) {
            comp = valA.compareTo(valB);
          } else if (valA is num || valB is num) {
            double numA = double.tryParse(valA?.toString() ?? '') ?? 0.0;
            double numB = double.tryParse(valB?.toString() ?? '') ?? 0.0;
            comp = numA.compareTo(numB);
          } else {
            String strA = valA?.toString().toLowerCase() ?? '';
            String strB = valB?.toString().toLowerCase() ?? '';
            comp = strA.compareTo(strB);
          }
          return _isAscending ? comp : -comp;
        });
      }

      _displayData = filtered;
      _isLoading = false;
    });
  }

  void _onColumnHeaderTap(String key) {
    setState(() {
      if (_sortColumnKey == key) {
        if (_isAscending) {
          _isAscending = false;
        } else {
          _sortColumnKey = null;
          _isAscending = true;
        }
      } else {
        _sortColumnKey = key;
        _isAscending = true;
      }
      _applyFilters();
    });
  }

  void _applyQuickFilter(String col, String condition, String value) {
    if (condition == 'Clear' || value.isEmpty) {
      _activeFilters.remove(col);
    } else {
      _activeFilters[col] = {
        'condition': condition,
        'value': value,
      };
    }
    _applyFilters();
  }

  void _openAdvancedFilter(String colKey, String title, Offset position) async {
    List<String> uniqueVals = _masterData.map((d) => d[colKey]?.toString() ?? "").toSet().toList();
    uniqueVals.sort();

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierColor: Colors.transparent,
      builder: (ctx) => Stack(
        children: [
          Positioned(
            top: position.dy + 10,
            left: (position.dx - 100).clamp(0, MediaQuery.of(context).size.width - 250),
            child: Material(
              elevation: 8,
              borderRadius: BorderRadius.circular(4),
              child: _AdvancedFilterPopup(
                columnName: title,
                uniqueValues: uniqueVals,
                initialFilter: _activeFilters[colKey],
              ),
            ),
          )
        ],
      ),
    );

    if (result != null) {
      if (result['condition'] == 'Clear') {
        _activeFilters.remove(colKey);
      } else {
        _activeFilters[colKey] = result;
      }
      _applyFilters();
    }
  }

  bool _matchesFilter(dynamic val, String colKey) {
    if (!_activeFilters.containsKey(colKey)) return true;
    final filter = _activeFilters[colKey]!;
    String condition = filter['condition'];

    if (condition == 'Values') {
      List<String> selected = List<String>.from(filter['selected']);
      return selected.contains(val?.toString() ?? "");
    }

    String filterVal = filter['value'].toString().toLowerCase();
    String itemVal = val?.toString().toLowerCase() ?? "";

    switch (condition) {
      case 'Equals': return itemVal == filterVal;
      case 'Does Not Equal': return itemVal != filterVal;
      case 'Contains': return itemVal.contains(filterVal);
      case 'Does Not Contain': return !itemVal.contains(filterVal);
      case 'Begins With': return itemVal.startsWith(filterVal);
      case 'Ends With': return itemVal.endsWith(filterVal);
      default: return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final columns = _getColumns();
    double totalWidth = 40 + columns.fold<double>(0.0, (a, b) => a + (_colWidths[b['key']] ?? 100));

    return Scaffold(
      backgroundColor: AppColors.of(context).background,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSidebar(),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildReportHeader(),
                if (_isLoading)
                  const SizedBox(
                    height: 3,
                    child: LinearProgressIndicator(minHeight: 3, backgroundColor: Color(0xFFD1D9E1), color: Colors.indigo),
                  )
                else
                  const SizedBox(height: 3),
                Expanded(
                  child: Container(
                    color: const Color(0xFFF5F5F5),
                    child: Scrollbar(
                          controller: _horizontalScrollController,
                          thumbVisibility: true,
                          trackVisibility: true,
                          interactive: true,
                          thickness: 12.0,
                          radius: const Radius.circular(6),
                          notificationPredicate: (notif) => notif.depth == 1,
                          child: SingleChildScrollView(
                            controller: _horizontalScrollController,
                            scrollDirection: Axis.horizontal,
                            child: Container(
                              color: Colors.white,
                              child: SizedBox(
                                width: totalWidth,
                                child: Column(
                                  children: [
                                    Container(
                                        height: _headerHeight,
                                        color: const Color(0xFFF5F5F5),
                                        child: Row(children: [
                                          const SizedBox(width: 40, child: Center(child: Text("SL", style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.blueGrey)))),
                                          ...columns.map((col) => _hdr(col['title']!, col['key']!, columnType: col['type'] ?? 'text')),
                                        ])),
                                    Expanded(
                                      child: Stack(
                                        children: [
                                          Scrollbar(
                                            controller: _scrollController,
                                            thumbVisibility: true,
                                            trackVisibility: true,
                                            interactive: true,
                                            thickness: 12.0,
                                            radius: const Radius.circular(6),
                                            child: ListView.builder(
                                              controller: _scrollController,
                                              itemExtent: 25.0,
                                              itemCount: _displayData.length + (_hasMore ? 1 : 0),
                                              itemBuilder: (context, i) {
                                                if (i == _displayData.length) {
                                                  return Container(
                                                    height: 25,
                                                    alignment: Alignment.center,
                                                    child: const SizedBox(
                                                      width: 14,
                                                      height: 14,
                                                      child: CircularProgressIndicator(strokeWidth: 2),
                                                    ),
                                                  );
                                                }
                                                final row = _displayData[i];
                                                final bool isDeleted = _isRowDeleted(row);
                                                final bool isDuplicate = !isDeleted && row['is_duplicate'] == true;
                                                final bool isSelected = i == _selectedIndex;

                                                return InkWell(
                                                  onTap: () {
                                                    final now = DateTime.now();
                                                    if (_lastTapIndex == i && _lastTapTime != null && now.difference(_lastTapTime!) < const Duration(milliseconds: 350)) {
                                                      _lastTapTime = null;
                                                      _lastTapIndex = -1;
                                                      final targetEntryNo = (row['raw_entry_no'] ?? row['entry_no'])?.toString() ?? '';
                                                      if (targetEntryNo.isNotEmpty) {
                                                        Provider.of<AppProvider>(context, listen: false).openPurchase(entryNo: targetEntryNo);
                                                      }
                                                    } else {
                                                      _lastTapIndex = i;
                                                      _lastTapTime = now;
                                                      setState(() => _selectedIndex = i);
                                                    }
                                                  },
                                                  child: DeletedEntryStyle.strikethroughRow(
                                                    isDeleted: isDeleted,
                                                    child: Container(
                                                      height: 25,
                                                      decoration: BoxDecoration(
                                                        color: isDeleted
                                                            ? (isSelected ? const Color(0xFFFECACA).withValues(alpha: 0.65) : Colors.transparent)
                                                            : (isSelected ? const Color(0xFFBAE6FD) : (isDuplicate ? Colors.red.shade50 : (i % 2 == 0 ? Colors.white : const Color(0xFFF9F9F9)))),
                                                        border: const Border(bottom: BorderSide(color: Colors.grey, width: 0.1))
                                                      ),
                                                      child: Row(children: [
                                                        SizedBox(
                                                          width: 40,
                                                          child: Row(
                                                            mainAxisAlignment: MainAxisAlignment.center,
                                                            children: [
                                                              Text(
                                                                "${i + 1}",
                                                                style: DeletedEntryStyle.textStyle(
                                                                  isDeleted: isDeleted,
                                                                  fontSize: 10,
                                                                  fontWeight: isDeleted ? FontWeight.bold : FontWeight.normal,
                                                                  color: Colors.blueGrey,
                                                                ),
                                                              ),
                                                              if (isDuplicate)
                                                                Padding(
                                                                  padding: const EdgeInsets.only(left: 2),
                                                                  child: Tooltip(
                                                                    message: "Duplicate entry detected (Same Financial Year, Wholesaler, and Invoice Number)",
                                                                    child: Icon(Icons.warning_amber_rounded, color: Colors.red.shade700, size: 12),
                                                                  ),
                                                                ),
                                                            ],
                                                          ),
                                                        ),
                                                        ...columns.map((col) {
                                                          final colKey = col['key']!;
                                                          final colWidth = _colWidths[colKey] ?? 100;
                                                          if (colKey == 'actions') {
                                                            final targetEntryNo = (row['raw_entry_no'] ?? row['entry_no'])?.toString() ?? '';
                                                            return Container(
                                                              width: colWidth,
                                                              padding: const EdgeInsets.symmetric(horizontal: 2),
                                                              alignment: Alignment.center,
                                                              decoration: const BoxDecoration(border: Border(right: BorderSide(color: Colors.grey, width: 0.5))),
                                                              child: isDeleted
                                                                  ? const Text("LOCKED", style: TextStyle(fontSize: 8, color: Colors.grey, fontWeight: FontWeight.bold))
                                                                  : Tooltip(
                                                                      message: "Delete",
                                                                      child: InkWell(
                                                                        onTap: () => _handleDelete(
                                                                          targetEntryNo,
                                                                          row['raw_date'] is DateTime ? row['raw_date'] as DateTime : DateTime.now(),
                                                                          isDeleted: isDeleted,
                                                                          expectedUpdatedAt: row['updated_at']?.toString(),
                                                                          productNameHint: row['product_name_hint']?.toString() ?? '',
                                                                        ),
                                                                        child: const Padding(
                                                                          padding: EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                                                                          child: Icon(Icons.delete_forever_rounded, color: Colors.redAccent, size: 14),
                                                                        ),
                                                                      ),
                                                                    ),
                                                            );
                                                          }
                                                          if (colKey == 'terminal_id') {
                                                            final term = row['terminal_id']?.toString() ?? '';
                                                            return ERPTooltip(
                                                              message: term,
                                                              child: Container(
                                                                width: colWidth,
                                                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                                                alignment: Alignment.centerLeft,
                                                                decoration: const BoxDecoration(border: Border(right: BorderSide(color: Colors.grey, width: 0.5))),
                                                                child: DeletedEntryStyle.terminalBadge(term, isDeleted: isDeleted),
                                                              ),
                                                            );
                                                          }
                                                          if (colKey == 'entry_status' || (colKey == 'status' && isDeleted)) {
                                                            final statusVal = row[colKey]?.toString() ?? '';
                                                            return ERPTooltip(
                                                              message: statusVal,
                                                              child: Container(
                                                                width: colWidth,
                                                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                                                alignment: Alignment.centerLeft,
                                                                decoration: const BoxDecoration(border: Border(right: BorderSide(color: Colors.grey, width: 0.5))),
                                                                child: isDeleted
                                                                    ? DeletedEntryStyle.deletedBadge()
                                                                    : Container(
                                                                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                                                        decoration: BoxDecoration(
                                                                          color: Colors.green.shade50,
                                                                          borderRadius: BorderRadius.circular(4),
                                                                          border: Border.all(color: Colors.green.shade300, width: 0.6),
                                                                        ),
                                                                        child: Text(
                                                                          statusVal,
                                                                          style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.green.shade800),
                                                                          overflow: TextOverflow.ellipsis,
                                                                        ),
                                                                      ),
                                                              ),
                                                            );
                                                          }
                                                          String val = row[colKey]?.toString() ?? "";
                                                          if (col['type'] == 'numeric') {
                                                            try {
                                                              double d = double.parse(val);
                                                              val = d.toStringAsFixed(2);
                                                            } catch (_) {}
                                                          }
                                                          return _Cell(
                                                            val,
                                                            width: colWidth,
                                                            align: col['type'] == 'numeric' ? TextAlign.right : TextAlign.left,
                                                            fontWeight: colKey == 'total' ? FontWeight.bold : FontWeight.normal,
                                                            isDeleted: isDeleted,
                                                          );
                                                        }),
                                                      ]),
                                                    ),
                                                  ),
                                                );
                                              },
                                            ),
                                          ),
                                          Positioned(
                                            right: 20,
                                            bottom: 10,
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Tooltip(
                                                  message: "Scroll to Top",
                                                  child: Material(
                                                    elevation: 4,
                                                    shape: const CircleBorder(),
                                                    color: Colors.blue.shade700,
                                                    child: InkWell(
                                                      customBorder: const CircleBorder(),
                                                      onTap: () {
                                                        if (_scrollController.hasClients) {
                                                          _scrollController.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
                                                        }
                                                      },
                                                      child: const Padding(
                                                        padding: EdgeInsets.all(8.0),
                                                        child: Icon(Icons.keyboard_arrow_up_rounded, color: Colors.white, size: 20),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(height: 6),
                                                Tooltip(
                                                  message: "Scroll to Bottom",
                                                  child: Material(
                                                    elevation: 4,
                                                    shape: const CircleBorder(),
                                                    color: Colors.blue.shade700,
                                                    child: InkWell(
                                                      customBorder: const CircleBorder(),
                                                      onTap: () {
                                                        if (_scrollController.hasClients) {
                                                          _scrollController.animateTo(_scrollController.position.maxScrollExtent, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
                                                        }
                                                      },
                                                      child: const Padding(
                                                        padding: EdgeInsets.all(8.0),
                                                        child: Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white, size: 20),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                  ),
                ),
                _buildFooter(_displayData),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSidebar() {
    return Container(
      width: 200,
      color: AppColors.of(context).cardBg,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: _datePickerSide("From", _from, (d) { setState(() => _from = d); _processData(); })),
              const SizedBox(width: 8),
              Expanded(child: _datePickerSide("To", _to, (d) { setState(() => _to = d); _processData(); })),
            ],
          ),
          const SizedBox(height: 20),
          _reportTypeRadio(PurchaseReportType.detailed, "Detailed"),
          _reportTypeRadio(PurchaseReportType.summary, "Summary"),
          _reportTypeRadio(PurchaseReportType.supplierWise, "Supplier Wise"),
          _reportTypeRadio(PurchaseReportType.categoryWise, "Category Wise"),
          const Divider(height: 20),
          Material(
            color: Colors.transparent,
            child: CheckboxListTile(
              value: _hideDeletedEntries,
              onChanged: (v) {
                _hideDeletedEntries = v ?? false;
                _applyFilters();
              },
              title: const Text(
                "Hide Deleted Entries",
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
              ),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              dense: true,
              visualDensity: VisualDensity.compact,
            ),
          ),
          const Spacer(),
          Row(
            children: [
              Expanded(child: _sideActionBtn("Export", Icons.exit_to_app, onPressed: _exportExcel)),
              const SizedBox(width: 4),
              Expanded(child: _sideActionBtn("Print", Icons.print, onPressed: _printReport)),
              const SizedBox(width: 4),
              Expanded(child: _sideActionBtn("Audit", Icons.youtube_searched_for_rounded, onPressed: () {
                ServerDiscrepancyDialog.show(context, initialCategoryKey: 'purchase_entries');
              })),
            ],
          )
        ],
      ),
    );
  }

  Widget _datePickerSide(String label, DateTime date, Function(DateTime) onPick) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        InkWell(
          onTap: () async {
            final picked = await showAppDatePicker(context: context, initialDate: date, firstDate: DateTime(2000), lastDate: DateTime(2100));
            if (picked != null) {
              if (label == "From") {
                if (picked.isAfter(_to)) {
                  setState(() => _to = picked);
                }
              } else {
                if (picked.isBefore(_from)) {
                  setState(() => _from = picked);
                }
              }
              onPick(picked);
            }
          },
          child: Container(
            height: 25,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(border: Border.all(color: Colors.grey), color: Colors.white),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(DateFormat('dd/MM/yyyy').format(date), style: const TextStyle(fontSize: 10)),
                  ),
                ),
                const Icon(Icons.arrow_drop_down, size: 14),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _reportTypeRadio(PurchaseReportType type, String label) {
    return SizedBox(
      height: 30,
      child: RadioGroup<PurchaseReportType>(
        groupValue: _reportType,
        onChanged: (v) { if (v != null) { setState(() { _reportType = v; _selectedIndex = 0; }); _processData(); } },
        child: Row(
          children: [
            Radio<PurchaseReportType>(
              value: type,
              visualDensity: VisualDensity.compact,
            ),
            Expanded(
              child: Text(
                label,
                style: const TextStyle(fontSize: 11),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sideActionBtn(String label, IconData icon, {required VoidCallback onPressed}) {
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13),
            const SizedBox(width: 3),
            Text(label, style: const TextStyle(fontSize: 10)),
          ],
        ),
      ),
    );
  }

  void _printReport() async {
    if (_displayData.isEmpty) return;
    final pharma = Provider.of<PharmacyProvider>(context, listen: false);
    final columns = _getColumns().where((c) => c['key'] != 'actions').toList();
    
    final headers = columns.map((c) => c['title'] ?? "").toList();
    final data = _displayData.map((row) {
      return columns.map((col) {
        final val = row[col['key']];
        if (val == null) return "";
        if (val is double) return val.toStringAsFixed(2);
        return val.toString();
      }).toList();
    }).toList();

    final doc = await ReportPdfGenerator.buildReportPdf(
      title: "Purchase Report (${_reportType.name.toUpperCase()})",
      headers: headers,
      data: data,
      company: pharma.companyProfile,
      subtitle: "From: ${DateFormat('dd/MM/yyyy').format(_from)} To: ${DateFormat('dd/MM/yyyy').format(_to)}",
    );

    if (!mounted) return;
    PrinterService.showProfessionalPreview(
      context: context,
      doc: doc,
      title: "Purchase Report Preview",
    );
  }

  Widget _buildReportHeader() {
    String title = "Purchase Summary";
    if (_reportType == PurchaseReportType.detailed) title = "Detailed Purchase Report";
    if (_reportType == PurchaseReportType.supplierWise) title = "Supplier Wise Purchase Summary";
    if (_reportType == PurchaseReportType.categoryWise) title = "Product Wise Purchase Summary";

    return Container(
      width: double.infinity,
      color: const Color(0xFFD1D9E1),
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
      child: Row(
        children: [
          Expanded(
            child: Text(
              "$title From: ${DateFormat('dd/MM/yyyy').format(_from)} To: ${DateFormat('dd/MM/yyyy').format(_to)}",
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xFF2C3E50)),
            ),
          ),
          InkWell(
            onTap: () => ServerDiscrepancyDialog.show(context, initialCategoryKey: 'purchase_entries'),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.red.shade700,
                borderRadius: BorderRadius.circular(4),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.youtube_searched_for_rounded, size: 14, color: Colors.white),
                  SizedBox(width: 4),
                  Text('Cloud Audit', style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hdr(String title, String key, {String columnType = 'text'}) {
     return _Hdr(
       title: title, 
       width: _colWidths[key] ?? 100, 
       columnType: columnType,
       isSorted: _sortColumnKey == key,
       isAscending: _isAscending,
       onSortTap: () => _onColumnHeaderTap(key),
       onQuickFilter: (c, v) => _applyQuickFilter(key, c, v),
       onAdvancedTap: (pos) => _openAdvancedFilter(key, title, pos),
       onResize: (v) => setState(() => _colWidths[key] = v.clamp(40, 500)),
       onHeightResize: (v) => setState(() => _headerHeight = v.clamp(40, 150)),
     );
  }

  String _calculateAggregation(String colKey, AggregationType type, List<Map<String, dynamic>> data) {
    if (type == AggregationType.none || data.isEmpty) return "";
    final activeRows = data.where((row) => !_isRowDeleted(row)).toList();
    if (type == AggregationType.count) return "${activeRows.length}";
    if (activeRows.isEmpty) return "";

    List<double> values = [];
    for (var row in activeRows) {
      final val = row[colKey];
      if (val is num) {
        values.add(val.toDouble());
      } else if (val is String) {
        final parsed = double.tryParse(val);
        if (parsed != null) values.add(parsed);
      }
    }

    if (values.isEmpty) return "";

    switch (type) {
      case AggregationType.sum:
        return values.fold(0.0, (s, v) => s + v).toStringAsFixed(2);
      case AggregationType.min:
        return values.reduce((a, b) => a < b ? a : b).toStringAsFixed(2);
      case AggregationType.max:
        return values.reduce((a, b) => a > b ? a : b).toStringAsFixed(2);
      case AggregationType.average:
        return (values.fold(0.0, (s, v) => s + v) / values.length).toStringAsFixed(2);
      default:
        return "";
    }
  }

  void _showAggregationMenu(Offset position, String colKey, List<Map<String, dynamic>> data) {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    final currentAgg = _columnAggregations[colKey] ?? AggregationType.none;
    final resultStr = _calculateAggregation(colKey, currentAgg, data);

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

  Widget _buildFooter(List<Map<String, dynamic>> data) {
    final columns = _getColumns();
    double totalSum = 0.0;
    for (var p in data) {
      if (_isRowDeleted(p)) continue;
      final t = p['total'];
      if (t is num) totalSum += t.toDouble();
    }

    return Container(
      height: 30,
      decoration: BoxDecoration(
        color: const Color(0xFFE8EAF6),
        border: Border(top: BorderSide(color: Colors.grey.shade400, width: 1)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        child: Row(
          children: [
            const SizedBox(width: 40),
            ...columns.map((col) {
              final key = col['key'] as String;
              final colW = _colWidths[key] ?? 100.0;
              final selectedAgg = _columnAggregations[key];

              String valStr = '';
              if (selectedAgg != null && selectedAgg != AggregationType.none) {
                valStr = _calculateAggregation(key, selectedAgg, data);
              } else if (key == 'date' || (key == 'supplier' && _reportType == PurchaseReportType.supplierWise) || (key == 'name' && _reportType == PurchaseReportType.categoryWise)) {
                valStr = 'TOTAL';
              } else if (key == 'total') {
                valStr = '₹${totalSum.toStringAsFixed(2)}';
              }

              return GestureDetector(
                onTapDown: (details) => _showAggregationMenu(details.globalPosition, key, data),
                onSecondaryTapDown: (details) => _showAggregationMenu(details.globalPosition, key, data),
                child: ERPTooltip(
                  message: valStr,
                  child: Container(
                    width: colW,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    alignment: col['type'] == 'numeric' ? Alignment.centerRight : Alignment.centerLeft,
                    decoration: BoxDecoration(
                      border: Border(right: BorderSide(color: Colors.grey.shade300, width: 0.5)),
                    ),
                    child: Text(
                      valStr,
                      style: const TextStyle(color: Colors.blue, fontSize: 10, fontWeight: FontWeight.bold),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  void _handleDelete(
    String entryNo,
    DateTime date, {
    bool isDeleted = false,
    String? expectedUpdatedAt,
    String productNameHint = '',
  }) async {
    if (isDeleted || entryNo.isEmpty) return;
    if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
    if (!mounted) return;

    final provider = Provider.of<PharmacyProvider>(context, listen: false);
    final displayNo = formatSaleDisplayNo(entryNo);

    final hasPerm = await PharmacyConvergenceHelper.verifyDeletePermission(
      context,
      provider,
      entryDate: date,
      fromAnalysisOrReport: true,
      entryLabel: 'Purchase #$displayNo',
    );
    if (!hasPerm || !mounted) return;

    final bool? confirm = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text("Delete Purchase"),
        content: Text(
          "Are you sure you want to delete Purchase #$displayNo?\nOriginal totals & items will remain visible as DELETED ENTRY and stock will be reverted.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text("CANCEL")),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            child: const Text("DELETE"),
          ),
        ],
      ),
    );

    if (confirm == true && mounted) {
      try {
        await PharmacyConvergenceHelper.voidDocumentOnlineFirst(
          context,
          provider,
          table: 'purchase_entries',
          entryNo: entryNo,
          expectedUpdatedAt: expectedUpdatedAt,
          productNameHint: productNameHint,
        );
        ReportCacheService.instance.invalidate();
        _search();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text("Purchase #$displayNo marked as DELETED ENTRY and stock reverted."),
              backgroundColor: Colors.green.shade700,
            ),
          );
        }
      } on BlockingEntriesException catch (blk) {
        if (mounted) {
          await PharmacyConvergenceHelper.showBlockingEntriesDialog(context, blk);
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text("Error deleting Purchase #$displayNo: $e"), backgroundColor: Colors.red),
          );
        }
      }
    }
  }
}

class _Hdr extends StatefulWidget {
  final String title;
  final double width;
  final String columnType;
  final bool isSorted;
  final bool isAscending;
  final VoidCallback? onSortTap;
  final Function(String condition, String value) onQuickFilter;
  final Function(Offset position)? onAdvancedTap;
  final Function(double) onResize;
  final Function(double) onHeightResize;

  const _Hdr({
    required this.title,
    required this.width,
    this.columnType = 'text',
    this.isSorted = false,
    this.isAscending = true,
    this.onSortTap,
    required this.onQuickFilter,
    this.onAdvancedTap,
    required this.onResize,
    required this.onHeightResize,
  });

  @override
  State<_Hdr> createState() => _HdrState();
}

class _HdrState extends State<_Hdr> {
  String _quickCondition = 'Contains';
  final TextEditingController _quickCtrl = TextEditingController();
  bool _isHovered = false;

  @override
  void initState() {
    super.initState();
    _quickCondition = widget.columnType == 'text' ? 'Contains' : 'Equals';
  }

  @override
  void dispose() {
    _quickCtrl.dispose();
    super.dispose();
  }

  String _getConditionSymbol() {
    switch (_quickCondition) {
      case 'Equals': return '=';
      case 'Does Not Equal': return '≠';
      case 'Contains': return 'inc';
      case 'Does Not Contain': return '!inc';
      case 'Begins With': return 'A..';
      case 'Ends With': return '..Z';
      default: return '=';
    }
  }

  void _showQuickConditionMenu(TapDownDetails details) async {
    final items = ['Equals', 'Does Not Equal', 'Contains', 'Does Not Contain', 'Begins With', 'Ends With'];
    final result = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(details.globalPosition.dx, details.globalPosition.dy + 10, details.globalPosition.dx, 0),
      items: items.map((e) => PopupMenuItem(value: e, height: 30, child: Text(e, style: const TextStyle(fontSize: 12)))).toList(),
    );
    if (result != null) {
      setState(() => _quickCondition = result);
      if (_quickCtrl.text.isNotEmpty) widget.onQuickFilter(_quickCondition, _quickCtrl.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    bool showFilter = _isHovered || _quickCtrl.text.isNotEmpty;
    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: Container(
        width: widget.width,
        decoration: BoxDecoration(
          border: Border(
            right: BorderSide(color: Colors.grey.shade300, width: 1),
            bottom: BorderSide(color: Colors.grey.shade400, width: 1),
          ),
        ),
        child: Stack(
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: widget.onSortTap,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 6, top: 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  widget.title,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: widget.isSorted ? Colors.blue.shade900 : Colors.grey.shade800,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (widget.isSorted) ...[
                                const SizedBox(width: 2),
                                Icon(
                                  widget.isAscending ? Icons.arrow_upward : Icons.arrow_downward,
                                  size: 11,
                                  color: Colors.blue.shade900,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    Opacity(
                      opacity: showFilter ? 1.0 : 0.0,
                      child: GestureDetector(
                        onTapDown: (details) => widget.onAdvancedTap?.call(details.globalPosition),
                        child: Padding(padding: const EdgeInsets.only(right: 4), child: Icon(Icons.filter_alt_outlined, size: 14, color: Colors.blueGrey.shade600)),
                      ),
                    ),
                  ],
                ),
                Container(
                  height: 20,
                  margin: const EdgeInsets.fromLTRB(2, 2, 2, 4),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border.all(color: Colors.grey.shade300),
                    borderRadius: BorderRadius.circular(2),
                  ),
                  child: Row(
                    children: [
                      GestureDetector(onTapDown: _showQuickConditionMenu, child: Container(padding: const EdgeInsets.symmetric(horizontal: 4), color: Colors.grey.shade100, child: Text(_getConditionSymbol(), style: const TextStyle(fontSize: 9, color: Colors.green, fontWeight: FontWeight.bold)))),
                      Expanded(child: TextField(controller: _quickCtrl, style: const TextStyle(fontSize: 10), decoration: const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 6), border: InputBorder.none), onChanged: (v) { widget.onQuickFilter(_quickCondition, v); setState(() {}); })),
                    ],
                  ),
                ),
              ],
            ),
            Positioned(
              right: 0, top: 0, bottom: 0,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeLeftRight,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragUpdate: (details) => widget.onResize(widget.width + details.delta.dx),
                  child: Container(width: 4),
                ),
              ),
            ),
            Positioned(
              left: 0, right: 0, bottom: 0,
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeUpDown,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragUpdate: (details) {
                     final rb = context.findRenderObject() as RenderBox;
                     widget.onHeightResize(rb.size.height + details.delta.dy);
                  },
                  child: Container(height: 4),
                ),
              ),
            )
          ],
        ),
      ),
    );
  }
}

class _Cell extends StatelessWidget {
  final String text;
  final double width;
  final Color? color;
  final FontWeight? fontWeight;
  final TextAlign align;
  final bool isDeleted;
  const _Cell(this.text, {required this.width, this.fontWeight, this.align = TextAlign.left, this.isDeleted = false}) : color = null;
  @override Widget build(BuildContext context) => ERPTooltip(
    message: text,
    child: Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      alignment: align == TextAlign.left ? Alignment.centerLeft : (align == TextAlign.center ? Alignment.center : Alignment.centerRight),
      decoration: const BoxDecoration(border: Border(right: BorderSide(color: Colors.grey, width: 0.5))),
      child: Text(
        text,
        style: DeletedEntryStyle.textStyle(
          isDeleted: isDeleted,
          fontSize: 10,
          fontWeight: isDeleted ? FontWeight.bold : (fontWeight ?? FontWeight.normal),
          color: color,
        ),
        overflow: TextOverflow.ellipsis,
      ),
    ),
  );
}

class _AdvancedFilterPopup extends StatefulWidget {
  final String columnName;
  final List<String> uniqueValues;
  final Map<String, dynamic>? initialFilter;
  const _AdvancedFilterPopup({required this.columnName, required this.uniqueValues, this.initialFilter});
  @override State<_AdvancedFilterPopup> createState() => _AdvancedFilterPopupState();
}

class _AdvancedFilterPopupState extends State<_AdvancedFilterPopup> {
  final TextEditingController _searchCtrl = TextEditingController();
  List<String> _filteredValues = [];
  Set<String> _selectedValues = {};

  @override
  void initState() {
    super.initState();
    _filteredValues = List.from(widget.uniqueValues);
    if (widget.initialFilter != null && widget.initialFilter!['selected'] != null) {
      _selectedValues = Set<String>.from(widget.initialFilter!['selected']);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 250, height: 350,
      decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Colors.grey.shade400), borderRadius: BorderRadius.circular(4)),
      child: Column(
        children: [
          Container(padding: const EdgeInsets.all(8), color: Colors.blueGrey.shade50, child: Row(children: [Text(widget.columnName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12))])),
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: TextField(
              controller: _searchCtrl,
              decoration: const InputDecoration(hintText: "Search values...", prefixIcon: Icon(Icons.search, size: 16), isDense: true, border: OutlineInputBorder()),
              onChanged: (v) => setState(() => _filteredValues = widget.uniqueValues.where((e) => e.toLowerCase().contains(v.toLowerCase())).toList()),
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: _filteredValues.length,
              itemBuilder: (ctx, i) => CheckboxListTile(
                title: Text(_filteredValues[i], style: const TextStyle(fontSize: 11)),
                value: _selectedValues.contains(_filteredValues[i]),
                onChanged: (v) => setState(() => v! ? _selectedValues.add(_filteredValues[i]) : _selectedValues.remove(_filteredValues[i])),
                dense: true, visualDensity: VisualDensity.compact,
              ),
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: Row(
              children: [
                TextButton(onPressed: () => Navigator.pop(context, {'condition': 'Clear'}), child: const Text("Clear")),
                const Spacer(),
                ElevatedButton(onPressed: () => Navigator.pop(context, {'condition': 'Values', 'selected': _selectedValues.toList()}), child: const Text("Apply")),
              ],
            ),
          )
        ],
      ),
    );
  }
}
