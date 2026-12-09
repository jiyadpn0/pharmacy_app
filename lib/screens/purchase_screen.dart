import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';
import 'package:file_picker/file_picker.dart';
import 'dart:async';
import '../database/db_helper.dart';
import '../providers/pharmacy_provider.dart';
import '../providers/pharmacy_convergence_helper.dart';
import '../providers/app_provider.dart';
import '../services/supabase_sync_service.dart';
import '../services/delta_sync_service.dart';
import '../services/server_config_service.dart';
import '../services/app_notification_service.dart';
import '../services/pure_cloud_service.dart';
import '../services/blocking_dependency_service.dart';
import '../services/product_history_cache.dart';
import '../widgets/deleted_entry_style.dart';
import '../widgets/stock_start_banner.dart';
import '../providers/mdi_controller.dart';
import '../utils/app_dialogs.dart';
import '../widgets/import_widgets.dart';
import '../widgets/dynamic_excel_mapping_dialog.dart';
import '../widgets/pdf_visual_mapper_dialog.dart';
import '../widgets/purchase_rule_config_dialog.dart';
import '../widgets/fluent_nav_button.dart';
import '../utils/invoice_pdf_generator.dart';
import '../utils/printer_service.dart';
import '../utils/tax_calculator.dart';
import '../widgets/erp_tooltip.dart';

import '../utils/app_formatters.dart';
import '../utils/app_validators.dart';
import '../utils/app_logger.dart';
import '../utils/theme_constants.dart';
import '../utils/search_debouncer.dart';
import '../utils/unsaved_handler.dart';
import '../widgets/purchase/purchase_header.dart';
import '../widgets/purchase/purchase_footer.dart';
import '../windows/window_spawner.dart';
import '../services/sync_event_bus.dart';
import '../services/catalog_search_service.dart';
import 'master/product_registration_screen.dart';
import '../widgets/erp_grid_text_field.dart';
import '../widgets/sync_health_badge.dart';

class VisualWord {
  final String text;
  final Rect bounds;
  VisualWord({required this.text, required this.bounds});
}

class DiscountColorInfo {
  final Color bgColor;
  final Color textColor;
  const DiscountColorInfo({required this.bgColor, required this.textColor});
}

class ExpiryStyle {
  final Color bgColor;
  final Color textColor;
  const ExpiryStyle(this.bgColor, this.textColor);
}

String normalizeExpiry(String input) {
  String trimmed = input.trim();
  if (trimmed.isEmpty || trimmed == "--/--") return "--/--";

  // Handle numeric Excel timestamps (e.g. 45541 or 45541.5)
  final doubleVal = double.tryParse(trimmed);
  if (doubleVal != null && doubleVal > 1000 && doubleVal < 100000) {
    int days = doubleVal.floor();
    DateTime dt = DateTime(1899, 12, 30).add(Duration(days: days));
    String mStr = dt.month.toString().padLeft(2, '0');
    String yStr = (dt.year % 100).toString().padLeft(2, '0');
    return "$mStr/$yStr";
  }

  // 1. Handle ISO or full year date strings (e.g. 2027-05-31 or 31/05/2027)
  if (trimmed.contains('-') || trimmed.length >= 8) {
    try {
      DateTime? dt = DateTime.tryParse(trimmed);
      if (dt == null && trimmed.contains('/')) {
        final pts = trimmed.split('/');
        if (pts.length == 3) {
          int d = int.parse(pts[0]);
          int m = int.parse(pts[1]);
          int y = int.parse(pts[2]);
          if (y < 100) y += 2000;
          dt = DateTime(y, m, d);
        }
      }
      if (dt != null) {
        String mStr = dt.month.toString().padLeft(2, '0');
        String yStr = (dt.year % 100).toString().padLeft(2, '0');
        return "$mStr/$yStr";
      }
    } catch (_) {}
  }

  // 2. Standard MM/YY or MM/YYYY parsing
  String clean = trimmed.replaceAll(RegExp(r'[-.\s]+'), '/');
  final parts = clean.split('/').where((s) => s.isNotEmpty).toList();

  if (parts.length == 2) {
    int? p1 = int.tryParse(parts[0]);
    int? p2 = int.tryParse(parts[1]);

    if (p1 != null && p2 != null) {
      int month = p1;
      int year = p2;

      // Handle YY/MM format
      if (p1 > 12 && p2 <= 12) {
        year = p1;
        month = p2;
      }

      if (year >= 2000) year = year % 100;

      if (month >= 1 && month <= 12 && year >= 0 && year <= 99) {
        String mStr = month.toString().padLeft(2, '0');
        String yStr = year.toString().padLeft(2, '0');
        return "$mStr/$yStr";
      }
    }
  }

  return trimmed;
}

DiscountColorInfo _getDiscountColorInfo(double discVal) {
  if (discVal <= 1.1) {
    return const DiscountColorInfo(
      bgColor: Color(0xFFE53935), // Red
      textColor: Colors.white,
    );
  } else if (discVal <= 3.1) {
    return const DiscountColorInfo(
      bgColor: Color(0xFFFB8C00), // Orange
      textColor: Colors.black,
    );
  } else if (discVal <= 4.1) {
    return const DiscountColorInfo(
      bgColor: Color(0xFFFFD54F), // Yellow
      textColor: Colors.black,
    );
  } else if (discVal <= 5.1) {
    return const DiscountColorInfo(
      bgColor: Color(0xFF81C784), // Light Green
      textColor: Colors.black,
    );
  } else {
    return const DiscountColorInfo(
      bgColor: Color(0xFF2E7D32), // Dark Green
      textColor: Colors.white,
    );
  }
}

class PurchaseItemData {
  static int _idCounter = 0;
  final String uuid;
  String productId = "";
  String productName = "";
  String lastPulledName = "";
  String batch = "";
  String rack = "";
  String hsncode = "";
  String expiry = "--/--";
  int packin = 1;
  int qty = 0;
  int fQty = 0;
  int originalIndex = -1; // Index in original loaded entry (-1 indicates newly added row)

  // NEW TRACKING VARIABLES
  bool isConsumed = false;
  int consumedLooseUnits = 0;
  int minStripsRequired = 0;

  double mrp = 0.0;
  double pRate = 0.0;
  double? masterMrp; // Last stored MRP in Product Master
  double? masterPRate; // Last stored Purchase Rate in Product Master
  int? masterPack; // Default pack size from Product Master
  double? prevPRate; // Previous Purchase Rate from actual purchase invoice history
  double? prevMrp; // Previous MRP from actual purchase invoice history
  int? prevPack; // Previous Pack Size from actual purchase invoice history
  bool hasPrevPurchase = false; // True if this product was purchased at least once before
  double gross = 0.0;
  double discPercent = 0.0;
  double discAmt = 0.0;
  double net = 0.0;
  double gstPercent = 0.0;
  double? masterGstPercent; // Stores default GST rate from Product Master
  bool updateMasterGst = false; // Option B: Toggle to update Product Master GST
  double gstAmt = 0.0;
  double cgstAmt = 0.0;
  double sgstAmt = 0.0;
  double igstAmt = 0.0;
  double total = 0.0;
  double sDiscPercent = 0.0;
  double sDiscAmt = 0.0;
  double sRate = 0.0;
  double lCost = 0.0;

  double get effectivePRate {
    int totalUnits = qty + fQty;
    if (totalUnits <= 0) return pRate;
    return (pRate * qty) / totalUnits;
  }

  double get profitPctNoDisc {
    if (mrp <= 0) return 0.0;
    double effRate = lCost > 0 ? lCost : effectivePRate;
    return ((mrp - effRate) / mrp) * 100.0;
  }

  bool get isLowMargin {
    if (mrp <= 0) return false;
    return profitPctNoDisc < 23.7;
  }

  bool get isNegativeMargin {
    if (mrp <= 0) return false;
    double effectiveCost = lCost > 0 ? lCost : effectivePRate;
    if (effectiveCost <= 0) return false;
    return effectiveCost >= mrp;
  }

  bool get hasMrpChanged {
    if (masterMrp == null || masterMrp! <= 0 || mrp <= 0) return false;
    return (mrp - masterMrp!).abs() > 0.01;
  }

  bool get isMrpIncreased => masterMrp != null && mrp > masterMrp! + 0.01;
  bool get isMrpDecreased => masterMrp != null && mrp < masterMrp! - 0.01;

  bool get hasPRateChanged {
    if (masterPRate == null || masterPRate! <= 0 || pRate <= 0) return false;
    return (pRate - masterPRate!).abs() > 0.01;
  }

  bool get isPRateIncreased => masterPRate != null && pRate > masterPRate! + 0.01;
  bool get isPRateDecreased => masterPRate != null && pRate < masterPRate! - 0.01;

  bool get hasGstMismatch {
    if (masterGstPercent == null || productId.isEmpty) return false;
    return (gstPercent - masterGstPercent!).abs() > 0.01;
  }

  bool get hasPackAnomaly {
    if (masterMrp == null || masterMrp! <= 0 || mrp <= 0) return false;
    bool isMrpSpike = mrp >= masterMrp! * 1.38;
    if (!isMrpSpike) return false;
    if (masterPack != null && masterPack! > 0) {
      return (packin - masterPack!).abs() <= 4;
    }
    return false;
  }

  final Map<int, TextEditingController> controllers = {};
  final Map<int, FocusNode> focusNodes = {};

  final ValueNotifier<int> notifier = ValueNotifier(0);
  void notify() => notifier.value++;

  PurchaseItemData({String? uuid}) : uuid = uuid ?? "item_${DateTime.now().microsecondsSinceEpoch}_${_idCounter++}";

  void dispose() {
    for (var c in controllers.values) {
      c.dispose();
    }
    for (var f in focusNodes.values) {
      f.dispose();
    }
    notifier.dispose();
  }

  PurchaseItemData clone() {
    return PurchaseItemData(uuid: uuid)
      ..productId = productId
      ..productName = productName
      ..lastPulledName = lastPulledName
      ..batch = batch
      ..rack = rack
      ..hsncode = hsncode
      ..expiry = expiry
      ..packin = packin
      ..qty = qty
      ..fQty = fQty
      ..mrp = mrp
      ..pRate = pRate
      ..gross = gross
      ..discPercent = discPercent
      ..discAmt = discAmt
      ..net = net
      ..gstPercent = gstPercent
      ..gstAmt = gstAmt
      ..cgstAmt = cgstAmt
      ..sgstAmt = sgstAmt
      ..total = total
      ..sDiscPercent = sDiscPercent
      ..sDiscAmt = sDiscAmt
      ..sRate = sRate
      ..lCost = lCost
      ..originalIndex = originalIndex;
  }

  void recalculate({
    required bool isGstMode,
    bool isInterstate = false,
    bool isDiscAmtFocused = false,
    bool isGstAmtFocused = false,
    bool isSDiscAmtFocused = false,
  }) {
    // Every money figure on the line is held to whole paise so the footer adds up exactly.
    gross = double.parse((pRate * qty).toStringAsFixed(2));

    // 1. Discount Sync
    if (isDiscAmtFocused) {
      if (gross > 0) {
        discPercent = double.parse(((discAmt / gross) * 100.0).toStringAsFixed(2));
      }
    } else {
      if (discPercent < 0) discPercent = 0.0;
      if (discPercent > 100) discPercent = 100.0;
      discAmt = double.parse((gross * (discPercent / 100.0)).toStringAsFixed(2));
    }

    net = double.parse((gross - discAmt).toStringAsFixed(2));
    if (net < 0) net = 0.0;

    // 2. GST Sync
    if (isGstMode) {
      if (isGstAmtFocused) {
        if (net > 0) {
          gstPercent = TaxCalculator.roundGstPercent(double.parse(((gstAmt / net) * 100.0).toStringAsFixed(2)));
        }
      } else {
        gstPercent = TaxCalculator.roundGstPercent(gstPercent);
        gstAmt = double.parse((net * (gstPercent / 100.0)).toStringAsFixed(2));
      }
      if (isInterstate) {
        igstAmt = gstAmt;
        cgstAmt = 0.0;
        sgstAmt = 0.0;
      } else {
        // split in whole paise: CGST + SGST always equals the GST amount
        final gstPaise = (gstAmt * 100).round();
        cgstAmt = (gstPaise ~/ 2) / 100.0;
        sgstAmt = (gstPaise - (gstPaise ~/ 2)) / 100.0;
        igstAmt = 0.0;
      }
      total = double.parse((net + gstAmt).toStringAsFixed(2));
    } else {
      gstPercent = 0.0;
      gstAmt = 0.0;
      cgstAmt = 0.0;
      sgstAmt = 0.0;
      igstAmt = 0.0;
      total = double.parse(net.toStringAsFixed(2));
    }

    // 3. Scheme Discount Sync (calculated from Net)
    if (isSDiscAmtFocused) {
      if (net > 0) {
        sDiscPercent = double.parse(((sDiscAmt / net) * 100.0).toStringAsFixed(2));
      }
    } else {
      if (sDiscPercent < 0) sDiscPercent = 0.0;
      if (sDiscPercent > 100) sDiscPercent = 100.0;
      sDiscAmt = double.parse((net * (sDiscPercent / 100.0)).toStringAsFixed(2));
    }

    if (packin <= 0) packin = 1;

    // 4. Landing Cost calculation (Protected against division by zero)
    lCost = double.parse(TaxCalculator.calculateLandedCostPerPack(
      purchaseRate: pRate,
      qty: qty,
      fQty: fQty,
      discPercent: discPercent,
      gstPercent: gstPercent,
    ).toStringAsFixed(2));

    if (sDiscPercent > 0) {
      sRate = double.parse((mrp - (mrp * (sDiscPercent / 100.0))).toStringAsFixed(2));
    } else {
      sRate = mrp;
    }
  }

  String getColValue(int col) {
    switch (col) {
      case 1: return productName;
      case 2: return batch;
      case 3: return rack;
      case 4: return hsncode;
      case 5: return expiry;
      case 6: return packin > 0 ? packin.toString() : "1";
      case 7: return qty > 0 ? qty.toString() : "";
      case 8: return fQty > 0 ? fQty.toString() : "0";
      case 9: return mrp > 0 ? mrp.toStringAsFixed(2) : "";
      case 10: return pRate > 0 ? pRate.toStringAsFixed(2) : "";
      case 12: return discPercent > 0 ? (discPercent % 1 == 0 ? discPercent.toInt().toString() : discPercent.toStringAsFixed(1)) : "";
      case 13: return discAmt > 0 ? discAmt.toStringAsFixed(2) : "";
      case 15: {
        double g = TaxCalculator.roundGstPercent(gstPercent);
        return g > 0 ? (g % 1 == 0 ? g.toInt().toString() : g.toStringAsFixed(1)) : "12";
      }
      case 18: return (sDiscPercent % 1 == 0 ? sDiscPercent.toInt().toString() : sDiscPercent.toStringAsFixed(1));
      case 19: return sDiscAmt.toStringAsFixed(2);
      default: return "";
    }
  }

  void syncControllers() {
    for (int col in [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 13, 15, 18, 19]) {
      String val = getColValue(col);
      if (controllers.containsKey(col)) {
        controllers[col]!.text = val;
      } else {
        if (col == 5) {
          controllers[col] = ExpiryTextEditingController(text: val);
        } else {
          controllers[col] = TextEditingController(text: val);
        }
      }
    }
  }

  Map<String, dynamic> toJson() {
    return {
      'uuid': uuid,
      'productId': productId,
      'productName': productName,
      'lastPulledName': lastPulledName,
      'batch': batch,
      'rack': rack,
      'hsncode': hsncode,
      'expiry': expiry,
      'packin': packin,
      'qty': qty,
      'fQty': fQty,
      'isConsumed': isConsumed,
      'consumedLooseUnits': consumedLooseUnits,
      'minStripsRequired': minStripsRequired,
      'mrp': mrp,
      'pRate': pRate,
      'gross': gross,
      'discPercent': discPercent,
      'discAmt': discAmt,
      'net': net,
      'gstPercent': gstPercent,
      'gstAmt': gstAmt,
      'cgstAmt': cgstAmt,
      'sgstAmt': sgstAmt,
      'total': total,
      'sDiscPercent': sDiscPercent,
      'sDiscAmt': sDiscAmt,
      'sRate': sRate,
      'lCost': lCost,
    };
  }

  factory PurchaseItemData.fromJson(Map<String, dynamic> json) {
    final item = PurchaseItemData(uuid: json['uuid'] as String?);
    item.productId = json['productId']?.toString() ?? "";
    item.productName = json['productName']?.toString() ?? "";
    item.lastPulledName = json['lastPulledName']?.toString() ?? "";
    item.batch = json['batch']?.toString() ?? "";
    item.rack = json['rack']?.toString() ?? "";
    item.hsncode = json['hsncode']?.toString() ?? "";
    item.expiry = normalizeExpiry(json['expiry']?.toString() ?? "--/--");
    item.packin = (json['packin'] as num?)?.toInt() ?? 1;
    item.qty = (json['qty'] as num?)?.toInt() ?? 0;
    item.fQty = (json['fQty'] as num?)?.toInt() ?? 0;
    item.isConsumed = json['isConsumed'] as bool? ?? false;
    item.consumedLooseUnits = (json['consumedLooseUnits'] as num?)?.toInt() ?? 0;
    item.minStripsRequired = (json['minStripsRequired'] as num?)?.toInt() ?? 0;
    item.mrp = (json['mrp'] as num?)?.toDouble() ?? 0.0;
    item.pRate = (json['pRate'] as num?)?.toDouble() ?? 0.0;
    item.gross = (json['gross'] as num?)?.toDouble() ?? 0.0;
    item.discPercent = (json['discPercent'] as num?)?.toDouble() ?? 0.0;
    item.discAmt = (json['discAmt'] as num?)?.toDouble() ?? 0.0;
    item.net = (json['net'] as num?)?.toDouble() ?? 0.0;
    item.gstPercent = (json['gstPercent'] as num?)?.toDouble() ?? 0.0;
    item.gstAmt = (json['gstAmt'] as num?)?.toDouble() ?? 0.0;
    item.cgstAmt = (json['cgstAmt'] as num?)?.toDouble() ?? 0.0;
    item.sgstAmt = (json['sgstAmt'] as num?)?.toDouble() ?? 0.0;
    item.total = (json['total'] as num?)?.toDouble() ?? 0.0;
    item.sDiscPercent = (json['sDiscPercent'] as num?)?.toDouble() ?? 0.0;
    item.sDiscAmt = (json['sDiscAmt'] as num?)?.toDouble() ?? 0.0;
    item.sRate = (json['sRate'] as num?)?.toDouble() ?? 0.0;
    item.lCost = (json['lCost'] as num?)?.toDouble() ?? 0.0;
    return item;
  }
}

class LocalPurchaseScreen extends StatefulWidget {
  final String? initialInvoiceNo;
  final String? initialImportFilePath;
  final String? initialSupplierName;
  final String? initialSupplierInvNo;
  final String? initialInvDate;
  final String? highlightProduct;
  final bool isDialog;

  const LocalPurchaseScreen({
    super.key,
    this.initialInvoiceNo,
    this.initialImportFilePath,
    this.initialSupplierName,
    this.initialSupplierInvNo,
    this.initialInvDate,
    this.highlightProduct,
    this.isDialog = false,
  });

  @override
  State<LocalPurchaseScreen> createState() => _LocalPurchaseScreenState();
}

class _LocalPurchaseScreenState extends State<LocalPurchaseScreen> implements UnsavedHandler {
  final Set<int> _highlightedRowIndices = {};
  final List<PurchaseItemData> _items = [];
  final List<List<PurchaseItemData>> _undoStack = [];

  void _markDirty() {
    if (_isLoading) return;
    if (!_isDirty) {
      if (mounted) {
        setState(() => _isDirty = true);
      }
    }
  }

  void _saveUndoState() {
    if (!mounted) return;
    _markDirty();
    _undoStack.add(_items.map((it) => it.clone()).toList());
    if (_undoStack.length > 5) _undoStack.removeAt(0);
  }

  void _performUndo() {
    if (_undoStack.isEmpty) return;
    List<PurchaseItemData> lastState = _undoStack.removeLast();
    setState(() {
      for (var it in _items) {
        it.dispose();
      }
      _items.clear();
      _errorCells.clear();
      _items.addAll(lastState);
      for (int i = 0; i < _items.length; i++) {
        _calculateItem(i);
      }
    });
  }

  String? _activeFormatName;
  String? _lastUploadedFilePath;
  /// The owner's answer to "should this imported bill change stock?" ('on' / 'off'); null = follow the rules.
  String? _importStockEffect;
  bool _askingImportStockEffect = false;
  DateTime _date = DateTime.now();
  DateTime _supInvDate = DateTime.now();
  DateTime _dueDate = DateTime.now().add(const Duration(days: 30));
  bool _isExistingEntry = false;
  bool _isDeleted = false;
  bool _isImported = false;
  bool _isDirty = false;
  bool _isAutoGeneratedSupInv = false;
  final Map<PurchaseItemData, Map<int, TextEditingController>> _gridCtrls = {};
  final Map<PurchaseItemData, Map<int, FocusNode>> _gridFocusNodes = {};
  PurchaseEntry? _originalLoadedEntry; // NEW: To capture pre-edit state
  String _loadedEntryUpdatedAt = "";
  String _entryTerminalId = "";
  List<PurchaseEntry> _recentPurchasesIncludingDeleted = [];
  bool _isLoading = false;
  bool _isNavigating = false; // Multi-tap and rapid navigation debounce lock
  bool _isSaving = false; // Multi-tap and rapid shortcut guard
  bool _isDeleting = false;
  bool _isProcessing = false;

  int _paymentMode = 1;
  int _gstMode = 1;

  final Map<int, Set<int>> _errorCells = {};
  final Set<String> _discountInteractedRows = {};

  final TextEditingController _entryNoCtrl = TextEditingController();
  final TextEditingController _supplierCtrl = TextEditingController();
  final TextEditingController _doneByCtrl = TextEditingController();
  final TextEditingController _supInvNoCtrl = TextEditingController();
  final TextEditingController _invTotalCtrl = TextEditingController();
  final TextEditingController _remarksCtrl = TextEditingController();
  final TextEditingController _poNoCtrl = TextEditingController();

  final FocusNode _supplierFocus = FocusNode();
  final FocusNode _doneByFocus = FocusNode();
  final FocusNode _supInvNoFocus = FocusNode();
  final FocusNode _invTotalFocus = FocusNode();
  final FocusNode _remarksFocus = FocusNode();
  final FocusNode _poNoFocus = FocusNode();

  final FocusNode _footerDiscPctFocus = FocusNode();
  final FocusNode _footerDiscAmtFocus = FocusNode();
  final FocusNode _otherChargePctFocus = FocusNode();
  final FocusNode _otherChargeAmtFocus = FocusNode();

  final TextEditingController _subTotalCtrl = TextEditingController(text: "0.00");
  final TextEditingController _footerDiscPctCtrl = TextEditingController(text: "0");
  final TextEditingController _footerDiscAmtCtrl = TextEditingController(text: "0.00");
  final TextEditingController _otherChargePctCtrl = TextEditingController(text: "0");
  final TextEditingController _otherChargeAmtCtrl = TextEditingController(text: "0.00");
  final TextEditingController _lessCrNoteCtrl = TextEditingController(text: "0.00");
  final TextEditingController _roundOffCtrl = TextEditingController(text: "0.00");
  final TextEditingController _grandTotalCtrl = TextEditingController(text: "0.00");

  final ScrollController _gridScrollCtrl = ScrollController();
  final ScrollController _verticalGridScrollCtrl = ScrollController();
  final ScrollController _dropdownScrollCtrl = ScrollController();

  final Map<int, double> _colWidths = {
    0: 30, 1: 220, 2: 90, 3: 40, 4: 70, 5: 50, 6: 35, 7: 55, 8: 55, 9: 65, 10: 65,
    11: 75, 12: 38, 13: 65, 14: 75, 15: 38, 16: 54, 17: 85, 18: 42, 19: 52, 20: 75, 21: 75, 22: 48,
  };

  bool _hasCustomColWidths = false;
  Timer? _saveColWidthsTimer;

  Future<void> _loadColumnWidths() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final String? jsonStr = prefs.getString('purchase_col_widths');
      if (jsonStr != null) {
        final Map<String, dynamic> decoded = jsonDecode(jsonStr);
        if (mounted) {
          setState(() {
            decoded.forEach((key, value) {
              int idx = int.parse(key);
              if (value is num) {
                _colWidths[idx] = value.toDouble();
              }
            });
            _hasCustomColWidths = true;
          });
        }
      }
    } catch (e) {
      debugPrint("Error loading purchase column widths: $e");
    }
  }

  void _onColumnResized(int colIndex, double delta) {
    setState(() {
      _hasCustomColWidths = true;
      double current = _colWidths[colIndex] ?? 50.0;
      double minW = colIndex == 0 ? 25.0 : 35.0;
      _colWidths[colIndex] = (current + delta).clamp(minW, 600.0);
    });
    _debouncedSaveColumnWidths();
  }

  void _debouncedSaveColumnWidths() {
    _saveColWidthsTimer?.cancel();
    _saveColWidthsTimer = Timer(const Duration(milliseconds: 300), () {
      _saveColumnWidths();
    });
  }

  /// Month/year from "MM/YY", "MM/YYYY" or "YYYY-MM[-DD]"; null when it cannot be read (no warning then).
  int? _expiryMonthKey(String raw) {
    final t = raw.trim();
    var m = RegExp(r'^(\d{4})-(\d{1,2})').firstMatch(t);
    if (m != null) return int.parse(m.group(1)!) * 100 + int.parse(m.group(2)!);
    m = RegExp(r'^(\d{1,2})[/-](\d{2}|\d{4})$').firstMatch(t);
    if (m != null) {
      final y = int.parse(m.group(2)!);
      return (y < 100 ? 2000 + y : y) * 100 + int.parse(m.group(1)!);
    }
    return null;
  }

  Future<String?> _findBatchExpiryClash(List<PurchaseItem> items) async {
    try {
      final db = await DbHelper.instance.database;
      for (final it in items) {
        final batch = it.batch.trim();
        final newKey = _expiryMonthKey(it.expiry);
        if (it.id.isEmpty || batch.isEmpty || newKey == null) continue;
        final rows = await db.rawQuery(
          'SELECT DISTINCT expiry_date FROM stock_batches WHERE product_id = ? AND LOWER(TRIM(batch_number)) = ? AND IFNULL(current_stock, 0) > 0',
          [it.id, batch.toLowerCase()],
        );
        for (final r in rows) {
          final oldRaw = r['expiry_date']?.toString() ?? '';
          final oldKey = _expiryMonthKey(oldRaw);
          if (oldKey != null && oldKey != newKey) {
            return "${it.productName} batch $batch is already in stock with expiry $oldRaw, but this bill says ${it.expiry}.\n\nOne batch number should have one expiry. Check the strip, or save anyway if this really is a different lot.";
          }
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _saveColumnWidths() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final Map<String, double> exportMap = {};
      _colWidths.forEach((k, v) => exportMap[k.toString()] = v);
      await prefs.setString('purchase_col_widths', jsonEncode(exportMap));
    } catch (e) {
      debugPrint("Error saving purchase column widths: $e");
    }
  }

  double _totalWidth = 0;

  final List<int> _navCols = [1, 2, 4, 5, 6, 7, 8, 9, 10, 12];

  final ValueNotifier<IntPair?> _focusNotifier = ValueNotifier(const IntPair(-1, 0));
  IntPair? _lastFocus;
  final FocusNode _rootFocus = FocusNode();

  final ValueNotifier<double> _grandTotalNotifier = ValueNotifier(0.0);
  final ValueNotifier<int> _summaryNotifier = ValueNotifier(0);
  final ValueNotifier<List<Product>> _searchList = ValueNotifier([]);
  final ValueNotifier<List<Product>> _batchList = ValueNotifier([]);
  final ValueNotifier<List<String>> _supplierSearchList = ValueNotifier([]);
  final ValueNotifier<List<String>> _doneBySearchList = ValueNotifier([]);
  final ValueNotifier<int> _searchIdx = ValueNotifier(0);
  final LayerLink _searchLayer = LayerLink();
  final LayerLink _batchLayer = LayerLink();
  final LayerLink _supplierLayer = LayerLink();
  final LayerLink _doneByLayer = LayerLink();

  Timer? _scrollTimer;
  final SearchDebouncer _searchDebouncer = SearchDebouncer(milliseconds: 150);
  final SearchDebouncer _historyDebouncer = SearchDebouncer(milliseconds: 250);
  final SearchDebouncer _footerDebouncer = SearchDebouncer(milliseconds: 100);

  // Headless Barcode Scanning state
  String _barcodeBuffer = "";
  DateTime _lastKeyPress = DateTime.now();
  final SearchDebouncer _barcodeDebouncer = SearchDebouncer(milliseconds: 80);
  bool _isSelectingBatch = false;
  bool _isDialogOpen = false;
  bool _isSelectingFromDropdown = false;
  bool _isResetting = false;
  List<Map<String, dynamic>> _productHistory = [];
  String _historyProductName = "";

  PurchaseItemData _nextItem = PurchaseItemData();

  int get _focusedRowIndex => _focusNotifier.value?.row ?? -1;
  int get _focusedColIndex => _focusNotifier.value?.col ?? 1;

  PurchaseItemData _getItemAt(int row) => (row < _items.length && row >= 0) ? _items[row] : _nextItem;


  String _lastYear = "";

  void _onProviderChange() {
    if (!mounted || _isDisposed) return;
    final p = Provider.of<PharmacyProvider>(context, listen: false);

    bool yearChanged = p.selectedFinancialYear != _lastYear;

    if (yearChanged) {
      _lastYear = p.selectedFinancialYear;
      if (!_isExistingEntry || (_originalLoadedEntry != null && _originalLoadedEntry!.financialYear != _lastYear)) {
        _resetPage();
        return;
      }
    }

    // Only re-check sequence if empty and NOT already holding a valid sequence number
    if (!_isExistingEntry && _items.isEmpty && !_isDirty && _entryNoCtrl.text.trim().isEmpty) {
      _checkAndRefreshEntryNo();
    }
  }

  bool _isCheckingEntryNo = false;

  Future<void> _checkAndRefreshEntryNo() async {
    if (_isCheckingEntryNo || _isExistingEntry || _items.isNotEmpty || _isDirty || _isDisposed || !mounted) return;
    _isCheckingEntryNo = true;
    try {
      final p = Provider.of<PharmacyProvider>(context, listen: false);
      final String currentText = _entryNoCtrl.text.trim();
      if (currentText.isEmpty) return;

      final bool currentTaken = await p.isEntryTaken('purchase_entries', currentText);
      final String freshNext = await p.getNextPurchaseEntryNo();

      if (!mounted || _isExistingEntry || _items.isNotEmpty || _isDirty || _isDisposed) return;

      int currentNum = p.parseSequenceNumber(currentText);
      int freshNum = p.parseSequenceNumber(freshNext);

      // Refresh if current entry was taken OR if server has a higher entry sequence
      if ((currentTaken || freshNum > currentNum) && freshNext.isNotEmpty && currentText != freshNext) {
        setState(() {
          p.releaseEntryNo(currentText);
          _entryNoCtrl.text = formatSaleDisplayNo(freshNext);
          p.reserveEntryNo(freshNext);
        });
      }
    } catch (_) {
    } finally {
      _isCheckingEntryNo = false;
    }
  }

  PharmacyProvider? _pharmacyProvider;
  Timer? _draftTimer;
  StreamSubscription<AppNotification>? _watchdogSub;
  StreamSubscription<dynamic>? _syncBusSub;

  @override
  void initState() {
    super.initState();
    DbHelper.setBillingActive(true);
    UnsavedChangesRegistry.register("PURCHASE ENTRY", this);
    _loadColumnWidths();
    _colWidths.forEach((k, v) => _totalWidth += v);
    _pharmacyProvider = Provider.of<PharmacyProvider>(context, listen: false);
    _lastYear = _pharmacyProvider!.selectedFinancialYear;
    _pharmacyProvider!.addListener(_onProviderChange);

    _isExistingEntry = widget.initialInvoiceNo != null;
    if (widget.initialInvoiceNo != null) {
      _entryNoCtrl.text = formatSaleDisplayNo(widget.initialInvoiceNo!);
    } else {
      _entryNoCtrl.text = formatSaleDisplayNo(_pharmacyProvider!.getNextPurchaseEntryNoSync());
      Future.microtask(() async {
        String next = await _pharmacyProvider!.getNextPurchaseEntryNo();
        if (mounted && !_isExistingEntry && next.isNotEmpty && _entryNoCtrl.text != formatSaleDisplayNo(next)) {
          setState(() => _entryNoCtrl.text = formatSaleDisplayNo(next));
        }
      });
    }

    _watchdogSub = AppNotificationService.instance.watchdogStream.listen((notif) {
      if (!mounted) return;
      final cat = notif.detectedCategory;
      if (cat == 'STOCK' || cat == 'CATALOG') {
        _pharmacyProvider?.refreshLiveStock();
      }
    });

    _syncBusSub = SyncEventBus.instance.stream.listen((event) {
      if (!mounted || _isDisposed) return;
      final String? table = event is TableChangedEvent ? event.tableName : (event is String ? event : null);
      if (table == 'purchase_entries' || table == 'purchase_items' || table == 'stock_batches' || table == 'voucher_sequences') {
        final p = Provider.of<PharmacyProvider>(context, listen: false);
        DbHelper.instance.database.then((db) {
          if (mounted && !_isDisposed) {
            p.loadRecentDocumentsFromDb(db).then((_) {
              if (mounted) setState(() {});
            });
          }
        });
        _refreshRecentPurchasesList();
        _checkAndRefreshEntryNo();
      }
    });

    _footerDiscPctCtrl.addListener(_calculateFooter);
    _footerDiscAmtCtrl.addListener(_calculateFooter);
    _otherChargePctCtrl.addListener(_calculateFooter);
    _otherChargeAmtCtrl.addListener(_calculateFooter);
    _lessCrNoteCtrl.addListener(_calculateFooter);

    if (widget.initialImportFilePath != null && widget.initialImportFilePath!.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _handleAutoImportFile(
          widget.initialImportFilePath!,
          widget.initialSupplierName,
          widget.initialSupplierInvNo ?? widget.initialInvoiceNo,
          widget.initialInvDate,
        );
      });
    }

    _draftTimer = Timer.periodic(const Duration(seconds: 30), (timer) {
      if (mounted) _triggerAutoSaveDraft();
    });

    if (!_isExistingEntry) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _checkAndPromptDraftRecovery();
      });
    }

    // SYNC HEADER FOCUS WITH NOTIFIER (For Mouse Clicks)
    _supplierFocus.addListener(() {
      if (_supplierFocus.hasFocus) {
        _focusNotifier.value = const IntPair(-1, 0);
        _supplierSearchList.value = [];
      } else {
        Future.delayed(const Duration(milliseconds: 150), () {
          if (!_isSelectingFromDropdown && mounted && !_supplierFocus.hasFocus) {
            _supplierSearchList.value = [];
          }
        });
      }
    });
    _doneByFocus.addListener(() {
      if (_doneByFocus.hasFocus) {
        _focusNotifier.value = const IntPair(-1, 1);
        _doneBySearchList.value = [];
      } else {
        Future.delayed(const Duration(milliseconds: 150), () {
          if (!_isSelectingFromDropdown && mounted && !_doneByFocus.hasFocus) {
            _doneBySearchList.value = [];
          }
        });
      }
    });
    _supInvNoFocus.addListener(() {
      if (_supInvNoFocus.hasFocus) {
        _focusNotifier.value = const IntPair(-1, 2);
        _closeAllDropdowns();
      } else {
        String cleaned = cleanInvoiceNo(_supInvNoCtrl.text);
        if (cleaned != _supInvNoCtrl.text) {
          _supInvNoCtrl.text = cleaned;
        }
      }
    });
    _invTotalFocus.addListener(() { if (_invTotalFocus.hasFocus) { _focusNotifier.value = const IntPair(-1, 3); _closeAllDropdowns(); } });
    _poNoFocus.addListener(() { if (_poNoFocus.hasFocus) { _focusNotifier.value = const IntPair(-1, 4); _closeAllDropdowns(); } });

    _focusNotifier.addListener(() {
      if (_lastFocus != null && _lastFocus!.row >= 0 && _lastFocus!.row < _items.length) {
        _getItemAt(_lastFocus!.row).notify();
      }
      if (_focusNotifier.value != null && _focusNotifier.value!.row >= 0 && _focusNotifier.value!.row < _items.length) {
        _getItemAt(_focusNotifier.value!.row).notify();
      }
      _lastFocus = _focusNotifier.value;
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.initialInvoiceNo != null) {
        _loadPurchaseData(widget.initialInvoiceNo!);
      } else {
        _moveFocus(-1, 0);
      }
      // Revalidate recent purchases against server in the background for zero-lag live accuracy
      if (ServerConfigService.instance.isConnected) {
        final p = _pharmacyProvider;
        if (p != null) {
          DbHelper.instance.database.then((db) {
            if (mounted && !_isDisposed) {
              p.loadRecentDocumentsFromDb(db);
            }
          });
        }
      }
      _refreshRecentPurchasesList();
    });
  }

  bool _isDisposed = false;

  @override
  void dispose() {
    _isDisposed = true;
    _syncBusSub?.cancel();
    _watchdogSub?.cancel();
    _saveColWidthsTimer?.cancel();
    DbHelper.setBillingActive(false);
    UnsavedChangesRegistry.unregister("PURCHASE ENTRY");
    _draftTimer?.cancel();
    _closeAllDropdowns();
    _searchList.dispose();
    _batchList.dispose();
    _supplierSearchList.dispose();
    _doneBySearchList.dispose();
    _searchIdx.dispose();
    _grandTotalNotifier.dispose();
    _summaryNotifier.dispose();
    _focusNotifier.dispose();
    _pharmacyProvider?.removeListener(_onProviderChange);
    try {
      SupabaseSyncService.instance.removeListener(_checkAndRefreshEntryNo);
    } catch (_) {}
    _scrollTimer?.cancel();
    _searchDebouncer.dispose();
    _historyDebouncer.dispose();
    _footerDebouncer.dispose();
    _barcodeDebouncer.dispose();
    _gridScrollCtrl.dispose();
    _verticalGridScrollCtrl.dispose();
    _dropdownScrollCtrl.dispose();
    _rootFocus.dispose();
    _entryNoCtrl.dispose();
    _subTotalCtrl.dispose();
    _footerDiscPctCtrl.dispose();
    _footerDiscAmtCtrl.dispose();
    _otherChargePctCtrl.dispose();
    _otherChargeAmtCtrl.dispose();
    _lessCrNoteCtrl.dispose();
    _roundOffCtrl.dispose();
    _grandTotalCtrl.dispose();
    _supplierFocus.dispose();
    _doneByFocus.dispose();
    _supInvNoFocus.dispose();
    _invTotalFocus.dispose();
    _remarksFocus.dispose();
    _poNoFocus.dispose();
    _footerDiscPctFocus.dispose();
    _footerDiscAmtFocus.dispose();
    _otherChargePctFocus.dispose();
    _otherChargeAmtFocus.dispose();
    for (var it in _items) {
      it.dispose();
    }
    _nextItem.dispose();
    super.dispose();
  }

  bool _hasValidItems() {
    if (_isExistingEntry) return _hasMeaningfulEdits();

    for (int i = 0; i < _items.length; i++) {
      final it = _items[i];
      final prodName = it.productName.trim().isNotEmpty
          ? it.productName.trim()
          : (it.controllers[1]?.text.trim() ?? "");
      final ctrlQty = int.tryParse(it.controllers[7]?.text.trim() ?? "") ?? 0;
      final ctrlFQty = int.tryParse(it.controllers[8]?.text.trim() ?? "") ?? 0;
      final totalQty = (it.qty > 0 ? it.qty : ctrlQty) + (it.fQty > 0 ? it.fQty : ctrlFQty);

      if (prodName.isNotEmpty && totalQty > 0) {
        return true;
      }
    }

    final nextName = _nextItem.productName.trim().isNotEmpty
        ? _nextItem.productName.trim()
        : (_nextItem.controllers[1]?.text.trim() ?? "");
    final nextCtrlQty = int.tryParse(_nextItem.controllers[7]?.text.trim() ?? "") ?? 0;
    final nextCtrlFQty = int.tryParse(_nextItem.controllers[8]?.text.trim() ?? "") ?? 0;
    final nextTotalQty = (_nextItem.qty > 0 ? _nextItem.qty : nextCtrlQty) + (_nextItem.fQty > 0 ? _nextItem.fQty : nextCtrlFQty);

    if (nextName.isNotEmpty && nextTotalQty > 0) {
      return true;
    }

    return false;
  }

  void _triggerAutoSaveDraft() async {
    if (_isExistingEntry || _pharmacyProvider == null) return;

    if (!_hasValidItems()) {
      await _pharmacyProvider!.clearPurchaseDraft();
      return;
    }

    final validItems = _items.where((it) {
      final pName = it.productName.trim().isNotEmpty ? it.productName.trim() : (it.controllers[1]?.text.trim() ?? "");
      final cQty = int.tryParse(it.controllers[7]?.text.trim() ?? "") ?? 0;
      final cFQty = int.tryParse(it.controllers[8]?.text.trim() ?? "") ?? 0;
      final tQty = (it.qty > 0 ? it.qty : cQty) + (it.fQty > 0 ? it.fQty : cFQty);
      return pName.isNotEmpty && tQty > 0;
    }).map((it) {
      final cQty = int.tryParse(it.controllers[7]?.text.trim() ?? "") ?? 0;
      final cFQty = int.tryParse(it.controllers[8]?.text.trim() ?? "") ?? 0;
      if (it.qty <= 0 && cQty > 0) it.qty = cQty;
      if (it.fQty <= 0 && cFQty > 0) it.fQty = cFQty;
      return it.toJson();
    }).toList();

    final nextName = _nextItem.productName.trim().isNotEmpty
        ? _nextItem.productName.trim()
        : (_nextItem.controllers[1]?.text.trim() ?? "");
    final nextCtrlQty = int.tryParse(_nextItem.controllers[7]?.text.trim() ?? "") ?? 0;
    final nextCtrlFQty = int.tryParse(_nextItem.controllers[8]?.text.trim() ?? "") ?? 0;
    final nextTotalQty = (_nextItem.qty > 0 ? _nextItem.qty : nextCtrlQty) + (_nextItem.fQty > 0 ? _nextItem.fQty : nextCtrlFQty);

    if (nextName.isNotEmpty && nextTotalQty > 0) {
      _nextItem.productName = nextName;
      if (_nextItem.qty <= 0 && nextCtrlQty > 0) _nextItem.qty = nextCtrlQty;
      if (_nextItem.fQty <= 0 && nextCtrlFQty > 0) _nextItem.fQty = nextCtrlFQty;
      validItems.add(_nextItem.toJson());
    }

    if (validItems.isEmpty) {
      await _pharmacyProvider!.clearPurchaseDraft();
      return;
    }

    final draftData = {
      'timestamp': DateTime.now().toIso8601String(),
      'supplier': _supplierCtrl.text,
      'supInvNo': _supInvNoCtrl.text,
      'supInvDate': _supInvDate.toIso8601String(),
      'entryNo': _entryNoCtrl.text,
      'entryDate': _date.toIso8601String(),
      'gstMode': _gstMode,
      'items': validItems,
    };

    try {
      await _pharmacyProvider!.savePurchaseDraft(draftData).timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  Future<void> _checkAndPromptDraftRecovery() async {
    if (_isExistingEntry || _pharmacyProvider == null) return;
    final draft = await _pharmacyProvider!.loadPurchaseDraft();
    if (draft == null || !mounted) return;

    final List rawItemsJson = draft['items'] as List? ?? [];
    final itemsJson = rawItemsJson.where((ij) {
      if (ij is! Map) return false;
      final String name = (ij['productName'] ?? ij['product_name'] ?? ij['name'] ?? '').toString().trim();
      final int q = (ij['qty'] as num?)?.toInt() ?? 0;
      final int fq = (ij['fQty'] as num?)?.toInt() ?? (ij['fqty'] as num?)?.toInt() ?? 0;
      return name.isNotEmpty && (q + fq) > 0;
    }).toList();

    if (itemsJson.isEmpty) {
      await _pharmacyProvider?.clearPurchaseDraft();
      return;
    }

    final String timeStr = draft['timestamp'] != null
        ? DateFormat('dd-MM-yyyy hh:mm a').format(DateTime.tryParse(draft['timestamp']) ?? DateTime.now())
        : 'Recent Session';

    final bool? shouldRestore = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF0F172A),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: Color(0xFF334155), width: 1),
        ),
        titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
        contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 0),
        actionsPadding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.amber.shade900.withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.history_toggle_off_rounded, color: Colors.amberAccent, size: 24),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "Unsaved Purchase Draft Found",
                    style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  SizedBox(height: 2),
                  Text(
                    "Review draft contents before restoring or discarding",
                    style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 11, fontWeight: FontWeight.normal),
                  ),
                ],
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 700,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Summary Info Card
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFF334155)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.business_rounded, color: Colors.amberAccent, size: 14),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  "Supplier: ${draft['supplier']?.toString().isNotEmpty == true ? draft['supplier'] : 'N/A'}",
                                  style: const TextStyle(color: Colors.amberAccent, fontSize: 12, fontWeight: FontWeight.bold),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              const Icon(Icons.receipt_long_rounded, color: Color(0xFFCBD5E1), size: 14),
                              const SizedBox(width: 6),
                              Text(
                                "Inv No: ${draft['supInvNo']?.toString().isNotEmpty == true ? draft['supInvNo'] : 'N/A'}",
                                style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 11),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          timeStr,
                          style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
                        ),
                        const SizedBox(height: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.blue.shade900.withValues(alpha: 0.5),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.blue.shade700),
                          ),
                          child: Text(
                            "${itemsJson.length} Items",
                            style: const TextStyle(color: Colors.lightBlueAccent, fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 12),

              // Item List Header
              Container(
                height: 28,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: const BoxDecoration(
                  color: Color(0xFF1E293B),
                  borderRadius: BorderRadius.only(topLeft: Radius.circular(6), topRight: Radius.circular(6)),
                ),
                child: const Row(
                  children: [
                    SizedBox(width: 24, child: Text("#", style: TextStyle(color: Color(0xFF94A3B8), fontSize: 10, fontWeight: FontWeight.bold))),
                    Expanded(flex: 4, child: Text("ITEM / PRODUCT NAME", style: TextStyle(color: Color(0xFF94A3B8), fontSize: 10, fontWeight: FontWeight.bold))),
                    Expanded(flex: 2, child: Text("BATCH / EXP", style: TextStyle(color: Color(0xFF94A3B8), fontSize: 10, fontWeight: FontWeight.bold))),
                    Expanded(flex: 2, child: Text("QTY (+FREE)", style: TextStyle(color: Color(0xFF94A3B8), fontSize: 10, fontWeight: FontWeight.bold), textAlign: TextAlign.right)),
                    Expanded(flex: 2, child: Text("P.RATE / MRP", style: TextStyle(color: Color(0xFF94A3B8), fontSize: 10, fontWeight: FontWeight.bold), textAlign: TextAlign.right)),
                  ],
                ),
              ),

              // Item List Scrollable Table
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF020617),
                    border: Border.all(color: const Color(0xFF1E293B)),
                    borderRadius: const BorderRadius.only(bottomLeft: Radius.circular(6), bottomRight: Radius.circular(6)),
                  ),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: itemsJson.length,
                    separatorBuilder: (_, __) => const Divider(height: 1, color: Color(0xFF1E293B)),
                    itemBuilder: (context, idx) {
                      final ij = itemsJson[idx] as Map;
                      final String pName = (ij['productName'] ?? ij['product_name'] ?? ij['name'] ?? 'Item #${idx + 1}').toString().trim();
                      final String batch = (ij['batch'] ?? '-').toString().trim();
                      final String exp = (ij['expiry'] ?? ij['exp'] ?? '-').toString().trim();
                      final int q = (ij['qty'] as num?)?.toInt() ?? 0;
                      final int fq = (ij['fQty'] as num?)?.toInt() ?? (ij['fqty'] as num?)?.toInt() ?? 0;
                      final double pRate = (ij['pRate'] as num?)?.toDouble() ?? (ij['prate'] as num?)?.toDouble() ?? 0.0;
                      final double mrp = (ij['mrp'] as num?)?.toDouble() ?? 0.0;

                      final String qtyStr = fq > 0 ? "$q + $fq Free" : "$q";
                      final String batchExpStr = batch.isNotEmpty && batch != '-' ? "$batch (${exp.isNotEmpty ? exp : '-'})" : (exp.isNotEmpty ? exp : '-');

                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        color: idx % 2 == 0 ? Colors.transparent : const Color(0xFF0F172A).withValues(alpha: 0.5),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 24,
                              child: Text(
                                "${idx + 1}",
                                style: const TextStyle(color: Color(0xFF64748B), fontSize: 10, fontWeight: FontWeight.bold),
                              ),
                            ),
                            Expanded(
                              flex: 4,
                              child: Tooltip(
                                message: pName,
                                child: Text(
                                  pName,
                                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                batchExpStr,
                                style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 10),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                qtyStr,
                                style: const TextStyle(color: Colors.lightGreenAccent, fontSize: 11, fontWeight: FontWeight.bold),
                                textAlign: TextAlign.right,
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                pRate > 0 ? "₹${pRate.toStringAsFixed(2)}" : (mrp > 0 ? "₹${mrp.toStringAsFixed(2)}" : "-"),
                                style: const TextStyle(color: Colors.amberAccent, fontSize: 11, fontWeight: FontWeight.bold),
                                textAlign: TextAlign.right,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),

              const SizedBox(height: 12),
              const Text(
                "Would you like to restore this draft or start a new bill?",
                style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
              ),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await _pharmacyProvider?.clearPurchaseDraft();
              if (ctx.mounted) Navigator.of(ctx).pop(false);
            },
            icon: const Icon(Icons.delete_outline_rounded, size: 16, color: Colors.redAccent),
            label: const Text("Discard Draft", style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold)),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.teal.shade700,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            icon: const Icon(Icons.check_circle_rounded, size: 18),
            label: const Text("Restore Draft", style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (shouldRestore == true && mounted) {
      setState(() {
        _supplierCtrl.text = draft['supplier']?.toString() ?? '';
        _supInvNoCtrl.text = draft['supInvNo']?.toString() ?? '';
        if (draft['supInvDate'] != null) {
          _supInvDate = DateTime.tryParse(draft['supInvDate']) ?? DateTime.now();
        }
        if (draft['entryDate'] != null) {
          _date = DateTime.tryParse(draft['entryDate']) ?? DateTime.now();
        }
        _gstMode = (draft['gstMode'] as num?)?.toInt() ?? 1;

        for (var it in _items) {
          it.dispose();
        }
        _items.clear();
        for (var ij in itemsJson) {
          _items.add(PurchaseItemData.fromJson(Map<String, dynamic>.from(ij)));
        }
        _calculateFooter();
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("Restored ${itemsJson.length} items from unsaved draft."),
          backgroundColor: Colors.teal.shade800,
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  DateTime _parseExpiry(String exp) {
    String normalized = normalizeExpiry(exp);
    if (normalized.contains('/')) {
      final parts = normalized.split('/');
      int m = int.tryParse(parts[0]) ?? 1;
      int y = int.tryParse(parts[1]) ?? 99;

      // Strict month validation to prevent report pollution
      if (m < 1 || m > 12) m = 12;

      if (y < 100) y += 2000;
      return DateTime(y, m + 1, 0);
    }
    return DateTime(2099);
  }

  ExpiryStyle? _getExpiryStyle(String expiryStr) {
    final rawStr = expiryStr.trim();
    if (rawStr.isEmpty || rawStr == "--/--" || !rawStr.contains('/')) {
      return null;
    }

    // MUST WAIT FOR THE 4TH NUMBER IN EXPIRY (2 Month digits + 2 Year digits, e.g. 01/27)
    final rawParts = rawStr.split('/');
    if (rawParts.length != 2 || rawParts[0].length < 2 || rawParts[1].length < 2) {
      return null; // Keep standard cell background while user is still typing!
    }

    final normalized = normalizeExpiry(expiryStr);
    if (normalized.isEmpty || normalized == "--/--" || !normalized.contains('/')) {
      return null;
    }

    final parts = normalized.split('/');
    if (parts.length != 2 || parts[0].length < 2 || parts[1].length < 2) return null;
    int? m = int.tryParse(parts[0]);
    int? y = int.tryParse(parts[1]);
    if (m == null || y == null || m < 1 || m > 12) return null;

    if (y < 100) y += 2000;
    DateTime expDate = DateTime(y, m + 1, 0);

    DateTime now = DateTime.now();
    DateTime today = DateTime(now.year, now.month, now.day);

    if (expDate.isBefore(today)) {
      // 1. Expired ➜ Black background with White text
      return const ExpiryStyle(Colors.black, Colors.white);
    }

    int months = (expDate.year - now.year) * 12 + (expDate.month - now.month);

    if (months <= 3) {
      // 2. Up to 3 Months ➜ Red
      return ExpiryStyle(Colors.red.shade700, Colors.white);
    } else if (months <= 6) {
      // 3. Up to 6 Months ➜ Orange
      return ExpiryStyle(Colors.orange.shade800, Colors.white);
    } else if (months <= 12) {
      // 4. Up to 12 Months ➜ Yellow
      return ExpiryStyle(Colors.amber.shade700, Colors.white);
    } else if (months <= 18) {
      // 5. Up to 18 Months ➜ Light Green
      return ExpiryStyle(Colors.lightGreen.shade700, Colors.white);
    } else if (months <= 24) {
      // 6. Up to 24 Months ➜ Green
      return ExpiryStyle(Colors.green.shade700, Colors.white);
    } else {
      // 7. Above 24 Months ➜ Dark Green
      return ExpiryStyle(Colors.teal.shade800, Colors.white);
    }
  }

  Color _getBatchBgColor(String expiryStr) {
    ExpiryStyle? style = _getExpiryStyle(expiryStr);
    return style?.bgColor ?? Colors.green.shade800.withValues(alpha: 0.9);
  }

  ({Color bg, Color text})? _evalDynamicRuleColor(PharmacyProvider provider, PurchaseItemData item, int col, String text) {
    // A deleted entry is read-only: no colour warnings on it.
    if (_isDeleted) return null;
    final rules = provider.getValidationRules("PURCHASE");
    if (rules.isEmpty) return null;

    // STRICT RULE: If BOTH MRP and P.Rate are blank / zero (or unentered), do NOT trigger rate/cost validation rules
    bool isRateOrPriceCol = (col == 9 || col == 10 || col == 21); // 9: MRP, 10: P.Rate, 21: L.Cost
    if (isRateOrPriceCol && item.mrp <= 0 && item.pRate <= 0) {
      return null;
    }

    // For Previous P.Rate and Master Pack comparison rules,
    // do NOT trigger color validation on 1st purchase when prior purchase history does not exist.
    bool isFirstTimePurchase = !item.hasPrevPurchase || (item.prevPRate == null || item.prevPRate! <= 0);

    for (var rule in rules) {
      if (!rule.enabled) continue;

      bool isPrevRateRule = (rule.fieldB == "Prev P.Rate");
      if (isPrevRateRule && isFirstTimePurchase) {
        // Skip previous rate comparison rules on 1st time purchase
        continue;
      }

      bool isPackRule = (rule.fieldA == "Pack Size" && rule.fieldB == "Master Pack");
      if (isPackRule && isFirstTimePurchase) {
        // Skip master pack size validation rule on 1st time purchase
        continue;
      }

      bool isRateRule = (rule.fieldA == "L.Cost / P.Rate" || rule.fieldA == "P.Rate" || rule.fieldA == "MRP");

      bool appliesToCol = false;
      if (rule.fieldA == "Disc %" && col == 12) appliesToCol = true;
      if (rule.fieldA == "Expiry (Months)" && col == 5) appliesToCol = true;
      if (rule.fieldA == "Pack Size" && col == 6) appliesToCol = true;
      if (isRateRule && isRateOrPriceCol) appliesToCol = true;
      if (rule.fieldA == "S.Disc %" && col == 13) appliesToCol = true;
      if (rule.fieldA == "Gross" && col == 11) appliesToCol = true;
      if (rule.fieldA == "Net" && col == 14) appliesToCol = true;
      if (rule.fieldA == "GST %" && col == 15) appliesToCol = true;

      if (!appliesToCol) continue;

      double valA = 0.0;
      switch (rule.fieldA) {
        case "L.Cost / P.Rate":
          valA = item.lCost > 0 ? item.lCost : item.pRate;
          break;
        case "P.Rate":
          valA = item.pRate;
          break;
        case "Disc %":
          valA = double.tryParse(text) ?? item.discPercent;
          break;
        case "S.Disc %":
          valA = item.sDiscPercent;
          break;
        case "MRP":
          valA = item.mrp;
          break;
        case "Gross":
          valA = item.gross;
          break;
        case "Net":
          valA = item.net;
          break;
        case "GST %":
          valA = item.gstPercent;
          break;
        case "Pack Size":
          valA = item.packin.toDouble();
          break;
        case "Expiry (Months)":
          valA = _getExpiryMonths(text.isNotEmpty ? text : item.expiry);
          break;
        default:
          valA = 0.0;
      }

      // If valA <= 0 for numeric/rate fields, do not trigger validation on empty or 0 values
      if (valA <= 0 && rule.fieldA != "Expiry (Months)") {
        continue;
      }

      double valB = 0.0;
      if (rule.isFieldBHeading) {
        switch (rule.fieldB) {
          case "MRP":
            if (item.mrp <= 0) continue;
            valB = item.mrp;
            break;
          case "Prev P.Rate":
            if (!item.hasPrevPurchase || item.prevPRate == null || item.prevPRate! <= 0) continue;
            valB = item.prevPRate!;
            break;
          case "Master Pack":
            if (!item.hasPrevPurchase || item.masterPack == null || item.masterPack! <= 0) continue;
            valB = item.masterPack!.toDouble();
            break;
          case "L.Cost / P.Rate":
            valB = item.lCost > 0 ? item.lCost : item.pRate;
            if (valB <= 0) continue;
            break;
          case "P.Rate":
            if (item.pRate <= 0) continue;
            valB = item.pRate;
            break;
          case "Disc %":
            valB = item.discPercent;
            break;
          default:
            valB = 0.0;
        }
      } else {
        valB = double.tryParse(rule.fieldB) ?? 0.0;
      }

      bool isMatch = false;
      switch (rule.operator) {
        case ">=":
          isMatch = valA >= valB;
          break;
        case ">":
          isMatch = valA > valB;
          break;
        case "<=":
          isMatch = valA <= valB && valA > 0;
          break;
        case "<":
          isMatch = valA < valB && valA > 0;
          break;
        case "=":
          isMatch = (valA - valB).abs() < 0.001;
          break;
        case "!=":
          isMatch = (valA - valB).abs() >= 0.001;
          break;
      }

      if (isMatch) {
        return (bg: Color(rule.bgColorHex), text: Color(rule.textColorHex));
      }
    }

    return null;
  }

  double _getExpiryMonths(String expStr) {
    if (expStr.trim().isEmpty || expStr == "--/--") return 999.0;
    try {
      final parts = expStr.split(RegExp(r'[-/]'));
      if (parts.length == 2) {
        int m = int.parse(parts[0]);
        int y = int.parse(parts[1]);
        if (y < 100) y += 2000;
        final now = DateTime.now();
        final expDate = DateTime(y, m, 1);
        int diffMonths = (expDate.year - now.year) * 12 + (expDate.month - now.month);
        return diffMonths.toDouble();
      }
    } catch (_) {}
    return 999.0;
  }

  String _fmt(double val) {
    if (val % 1 == 0) return val.toInt().toString();
    return val.toStringAsFixed(2);
  }

  TextEditingController _getHeaderCtrl(int col) {
    if (col == 0) return _supplierCtrl;
    if (col == 1) return _doneByCtrl;
    if (col == 2) return _supInvNoCtrl;
    if (col == 3) return _invTotalCtrl;
    return _poNoCtrl;
  }

  String _getBestExpiryForProduct(String productId, String productName) {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    final nameClean = productName.trim();
    if (nameClean.isEmpty) return "--/--";

    // 1. Check existing batches in stock for this product
    final batches = p.getBatchesForProduct(productId, nameClean);
    for (var b in batches) {
      String expNorm = normalizeExpiry(b.expiry);
      if (expNorm.isNotEmpty && expNorm != "--/--" && expNorm.contains('/')) {
        return expNorm;
      }
    }

    // 2. Check Product Master match (Fast)
    try {
      final masterMatch = p.productMaster.firstWhere(
        (m) => m.name.trim().toLowerCase() == nameClean.toLowerCase(),
      );
      if (masterMatch.expiry.isNotEmpty && masterMatch.expiry != "--/--") {
        return normalizeExpiry(masterMatch.expiry);
      }
    } catch (_) {}

    // 3. Check recent historical purchase batches (Limit to recent 50 purchases to avoid UI thread freeze)
    try {
      final String targetLower = nameClean.toLowerCase();
      for (var pur in p.purchases.take(50)) {
        for (var item in pur.items) {
          if (item.productName.trim().toLowerCase() == targetLower) {
            String expNorm = normalizeExpiry(item.expiry);
            if (expNorm.isNotEmpty && expNorm != "--/--" && expNorm.contains('/')) {
              return expNorm;
            }
          }
        }
      }
    } catch (_) {}

    return "--/--";
  }

  TextEditingController _getGridCtrl(int row, int col, [String init = ""]) {
    final it = _getItemAt(row);
    if (!it.controllers.containsKey(col)) {
      String val = init;
      if (val.isEmpty && row < _items.length) {
        val = it.getColValue(col);
      }
      if (col == 5) {
        it.controllers[col] = ExpiryTextEditingController(text: val);
      } else {
        it.controllers[col] = TextEditingController(text: val);
      }
    }
    return it.controllers[col]!;
  }

  FocusNode _getGridFocusNode(int row, int col) {
    final it = _getItemAt(row);
    if (!it.focusNodes.containsKey(col)) {
      final fn = FocusNode();
      fn.addListener(() {
        if (_isResetting || _isDisposed || !mounted) return;
        // CODE MASTER FIX: Dynamic Row Lookup to prevent data corruption after row deletion
        int currentRow = _items.indexOf(it);
        if (currentRow == -1 && it == _nextItem) currentRow = _items.length;
        if (currentRow == -1) return; // Item was deleted, do nothing

        if (fn.hasFocus) {
          final ctrl = _getGridCtrl(currentRow, col);
          if (_focusNotifier.value?.row != currentRow || _focusNotifier.value?.col != col) {
            _focusNotifier.value = IntPair(currentRow, col);
            _updateHistory(it.productName);
          }
          if (col == 1) {
            _batchList.value = [];
            if (_isSelectingBatch) {
              setState(() => _isSelectingBatch = false);
            }
          } else if (col == 2) {
            _searchList.value = [];
            if (!_isSelectingBatch) {
              setState(() => _isSelectingBatch = true);
            }
            _startBatchSearch(currentRow, "");
          } else {
            _closeAllDropdowns();
          }
          if (ctrl.text.isNotEmpty) {
            Timer.run(() {
              if (fn.hasFocus) {
                ctrl.selection = TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);
              }
            });
          }
        } else {
          _onBlur(currentRow, col, _getGridCtrl(currentRow, col).text);
          // DELAY DROPDOWN CLOSURE: Gives the click event 150ms to register
          Future.delayed(const Duration(milliseconds: 150), () {
            if (!_isSelectingFromDropdown && mounted) {
              final currentFocus = _focusNotifier.value;
              if (currentFocus != null && currentFocus.row != -1) {
                if (currentFocus.col == 1) {
                  _batchList.value = [];
                  return;
                } else if (currentFocus.col == 2) {
                  _searchList.value = [];
                  return;
                }
              }
              _closeAllDropdowns();
            }
          });
        }
      });
      it.focusNodes[col] = fn;
    }
    return it.focusNodes[col]!;
  }

  void _onBlur(int row, int col, String value) {
    if (_isSelectingFromDropdown) return;

    if (col == 12 && row < _items.length && value.trim().isNotEmpty) {
      _discountInteractedRows.add(_items[row].uuid);
    }

    // Purchase screen handles _items[row] OR _nextItem if it's the last empty row
    final it = _getItemAt(row);

    // ---> THE FIX: AUTO-FILL PRODUCT ON BLUR <---
    if (col == 1) {
      if (value.trim().isNotEmpty && it.productId.isEmpty) {
        final p = Provider.of<PharmacyProvider>(context, listen: false);
        final matches = p.searchProducts(value.trim(), includeGenerics: false);
        if (matches.isNotEmpty) {
          final best = matches.firstWhere(
            (m) => m.name.toLowerCase() == value.trim().toLowerCase(),
            orElse: () => matches.first,
          );
          _onProductSelected(best);
        } else {
          it.productId = "";
          it.productName = "";
          _getGridCtrl(row, 1).clear();
        }
      } else if (value.trim().isEmpty) {
        it.productId = "";
        it.productName = "";
      }

      if (row == _items.length && it.productName.isNotEmpty) {
        setState(() {
          _items.add(it);
          _nextItem = PurchaseItemData();
          _calculateItem(row);
        });
        return;
      }
    }
    // ---> THE FIX: AUTO-FILL BATCH ON BLUR <---
    else if (col == 2) {
      if (value.trim().isEmpty && it.productName.isNotEmpty) {
        final p = Provider.of<PharmacyProvider>(context, listen: false);
        final availableBatches = p.products.where((prod) => prod.name.toLowerCase() == it.productName.toLowerCase()).toList();

        if (availableBatches.isNotEmpty) {
          // Sort to pull the oldest batch as a template
          availableBatches.sort((a, b) => _parseExpiry(a.expiry).compareTo(_parseExpiry(b.expiry)));
          final bestBatch = availableBatches.first;

          it.batch = bestBatch.batch;
          it.expiry = bestBatch.expiry;
          it.hsncode = bestBatch.hsnCode;
          it.packin = bestBatch.packSize;
          it.mrp = bestBatch.mrp;
          it.pRate = bestBatch.purchaseRate;
          it.gstPercent = bestBatch.gstPercent;
          it.sDiscPercent = bestBatch.sDiscPercent;
          it.rack = bestBatch.rack;

          _getGridCtrl(row, 2).text = cleanBatch(bestBatch.batch);
          _getGridCtrl(row, 5).text = bestBatch.expiry;
        } else {
          it.batch = value;
        }
      } else {
        it.batch = value;
      }
    }
    else if (col == 3) {
      it.rack = value;
    } else if (col == 4) {
      it.hsncode = value;
    } else if (col == 5) {
      it.expiry = normalizeExpiry(value);
    } else if (col == 6) {
      it.packin = int.tryParse(value) ?? it.packin;
    } else if (col == 7) {
      it.qty = int.tryParse(value) ?? 0;

      // ---> THE FIX: NO AUTO-CORRECT. Just show a warning popup! <---
      if (it.isConsumed && (it.qty + it.fQty) < it.minStripsRequired) {
        _showFastDialog(
          title: "Warning: Quantity Too Low",
          content: "You entered ${it.qty}. However, ${it.minStripsRequired} strips have already been consumed from this batch.\n\nThe system will block you from saving this entry unless you fix the quantity."
        );
      }

    } else if (col == 8) {
      it.fQty = int.tryParse(value) ?? 0;
    } else if (col == 9) {
      it.mrp = double.tryParse(value) ?? 0.0;
    } else if (col == 10) {
      it.pRate = double.tryParse(value) ?? 0.0;
    } else if (col == 12) {
      it.discPercent = double.tryParse(value) ?? 0.0;
    } else if (col == 13) {
      it.discAmt = double.tryParse(value) ?? 0.0;
    } else if (col == 15) {
      it.gstPercent = TaxCalculator.roundGstPercent(double.tryParse(value) ?? 0.0);
    } else if (col == 18) {
      it.sDiscPercent = double.tryParse(value) ?? 0.0;
    } else if (col == 19) {
      it.sDiscAmt = double.tryParse(value) ?? 0.0;
    }

    if (row < _items.length) {
      _calculateItem(row);
    }
  }

  void _calculateItem(int row) {
    if (!_isBulkUpdating && !_isLoading) {
      _markDirty();
    }
    final it = (row < _items.length) ? _items[row] : _nextItem;

    it.recalculate(
      isGstMode: _gstMode == 1,
      isDiscAmtFocused: _getGridFocusNode(row, 13).hasFocus,
      isGstAmtFocused: _getGridFocusNode(row, 16).hasFocus,
      isSDiscAmtFocused: _getGridFocusNode(row, 19).hasFocus,
    );

    void updateCtrl(int col, String val) {
      final c = _getGridCtrl(row, col);
      if (c.text != val) c.text = val;
    }

    if (!_getGridFocusNode(row, 1).hasFocus) updateCtrl(1, it.productName);
    if (!_getGridFocusNode(row, 2).hasFocus) updateCtrl(2, it.batch);
    if (!_getGridFocusNode(row, 4).hasFocus) updateCtrl(4, it.hsncode);
    if (!_getGridFocusNode(row, 3).hasFocus) updateCtrl(3, it.rack);
    if (!_getGridFocusNode(row, 6).hasFocus) updateCtrl(6, it.packin.toString());
    if (!_getGridFocusNode(row, 7).hasFocus) updateCtrl(7, it.qty.toString());
    if (!_getGridFocusNode(row, 8).hasFocus) updateCtrl(8, it.fQty.toString());
    if (!_getGridFocusNode(row, 9).hasFocus) updateCtrl(9, _fmt(it.mrp));
    if (!_getGridFocusNode(row, 10).hasFocus) updateCtrl(10, _fmt(it.pRate));
    updateCtrl(11, _fmt(it.gross));

    if (!_getGridFocusNode(row, 12).hasFocus) updateCtrl(12, _fmt(it.discPercent));
    if (!_getGridFocusNode(row, 13).hasFocus) updateCtrl(13, _fmt(it.discAmt));

    updateCtrl(14, _fmt(it.net));
    if (!_getGridFocusNode(row, 15).hasFocus) updateCtrl(15, _fmt(TaxCalculator.roundGstPercent(it.gstPercent)));
    updateCtrl(16, _fmt(it.gstAmt));
    updateCtrl(17, _fmt(it.total));

    if (!_getGridFocusNode(row, 18).hasFocus) updateCtrl(18, _fmt(it.sDiscPercent));
    if (!_getGridFocusNode(row, 19).hasFocus) updateCtrl(19, _fmt(it.sDiscAmt));

    updateCtrl(20, _fmt(it.sRate));
    updateCtrl(21, _fmt(it.lCost));
    _calculateFooter();
  }

  // CODE MASTER FIX: Debounced Footer math to eliminate typing lag
  bool _isBulkUpdating = false;
  void _calculateFooter() {
    if (_isBulkUpdating) return;
    if (!_isLoading) {
      _markDirty();
    }

    _footerDebouncer.run(() {
      if (!mounted) return;

      double sub = _items.fold(0.0, (s, i) => s + i.total);

      if (_footerDiscAmtFocus.hasFocus) {
        double amt = double.tryParse(_footerDiscAmtCtrl.text) ?? 0;
        if (sub > 0) {
          String pctStr = _fmt((amt / sub) * 100);
          if (_footerDiscPctCtrl.text != pctStr) _footerDiscPctCtrl.text = pctStr;
        }
      } else {
        double pct = double.tryParse(_footerDiscPctCtrl.text) ?? 0;
        String amtStr = _fmt(sub * (pct / 100));
        if (_footerDiscAmtCtrl.text != amtStr) _footerDiscAmtCtrl.text = amtStr;
      }

      if (_otherChargeAmtFocus.hasFocus) {
        double amt = double.tryParse(_otherChargeAmtCtrl.text) ?? 0;
        if (sub > 0) {
          String pctStr = _fmt((amt / sub) * 100);
          if (_otherChargePctCtrl.text != pctStr) _otherChargePctCtrl.text = pctStr;
        }
      } else {
        double pct = double.tryParse(_otherChargePctCtrl.text) ?? 0;
        String amtStr = _fmt(sub * (pct / 100));
        if (_otherChargeAmtCtrl.text != amtStr) _otherChargeAmtCtrl.text = amtStr;
      }

      double footerDiscAmt = double.tryParse(_footerDiscAmtCtrl.text) ?? 0;
      double otherAmt = double.tryParse(_otherChargeAmtCtrl.text) ?? 0;
      double lessCr = double.tryParse(_lessCrNoteCtrl.text) ?? 0;

      // Money in integer paise (never summed as floating point), see TaxCalculator.purchaseFooterPaise.
      final footer = TaxCalculator.purchaseFooterPaise(
        lineTotals: _items.map((i) => i.total),
        discount: footerDiscAmt,
        otherCharge: otherAmt,
        lessCreditNote: lessCr,
      );
      final double rounded = footer.grandPaise / 100.0;

      _subTotalCtrl.text = _fmt(footer.subPaise / 100.0);
      _roundOffCtrl.text = _fmt(footer.roundOffPaise / 100.0);
      _grandTotalCtrl.text = _fmt(rounded);
      _grandTotalNotifier.value = rounded;
      _summaryNotifier.value++;
    });
  }

  Future<void> _refreshRecentPurchasesList() async {
    final p = _pharmacyProvider ?? Provider.of<PharmacyProvider>(context, listen: false);
    try {
      final list = await PharmacyConvergenceHelper.loadRecentPurchasesIncludingDeleted(
        p.selectedFinancialYear,
        limit: 30,
      );
      if (mounted && !_isDisposed) {
        setState(() => _recentPurchasesIncludingDeleted = list);
      }
    } catch (_) {}
  }

  void _moveFocus(int row, int col, {bool autoOpen = false}) {
    int safeRow = row.clamp(-1, _items.length);

    // STRICT RULE: If the column is not in _navCols, jump to the nearest valid one (except col 15 GST % which is mouse-selectable)
    int safeCol = col;
    if (safeRow >= 0 && !_navCols.contains(col) && col != 15) {
      if (col < _navCols.first) {
        safeCol = _navCols.first;
      } else if (col > _navCols.last) {
        safeCol = _navCols.last;
      } else {
        safeCol = _navCols.reduce((a, b) => (a - col).abs() < (b - col).abs() ? a : b);
      }
    }

    final oldFocus = _focusNotifier.value;
    if (oldFocus?.row != safeRow || oldFocus?.col != safeCol) {
      if (safeCol == 1) {
        _batchList.value = [];
      } else if (safeCol == 2) {
        _searchList.value = [];
      } else {
        _closeAllDropdowns();
      }
    }

    _focusNotifier.value = IntPair(safeRow, safeCol);

    final bool targetIsBatch = (safeCol == 2);
    _isSelectingBatch = targetIsBatch;

    // Request focus immediately for snappier "one-click" experience
    if (safeRow != -1) {
      FocusScope.of(context).requestFocus(_getGridFocusNode(safeRow, safeCol));
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (safeRow == -1) {
        FocusNode? fn;
        if (safeCol == 0) {
          fn = _supplierFocus;
        } else if (safeCol == 1) {
          fn = _doneByFocus;
        } else if (safeCol == 2) {
          fn = _supInvNoFocus;
        } else if (safeCol == 3) {
          fn = _invTotalFocus;
        } else {
          fn = _poNoFocus;
        }

        bool wasFocused = fn.hasFocus;
        if (!wasFocused) {
          FocusScope.of(context).requestFocus(fn);
          final ctrl = _getHeaderCtrl(safeCol);
          ctrl.selection = TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);
        }
      } else {
        final fn = _getGridFocusNode(safeRow, safeCol);
        final ctrl = _getGridCtrl(safeRow, safeCol);
        final initialText = ctrl.text;

        FocusScope.of(context).requestFocus(fn);

        // Ensure selection is full on focus change
        if (initialText.isNotEmpty) {
          ctrl.selection = TextSelection(baseOffset: 0, extentOffset: initialText.length);
        }

        if (autoOpen) {
          if (safeCol == 2 && initialText.trim().isEmpty) {
            _startBatchSearch(safeRow, "");
          }
        }
      }
    });
  }

  Map<String, String>? _parseGs1Barcode(String rawBarcode) {
    try {
      String code = rawBarcode;
      String? gtin;
      String? expiry;
      String? batch;

      if (code.contains('(01)')) {
        int idx = code.indexOf('(01)');
        int start = idx + 4;
        if (code.length >= start + 14) {
          gtin = code.substring(start, start + 14);
        }
      }
      if (code.contains('(17)')) {
        int idx = code.indexOf('(17)');
        int start = idx + 4;
        if (code.length >= start + 6) {
          final rawExp = code.substring(start, start + 6);
          if (rawExp.length >= 4) {
            expiry = '${rawExp.substring(2, 4)}/${rawExp.substring(0, 2)}';
          } else {
            expiry = rawExp;
          }
        }
      }
      if (code.contains('(10)')) {
        int idx = code.indexOf('(10)');
        int start = idx + 4;
        batch = code.substring(start).replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
      }

      if (gtin != null || batch != null || expiry != null) {
        return {'gtin': gtin ?? '', 'expiry': expiry ?? '', 'batch': batch ?? ''};
      }
    } catch (_) {}
    return null;
  }

  void _processBarcode(String barcode) async {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    final cleanCode = barcode.trim().toUpperCase();
    Product? found;
    String? scannedBatch;
    String? scannedExpiry;

    // 1. Check GS1 / DataMatrix parsing ((01)GTIN(17)EXP(10)BATCH)
    final gs1 = _parseGs1Barcode(barcode);
    if (gs1 != null && (gs1['gtin']!.isNotEmpty || gs1['batch']!.isNotEmpty)) {
      final targetBatch = gs1['batch']!.trim().toUpperCase();
      final targetGtin = gs1['gtin']!.trim();
      scannedBatch = targetBatch.isNotEmpty ? targetBatch : null;
      scannedExpiry = gs1['expiry']!.isNotEmpty ? gs1['expiry'] : null;

      try {
        found = p.products.firstWhere(
          (it) => (targetBatch.isNotEmpty && it.batch.trim().toUpperCase() == targetBatch) ||
                  (targetGtin.isNotEmpty && it.id == targetGtin),
        );
      } catch (_) {}

      if (found == null && targetGtin.isNotEmpty) {
        try {
          found = p.productMaster.firstWhere(
            (pm) => pm.id == targetGtin || pm.hsnCode == targetGtin,
          );
        } catch (_) {}
      }
    }

    // 2. PRIORITY: Check if barcode identifies a specific existing batch in inventory
    if (found == null) {
      try {
        final bMatch = p.products.firstWhere(
          (it) => it.batch.trim().toUpperCase() == cleanCode || it.id.trim().toUpperCase() == cleanCode,
        );
        found = bMatch;
        scannedBatch = bMatch.batch;
        scannedExpiry = bMatch.expiry;
      } catch (_) {}
    }

    // 3. Fallback: Check if barcode matches a Product Master item (by ID or HSN)
    if (found == null) {
      try {
        found = p.productMaster.firstWhere(
          (pm) => pm.id.trim().toUpperCase() == cleanCode || pm.hsnCode.trim().toUpperCase() == cleanCode,
        );
      } catch (_) {}
    }

    // 4. Fallback 2: Check active batches matching product name
    if (found == null) {
      try {
        final matches = p.searchProducts(cleanCode, includeGenerics: false);
        if (matches.isNotEmpty) {
          found = matches.first;
        }
      } catch (_) {}
    }

    if (found != null) {
      // Isolate and clean up any text fields that caught rapid scanner keystrokes
      if (_supplierCtrl.text.endsWith(cleanCode)) {
        _supplierCtrl.text = _supplierCtrl.text.substring(0, _supplierCtrl.text.length - cleanCode.length).trim();
      }
      if (_remarksCtrl.text.endsWith(cleanCode)) {
        _remarksCtrl.text = _remarksCtrl.text.substring(0, _remarksCtrl.text.length - cleanCode.length).trim();
      }
      if (_focusedRowIndex >= 0 && _focusedColIndex == 1) {
        final ctrl = _getGridCtrl(_focusedRowIndex, 1);
        if (ctrl.text.trim().toUpperCase() == cleanCode || cleanCode.contains(ctrl.text.trim().toUpperCase())) {
          ctrl.clear();
        }
      }

      // Check if this product is already in the purchase grid with the same batch
      int targetRow = _focusedRowIndex;
      if (targetRow < 0 || (targetRow < _items.length && _items[targetRow].productName.isNotEmpty && _focusedColIndex != 1)) {
        final existingIdx = _items.indexWhere(
          (it) => it.productId == found!.id && (scannedBatch == null || it.batch.trim().toUpperCase() == scannedBatch.trim().toUpperCase()),
        );
        if (existingIdx != -1) {
          setState(() {
            _items[existingIdx].qty += 1;
            _getGridCtrl(existingIdx, 7).text = _items[existingIdx].qty.toString();
            _calculateItem(existingIdx);
          });
          _moveFocus(existingIdx, 7);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text("PURCHASE QTY INCREMENTED: ${found.name} (Qty: ${_items[existingIdx].qty})"),
              backgroundColor: Colors.blue.shade800,
              duration: const Duration(milliseconds: 900),
            ),
          );
          return;
        }
        targetRow = _items.length;
      }

      _focusNotifier.value = IntPair(targetRow, 1);
      _onProductSelected(found);

      final activeRow = targetRow < _items.length ? targetRow : _items.length - 1;
      if (activeRow >= 0 && activeRow < _items.length) {
        if (scannedBatch != null && scannedBatch.isNotEmpty) {
          _items[activeRow].batch = scannedBatch;
          _getGridCtrl(activeRow, 2).text = scannedBatch;
        }
        if (scannedExpiry != null && scannedExpiry.isNotEmpty) {
          final normExp = normalizeExpiry(scannedExpiry);
          _items[activeRow].expiry = normExp;
          _getGridCtrl(activeRow, 5).text = normExp;
        }
        _calculateItem(activeRow);

        if (scannedBatch != null && scannedBatch.isNotEmpty) {
          _moveFocus(activeRow, 7);
        } else {
          _moveFocus(activeRow, 2);
        }
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("BARCODE SCANNED: ${found.name}${scannedBatch != null ? ' (Batch: $scannedBatch)' : ''}"),
          backgroundColor: Colors.green.shade800,
          duration: const Duration(milliseconds: 900),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("Barcode Not Found: $barcode"),
          backgroundColor: Colors.red.shade700,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (_isDialogOpen) return true;
    if (event is KeyUpEvent) return false;
    final key = event.logicalKey;

    // Headless Barcode Scanner handling
    final now = DateTime.now();
    if (now.difference(_lastKeyPress).inMilliseconds > 60) {
      _barcodeBuffer = "";
    }
    _lastKeyPress = now;

    if ((key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) && _barcodeBuffer.length >= 5) {
      final codeToProcess = _barcodeBuffer;
      _barcodeBuffer = "";
      _barcodeDebouncer.run(() {
        _processBarcode(codeToProcess);
      });
      return true; // Stop event from leaking to grid submission or navigation
    }

    if (event.character != null && event.character!.isNotEmpty) {
      _barcodeBuffer += event.character!;
    }

    if (_footerDiscPctFocus.hasFocus) {
      // Only Enter saves; Tab must never post a purchase (it updates stock).
      if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
        if (!_isExistingEntry) {
          _promptSave();
        }
        return true;
      }
    }

    if (key == LogicalKeyboardKey.f6) {
      if (!_isExistingEntry && !_isDeleted && !_isImported) {
        _savePurchase(isEdit: false);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Save (F6) is for NEW entries only. Click Edit to update this entry.")),
        );
      }
      return true;
    }

    if (key == LogicalKeyboardKey.f1) {
      _moveFocus(_focusedRowIndex != -1 ? _focusedRowIndex : _items.length, 1);
      return true;
    }

    if (key == LogicalKeyboardKey.f2 || (HardwareKeyboard.instance.isAltPressed && key == LogicalKeyboardKey.arrowDown)) {
      if (_focusedColIndex == 1) {
        final txt = _getGridCtrl(_focusedRowIndex, 1).text.trim();
        if (txt.isNotEmpty) {
          _startProductSearch(txt);
        }
        return true;
      } else if (_focusedColIndex == 2) {
        _startBatchSearch(_focusedRowIndex, "");
        return true;
      }
    }

    if (key == LogicalKeyboardKey.f4) {
      _moveFocus(_items.length, 1);
      return true;
    }

    if (key == LogicalKeyboardKey.f7 || key == LogicalKeyboardKey.f10) {
      if (!_isExistingEntry && !_isDeleted && !_isImported) {
        _savePurchase(isEdit: false);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Save shortcut is for NEW entries only. Click Edit to update this entry.")),
        );
      }
      return true;
    }

    if (key == LogicalKeyboardKey.f12) {
      if (_isDeleted) {
        _showFastDialog(title: "Print Locked", content: "Cannot print a deleted purchase entry. Click Edit to modify & restore it first.");
      } else if (_isExistingEntry) {
        _printPurchase();
      } else {
        _promptSave();
      }
      return true;
    }

    if (key == LogicalKeyboardKey.escape) {
      if (_searchList.value.isNotEmpty || _batchList.value.isNotEmpty || _supplierSearchList.value.isNotEmpty || _doneBySearchList.value.isNotEmpty) {
        _closeAllDropdowns();
        return true;
      }
    }

    if (HardwareKeyboard.instance.isControlPressed) {
      if (key == LogicalKeyboardKey.digit1) {
        String pName = _getActiveProductName();
        if (pName.trim().isNotEmpty) _openHistoryWindow(pName.trim(), false);
        return true;
      }
      if (key == LogicalKeyboardKey.digit2) {
        String pName = _getActiveProductName();
        if (pName.trim().isNotEmpty) _openHistoryWindow(pName.trim(), true);
        return true;
      }
      if (key == LogicalKeyboardKey.keyL) {
        String pName = _getActiveProductName();
        if (pName.trim().isNotEmpty) _openHistoryWindow(pName.trim(), false);
        return true;
      }
      if (key == LogicalKeyboardKey.keyZ) {
        _performUndo();
        return true;
      }
      if (key == LogicalKeyboardKey.delete && _focusedRowIndex >= 0 && _focusedRowIndex < _items.length) {
        final it = _items[_focusedRowIndex];
        if (it.isConsumed) {
          _showFastDialog(
              title: "Row Locked",
              content: "Cannot delete this row because ${it.consumedLooseUnits} units are already consumed."
          );
          return true;
        }
        _saveUndoState();
        setState(() {
          final removed = _items.removeAt(_focusedRowIndex);
          removed.dispose();
          _errorCells.clear();
          _calculateFooter();
        });
        _moveFocus(_focusedRowIndex, 1);
        return true;
      }
    }

    if (HardwareKeyboard.instance.isControlPressed && key == LogicalKeyboardKey.keyV) {
      _processPastedClipboardData();
      return true;
    }

    if (HardwareKeyboard.instance.isAltPressed) {
      if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.pageUp) { _navigateEntry("prev"); return true; }
      if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.pageDown) { _navigateEntry("next"); return true; }
    }

    if (key == LogicalKeyboardKey.pageUp) {
      _navigateEntry("prev");
      return true;
    }
    if (key == LogicalKeyboardKey.pageDown) {
      _navigateEntry("next");
      return true;
    }

    final bool isBatchActive = _isSelectingBatch && _batchList.value.isNotEmpty;
    final bool isSearchActive = !_isSelectingBatch && _searchList.value.isNotEmpty;
    final bool isSupplierActive = _supplierSearchList.value.isNotEmpty;
    final bool isDoneByActive = _doneBySearchList.value.isNotEmpty;

    final bool isOverlayOpen = isSupplierActive || isDoneByActive || isBatchActive || isSearchActive;

    if (isOverlayOpen) {
      if (key == LogicalKeyboardKey.escape) {
        _closeAllDropdowns();
        return true;
      }

      final List list = isSupplierActive ? _supplierSearchList.value
                      : isDoneByActive ? _doneBySearchList.value
                      : isBatchActive ? _batchList.value
                      : _searchList.value;

      if (list.isNotEmpty) {
        if (key == LogicalKeyboardKey.arrowDown) {
          _searchIdx.value = (_searchIdx.value + 1).clamp(0, list.length - 1);
          if (isSearchActive && list[_searchIdx.value] is Product) {
            _updateHistory((list[_searchIdx.value] as Product).name);
          }
          _scrollToIdx(_searchIdx.value);
          return true;
        } else if (key == LogicalKeyboardKey.arrowUp) {
          _searchIdx.value = (_searchIdx.value - 1).clamp(0, list.length - 1);
          if (isSearchActive && list[_searchIdx.value] is Product) {
            _updateHistory((list[_searchIdx.value] as Product).name);
          }
          _scrollToIdx(_searchIdx.value);
          return true;
        } else if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
          if (isSupplierActive) {
            _onSupplierSelected(list[_searchIdx.value] as String);
          } else if (isDoneByActive) {
            _onDoneBySelected(list[_searchIdx.value] as String);
          } else if (isBatchActive) {
            _finalizeBatchSelection(list[_searchIdx.value] as Product);
          } else {
            _onProductSelected(list[_searchIdx.value] as Product);
          }
          return true;
        }
      }
    }

    int row = _focusedRowIndex;
    int col = _focusedColIndex;
    if (row == -1) {
      if (key == LogicalKeyboardKey.arrowDown && !isOverlayOpen) {
        if (col == 0) {
          _startSupplierSearch(_supplierCtrl.text, showAllIfEmpty: true);
          return true;
        } else if (col == 1) {
          _startDoneBySearch(_doneByCtrl.text, showAllIfEmpty: true);
          return true;
        }
      }

      if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter || key == LogicalKeyboardKey.tab) {
        // ---> THE FIX: Sequential Header Jumping <---
        if (col == 0) {
          _moveFocus(-1, 1); // Supplier -> Done By
        } else if (col == 1) {
          _moveFocus(-1, 2); // Done By -> Sup Inv No
        } else if (col == 2) {
          _moveFocus(-1, 3); // Sup Inv No -> Inv Total
        } else {
          _moveFocus(_items.length, 1, autoOpen: true); // Inv Total -> Grid Blank Line
        }
        return true;
      }

      if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
        return false;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        _moveFocus(_items.length, 1);
        return true;
      }
      return false;
    }

    final isShift = HardwareKeyboard.instance.isShiftPressed;

    if ((key == LogicalKeyboardKey.tab || key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) && isShift) {
      int curIdx = _navCols.indexOf(col);
      if (curIdx > 0) {
        _moveFocus(row, _navCols[curIdx - 1], autoOpen: _navCols[curIdx - 1] == 2);
      } else if (curIdx == 0 && row > 0) {
        _moveFocus(row - 1, _navCols.last);
      } else if (curIdx == -1) {
        int prevCol = _navCols.lastWhere((c) => c < col, orElse: () => _navCols.first);
        _moveFocus(row, prevCol);
      }
      return true;
    }

    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter || key == LogicalKeyboardKey.tab) {
      _onFieldSubmitted(row, col);
      return true;
    }

    // Allow native Left and Right arrow keys to move the cursor character-by-character inside the text field
    if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
      return false;
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      if (!isOverlayOpen) {
        if (col == 1 && _searchList.value.isEmpty) {
          final txt = _getGridCtrl(row, 1).text.trim();
          if (txt.isNotEmpty) {
            _startProductSearch(txt);
            return true;
          }
        } else if (col == 2 && _batchList.value.isEmpty) {
          _startBatchSearch(row, "");
          return true;
        }
      }
      if (row < _items.length) {
        _moveFocus(row + 1, col, autoOpen: (row + 1) == _items.length && col == 2);
      }
      return true;
    } else if (key == LogicalKeyboardKey.arrowUp) {
      if (row > 0) {
        _moveFocus(row - 1, col, autoOpen: false); // Never auto-open moving up to old rows
      } else {
        _moveFocus(-1, 0);
      }
      return true;
    }

    return false;
  }

  void _scrollToIdx(int index) {
    if (!_dropdownScrollCtrl.hasClients) return;
    const double itemHeight = 30.0;
    const double viewportHeight = 200.0;
    double targetOffset = index * itemHeight;
    double currentOffset = _dropdownScrollCtrl.offset;

    if (targetOffset < currentOffset) {
      _dropdownScrollCtrl.jumpTo(targetOffset);
    } else if (targetOffset + itemHeight > currentOffset + viewportHeight) {
      _dropdownScrollCtrl.jumpTo(targetOffset - viewportHeight + itemHeight);
    }
  }

  void _startFastScroll(bool upward) {
    _scrollTimer?.cancel();
    _scrollTimer = Timer.periodic(const Duration(milliseconds: 50), (timer) {
      if (!_dropdownScrollCtrl.hasClients) {
        timer.cancel();
        return;
      }
      final list = _supplierSearchList.value.isNotEmpty ? _supplierSearchList.value : (_isSelectingBatch ? _batchList.value : _searchList.value);
      if (list.isEmpty) {
        timer.cancel();
        return;
      }
      int newIdx;
      if (upward) {
        newIdx = _searchIdx.value - 1;
        if (newIdx < 0) newIdx = list.length - 1;
      } else {
        newIdx = _searchIdx.value + 1;
        if (newIdx >= list.length) newIdx = 0;
      }
      _searchIdx.value = newIdx;
      _scrollToIdx(newIdx);
    });
  }

  void _stopFastScroll() {
    _scrollTimer?.cancel();
  }

  void _applyHistoryToItems(String productName, List<Map<String, dynamic>> history) {
    final cleanReqName = productName.trim().toLowerCase();
    for (var it in _items) {
      final cleanItName = it.productName.trim().toLowerCase();
      if (cleanItName == cleanReqName && cleanItName.isNotEmpty) {
        if (history.isNotEmpty) {
          it.hasPrevPurchase = true;
          it.prevPRate = (history.first['p_rate'] as num?)?.toDouble();
          it.prevMrp = (history.first['mrp'] as num?)?.toDouble();
          it.prevPack = (history.first['packin'] as num?)?.toInt();
        } else {
          it.hasPrevPurchase = false;
          it.prevPRate = null;
          it.prevMrp = null;
          it.prevPack = null;
        }
      }
    }
  }

  List<Map<String, dynamic>> _sortHistoryNewestFirst(List<Map<String, dynamic>> raw) {
    final list = List<Map<String, dynamic>>.from(raw);
    list.sort((a, b) {
      final dtA = a['date']?.toString() ?? '';
      final dtB = b['date']?.toString() ?? '';
      final cmp = dtB.compareTo(dtA);
      if (cmp != 0) return cmp;

      final eNoA = int.tryParse(a['entry_no']?.toString().replaceAll(RegExp(r'\D'), '') ?? '0') ?? 0;
      final eNoB = int.tryParse(b['entry_no']?.toString().replaceAll(RegExp(r'\D'), '') ?? '0') ?? 0;
      return eNoB.compareTo(eNoA);
    });
    return list;
  }

  // CODE MASTER FIX: Instant RAM-Cached History Lookup for zero-latency UI response
  void _updateHistory(String productName) {
    if (productName.isEmpty) {
      setState(() { _productHistory = []; _historyProductName = ""; });
      return;
    }

    // 1. Instant RAM Cache hit (< 1ms)
    final cached = ProductHistoryCache.instance.getPurchaseHistory(productName);
    if (cached != null) {
      final sorted = _sortHistoryNewestFirst(cached);
      setState(() {
        _productHistory = sorted;
        _historyProductName = productName;
        _applyHistoryToItems(productName, sorted);
      });
      return;
    }

    final p = Provider.of<PharmacyProvider>(context, listen: false);

    // 2. Async database query if not in cache
    _historyDebouncer.run(() async {
      final history = await p.getProductPurchaseHistory(productName);
      final sorted = _sortHistoryNewestFirst(history);
      ProductHistoryCache.instance.putPurchaseHistory(productName, sorted);
      if (mounted) {
        setState(() {
          _productHistory = sorted;
          _historyProductName = productName;
          _applyHistoryToItems(productName, sorted);
        });
      }
    });
  }

  void _startSupplierSearch(String q, {bool showAllIfEmpty = false}) {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    if (q.trim().isEmpty) {
      if (showAllIfEmpty) {
        _supplierSearchList.value = p.suppliers.take(50).toList();
        _searchIdx.value = 0;
      } else {
        _supplierSearchList.value = [];
      }
      return;
    }
    _supplierSearchList.value = p.suppliers.where((s) => s.toLowerCase().contains(q.toLowerCase())).take(50).toList();
    _searchIdx.value = 0;
  }

  void _startDoneBySearch(String q, {bool showAllIfEmpty = false}) {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    if (q.trim().isEmpty) {
      if (showAllIfEmpty) {
        _doneBySearchList.value = p.doneByNames.take(20).toList();
        _searchIdx.value = 0;
      } else {
        _doneBySearchList.value = [];
      }
      return;
    }
    _doneBySearchList.value = p.doneByNames.where((s) => s.toLowerCase().contains(q.toLowerCase())).take(20).toList();
    _searchIdx.value = 0;
  }

  void _onDoneBySelected(String name) {
    _isSelectingFromDropdown = true;
    setState(() {
      _doneByCtrl.text = name;
      _doneBySearchList.value = [];
    });
    _moveFocus(-1, 2); // Jump to Sup Inv No
    Future.delayed(const Duration(milliseconds: 100), () => _isSelectingFromDropdown = false);
  }

  void _onSupplierSelected(String s) {
    _isSelectingFromDropdown = true;
    _supplierCtrl.text = s;
    _supplierSearchList.value = [];
    _autoSelectFormat(s);
    _moveFocus(-1, 1); // ---> THE FIX: Jumps straight to Done By
    Future.delayed(const Duration(milliseconds: 100), () => _isSelectingFromDropdown = false);
  }

  void _autoSelectFormat(String supplierName) {
    if (supplierName.trim().isEmpty) return;

    final p = Provider.of<PharmacyProvider>(context, listen: false);

    final allNames = {
      ...p.importMappings.map((m) => m.name.replaceAll(' - EXCEL', '').replaceAll(' - PDF', '')),
      ...p.suppliers
    }.toList();

    String searchName = supplierName.trim().toLowerCase();
    String? matchedName;

    for (var name in allNames) {
      if (name.toLowerCase() == searchName) {
        matchedName = name;
        break;
      }
    }

    if (matchedName != null) {
      setState(() => _activeFormatName = matchedName);

      bool hasMapping = p.importMappings.any((m) =>
      m.name == "$matchedName - EXCEL" || m.name == "$matchedName - PDF"
      );

      if (hasMapping) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Format linked for $matchedName"), backgroundColor: Colors.green.shade700, duration: const Duration(seconds: 1)),
        );
      }
    }
  }

  int _productSearchRequestId = 0;

  void _startProductSearch(String q) {
    if (_isSelectingBatch) {
      setState(() => _isSelectingBatch = false);
    }
    _batchList.value = []; // Mutual exclusion: ensure batch dropdown is closed!
    final query = q.trim();
    final provider = Provider.of<PharmacyProvider>(context, listen: false);

    if (query.isEmpty) {
      _searchList.value = [];
      _searchIdx.value = 0;
      return;
    }

    final currentReqId = ++_productSearchRequestId;

    // 1. Instant RAM stock matches (< 1ms)
    List<Product> matches = provider.searchProducts(query);
    if (matches.isEmpty) {
      matches = [Product(id: "NEW", name: query.toUpperCase())];
    }

    _searchList.value = matches.take(50).toList();
    _searchIdx.value = 0;

    // 2. Query full 117,000+ registered product master catalog in SQLite (< 5ms)
    CatalogSearchService.instance.searchMasterCatalog(
      query,
      limit: 50,
      provider: provider,
    ).then((catalogMatches) {
      if (!mounted || currentReqId != _productSearchRequestId) return;
      if (catalogMatches.isEmpty) return;

      final Map<String, Product> merged = {};
      // Prioritize RAM products (which have batch/stock details)
      for (var prod in matches) {
        if (prod.id != "NEW") {
          merged[prod.id] = prod;
        }
      }
      // Augment with full catalog registered products
      for (var cp in catalogMatches) {
        if (!merged.containsKey(cp.id)) {
          merged[cp.id] = cp;
        }
      }

      final list = merged.values.take(50).toList();
      final cleanQ = Product.cleanProductName(query).toLowerCase();
      final bool hasExact = list.any((p) =>
          p.id != "NEW" && Product.cleanProductName(p.name).toLowerCase() == cleanQ);

      if (!hasExact) {
        list.add(Product(id: "NEW", name: query.toUpperCase()));
      }

      _searchList.value = list;
    }).catchError((e) {
      debugPrint("Purchase product master catalog search error: $e");
    });
  }

  void _startBatchSearch(int row, String q) {
    if (!_isSelectingBatch) {
      setState(() => _isSelectingBatch = true);
    }
    _searchList.value = []; // Clear product search list so dropdown doesn't conflict
    final p = Provider.of<PharmacyProvider>(context, listen: false);

    String prodName = row < _items.length ? _items[row].productName.trim() : "";
    if (prodName.isEmpty) {
      prodName = _getGridCtrl(row, 1).text.trim();
    }
    if (prodName.isEmpty) {
      _batchList.value = [];
      return;
    }

    final String targetNameLower = prodName.toLowerCase();
    final List<Product> allStock = [];
    final Set<String> seenBatches = {};

    // 1. Add active stock batches via O(1) fast lookup
    final batchesFromMap = p.getBatchesForProductName(prodName);
    for (var prod in batchesFromMap) {
      final String bKey = cleanBatch(prod.batch).toUpperCase();
      if (bKey.isNotEmpty && !seenBatches.contains(bKey)) {
        seenBatches.add(bKey);
        allStock.add(prod);
      }
    }

    // 2. Find master record for default pricing/pack/generic info
    final masterMatch = p.productMaster.firstWhere(
      (m) => m.name.trim().toLowerCase() == targetNameLower,
      orElse: () => Product(id: "", name: prodName),
    );

    if (masterMatch.batch.trim().isNotEmpty) {
      final String mbKey = cleanBatch(masterMatch.batch).toUpperCase();
      if (!seenBatches.contains(mbKey)) {
        seenBatches.add(mbKey);
        allStock.add(masterMatch);
      }
    }

    // 3. Add historical purchase batches for this product (Limit to recent 50 purchases to avoid UI thread freeze)
    try {
      for (var pur in p.purchases.take(50)) {
        for (var item in pur.items) {
          if (item.productName.trim().toLowerCase() == targetNameLower) {
            final String bKey = cleanBatch(item.batch).toUpperCase();
            if (bKey.isNotEmpty && !seenBatches.contains(bKey)) {
              seenBatches.add(bKey);
              allStock.add(Product(
                id: masterMatch.id,
                name: item.productName,
                batch: item.batch,
                expiry: item.expiry,
                mrp: item.mrp,
                purchaseRate: item.pRate,
                salePrice: item.sRate,
                packSize: item.packin,
                gstPercent: item.gstPercent,
                supplier: pur.supplierName,
                genericName: masterMatch.genericName,
              )..stock = 0);
            }
          }
        }
      }
    } catch (_) {}

    final String query = q.trim().toLowerCase();
    final matches = query.isEmpty
        ? allStock
        : allStock.where((b) => cleanBatch(b.batch).toLowerCase().contains(query)).toList();

    matches.sort((a, b) {
      int expComp = _parseExpiry(a.expiry).compareTo(_parseExpiry(b.expiry));
      if (expComp != 0) return expComp;
      return b.stock.compareTo(a.stock);
    });
    _batchList.value = matches;
    _searchIdx.value = 0;
  }

  Future<void> _openProductRegistrationDialog(String initialName) async {
    final Product? newProd = await showDialog<Product>(
      context: context,
      builder: (ctx) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: 600,
          height: 680,
          child: ProductRegistrationScreen(
            initialName: initialName,
            isCompact: true,
          ),
        ),
      ),
    );

    if (newProd != null) {
      _onProductSelected(newProd);
    }
  }

  void _onProductSelected(Product p) {
    _isSelectingFromDropdown = true;
    final int row = _focusedRowIndex;
    bool isNewRow = (row == _items.length);

    // If user selected the "+ Create New" option
    if (p.id == "NEW") {
      _searchList.value = [];
      _openProductRegistrationDialog(p.name);
      return;
    }

    final provider = Provider.of<PharmacyProvider>(context, listen: false);
    if (!provider.productMaster.any((m) => m.id == p.id)) {
      provider.productMaster.add(p);
    }

    setState(() {
      _getGridCtrl(row, 1, p.name).text = p.name;
      String bestExp = (p.expiry.isNotEmpty && p.expiry != "--/--")
          ? normalizeExpiry(p.expiry)
          : _getBestExpiryForProduct(p.id, p.name);

      if (isNewRow) {
        final it = _nextItem;
        it.productId = p.id;
        it.productName = p.name;
        it.lastPulledName = p.name;
        it.packin = p.packSize;
        it.mrp = p.mrp;
        it.pRate = p.purchaseRate;
        it.masterMrp = p.mrp;
        it.masterPRate = p.purchaseRate;
        it.masterGstPercent = p.gstPercent;
        it.masterPack = p.packSize;
        it.hsncode = p.hsnCode;
        it.gstPercent = p.gstPercent;
        it.rack = p.rack;
        it.sDiscPercent = p.sDiscPercent;
        if (bestExp != "--/--") {
          it.expiry = bestExp;
        }

        it.syncControllers();
        _items.add(it);
        _nextItem = PurchaseItemData();
        _calculateItem(_items.length - 1);
      } else {
        final it = _items[row];
        it.productId = p.id;
        it.productName = p.name;
        it.lastPulledName = p.name;
        it.masterMrp = p.mrp;
        it.masterPRate = p.purchaseRate;
        it.masterGstPercent = p.gstPercent;
        it.masterPack = p.packSize;
        it.hsncode = p.hsnCode;
        it.rack = p.rack;
        it.sDiscPercent = p.sDiscPercent;
        if ((it.expiry.isEmpty || it.expiry == "--/--") && bestExp != "--/--") {
          it.expiry = bestExp;
        }
        it.syncControllers();
        _calculateItem(row);
      }
    });

    _searchList.value = [];
    _updateHistory(p.name);
    _moveFocus(isNewRow ? _items.length - 1 : row, 2, autoOpen: true);
    Future.delayed(const Duration(milliseconds: 100), () => _isSelectingFromDropdown = false);
  }

  void _finalizeBatchSelection(Product p) {
    _isSelectingFromDropdown = true;
    setState(() {
      final row = _focusedRowIndex;
      final String batchClean = cleanBatch(p.batch);
      String normalizedExp = normalizeExpiry(p.expiry);
      if ((normalizedExp == "--/--" || normalizedExp.isEmpty) && p.name.isNotEmpty) {
        final best = _getBestExpiryForProduct(p.id, p.name);
        if (best != "--/--") normalizedExp = best;
      }
      _getGridCtrl(row, 2, batchClean).text = batchClean;
      _getGridCtrl(row, 5, normalizedExp).text = normalizedExp;
      if (row < _items.length) {
        _items[row].batch = p.batch;
        _items[row].expiry = normalizedExp;
        if (p.mrp > 0) {
          _items[row].mrp = p.mrp;
          _getGridCtrl(row, 9, p.mrp.toStringAsFixed(2)).text = p.mrp.toStringAsFixed(2);
        }
        if (p.purchaseRate > 0) {
          _items[row].pRate = p.purchaseRate;
          _getGridCtrl(row, 10, p.purchaseRate.toStringAsFixed(2)).text = p.purchaseRate.toStringAsFixed(2);
        }
        if (p.salePrice > 0) {
          _items[row].sRate = p.salePrice;
        }
        if (p.packSize > 0) {
          _items[row].packin = p.packSize;
          _getGridCtrl(row, 6, p.packSize.toString()).text = p.packSize.toString();
        }
        if (p.gstPercent > 0) {
          _items[row].gstPercent = p.gstPercent;
          _getGridCtrl(row, 15, p.gstPercent.toStringAsFixed(2)).text = p.gstPercent.toStringAsFixed(2);
        }
        _items[row].syncControllers();
        _calculateItem(row);
      }
    });
    _batchList.value = [];
    _moveFocus(_focusedRowIndex, 4);
    Future.delayed(const Duration(milliseconds: 100), () => _isSelectingFromDropdown = false);
  }

  Future<void> _promptBulkExpiryUpdate() async {
    final validItems = _items.where((it) => it.productName.trim().isNotEmpty).toList();
    if (validItems.isEmpty) {
      _showFastDialog(title: "No Items", content: "Please add or import line items into the grid first.");
      return;
    }

    final DateTime? selectedDate = await showDatePicker(
      context: context,
      initialDate: DateTime.now().add(const Duration(days: 365 * 2)),
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365 * 10)),
      helpText: "SELECT EXPIRY DATE FOR ALL LINE ITEMS",
    );

    if (selectedDate == null || !mounted) return;

    final String formattedExp = DateFormat('MM/yy').format(selectedDate);

    setState(() {
      for (int i = 0; i < _items.length; i++) {
        if (_items[i].productName.trim().isNotEmpty) {
          _items[i].expiry = formattedExp;
          _getGridCtrl(i, 5, formattedExp).text = formattedExp;
        }
      }
      _isDirty = true;
    });

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("BULK EXPIRY UPDATED: Set Expiry to '$formattedExp' for ${validItems.length} items!"),
          backgroundColor: Colors.green.shade800,
        ),
      );
    }
  }

  void _readPdfDirectly() async {
    if (_activeFormatName == null) {
      String supplierPart = _supplierCtrl.text.isNotEmpty ? " for ${_supplierCtrl.text}" : "";
      _showFastDialog(title: "Format Required", content: "Please select a Format$supplierPart from the top dropdown before reading PDF.");
      return;
    }
    _importPdfFile();
  }

  Widget _buildSmartPasteZone() {
    return Container(
      height: 48,
      decoration: BoxDecoration(
        color: const Color(0xFFF2F7FD),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.blue.shade300, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 1. Gmail Import Button (On the LEFT SIDE of Read Excel)
          InkWell(
            onTap: () {
              final app = Provider.of<AppProvider>(context, listen: false);
              app.openGmailPurchaseImport();
            },
            borderRadius: const BorderRadius.only(topLeft: Radius.circular(5), bottomLeft: Radius.circular(5)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.mark_email_unread_rounded, size: 18, color: Colors.red.shade600),
                  const SizedBox(height: 2),
                  Text("Gmail", style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.red.shade800)),
                ],
              ),
            ),
          ),
          Container(width: 1, height: 32, color: Colors.blue.shade200),

          // 2. Read Excel Button
          InkWell(
            onTap: _importExcel,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.grid_on_rounded, size: 18, color: Colors.green.shade700),
                  const SizedBox(height: 2),
                  Text("Read Excel", style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.green.shade800)),
                ],
              ),
            ),
          ),
          Container(width: 1, height: 32, color: Colors.blue.shade200),

          // 2. Paste Excel ! (Open Window) Button
          InkWell(
            onTap: _processPastedClipboardData,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: Colors.blue.shade100,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.assignment_outlined, size: 15, color: Colors.blue.shade900),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text("Paste Excel ", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.blue.shade900)),
                          Text("!", style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: Colors.blue.shade900)),
                        ],
                      ),
                      const Text("(Open Window)", style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Color(0xFF0F172A))),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Container(width: 1, height: 32, color: Colors.blue.shade200),

          // 3. Read PDF Button
          InkWell(
            onTap: _readPdfDirectly,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.picture_as_pdf_rounded, size: 18, color: Colors.red.shade700),
                  const SizedBox(height: 2),
                  Text("Read PDF", style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.red.shade800)),
                ],
              ),
            ),
          ),
          Container(width: 1, height: 32, color: Colors.blue.shade200),

          // 4. Bulk Expiry Date Updater Tool
          InkWell(
            onTap: _promptBulkExpiryUpdate,
            borderRadius: const BorderRadius.only(topRight: Radius.circular(5), bottomRight: Radius.circular(5)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.edit_calendar_rounded, size: 18, color: Colors.purple.shade700),
                  const SizedBox(height: 2),
                  Text("Bulk Expiry", style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.purple.shade900)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _processRawPastedText(String text) async {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    final rows = text.split(RegExp(r'\r?\n')).where((r) => r.trim().isNotEmpty).toList();
    if (rows.isEmpty) return;

    String delimiter = '\t';
    if (!rows[0].contains('\t') && rows[0].contains(',')) {
      delimiter = ',';
    }

    List<String> headers = rows[0].split(delimiter).map((h) => h.trim().replaceAll('"', '')).toList();
    if (headers.length < 2) {
      _showFastDialog(title: "Paste Error", content: "Invalid data format. Please copy tab-separated or comma-separated rows from Excel.");
      return;
    }

    ImportMapping? mapping;
    if (_activeFormatName != null && _activeFormatName!.trim().isNotEmpty) {
      String cleanActive = _activeFormatName!
          .replaceAll(' - EXCEL', '')
          .replaceAll(' - PDF', '')
          .trim()
          .toLowerCase();

      mapping = p.importMappings.cast<ImportMapping?>().firstWhere(
        (m) {
          if (m == null) return false;
          String cleanM = m.name
              .replaceAll(' - EXCEL', '')
              .replaceAll(' - PDF', '')
              .trim()
              .toLowerCase();
          return cleanM == cleanActive;
        },
        orElse: () => null,
      );
    }

    // Fallback to default format if no custom format exists or active format is null
    mapping ??= ImportMapping.defaultMapping();

    List<List<dynamic>> dataRows = [];
    for (int i = 1; i < rows.length; i++) {
      dataRows.add(rows[i].split(delimiter).map((cell) => cell.trim().replaceAll('"', '')).toList());
    }

    _importPastedRows(mapping, headers, dataRows);
  }

  Widget _buildGridHeader() {
    return Container(
      height: 32,
      color: const Color(0xFF37474F),
      child: Row(
        children: [
          _Hdr("Slno", tooltip: "Serial Number", width: _colWidths[0], align: TextAlign.center, isLocked: true, colIndex: 0, onResize: _onColumnResized),
          _Hdr("Product Name", tooltip: "Product Name", width: _colWidths[1], colIndex: 1, onResize: _onColumnResized),
          _Hdr("Batch", tooltip: "Batch Number", width: _colWidths[2], colIndex: 2, onResize: _onColumnResized),
          _Hdr("Rack", tooltip: "Rack Location", width: _colWidths[3], isLocked: true, colIndex: 3, onResize: _onColumnResized),
          _Hdr("HSN", tooltip: "HSN Code", width: _colWidths[4], colIndex: 4, onResize: _onColumnResized),
          _Hdr("Expiry", tooltip: "Expiry Date (MM/YY)", width: _colWidths[5], align: TextAlign.center, colIndex: 5, onResize: _onColumnResized),
          _Hdr("Pack", tooltip: "Packing Size", width: _colWidths[6], align: TextAlign.right, colIndex: 6, onResize: _onColumnResized),
          _Hdr("Qty", tooltip: "Purchased Quantity", width: _colWidths[7], align: TextAlign.right, colIndex: 7, onResize: _onColumnResized),
          _Hdr("F.Qty", tooltip: "Free Quantity", width: _colWidths[8], align: TextAlign.right, colIndex: 8, onResize: _onColumnResized),
          _Hdr("MRP", tooltip: "Maximum Retail Price", width: _colWidths[9], align: TextAlign.right, colIndex: 9, onResize: _onColumnResized),
          _Hdr("P.Rate", tooltip: "Purchase Rate", width: _colWidths[10], align: TextAlign.right, colIndex: 10, onResize: _onColumnResized),
          _Hdr("Gross", tooltip: "Gross Amount", width: _colWidths[11], align: TextAlign.right, isLocked: true, colIndex: 11, onResize: _onColumnResized),
          _Hdr("Disc%", tooltip: "Discount Percentage", width: _colWidths[12], align: TextAlign.right, colIndex: 12, onResize: _onColumnResized),
          _Hdr("DiscAmt", tooltip: "Discount Amount", width: _colWidths[13], align: TextAlign.right, colIndex: 13, onResize: _onColumnResized),
          _Hdr("Net", tooltip: "Net Amount", width: _colWidths[14], align: TextAlign.right, isLocked: true, colIndex: 14, onResize: _onColumnResized),
          _Hdr("GST%", tooltip: "GST Percentage", width: _colWidths[15], align: TextAlign.right, colIndex: 15, onResize: _onColumnResized),
          _Hdr("GSTAmt", tooltip: "GST Amount", width: _colWidths[16], align: TextAlign.right, isLocked: true, colIndex: 16, onResize: _onColumnResized),
          _Hdr("Total", tooltip: "Total Amount", width: _colWidths[17], align: TextAlign.right, isLocked: true, colIndex: 17, onResize: _onColumnResized),
          _Hdr("S.Disc%", tooltip: "Sale Discount Percentage", width: _colWidths[18], align: TextAlign.right, colIndex: 18, onResize: _onColumnResized),
          _Hdr("S.Amt", tooltip: "Sale Discount Amount", width: _colWidths[19], align: TextAlign.right, colIndex: 19, onResize: _onColumnResized),
          _Hdr("S.Rate", tooltip: "Selling Rate", width: _colWidths[20], align: TextAlign.right, isLocked: true, colIndex: 20, onResize: _onColumnResized),
          _Hdr("L.Cost", tooltip: "Landing Cost", width: _colWidths[21], align: TextAlign.right, isLocked: true, colIndex: 21, onResize: _onColumnResized),
          _Hdr("", width: _colWidths[22]),
        ],
      ),
    );
  }

  Widget _safeScrollbar({
    required ScrollController controller,
    required Widget child,
    bool thumbVisibility = false,
    double? thickness,
  }) {
    if (!controller.hasClients) return child;
    return Scrollbar(
      controller: controller,
      thumbVisibility: thumbVisibility,
      thickness: thickness,
      child: child,
    );
  }

  Widget _buildGrid() {
    return _safeScrollbar(
      controller: _verticalGridScrollCtrl,
      child: ListView.builder(
        controller: _verticalGridScrollCtrl,
        itemCount: _items.length + 1,
        itemExtent: 28.0,
        itemBuilder: (ctx, i) => RepaintBoundary(child: _buildGridRow(i)),
      ),
    );
  }

  bool _isCellModified(int row, int col) {
    if (!_isExistingEntry || _originalLoadedEntry == null) return false;
    if (row < 0 || row >= _items.length) return false;

    final currentItem = _items[row];
    if (currentItem.originalIndex == -1) return false; // Handled as new row

    final origItems = _originalLoadedEntry!.items;
    if (currentItem.originalIndex < 0 || currentItem.originalIndex >= origItems.length) return false;

    final origItem = origItems[currentItem.originalIndex];

    switch (col) {
      case 1:
        return currentItem.productName.trim().toLowerCase() != origItem.productName.trim().toLowerCase();
      case 2:
        return currentItem.batch.trim().toLowerCase() != origItem.batch.trim().toLowerCase();
      case 4:
        return currentItem.rack.trim().toLowerCase() != origItem.rack.trim().toLowerCase();
      case 5:
        return currentItem.expiry.trim() != origItem.expiry.trim();
      case 6:
        return currentItem.packin != origItem.packin;
      case 7:
        return currentItem.qty != origItem.qty;
      case 8:
        return currentItem.fQty != origItem.fQty;
      case 9:
        return (currentItem.mrp - origItem.mrp).abs() > 0.01;
      case 10:
        return (currentItem.pRate - origItem.pRate).abs() > 0.01;
      case 12:
        return (currentItem.discPercent - origItem.discPercent).abs() > 0.01;
      case 15:
        return (currentItem.gstPercent - origItem.gstPercent).abs() > 0.01;
      case 18:
        return currentItem.hsncode.trim() != origItem.hsnCode.trim();
      default:
        return false;
    }
  }

  bool _isNewRowOnExistingEntry(int row) {
    if (!_isExistingEntry || _originalLoadedEntry == null) return false;
    if (row < 0 || row >= _items.length) return false;
    return _items[row].originalIndex == -1;
  }

  Widget _buildGridRow(int row) {
    final it = _getItemAt(row);
    final isNewRow = row == _items.length;

    return ValueListenableBuilder<IntPair?>(
      valueListenable: _focusNotifier,
      builder: (context, focus, _) {
        bool isFocused = focus?.row == row;
        bool isHighlightedProduct = _highlightedRowIndices.contains(row);
        Color rowBg = isHighlightedProduct
            ? const Color(0xFFFFF9C4)
            : (isFocused ? const Color(0xFFE3F2FD) : (row % 2 == 0 ? Colors.white : const Color(0xFFF5F7F9)));

        // Highlight row in RED if Negative Margin (Landed Cost >= MRP)
        if (row < _items.length && _items[row].isNegativeMargin) {
          rowBg = Colors.red.shade100;
        }

        // Highlight background colors for read-only / calculated locked cells
        Color lockedBg = isHighlightedProduct ? const Color(0xFFFFF9C4) : const Color(0xFFF1F5F9);
        Color totalLockedBg = isHighlightedProduct ? const Color(0xFFFFF9C4) : const Color(0xFFEFF6FF);
        Color slnoBg = isHighlightedProduct ? const Color(0xFFFFF9C4) : const Color(0xFFF8FAFC);

        return DeletedEntryStyle.strikethroughRow(
          isDeleted: _isDeleted,
          child: Container(
            height: 28,
            decoration: BoxDecoration(
              color: _isDeleted ? Colors.transparent : rowBg,
              border: Border(bottom: BorderSide(color: Colors.grey.shade300, width: 0.5)),
            ),
            child: Row(
              children: [
                _GridCell("${row + 1}", width: _colWidths[0], align: TextAlign.center, bgColor: _isDeleted ? Colors.transparent : slnoBg, isDeleted: _isDeleted),
                _buildEditableCell(row, 1),
                _buildEditableCell(row, 2),
                _GridCell(it.rack.toUpperCase(), width: _colWidths[3], bgColor: _isDeleted ? Colors.transparent : lockedBg, isDeleted: _isDeleted),
                _buildEditableCell(row, 4),
                _buildEditableCell(row, 5, formatter: _ExpiryFormatter()),
                _buildEditableCell(row, 6, isNumeric: true),
                _buildEditableCell(row, 7, isNumeric: true),
                _buildEditableCell(row, 8, isNumeric: true),
                _buildEditableCell(row, 9, isNumeric: true),
                _buildEditableCell(row, 10, isNumeric: true),
                _GridCell(_fmt(it.gross), width: _colWidths[11], align: TextAlign.right, bgColor: _isDeleted ? Colors.transparent : lockedBg, isDeleted: _isDeleted),
                _buildEditableCell(row, 12, isNumeric: true),
                _buildEditableCell(row, 13, isNumeric: true),
                _GridCell(_fmt(it.net), width: _colWidths[14], align: TextAlign.right, bgColor: _isDeleted ? Colors.transparent : lockedBg, isDeleted: _isDeleted),
                _buildEditableCell(row, 15, isNumeric: true),
                _GridCell(_fmt(it.gstAmt), width: _colWidths[16], align: TextAlign.right, bgColor: _isDeleted ? Colors.transparent : lockedBg, isDeleted: _isDeleted),
                _GridCell(_fmt(it.total), width: _colWidths[17], align: TextAlign.right, fontWeight: FontWeight.bold, color: Colors.blue.shade900, bgColor: _isDeleted ? Colors.transparent : totalLockedBg, isDeleted: _isDeleted),
                _buildEditableCell(row, 18, isNumeric: true),
                _buildEditableCell(row, 19, isNumeric: true),
                _GridCell(_fmt(it.sRate), width: _colWidths[20], align: TextAlign.right, bgColor: _isDeleted ? Colors.transparent : lockedBg, isDeleted: _isDeleted),
                _GridCell(_fmt(it.lCost), width: _colWidths[21], align: TextAlign.right, bgColor: _isDeleted ? Colors.transparent : lockedBg, isDeleted: _isDeleted),
                Container(
                  width: _colWidths[22],
                  alignment: Alignment.center,
                  child: isNewRow ? null : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.info_outline_rounded, size: 14, color: Colors.blueGrey),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      tooltip: "Live Math Breakdown",
                      onPressed: () => _showPurchaseItemMathBreakdown(it),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      icon: const Icon(Icons.close, size: 14, color: Colors.red),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: () {
                        _saveUndoState();
                        setState(() {
                          _items.removeAt(row).dispose();
                          _calculateFooter();
                        });
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        );
      }
    );
  }

  Widget _buildEditableCell(int row, int col, {bool isNumeric = false, TextInputFormatter? formatter}) {
    final actualFocusNode = _getGridFocusNode(row, col);
    final ctrl = _getGridCtrl(row, col);

    return ListenableBuilder(
      listenable: Listenable.merge([actualFocusNode, ctrl, _focusNotifier]),
      builder: (context, _) {
        bool isActive = (_focusNotifier.value?.row == row && _focusNotifier.value?.col == col) || actualFocusNode.hasFocus;
        bool hasError = _errorCells[row]?.contains(col) ?? false;

        Color? customCellBg;
        Color textColor = Colors.black;

        if (col == 12) {
          final it = _getItemAt(row);
          final text = ctrl.text.trim();
          bool hasValue = text.isNotEmpty || row < _items.length || it.productName.isNotEmpty;
          if (hasValue) {
            double discVal = double.tryParse(text) ?? it.discPercent;
            DiscountColorInfo info = _getDiscountColorInfo(discVal);
            customCellBg = info.bgColor;
            textColor = info.textColor;
          }
        } else if (col == 5) {
          final text = ctrl.text.trim();
          if (text.isNotEmpty && text != "--/--") {
            ExpiryStyle? style = _getExpiryStyle(text);
            if (style != null) {
              customCellBg = style.bgColor;
              textColor = style.textColor;
            }
          }
        } else if (col == 6 && row < _items.length) {
          if (_items[row].hasPackAnomaly) {
            customCellBg = Colors.red.shade50;
            textColor = Colors.red.shade800;
          }
        } else if (col == 10 && row < _items.length) {
          if (_items[row].isLowMargin) {
            customCellBg = Colors.white;
            textColor = Colors.red.shade800;
          }
        }

        // Apply Real-time Edit Highlighting for Existing Saved Entries
        if (_isExistingEntry && row < _items.length) {
          if (_isNewRowOnExistingEntry(row)) {
            customCellBg = const Color(0xFFDCFCE7); // Soft Green for new row
            textColor = Colors.green.shade900;
          } else if (_isCellModified(row, col)) {
            customCellBg = const Color(0xFFFEF3C7); // Soft Amber for modified cell
            textColor = Colors.amber.shade900;
          }
        }

        // Evaluate Dynamic Purchase Validation Rules
        final provider = Provider.of<PharmacyProvider>(context, listen: false);
        final dynamicStyle = _evalDynamicRuleColor(provider, _getItemAt(row), col, ctrl.text.trim());
        if (dynamicStyle != null) {
          customCellBg = dynamicStyle.bg;
          textColor = dynamicStyle.text;
        }

        Widget cellChild;
        bool isEditableCol = _navCols.contains(col) || col == 15;

        if (isEditableCol) {
          cellChild = ErpGridTextField(
            controller: ctrl,
            focusNode: actualFocusNode,
            textAlign: isNumeric ? TextAlign.right : (col == 5 ? TextAlign.center : TextAlign.left),
            onNavigatePrevious: () {
              int curIdx = _navCols.indexOf(col);
              if (curIdx > 0) {
                _moveFocus(row, _navCols[curIdx - 1], autoOpen: _navCols[curIdx - 1] == 2);
              } else if (curIdx == 0 && row > 0) {
                _moveFocus(row - 1, _navCols.last);
              } else if (curIdx == -1) {
                int prevCol = _navCols.lastWhere((c) => c < col, orElse: () => _navCols.first);
                _moveFocus(row, prevCol);
              }
            },
            onNavigateNext: () {
              int curIdx = _navCols.indexOf(col);
              if (curIdx != -1 && curIdx < _navCols.length - 1) {
                _moveFocus(row, _navCols[curIdx + 1], autoOpen: row == _items.length && (_navCols[curIdx + 1] == 1 || _navCols[curIdx + 1] == 2));
              } else if (curIdx == _navCols.length - 1 && row < _items.length) {
                _moveFocus(_items.length, 1, autoOpen: true);
              } else if (curIdx == -1) {
                int nextCol = _navCols.firstWhere((c) => c > col, orElse: () => -1);
                if (nextCol != -1) {
                  _moveFocus(row, nextCol);
                } else {
                  _moveFocus(row < _items.length ? row + 1 : _items.length, 1, autoOpen: true);
                }
              }
            },
            onNavigateUp: () {
              final bool isSupplierActive = _supplierSearchList.value.isNotEmpty;
              final bool isDoneByActive = _doneBySearchList.value.isNotEmpty;
              final bool isBatchActive = _isSelectingBatch && _batchList.value.isNotEmpty;
              final bool isSearchActive = _searchList.value.isNotEmpty;
              final bool isOverlayOpen = isSupplierActive || isDoneByActive || isBatchActive || isSearchActive;
              if (isOverlayOpen) {
                final list = isSupplierActive ? _supplierSearchList.value
                    : isDoneByActive ? _doneBySearchList.value
                    : isBatchActive ? _batchList.value
                    : _searchList.value;
                if (list.isNotEmpty) {
                  _searchIdx.value = (_searchIdx.value - 1).clamp(0, list.length - 1);
                  _scrollToIdx(_searchIdx.value);
                }
                return;
              }
              if (row > 0) {
                _moveFocus(row - 1, col);
              } else {
                _moveFocus(-1, 0);
              }
            },
            onNavigateDown: () {
              final bool isSupplierActive = _supplierSearchList.value.isNotEmpty;
              final bool isDoneByActive = _doneBySearchList.value.isNotEmpty;
              final bool isBatchActive = _isSelectingBatch && _batchList.value.isNotEmpty;
              final bool isSearchActive = _searchList.value.isNotEmpty;
              final bool isOverlayOpen = isSupplierActive || isDoneByActive || isBatchActive || isSearchActive;
              if (isOverlayOpen) {
                final list = isSupplierActive ? _supplierSearchList.value
                    : isDoneByActive ? _doneBySearchList.value
                    : isBatchActive ? _batchList.value
                    : _searchList.value;
                if (list.isNotEmpty) {
                  _searchIdx.value = (_searchIdx.value + 1).clamp(0, list.length - 1);
                  _scrollToIdx(_searchIdx.value);
                }
                return;
              }
              if (row < _items.length) {
                _moveFocus(row + 1, col);
              }
            },
            onSubmitted: (_) => _onFieldSubmitted(row, col),
            onTap: () {
              final bool isAlreadyFocused = (_focusNotifier.value?.row == row && _focusNotifier.value?.col == col) && actualFocusNode.hasFocus;

              if (!isAlreadyFocused) {
                _moveFocus(row, col, autoOpen: (col == 2) && ctrl.text.trim().isEmpty);
                FocusScope.of(context).requestFocus(actualFocusNode);
                if (ctrl.text.trim().isNotEmpty) {
                  ctrl.selection = TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);
                }
              } else {
                FocusScope.of(context).requestFocus(actualFocusNode);
                if (col == 1) {
                  _batchList.value = [];
                  if (ctrl.text.trim().isNotEmpty) {
                    _startProductSearch(ctrl.text);
                  } else {
                    _searchList.value = [];
                  }
                } else if (col == 2) {
                  _searchList.value = [];
                  if (ctrl.text.trim().isEmpty) {
                    _startBatchSearch(row, "");
                  }
                }
              }
            },
            onChanged: (v) {
              if (_errorCells[row]?.contains(col) == true) {
                setState(() => _errorCells[row]?.remove(col));
              }
              if (col == 1) {
                if (v.trim().isEmpty) {
                  final it = _getItemAt(row);
                  it.productName = "";
                  it.productId = "";
                  _searchList.value = [];
                } else {
                  _startProductSearch(v);
                }
              } else if (col == 2) {
                _startBatchSearch(row, v);
              } else {
                _onBlur(row, col, v);
              }
            },
            inputFormatters: [
              if (formatter != null) formatter,
              if (isNumeric) FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              if (!isNumeric && formatter == null && col != 1 && col != 4) UpperCaseTextFormatter(),
            ],
            style: DeletedEntryStyle.textStyle(
              isDeleted: _isDeleted,
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: customCellBg != null ? textColor : const Color(0xFF0F172A),
            ),
            decoration: InputDecoration(
              border: InputBorder.none,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              hintText: col == 1 && row == _items.length ? "Search Product..." : "",
              hintStyle: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: Color(0xFF475569)),
            ),
          );
        } else {
          final String displayText = ctrl.text.isEmpty && col == 1 && row == _items.length ? "Search Product..." : ctrl.text;
          final bool isHint = ctrl.text.isEmpty && col == 1 && row == _items.length;

          String? cellTooltip;
          bool hasChanged = false;
          bool isIncreased = false;

          if (row < _items.length) {
            final item = _items[row];
            if (col == 1) {
              final text = ctrl.text.trim();
              final pName = text.isNotEmpty ? text : item.productName.trim();
              if (pName.isNotEmpty) {
                final p = Provider.of<PharmacyProvider>(context, listen: false);
                bool existsInMaster = p.productMaster.any(
                  (m) => m.name.trim().toLowerCase() == pName.toLowerCase(),
                );
                if (!existsInMaster) {
                  cellTooltip = "⚠️ '$pName' is not in Product Master! Link or register this product.";
                }
              }
            } else if (col == 9 && item.hasMrpChanged) {
              hasChanged = true;
              isIncreased = item.isMrpIncreased;
              cellTooltip = "MRP Changed! Old Master MRP: ₹${item.masterMrp!.toStringAsFixed(2)}";
            } else if (col == 6) {
              if (item.hasPackAnomaly) {
                cellTooltip = "⚠️ Potential Pack Error: MRP increased significantly (+${((item.mrp - item.masterMrp!) / item.masterMrp! * 100).toStringAsFixed(0)}%), but pack size was not adjusted (master pack: ${item.masterPack}).";
              }
            } else if (col == 10) {
              if (item.isLowMargin) {
                cellTooltip = "⚠️ Low Margin: ${item.profitPctNoDisc.toStringAsFixed(1)}% (< 23.7%)";
              }
            } else if (col == 15 && item.hasGstMismatch) {
              cellTooltip = "Invoice GST: ${item.gstPercent.toStringAsFixed(1)}% (Master GST: ${item.masterGstPercent?.toStringAsFixed(1)}%)";
            }
          }

          Widget textWidget;
          if (hasChanged) {
            final String arrowSymbol = isIncreased ? " ▲" : " ▼";
            final Color arrowColor = isIncreased ? Colors.red : Colors.green;

            textWidget = RichText(
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
              text: TextSpan(
                style: DeletedEntryStyle.textStyle(
                  isDeleted: _isDeleted,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: isHint ? Colors.grey : textColor,
                ).copyWith(fontFamily: DefaultTextStyle.of(context).style.fontFamily),
                children: [
                  TextSpan(text: displayText),
                  TextSpan(
                    text: arrowSymbol,
                    style: TextStyle(color: arrowColor, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            );
          } else {
            textWidget = Text(
              displayText,
              style: DeletedEntryStyle.textStyle(
                isDeleted: _isDeleted,
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: isHint ? Colors.grey : textColor,
              ),
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
            );
          }

          if (cellTooltip != null) {
            textWidget = Tooltip(
              message: cellTooltip,
              child: textWidget,
            );
          }

          cellChild = InkWell(
            onTap: () {
              _moveFocus(row, col, autoOpen: col == 2 || ctrl.text.trim().isEmpty);
            },
            child: Container(
              alignment: isNumeric ? Alignment.centerRight : (col == 5 ? Alignment.center : Alignment.centerLeft),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: textWidget,
            ),
          );
        }

        Widget content = Container(
          decoration: BoxDecoration(
            border: isActive ? Border.all(color: Colors.blue.shade800, width: 1.5) : null,
            color: hasError
                ? Colors.red.shade50
                : (customCellBg ?? (isActive ? Colors.white : null)),
          ),
          child: (col == 1 || col == 2)
              ? CompositedTransformTarget(
                  link: ((isActive || _focusedRowIndex == row) && col == 1) ? _searchLayer : (((isActive || _focusedRowIndex == row) && col == 2) ? _batchLayer : LayerLink()),
                  child: cellChild,
                )
              : cellChild,
        );

        return Container(
          width: _colWidths[col],
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: Colors.grey.shade300, width: 0.5)),
          ),
          child: content,
        );
      },
    );
  }

  Widget _buildGridSummary() {
    return Container(
      height: 24,
      color: const Color(0xFF455A64),
      child: Row(
        children: [
          SizedBox(width: _colWidths[0]! + _colWidths[1]!),
          const Text(" TOTALS: ", style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  Widget _recentPurchasesList() {
    return Selector<PharmacyProvider, List<PurchaseEntry>>(
      selector: (_, p) => p.purchases,
      builder: (context, purchases, child) {
        final Set<String> seenNos = {};
        final List<PurchaseEntry> recent = [];

        final sourceList = _recentPurchasesIncludingDeleted.isNotEmpty
            ? _recentPurchasesIncludingDeleted
            : purchases;

        final sortedPurchases = List<PurchaseEntry>.from(sourceList);
        sortedPurchases.sort((a, b) {
          final int noA = int.tryParse(cleanEntryNo(a.entryNo)) ?? 0;
          final int noB = int.tryParse(cleanEntryNo(b.entryNo)) ?? 0;
          if (noA != noB) return noB.compareTo(noA);
          return b.date.compareTo(a.date);
        });

        for (var p in sortedPurchases) {
          final cleanNo = cleanEntryNo(p.entryNo);
          if (seenNos.add(cleanNo)) {
            recent.add(p);
            if (recent.length >= 25) break;
          }
        }

        if (recent.isEmpty) {
          // A fresh counter downloads products first; recent entries arrive after that.
          return Center(
            child: ValueListenableBuilder<double>(
              valueListenable: SupabaseSyncService.instance.syncProgressNotifier,
              builder: (_, __, ___) => Text(
                SupabaseSyncService.instance.isSyncing
                    ? "Syncing from cloud... recent entries will appear here"
                    : "No Recent Entries",
                style: const TextStyle(fontSize: 10, color: Colors.grey, fontStyle: FontStyle.italic),
              ),
            ),
          );
        }

        return ListView.builder(
          itemCount: recent.length,
          itemBuilder: (ctx, i) {
            final e = recent[i];
            final cleanNo = cleanEntryNo(e.entryNo);
            return InkWell(
              onTap: () => _loadPurchaseData(e.entryNo),
              child: DeletedEntryStyle.strikethroughRow(
                isDeleted: e.isDeleted,
                child: Container(
                  height: 24,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: Colors.grey.shade200)),
                  ),
                  child: Row(children: [
                    Expanded(
                      flex: 2,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              cleanNo,
                              overflow: TextOverflow.ellipsis,
                              style: DeletedEntryStyle.textStyle(
                                isDeleted: e.isDeleted,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (e.isDeleted) ...[
                            const SizedBox(width: 2),
                            Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: DeletedEntryStyle.deletedBadge())),
                          ],
                        ],
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Center(
                        child: DeletedEntryStyle.terminalBadge(e.terminalId, isDeleted: e.isDeleted),
                      ),
                    ),
                    Expanded(
                      flex: 3,
                      child: Text(
                        e.supplierName,
                        style: DeletedEntryStyle.textStyle(isDeleted: e.isDeleted, fontSize: 10, fontWeight: FontWeight.w500),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Text(
                        _fmt(e.grandTotal),
                        textAlign: TextAlign.right,
                        style: DeletedEntryStyle.textStyle(isDeleted: e.isDeleted, fontSize: 10, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ]),
                ),
              ),
            );
          },
        );
      }
    );
  }

  Widget _purchaseHistoryList() {
    if (_productHistory.isEmpty) {
      return Center(
        child: Text(
          "Select a product to view purchase history",
          style: TextStyle(fontSize: 10, color: Colors.grey.shade600, fontStyle: FontStyle.italic),
        ),
      );
    }
    return ListView.builder(
      itemCount: _productHistory.length,
      itemBuilder: (ctx, i) {
        final h = _productHistory[i];
        final double currentPRate = (_focusedRowIndex >= 0 && _focusedRowIndex < _items.length) ? _items[_focusedRowIndex].pRate : 0.0;
        final double historicPRate = (h['p_rate'] as num?)?.toDouble() ?? 0.0;

        Color rateColor = Colors.black87;
        if (currentPRate > 0 && historicPRate > 0) {
          if (currentPRate > historicPRate) {
            rateColor = Colors.red.shade700; // Rate hike alert
          } else if (currentPRate < historicPRate) {
            rateColor = Colors.green.shade700; // Price drop discount
          }
        }

        return Container(
          height: 22,
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: Colors.grey.shade200))),
          child: Row(children: [
            SizedBox(width: 65, child: Text(() { final dt = DateTime.tryParse(h['date']?.toString() ?? ''); return dt != null ? DateFormat('dd/MM/yy').format(dt) : (h['date']?.toString() ?? ''); }(), style: const TextStyle(fontSize: 10))),
            SizedBox(width: 45, child: Text(h['entry_no'], style: const TextStyle(fontSize: 10))),
            Expanded(flex: 2, child: Text(h['supplier_name'], style: const TextStyle(fontSize: 10), overflow: TextOverflow.ellipsis)),
            SizedBox(width: 50, child: Text(_fmt(h['mrp']), textAlign: TextAlign.right, style: const TextStyle(fontSize: 10))),
            SizedBox(width: 50, child: Text(_fmt(historicPRate), textAlign: TextAlign.right, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: rateColor))),
            SizedBox(width: 35, child: Text("${h['f_qty']}", textAlign: TextAlign.right, style: const TextStyle(fontSize: 10))),
            SizedBox(width: 35, child: Text("${h['disc_percent']}", textAlign: TextAlign.right, style: const TextStyle(fontSize: 10))),
            SizedBox(width: 60, child: Text(_fmt(h['l_cost']), textAlign: TextAlign.right, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.blue.shade900))),
          ]),
        );
      },
    );
  }

  Widget _totalCalculationSection() {
    return ValueListenableBuilder<double>(
      valueListenable: _grandTotalNotifier,
      builder: (context, total, _) {
        return SizedBox(
          width: 270,
          child: Column(children: [
            _calcRow("Sub Total:", _subTotalCtrl, readOnly: true),
            _calcRow("Discount:", _footerDiscAmtCtrl, pct: _footerDiscPctCtrl, pctFocus: _footerDiscPctFocus, amtFocus: _footerDiscAmtFocus),
            _calcRow("Other Chg:", _otherChargeAmtCtrl, pct: _otherChargePctCtrl, pctFocus: _otherChargePctFocus, amtFocus: _otherChargeAmtFocus),
            _calcRow("Less CrNote:", _lessCrNoteCtrl),
            _calcRow("Round Off:", _roundOffCtrl, readOnly: true),
            const Divider(height: 4, thickness: 1, color: Colors.black26),
            Row(children: [
              Text(
                "GRAND TOTAL:",
                style: DeletedEntryStyle.textStyle(
                  isDeleted: _isDeleted,
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  color: Colors.blue,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    "₹ ${_fmt(total)}",
                    style: DeletedEntryStyle.textStyle(
                      isDeleted: _isDeleted,
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: Colors.blue,
                    ),
                  ),
                ),
              ),
            ]),
          ]),
        );
      }
    );
  }

  /// Asks, once per imported bill, whether it should change stock. The default follows the stock start date.
  Future<void> _askImportStockEffect() async {
    if (_importStockEffect != null || _askingImportStockEffect || !mounted) return;
    _askingImportStockEffect = true;
    try {
      final start = SupabaseSyncService.stockStartDate.value;
      final d = _date;
      final entry = '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final olderThanStart = start.isNotEmpty && entry.compareTo(start) < 0;
      final choice = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('Imported bill: change stock?'),
          content: Text(
            olderThanStart
                ? 'This bill is dated $entry, before the stock start date ($start). By default it is accounts-only.'
                : 'Should this imported bill add its quantities to stock?\n\nChoose NO for old bills whose goods are already counted in your stock.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'off'),
              child: Text(olderThanStart ? "NO - ACCOUNTS ONLY (default)" : "NO - ACCOUNTS ONLY"),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, 'on'),
              child: Text(olderThanStart ? 'YES - ADD TO STOCK' : 'YES - ADD TO STOCK (default)'),
            ),
          ],
        ),
      );
      if (mounted) setState(() => _importStockEffect = choice);
    } finally {
      _askingImportStockEffect = false;
    }
  }

  void _resetGridAndInvoiceFieldsForImport() {
    for (var it in _items) {
      it.dispose();
    }
    _nextItem.dispose();
    _items.clear();
    _errorCells.clear();
    _discountInteractedRows.clear();
    _nextItem = PurchaseItemData();
  }

  void _finalizeImportAfterMapping(List<PurchaseItem>? mappedItems, List<PurchaseItem> importedItems, List<PurchaseItem> validItems) {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    unawaited(_askImportStockEffect());
    if (mappedItems != null && mappedItems.isNotEmpty) {
      String norm(String s) => s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

      for (var mapped in mappedItems) {
        for (var original in importedItems) {
          if (original.id == "UNKNOWN") {
            bool match = false;

            // 1. Primary Match: Match by External Description (Unique Wholesaler Item Name)
            String origExtName = norm(original.externalName.isNotEmpty ? original.externalName : original.productName);
            String mapExtName = norm(mapped.externalName.isNotEmpty ? mapped.externalName : mapped.productName);

            if (origExtName.isNotEmpty && origExtName == mapExtName) {
              match = true;
            }
            // 2. Secondary Match: Match by External Code ONLY if external names match or are empty
            else if (mapped.externalCode.isNotEmpty &&
                     original.externalCode.isNotEmpty &&
                     mapped.externalCode.trim() == original.externalCode.trim()) {
              if (origExtName.isEmpty || origExtName == mapExtName) {
                match = true;
              }
            }

            if (match) {
              original.id = mapped.id;
              original.productName = mapped.productName;
              original.mrp = mapped.mrp > 0 ? mapped.mrp : original.mrp;
              original.gstPercent = mapped.gstPercent > 0 ? mapped.gstPercent : original.gstPercent;
              original.packin = mapped.packin > 0 ? mapped.packin : original.packin;
              original.rack = mapped.rack.isNotEmpty ? mapped.rack : original.rack;
              original.hsnCode = mapped.hsnCode.isNotEmpty ? mapped.hsnCode : original.hsnCode;
              original.sDiscPercent = mapped.sDiscPercent;

              if (original.mrp <= 0) {
                final provider = Provider.of<PharmacyProvider>(context, listen: false);
                final pm = provider.productMaster.cast<Product?>().firstWhere(
                  (prod) => prod != null && (prod.id == original.id || prod.name.trim().toLowerCase() == original.productName.trim().toLowerCase()),
                  orElse: () => null,
                );
                if (pm != null && pm.mrp > 0) {
                  original.mrp = pm.mrp;
                }
              }

              if (!validItems.contains(original)) {
                validItems.add(original);
              }
              break; // Prevent mapped item from overwriting other distinct rows!
            }
          }
        }
      }

      // Fallback: If matching didn't catch all mapped items, append remaining mapped items directly
      for (var mapped in mappedItems) {
        if (mapped.id.isNotEmpty && mapped.id != "UNKNOWN") {
          bool alreadyInValid = validItems.any((v) => v.id == mapped.id && v.batch == mapped.batch);
          if (!alreadyInValid) {
            validItems.add(mapped);
          }
        }
      }
    }

    if (validItems.isNotEmpty) {
      setState(() {
        _resetGridAndInvoiceFieldsForImport();

        // Preserve current supplier text if already entered
        if (_supplierCtrl.text.trim().isEmpty && _activeFormatName != null && _activeFormatName!.trim().isNotEmpty) {
          _supplierCtrl.text = _activeFormatName!;
        }

        for (var item in validItems) {
          final matchedPm = p.productMaster.cast<Product?>().firstWhere(
            (pm) => pm != null && (pm.id == item.id || pm.name.trim().toLowerCase() == item.productName.trim().toLowerCase() || pm.name.trim().toLowerCase() == item.externalName.trim().toLowerCase()),
            orElse: () => null,
          );

          String displayName = item.productName.trim().isNotEmpty
              ? item.productName
              : (item.externalName.trim().isNotEmpty ? item.externalName : 'Item');

          final it = PurchaseItemData()
            ..productId = item.id.isNotEmpty && item.id != "UNKNOWN" ? item.id : (matchedPm?.id ?? "")
            ..productName = matchedPm?.name ?? displayName
            ..batch = item.batch
            ..rack = item.rack.isNotEmpty ? item.rack : (matchedPm?.rack ?? "")
            ..hsncode = item.hsnCode.isNotEmpty ? item.hsnCode : (matchedPm?.hsnCode ?? "")
            ..expiry = item.expiry
            ..packin = item.packin > 0 ? item.packin : (matchedPm?.packSize ?? 1)
            ..qty = item.qty
            ..fQty = item.fQty
            ..mrp = item.mrp > 0 ? item.mrp : (matchedPm?.mrp ?? 0.0)
            ..pRate = item.pRate > 0 ? item.pRate : (matchedPm?.purchaseRate ?? 0.0)
            ..masterMrp = matchedPm?.mrp
            ..masterPRate = matchedPm?.purchaseRate
            ..masterPack = matchedPm?.packSize
            ..discPercent = item.discPercent
            ..gstPercent = item.gstPercent > 0 ? item.gstPercent : (matchedPm?.gstPercent ?? 12.0)
            ..masterGstPercent = matchedPm?.gstPercent
            ..sDiscPercent = item.sDiscPercent;

          it.recalculate(isGstMode: _gstMode == 1);
          it.syncControllers();
          _discountInteractedRows.add(it.uuid);
          _items.add(it);
        }

        _isBulkUpdating = true;
        for (int i = 0; i < _items.length; i++) {
          _calculateItem(i);
        }
        _isBulkUpdating = false;
        _calculateTotals();
      });

      _calculateFooter();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Imported ${validItems.length} items instantly"), backgroundColor: Colors.green));
    }
  }

  int _getFirstBlankProductRowIndex() {
    for (int i = 0; i < _items.length; i++) {
      if (_items[i].productName.trim().isEmpty) return i;
    }
    return _items.length;
  }

  void _onFieldSubmitted(int row, int col) {
    // ---> THE FIX: Catch the Header Jumps FIRST before checking column numbers <---
    if (row == -1) {
      if (col == 0) {
        _moveFocus(-1, 1); // Supplier -> Done By
      } else if (col == 1) {
        _moveFocus(-1, 2); // Done By -> Sup Inv No
      } else if (col == 2) {
        _moveFocus(-1, 3); // Sup Inv No -> Inv Total
      } else if (col == 3) {
        _moveFocus(_getFirstBlankProductRowIndex(), 1, autoOpen: true); // Inv Total -> New Blank Line
      } else {
        _moveFocus(_getFirstBlankProductRowIndex(), 1, autoOpen: true);
      }
      return; // Stop here so it doesn't run the grid code below!
    }

    // --- GRID JUMPS BELOW ---
    if (col == 1) {
      String typedText = _getGridCtrl(row, 1).text.trim();

      if (_searchList.value.isNotEmpty) {
        _onProductSelected(_searchList.value[_searchIdx.value]);
      }
      else if (typedText.isEmpty && row == _items.length) {
        // Drop down to footer when finishing purchase entry
        _footerDiscPctFocus.requestFocus();
      }
      else if (typedText.isNotEmpty) {
        final p = Provider.of<PharmacyProvider>(context, listen: false);
        final matches = p.searchProducts(typedText, includeGenerics: false);

        if (matches.isNotEmpty) {
          _onProductSelected(matches.first);
        } else {
          _moveFocus(row, 2, autoOpen: true);
        }
      } else {
        int curIdx = _navCols.indexOf(col);
        if (curIdx != -1 && curIdx < _navCols.length - 1) {
          _moveFocus(row, _navCols[curIdx + 1], autoOpen: _navCols[curIdx + 1] == 1 || _navCols[curIdx + 1] == 2);
        }
      }
    }
    else if (col == 2) {
      String typed = _getGridCtrl(row, 2).text.trim().toUpperCase();

      if (_batchList.value.isNotEmpty) {
        final selected = _batchList.value[_searchIdx.value];
        final exactIdx = _batchList.value.indexWhere((b) => b.batch.toUpperCase() == typed);
        if (exactIdx != -1) {
          _finalizeBatchSelection(_batchList.value[exactIdx]);
        } else {
          _finalizeBatchSelection(selected);
        }
        return;
      }

      final p = Provider.of<PharmacyProvider>(context, listen: false);
      String prodName = row < _items.length ? _items[row].productName.trim() : "";
      if (prodName.isEmpty) {
        prodName = _getGridCtrl(row, 1).text.trim();
      }

      final availableBatches = p.products.where((it) => it.name.toLowerCase() == prodName.toLowerCase()).toList();
      final match = availableBatches.where((b) => b.batch.toUpperCase() == typed).toList();

      if (match.isNotEmpty) {
        _finalizeBatchSelection(match.first);
      } else if (typed.isEmpty) {
        if (availableBatches.isNotEmpty) {
          availableBatches.sort((a, b) => _parseExpiry(a.expiry).compareTo(_parseExpiry(b.expiry)));
          _finalizeBatchSelection(availableBatches.first);
        } else {
          _moveFocus(row, 4);
        }
      } else {
        if (row < _items.length) {
          _items[row].batch = typed;
          if ((_items[row].expiry.isEmpty || _items[row].expiry == "--/--") && _items[row].productName.isNotEmpty) {
            final bestExp = _getBestExpiryForProduct(_items[row].productId, _items[row].productName);
            if (bestExp != "--/--") {
              _items[row].expiry = bestExp;
              _items[row].syncControllers();
            }
          }
        }
        _moveFocus(row, 4);
      }
    }
    else {
      int curIdx = _navCols.indexOf(col);
      if (curIdx != -1 && curIdx < _navCols.length - 1) {
        _moveFocus(row, _navCols[curIdx + 1], autoOpen: row == _items.length && (_navCols[curIdx + 1] == 1 || _navCols[curIdx + 1] == 2));
      } else if (col == 15) {
        _moveFocus(row < _items.length - 1 ? row + 1 : _items.length, 1, autoOpen: true);
      } else {
        // Reached the end of the line. Jump straight to the blank line!
        _moveFocus(_items.length, 1, autoOpen: true);
      }
    }
  }

  void _showManualMappingDialog(PharmacyProvider p, {ImportMapping? initialMapping, int? index}) {
    final windowId = initialMapping == null ? "manual_mapping_new" : "manual_mapping_${initialMapping.name}";
    Provider.of<MdiController>(context, listen: false).openWindow(
      MdiWindow(
        id: windowId,
        title: initialMapping == null ? "Create Manual Mapping" : "Edit Manual Mapping",
        width: 600,
        height: 600,
        content: DynamicExcelMappingDialog(
          excelHeaders: const [],
          filePath: initialMapping == null ? "manual" : "manual_edit",
          provider: p,
          initialMapping: initialMapping,
          mappingIndex: index,
          closeWindow: (_) {
            Provider.of<MdiController>(context, listen: false).closeWindow(windowId);
          },
          onImportComplete: (newMapping) {
            Provider.of<MdiController>(context, listen: false).closeWindow(windowId);
            setState(() => _activeFormatName = newMapping.name.replaceAll(' - EXCEL', '').replaceAll(' - PDF', ''));
          },
        ),
      ),
    );
  }

  void _showFormatTypePicker(PharmacyProvider p) {
    Provider.of<MdiController>(context, listen: false).openWindow(
      MdiWindow(
        id: "format_type_picker",
        title: "Create New Format",
        width: 400,
        height: 250,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.table_chart, color: Colors.blue),
              title: const Text("Excel / CSV Format"),
              onTap: () {
                Provider.of<MdiController>(context, listen: false).closeWindow("format_type_picker");
                _showManualMappingDialog(p);
              },
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.picture_as_pdf, color: Colors.red),
              title: const Text("Visual PDF Format"),
              onTap: () {
                Provider.of<MdiController>(context, listen: false).closeWindow("format_type_picker");
                _startNewPdfMapping(p);
              },
            ),
          ],
        ),
      ),
    );
  }

  void _startNewPdfMapping(PharmacyProvider p) {
    showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => PdfVisualMapperDialog(
          currentSupplier: _supplierCtrl.text,
          onImportReady: (mapping, headers, rows, isSilent) {
            Navigator.pop(ctx);
            if (isSilent) {
              setState(() => _activeFormatName = mapping.name.replaceAll(' - EXCEL', '').replaceAll(' - PDF', ''));
            } else {
              Provider.of<MdiController>(context, listen: false).openWindow(
                MdiWindow(
                  id: "pdf_visual_mapping",
                  title: "Visual PDF Mapping",
                  width: 600,
                  height: 600,
                  content: DynamicExcelMappingDialog(
                    excelHeaders: headers,
                    filePath: "pdf_visual",
                    provider: p,
                    initialMapping: mapping,
                    closeWindow: (_) {
                      Provider.of<MdiController>(context, listen: false).closeWindow("pdf_visual_mapping");
                    },
                    onImportComplete: (finalMapping) {
                      Provider.of<MdiController>(context, listen: false).closeWindow("pdf_visual_mapping");
                      setState(() => _activeFormatName = finalMapping.name.replaceAll(' - EXCEL', '').replaceAll(' - PDF', ''));
                    },
                  ),
                ),
              );
            }
          },
        )
    );
  }

  void _showUnifiedFormatManagerDialog(PharmacyProvider p) {
    Provider.of<MdiController>(context, listen: false).openWindow(
      MdiWindow(
        id: "format_manager",
        title: "Format Manager",
        width: 500,
        height: 550,
        content: ImportFormatSelectionDialog(
          provider: p,
          closeWindow: (_) {
            Provider.of<MdiController>(context, listen: false).closeWindow("format_manager");
          },
          onFormatSelected: (mapping) {
            Provider.of<MdiController>(context, listen: false).closeWindow("format_manager");
            String cleanSupplier = mapping.name.replaceAll(' - EXCEL', '').replaceAll(' - PDF', '').replaceAll(' - excel', '').replaceAll(' - pdf', '').trim();
            setState(() {
              _supplierCtrl.text = cleanSupplier;
              _activeFormatName = cleanSupplier;
            });

            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text("Format '${mapping.name}' selected! Parsing invoice..."),
                backgroundColor: Colors.blue,
                duration: const Duration(seconds: 2),
              ),
            );

            _pickAndImport(mapping, _lastUploadedFilePath);
          },
          onEdit: (mapping, index) {
            Provider.of<MdiController>(context, listen: false).closeWindow("format_manager");
            bool isPdf = mapping.name.endsWith('- PDF');
            if (isPdf) {
              showDialog(
                  context: context,
                  barrierDismissible: false,
                  builder: (ctx2) => PdfVisualMapperDialog(
                    currentSupplier: mapping.name.replaceAll(' - PDF', ''),
                    initialMapping: mapping,
                    isEditMode: true,
                    mappingIndex: index,
                    onImportReady: (newMapping, headers, rows, isSilent) {
                      Navigator.pop(ctx2);
                      setState(() => _activeFormatName = newMapping.name.replaceAll(' - EXCEL', '').replaceAll(' - PDF', ''));
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("PDF Format Updated!"), backgroundColor: Colors.green));
                    },
                  )
              );
            } else {
              _showManualMappingDialog(p, initialMapping: mapping, index: index);
            }
          },
          onAddNew: (isPdf) {
            Provider.of<MdiController>(context, listen: false).closeWindow("format_manager");
            if (isPdf) {
              _startNewPdfMapping(p);
            } else {
              _showManualMappingDialog(p);
            }
          },
        ),
      ),
    );
  }



  bool _hasResolvedGstMismatches = false;
  bool _hasConfirmedNearExpiry = false;

  Future<bool?> _showGstMismatchDialog(List<PurchaseItemData> mismatchedItems) async {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: Colors.amber.shade100, shape: BoxShape.circle),
                    child: Icon(Icons.warning_amber_rounded, color: Colors.amber.shade800, size: 28),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text("⚠️ Purchase GST Rate Mismatch", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  ),
                ],
              ),
              content: SizedBox(
                width: 580,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      "The GST rate on the imported/entered purchase invoice differs from your Product Master default GST rate for the following items:",
                      style: TextStyle(fontSize: 12, color: Colors.blueGrey, height: 1.4),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      constraints: const BoxConstraints(maxHeight: 260),
                      child: SingleChildScrollView(
                        child: Column(
                          children: mismatchedItems.map((item) {
                            return Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.amber.shade50,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: Colors.amber.shade300, width: 1),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.productName,
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xFF0F172A)),
                                  ),
                                  const SizedBox(height: 6),
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(color: Colors.amber.shade200, borderRadius: BorderRadius.circular(6)),
                                        child: Text("Invoice GST: ${item.gstPercent.toStringAsFixed(1)}%", style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.black87)),
                                      ),
                                      const SizedBox(width: 8),
                                      const Icon(Icons.compare_arrows_rounded, size: 16, color: Colors.grey),
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(color: Colors.grey.shade200, borderRadius: BorderRadius.circular(6)),
                                        child: Text("Master GST: ${(item.masterGstPercent ?? 0.0).toStringAsFixed(1)}%", style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.black87)),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      InkWell(
                                        onTap: () {
                                          setDialogState(() => item.updateMasterGst = false);
                                          setState(() {});
                                        },
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                          decoration: BoxDecoration(
                                            color: !item.updateMasterGst ? Colors.blue.shade800 : Colors.white,
                                            borderRadius: BorderRadius.circular(6),
                                            border: Border.all(color: !item.updateMasterGst ? Colors.blue.shade800 : Colors.grey.shade400),
                                          ),
                                          child: Text(
                                            "Option A: Keep Invoice GST Only",
                                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: !item.updateMasterGst ? Colors.white : Colors.black87),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      InkWell(
                                        onTap: () {
                                          setDialogState(() => item.updateMasterGst = true);
                                          setState(() {});
                                        },
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                          decoration: BoxDecoration(
                                            color: item.updateMasterGst ? Colors.teal.shade700 : Colors.white,
                                            borderRadius: BorderRadius.circular(6),
                                            border: Border.all(color: item.updateMasterGst ? Colors.teal.shade700 : Colors.grey.shade400),
                                          ),
                                          child: Text(
                                            "Option B: Update Product Master",
                                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: item.updateMasterGst ? Colors.white : Colors.black87),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                OutlinedButton(
                  onPressed: () {
                    for (var item in mismatchedItems) {
                      item.updateMasterGst = false; // Option A for all
                    }
                    setState(() {});
                    Navigator.pop(ctx, true);
                  },
                  child: const Text("Keep All Invoice GST Only (Option A)", style: TextStyle(fontSize: 11)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.teal.shade700, foregroundColor: Colors.white),
                  onPressed: () {
                    for (var item in mismatchedItems) {
                      item.updateMasterGst = true; // Option B for all
                    }
                    setState(() {});
                    Navigator.pop(ctx, true);
                  },
                  child: const Text("Update All Product Masters (Option B)", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.blue.shade800, foregroundColor: Colors.white),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text("Apply & Continue", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _savePurchase({bool isEdit = false}) async {
    if (_isSaving || _isLoading) return;
    if (!isEdit && _isExistingEntry) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Save is for NEW entries only. Click Edit to update an existing entry.")),
      );
      return;
    }
    if (!await PharmacyConvergenceHelper.guardOnlineMutation(context, opKey: 'save_purchase')) {
      return;
    }
    if (!mounted) return;
    _isSaving = true;
    if (mounted) setState(() {});

    bool dialogShown = false;
    Timer? watchdogTimer;

    // Failsafe Watchdog: Guarantees action buttons NEVER get permanently stuck/frozen
    watchdogTimer = Timer(const Duration(seconds: 30), () {
      if (mounted) {
        debugPrint("⚠️ Watchdog: Releasing stuck saving/loading state in PurchaseScreen");
        _isSaving = false;
        _isLoading = false;
        _isDeleting = false;
        _isProcessing = false;
        _isResetting = false;
        DbHelper.setBillingActive(false);
        if (dialogShown && mounted) {
          try {
            Navigator.of(context, rootNavigator: true).pop();
          } catch (_) {}
          dialogShown = false;
        }
        setState(() {});
      }
    });

    try {
      DbHelper.setBillingActive(true);
      final p = Provider.of<PharmacyProvider>(context, listen: false);

      final supplierInput = _supplierCtrl.text.trim();
      if (supplierInput.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text("Please select a proper Wholesaler / Supplier from the dropdown list."),
            backgroundColor: Colors.red.shade700,
            duration: const Duration(seconds: 3),
          ),
        );
        _showFastDialog(
          title: "Wholesaler Required",
          content: "Please select a proper Wholesaler / Supplier from the dropdown list before saving.",
        );
        _supplierFocus.requestFocus();
        return;
      }

      final validSupplier = p.suppliers.firstWhere(
        (s) => s.trim().toLowerCase() == supplierInput.toLowerCase(),
        orElse: () => "",
      );

      if (validSupplier.isEmpty) {
        // Never create a supplier silently: a typo would split the supplier ledger.
        final lower = supplierInput.toLowerCase();
        final similar = p.suppliers
            .where((s) => s.toLowerCase().contains(lower.substring(0, lower.length < 3 ? lower.length : 3)))
            .take(5)
            .toList();
        if (!mounted) return;
        final bool create = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Supplier not in your list'),
                content: Text(
                  '"$supplierInput" does not match any supplier.'
                  '${similar.isEmpty ? '' : '\n\nDid you mean:\n• ${similar.join('\n• ')}'}'
                  '\n\nCreate it as a NEW supplier?',
                ),
                actions: [
                  TextButton(
                    autofocus: true,
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('No, fix the name'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Yes, create new'),
                  ),
                ],
              ),
            ) ??
            false;
        if (!mounted) return;
        if (!create) {
          _supplierFocus.requestFocus();
          return;
        }
        p.addSupplier(supplierInput);
      }

      if (double.tryParse(_invTotalCtrl.text) == null || double.parse(_invTotalCtrl.text) <= 0) {
        _showFastDialog(title: "Required", content: "ENTER INVOICE TOTAL");
        _invTotalFocus.requestFocus();
        return;
      }
      final validItems = _items.where((it) => it.productName.trim().isNotEmpty && (it.qty > 0 || it.fQty > 0)).toList();
      if (validItems.isEmpty) {
        _showFastDialog(title: "Cannot Save Empty Entry", content: "Please add at least one line item with valid quantity before saving.");
        return;
      }

      // === MINIMUM ₹1.00 GRAND TOTAL RULE ===
      if (_grandTotalNotifier.value < 1.0) {
        _showFastDialog(
          title: "Invalid Grand Total",
          content: "Purchase grand total must be at least ₹1.00.",
        );
        return;
      }

      double enteredTotal = double.tryParse(_invTotalCtrl.text) ?? 0.0;
      if ((enteredTotal - _grandTotalNotifier.value).abs() >= 0.01) {
        _showFastDialog(
            title: "Total Mismatch",
            content: "INV TOTAL (${_fmt(enteredTotal)}) DOES NOT MATCH CALCULATED GRAND TOTAL (${_fmt(_grandTotalNotifier.value)}).\n\nPlease verify your items or the invoice total."
        );
        _invTotalFocus.requestFocus();
        return;
      }

      // === PRE-SAVE INTEGRITY GATE ===
      List<String> validationErrors = [];
      setState(() => _errorCells.clear());

      for (int i = 0; i < _items.length; i++) {
        final it = _items[i];
        if (it.productName.trim().isEmpty) continue; // Skip blank trailing rows

        // 1. Verify Product Name
        if (it.productName.trim().isEmpty) {
          _errorCells.putIfAbsent(i, () => {}).add(1); // Column 1: Product Name
          validationErrors.add("Row ${i + 1}: Product Name is required.");
        }

        // 2. Verify Batch Selection & Expiry Format (MM/YY)
        if (it.batch.trim().isEmpty) {
          _errorCells.putIfAbsent(i, () => {}).add(2); // Column 2: Batch
          validationErrors.add("Row ${i + 1}: Batch number is missing or incomplete.");
        }

        String exp = normalizeExpiry(it.expiry);
        it.expiry = exp;
        _getGridCtrl(i, 5, exp).text = exp;

        if (!AppValidators.isValidExpiry(exp)) {
          _errorCells.putIfAbsent(i, () => {}).add(5); // Column 5: Expiry
          validationErrors.add("Row ${i + 1}: Expiry date must follow MM/YY or YYYY-MM format (e.g., 06/28).");
        } else if (AppValidators.isExpired(exp, asOf: _date)) {
          _errorCells.putIfAbsent(i, () => {}).add(5); // Column 5: Expiry
          validationErrors.add("Row ${i + 1}: '${it.productName}' (Batch: ${it.batch}) is ALREADY EXPIRED ($exp). Inward receipt of expired goods is prohibited.");
        }

        // 3. Verify Quantity Constraint (Qty + F.Qty > 0)
        if ((it.qty + it.fQty) <= 0) {
          _errorCells.putIfAbsent(i, () => {}).add(7); // Column 7: Quantity
          _errorCells.putIfAbsent(i, () => {}).add(8); // Column 8: Free Quantity
          validationErrors.add("Row ${i + 1}: Total Quantity (Qty + F.Qty) must be greater than 0.");
        }
      }

      // If any rule fails, highlight the cells in soft red and block saving entirely
      if (validationErrors.isNotEmpty) {
        _isSaving = false;
        if (mounted) setState(() {});
        AppDialogs.showFastDialog(
          context: context,
          title: "Save Blocked: Incomplete / Expired Data",
          content: validationErrors.join("\n")
        );
        return;
      }

      // --- DISTRIBUTOR RETURN WARNING ALERT (< CONFIGURABLE MONTHS) ---
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      int minAcceptableMonths = prefs.getInt('min_purchase_expiry_months') ?? 6;
      List<String> nearExpiryAlerts = [];

      for (int i = 0; i < _items.length; i++) {
        final it = _items[i];
        if (it.productName.trim().isEmpty) continue;
        DateTime expDate = _parseExpiry(it.expiry);
        DateTime now = DateTime.now();
        DateTime today = DateTime(now.year, now.month, now.day);
        int monthsRemaining = (expDate.year - now.year) * 12 + (expDate.month - now.month);

        if (!expDate.isBefore(today) && monthsRemaining < minAcceptableMonths) {
          nearExpiryAlerts.add("• ${it.productName} (Batch: ${it.batch}, Exp: ${it.expiry} - $monthsRemaining months left)");
        }
      }

      if (nearExpiryAlerts.isNotEmpty && !_hasConfirmedNearExpiry) {
        _isSaving = false;
        if (mounted) setState(() {});
        final bool? confirmNearExpiry = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: Colors.orange.shade100, shape: BoxShape.circle),
                  child: Icon(Icons.warning_amber_rounded, color: Colors.orange.shade900, size: 28),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text("⚠️ Distributor Return Warning", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                ),
              ],
            ),
            content: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "The following stock items expire in under $minAcceptableMonths months:\n",
                    style: const TextStyle(fontSize: 13, color: Colors.black87),
                  ),
                  Container(
                    constraints: const BoxConstraints(maxHeight: 180),
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: nearExpiryAlerts.map((e) => Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(e, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Colors.deepOrange)),
                        )).toList(),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    "Distributors / Suppliers may NOT accept returns for near-expiry stock. Do you want to accept and proceed anyway?",
                    style: TextStyle(fontSize: 12, color: Colors.blueGrey, height: 1.4),
                  ),
                ],
              ),
            ),
            actions: [
              OutlinedButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text("CANCEL & REVIEW", style: TextStyle(fontWeight: FontWeight.bold)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: Colors.orange.shade800, foregroundColor: Colors.white),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text("ACCEPT & PROCEED", style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        );

        if (!mounted) return;
        if (confirmNearExpiry != true) return;
        _hasConfirmedNearExpiry = true;
        _isSaving = true;
        if (mounted) setState(() {});
      }

      // --- GST MISMATCH WORKFLOW CHECK ---
      final mismatchedItems = _items.where((it) => it.hasGstMismatch).toList();
      if (mismatchedItems.isNotEmpty && !_hasResolvedGstMismatches) {
        _isSaving = false;
        if (mounted) setState(() {});
        final bool? resolved = await _showGstMismatchDialog(mismatchedItems);
        if (!mounted) return;
        if (resolved != true) return;
        _hasResolvedGstMismatches = true;
        _isSaving = true;
        if (mounted) setState(() {});
      }

      // --- OPTION B: UPDATE PRODUCT MASTER DEFAULT GST RATES ---
      final db = await DbHelper.instance.database;
      for (var it in _items) {
        if (it.updateMasterGst && it.productId.isNotEmpty && it.gstPercent > 0) {
          try {
            await db.rawUpdate(
              "UPDATE product_master SET gst_percent = ? WHERE id = ?",
              [it.gstPercent, it.productId],
            );
            final pmList = p.productMaster.where((prod) => prod.id == it.productId);
            for (var pm in pmList) {
              pm.gstPercent = it.gstPercent;
            }
          } catch (e) {
            debugPrint("Failed to update Product Master GST for ${it.productName}: $e");
          }
        }
      }

      // --- COMMERCIAL EDIT AUDIT LOG (SILENT) ---
      if (isEdit && _originalLoadedEntry != null) {
        // Snapshot the old items from the loaded entry
        List<Map<String, dynamic>> oldItemsSnapshot = _originalLoadedEntry!.items.map((i) => {
          'name': i.productName,
          'batch': i.batch,
          'qty': i.qty,
          'pack': i.packin,
          'mrp': i.mrp,
          'p_rate': i.pRate,
          'total': i.total,
        }).toList();

        List<Map<String, dynamic>> newItemsSnapshot = _items.map((i) => {
          'name': i.productName,
          'batch': i.batch,
          'qty': i.qty,
          'pack': i.packin,
          'mrp': i.mrp,
          'p_rate': i.pRate,
          'total': i.total,
        }).toList();

        // Save to the ledger asynchronously without blocking save
        unawaited(() async {
          await p.logEditHistory(
            entryNo: _entryNoCtrl.text,
            oldTotal: _originalLoadedEntry!.grandTotal,
            oldItemsJson: jsonEncode(oldItemsSnapshot),
            newItemsJson: jsonEncode(newItemsSnapshot),
            reason: "Edited from Purchase Entry",
          );
        }());
      }

      final validProductNames = p.productMaster.map((prod) => prod.name.toLowerCase().trim()).toSet();

      final List<String> errors = [];
      setState(() => _errorCells.clear()); // Clear previous errors
      bool hasError = false;

      for (int i = 0; i < _items.length; i++) {
        final it = _items[i];

        if (it.productName.trim().isEmpty) continue; // Skip blank rows

        if (!validProductNames.contains(it.productName.toLowerCase().trim())) {
          _errorCells.putIfAbsent(i, () => {}).add(1); // Col 1: Name
          hasError = true;
          errors.add("Row ${i+1}: '${it.productName}' is not a valid Product Name");
        }

        if (it.batch.isEmpty) {
          _errorCells.putIfAbsent(i, () => {}).add(2); // Col 2: Batch
          hasError = true;
          errors.add("Row ${i+1}: Batch required");
        }
        // Strict Expiry Validator Check
        it.expiry = normalizeExpiry(it.expiry);
        final parts = it.expiry.split('/');
        if (parts.length == 2) {
          int? month = int.tryParse(parts[0].trim());
          int? year = int.tryParse(parts[1].trim());

          if (month == null || month < 1 || month > 12 || year == null) {
            _errorCells.putIfAbsent(i, () => {}).add(5); // Column 5 is Expiry
            hasError = true;
            errors.add("Row ${i+1}: Invalid expiry month (${it.expiry}). Must be between 01 and 12.");
          }
        } else {
          _errorCells.putIfAbsent(i, () => {}).add(5);
          hasError = true;
          errors.add("Row ${i+1}: Expiry must follow MM/YY format.");
        }

        // ---> THE FIX: Pack Size Validation <---
        if (it.packin <= 0) {
          _errorCells.putIfAbsent(i, () => {}).add(6); // Col 6: Pack
          hasError = true;
          errors.add("Row ${i+1}: Pack size must be 1 or greater");
        }

        if ((it.qty + it.fQty) <= 0) {
          _errorCells.putIfAbsent(i, () => {}).add(7); // Col 7: Qty
          _errorCells.putIfAbsent(i, () => {}).add(8); // Col 8: F.Qty
          hasError = true;
          errors.add("Row ${i+1}: Total Qty (Qty + F.Qt) must be > 0");
        }
        if (it.mrp <= 0) {
          _errorCells.putIfAbsent(i, () => {}).add(9); // Col 9: MRP
          hasError = true;
          errors.add("Row ${i+1}: MRP > 0");
        }

        if (it.qty > 0 && it.total < 0.001) {
          _errorCells.putIfAbsent(i, () => {}).add(20); // Total is Col 20 in Purchase
          hasError = true;
          errors.add("Row ${i+1}: Item total must be at least ₹0.001");
        }
      }

      if (hasError) {
        _isSaving = false;
        if (mounted) setState(() {});
        _showFastDialog(title: "Errors", content: errors.join("\n"));
        return;
      }

      // --- EXPIRED ITEMS WARNING CHECK ---
      List<String> expiredItemWarnings = [];
      DateTime now = DateTime.now();
      DateTime today = DateTime(now.year, now.month, now.day);

      for (int i = 0; i < _items.length; i++) {
        final it = _items[i];
        if (it.productName.trim().isEmpty) continue;

        if (it.expiry.trim().isNotEmpty && it.expiry.trim() != "--/--") {
          DateTime expDate = _parseExpiry(it.expiry);
          if (expDate.isBefore(today)) {
            expiredItemWarnings.add("• Row ${i + 1}: ${it.productName} (Batch: ${it.batch}, Exp: ${it.expiry})");
          }
        }
      }

      if (expiredItemWarnings.isNotEmpty) {
        if (!mounted) return;
        _isSaving = false;
        if (mounted) setState(() {});
        bool confirmExpired = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            title: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.red.shade700, size: 28),
                const SizedBox(width: 10),
                const Text("Expired Items Warning", style: TextStyle(fontWeight: FontWeight.bold, color: Colors.red)),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  "This purchase entry contains expired item(s):",
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.red.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.red.shade200),
                  ),
                  child: Text(
                    expiredItemWarnings.join("\n"),
                    style: TextStyle(color: Colors.red.shade900, fontSize: 13, height: 1.3),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  "Are you sure you want to save this purchase entry with expired items?",
                  style: TextStyle(fontSize: 13),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text("CANCEL", style: TextStyle(color: Colors.grey, fontWeight: FontWeight.bold)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red.shade700,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text("SAVE ANYWAY", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ) ?? false;

        if (!confirmExpired) return;
        _isSaving = true;
        if (mounted) setState(() {});
      }

      // --- SMART DUPLICATE DETECTOR ---
      // Only check if it's a brand new entry (not an edit)
      if (!isEdit) {
        final validItemsForDupCheck = _items.map((it) => PurchaseItem(
          id: it.productId, productName: it.productName, batch: it.batch, expiry: it.expiry, qty: it.qty, mrp: it.mrp, pRate: it.pRate, total: it.total,
        )).toList();
        final totalForDupCheck = _grandTotalNotifier.value;

        if (p.isDuplicateRecentEntry(isPurchase: true, currentItems: validItemsForDupCheck, currentTotal: totalForDupCheck)) {
          if (!mounted) return;
          _isSaving = false;
          if (mounted) setState(() {});
          bool confirmSave = await showDialog(
            context: context,
            builder: (ctx) => AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              title: Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: Colors.orange.shade700, size: 28),
                  const SizedBox(width: 10),
                  const Text("Duplicate Entry Warning", style: TextStyle(fontWeight: FontWeight.bold)),
                ],
              ),
              content: const Text(
                "Please confirm it is not a duplicate entry.\n\nA purchase with these exact items and this exact total was saved very recently.",
                style: TextStyle(fontSize: 15),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text("CANCEL", style: TextStyle(color: Colors.grey, fontWeight: FontWeight.bold)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.orange.shade700,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))
                  ),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text("SAVE ANYWAY", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                )
              ],
            ),
          ) ?? false;

          if (!confirmSave) return;
          _isSaving = true;
          if (mounted) setState(() {});
        }
      }

      if (isEdit) {
        // Re-editing an existing or deleted entry requires NO PIN (restores is_deleted = 1 -> 0 seamlessly)
        if (mounted) {
          _isSaving = false;
          if (mounted) setState(() {});
          final confirmed = await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (ctx) => AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              title: Row(
                children: [
                  Icon(_isDeleted ? Icons.restore_from_trash_rounded : Icons.save_rounded,
                      color: _isDeleted ? Colors.deepOrange : Colors.blue, size: 28),
                  const SizedBox(width: 10),
                  Text(
                    _isDeleted ? "Edit & Restore Purchase Entry" : "Update Purchase Entry",
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                  ),
                ],
              ),
              content: Text(
                _isDeleted
                    ? "Entry #${_entryNoCtrl.text} is currently marked DELETED.\nSaving edits will update stock by exact net-delta and RESTORE this purchase entry to active."
                    : "Are you sure you want to update Entry ${_entryNoCtrl.text}?\nAll modifications will adjust stock by net-delta and update your supplier ledger.",
                style: const TextStyle(fontSize: 14, height: 1.4),
              ),
              actions: [
                OutlinedButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text("Cancel"),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _isDeleted ? Colors.deepOrange : Colors.blue.shade800,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  ),
                  child: Text(_isDeleted ? "Edit & Restore" : "Update Entry", style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          );
          if (confirmed != true) return;
          _isSaving = true;
          if (mounted) setState(() {});
        }

        if (!mounted) return;
      }

      bool isInterState = false;
      if (_gstMode == 1) {
        try {
          final sup = p.supplierMaster.firstWhere((s) => s.name.trim().toLowerCase() == _supplierCtrl.text.trim().toLowerCase());
          isInterState = TaxCalculator.isInterstate(p.companyProfile.gstIn, sup.gstIn);
        } catch (_) {}
      }
      String taxType = _gstMode == 2 ? "Non Gst" : (isInterState ? "Interstate" : "Gst");

      final String targetEntryNo = cleanEntryNo(_entryNoCtrl.text);
      if (!isEdit) {
        p.releaseEntryNo(targetEntryNo);
      }

      final entry = PurchaseEntry(
        entryNo: targetEntryNo,
        financialYear: (_originalLoadedEntry?.financialYear.isNotEmpty == true)
            ? _originalLoadedEntry!.financialYear
            : p.selectedFinancialYear,
        date: _date,
        supplierName: _supplierCtrl.text,
        supInvNo: cleanInvoiceNo(_supInvNoCtrl.text),
        supInvDate: _supInvDate,
        doneBy: _doneByCtrl.text,
        invTotal: double.tryParse(_invTotalCtrl.text) ?? 0.0,
        remarks: _remarksCtrl.text,
        days: _dueDate.difference(_date).inDays > 0 ? _dueDate.difference(_date).inDays : 0,
        subTotal: double.tryParse(_subTotalCtrl.text) ?? 0.0,
        discount: double.tryParse(_footerDiscAmtCtrl.text) ?? 0.0,
        otherCharge: double.tryParse(_otherChargeAmtCtrl.text) ?? 0.0,
        roundOff: double.tryParse(_roundOffCtrl.text) ?? 0.0,
        taxType: taxType,
        paymentMode: _paymentMode == 2 ? "CASH" : "CREDIT",
        paymentStatus: _paymentMode == 2 ? 1 : 0,
        paidAmount: _paymentMode == 2 ? _grandTotalNotifier.value : 0.0,
        paymentDate: _paymentMode == 2 ? _date : null,
        items: _items.where((it) => it.productName.trim().isNotEmpty).map((it) => PurchaseItem(
          id: it.productId,
          productName: it.productName, batch: it.batch, expiry: it.expiry,
          packin: it.packin, qty: it.qty, fQty: it.fQty, mrp: it.mrp, pRate: it.pRate,
          gross: it.gross, discPercent: it.discPercent, discAmt: it.discAmt, net: it.net,
          gstPercent: it.gstPercent, gstAmt: it.gstAmt,
          cgstAmt: isInterState ? 0.0 : it.gstAmt / 2,
          sgstAmt: isInterState ? 0.0 : it.gstAmt / 2,
          igstAmt: isInterState ? it.gstAmt : 0.0,
          total: it.total, rack: it.rack,
          hsnCode: it.hsncode, sDiscPercent: it.sDiscPercent, sRate: it.sRate, lCost: it.lCost,
        )).toList(),
        grandTotal: _grandTotalNotifier.value,
      );

      // Same product + batch number must carry the same expiry (a batch is one manufacturer lot).
      // Warn on a new entry when stock already holds this batch with a different expiry month.
      if (!isEdit) {
        final clash = await _findBatchExpiryClash(entry.items);
        if (!mounted) return;
        if (clash != null) {
          final goOn = await AppDialogs.showConfirmDialog(
            context: context,
            title: "Batch Expiry Mismatch",
            content: clash,
            yesLabel: "SAVE ANYWAY",
            noLabel: "GO BACK",
          );
          if (goOn != true) return;
        }
      }

      if (!mounted) return;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
                const SizedBox(width: 12),
                Text(isEdit
                    ? (_isDeleted ? "Restoring & Updating Purchase Entry #$targetEntryNo..." : "Updating Purchase Entry #$targetEntryNo...")
                    : "Saving Purchase Entry on Live Server..."),
              ],
            ),
            backgroundColor: Colors.blueGrey.shade800,
            duration: const Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }

      String actualSavedNo = targetEntryNo;
      try {
        final res = await PharmacyConvergenceHelper.saveOrEditPurchase(
          context,
          p,
          entry,
          isEditMode: isEdit,
          expectedUpdatedAt: _loadedEntryUpdatedAt,
          editReason: _isDeleted ? 'Restored & Edited from Purchase Entry' : 'Edited from Purchase Entry',
          stockEffect: isEdit ? null : _importStockEffect,
        ).timeout(const Duration(seconds: 25));
        final returnedNo = res['entry_no']?.toString() ?? '';
        if (returnedNo.isNotEmpty) {
          actualSavedNo = cleanEntryNo(returnedNo);
        }
      } on BlockingEntriesException catch (blk) {
        watchdogTimer.cancel();
        _isSaving = false;
        _isLoading = false;
        DbHelper.setBillingActive(false);
        if (mounted) {
          setState(() {});
          await PharmacyConvergenceHelper.showBlockingEntriesDialog(context, blk);
        }
        return;
      } catch (saveErr) {
        debugPrint("Purchase Save Error: $saveErr");
        watchdogTimer.cancel();
        _isSaving = false;
        _isLoading = false;
        DbHelper.setBillingActive(false);
        if (mounted) setState(() {});
        if (mounted) {
          await AppDialogs.showFastDialog(
            context: context,
            title: "Purchase Save Failed",
            content: "Failed to save purchase entry.\n\n${saveErr.toString().replaceAll('Exception: ', '')}",
          );
        }
        return; // Preserve typed form items and draft so user never loses work!
      }
      await p.clearPurchaseDraft();
      _importStockEffect = null;

      // Trigger the native system alert/success sound
      SystemSound.play(SystemSoundType.alert);

      DeltaSyncService.instance.triggerBackgroundSync(forcePostSave: true);
      SupabaseSyncService.instance.triggerInstantSync();

      if (!mounted) return;
      _isDirty = false;
      _isAutoGeneratedSupInv = false;
      await _resetPage(force: true);
      await _refreshRecentPurchasesList();

      if (!mounted) return;

      if (actualSavedNo != targetEntryNo) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Saved Purchase Entry #$actualSavedNo (previous number #$targetEntryNo was taken by another PC)."),
            backgroundColor: Colors.indigo.shade800,
            duration: const Duration(seconds: 4),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(isEdit
                ? (_isDeleted ? "Purchase Entry #$actualSavedNo Restored & Updated" : "Purchase Entry #$actualSavedNo Updated")
                : "Purchase Entry #$actualSavedNo Saved"),
            backgroundColor: Colors.green.shade800,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      _showFastDialog(title: "Error", content: e.toString());
    } finally {
      watchdogTimer.cancel();
      DbHelper.setBillingActive(false);
      if (dialogShown && mounted) {
        try {
          Navigator.of(context, rootNavigator: true).pop();
        } catch (_) {}
        dialogShown = false;
      }
      _isSaving = false;
      _isLoading = false;
      _isDeleting = false;
      _isProcessing = false;
      _isResetting = false;
      if (mounted) {
        setState(() {});
      }
    }
  }

  void _handleAutoImportFile(
    String filePath,
    String? supplierName,
    String? invoiceNo,
    String? invDate,
  ) {
    if (supplierName != null && supplierName.trim().isNotEmpty) {
      final p = Provider.of<PharmacyProvider>(context, listen: false);
      ImportMapping? matched = _findExcelMappingForSupplier(p, supplierName) ?? _findPdfMappingForSupplier(p, supplierName);
      if (matched != null) {
        String cleanFormatName = matched.name
            .replaceAll(' - EXCEL', '')
            .replaceAll(' - PDF', '')
            .replaceAll(' - excel', '')
            .replaceAll(' - pdf', '')
            .trim();
        _supplierCtrl.text = cleanFormatName;
        _activeFormatName = cleanFormatName;
      } else {
        _supplierCtrl.text = supplierName;
        _activeFormatName = supplierName;
      }
    }

    String? invNo = invoiceNo ?? widget.initialSupplierInvNo;
    if (invNo != null && invNo.trim().isNotEmpty) {
      _supInvNoCtrl.text = invNo;
    }

    if (invDate != null && invDate.trim().isNotEmpty) {
      try {
        DateTime? parsed = DateFormat('dd MMM yyyy').tryParse(invDate) ??
            DateFormat('dd/MM/yyyy').tryParse(invDate) ??
            DateTime.tryParse(invDate);
        if (parsed != null) {
          _supInvDate = parsed;
        }
      } catch (_) {}
    }

    final lowerPath = filePath.toLowerCase();
    if (lowerPath.endsWith('.pdf')) {
      _importPdfFile(null, filePath);
    } else if (lowerPath.endsWith('.xlsx') || lowerPath.endsWith('.xls') || lowerPath.endsWith('.csv')) {
      _importExcelWithFilePath(filePath);
    }
  }

  ImportMapping? _findExcelMappingForSupplier(PharmacyProvider p, String? supplierName) {
    if (supplierName == null || supplierName.trim().isEmpty) return null;

    String cleanTarget = supplierName
        .replaceAll(' - EXCEL', '')
        .replaceAll(' - PDF', '')
        .replaceAll(RegExp(r'[^a-zA-Z0-9\s]'), '')
        .trim()
        .toLowerCase();

    final targetTokens = cleanTarget
        .split(RegExp(r'\s+'))
        .where((t) => t.length > 2 && t != 'private' && t != 'limited' && t != 'ltd' && t != 'pvt')
        .toList();

    for (var m in p.importMappings) {
      if (m.name.toUpperCase().endsWith('- PDF')) continue;

      String cleanM = m.name
          .replaceAll(' - EXCEL', '')
          .replaceAll(' - PDF', '')
          .replaceAll(RegExp(r'[^a-zA-Z0-9\s]'), '')
          .trim()
          .toLowerCase();

      final mTokens = cleanM
          .split(RegExp(r'\s+'))
          .where((t) => t.length > 2 && t != 'private' && t != 'limited' && t != 'ltd' && t != 'pvt')
          .toList();

      if (cleanTarget == cleanM || cleanTarget.contains(cleanM) || cleanM.contains(cleanTarget)) {
        return m;
      }

      if (targetTokens.isNotEmpty && mTokens.isNotEmpty) {
        if (targetTokens.first == mTokens.first) {
          if (targetTokens.length == 1 || mTokens.length == 1 || targetTokens[1] == mTokens[1]) {
            return m;
          }
        }
      }
    }
    return null;
  }

  ImportMapping? _findPdfMappingForSupplier(PharmacyProvider p, String? supplierName) {
    if (supplierName == null || supplierName.trim().isEmpty) return null;

    String cleanTarget = supplierName
        .replaceAll(' - EXCEL', '')
        .replaceAll(' - PDF', '')
        .replaceAll(RegExp(r'[^a-zA-Z0-9\s]'), '')
        .trim()
        .toLowerCase();

    final targetTokens = cleanTarget
        .split(RegExp(r'\s+'))
        .where((t) => t.length > 2 && t != 'private' && t != 'limited' && t != 'ltd' && t != 'pvt')
        .toList();

    for (var m in p.importMappings) {
      if (!m.name.toUpperCase().endsWith('- PDF') && !m.name.toLowerCase().contains('pdf')) continue;

      String cleanM = m.name
          .replaceAll(' - EXCEL', '')
          .replaceAll(' - PDF', '')
          .replaceAll(RegExp(r'[^a-zA-Z0-9\s]'), '')
          .trim()
          .toLowerCase();

      final mTokens = cleanM
          .split(RegExp(r'\s+'))
          .where((t) => t.length > 2 && t != 'private' && t != 'limited' && t != 'ltd' && t != 'pvt')
          .toList();

      if (cleanTarget == cleanM || cleanTarget.contains(cleanM) || cleanM.contains(cleanTarget)) {
        return m;
      }

      if (targetTokens.isNotEmpty && mTokens.isNotEmpty) {
        if (targetTokens.first == mTokens.first) {
          if (targetTokens.length == 1 || mTokens.length == 1 || targetTokens[1] == mTokens[1]) {
            return m;
          }
        }
      }
    }
    return null;
  }

  void _importExcelWithFilePath(String filePath) {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    final supplierName = _activeFormatName ?? _supplierCtrl.text;

    ImportMapping? mapping = _findExcelMappingForSupplier(p, supplierName);

    if (mapping != null) {
      String cleanFormatName = mapping.name
          .replaceAll(' - EXCEL', '')
          .replaceAll(' - PDF', '')
          .replaceAll(' - excel', '')
          .replaceAll(' - pdf', '')
          .trim();
      setState(() {
        _activeFormatName = cleanFormatName;
        _supplierCtrl.text = cleanFormatName;
      });
      _pickAndImport(mapping, filePath);
    } else {
      // First time for this wholesale from Gmail -> Open Format Manager Dialog (Photo 3)
      _showFormatManagerForFileImport(p, filePath, isPdf: false);
    }
  }

  void _showFormatManagerForFileImport(PharmacyProvider p, String filePath, {bool isPdf = false}) {
    Provider.of<MdiController>(context, listen: false).openWindow(
      MdiWindow(
        id: "format_manager_import",
        title: "Format Manager",
        width: 500,
        height: 550,
        content: ImportFormatSelectionDialog(
          isGmailSelector: true,
          provider: p,
          closeWindow: (_) {
            Provider.of<MdiController>(context, listen: false).closeWindow("format_manager_import");
          },
          onFormatSelected: (mapping) {
            Provider.of<MdiController>(context, listen: false).closeWindow("format_manager_import");
            String cleanSupplier = mapping.name.replaceAll(' - EXCEL', '').replaceAll(' - PDF', '').trim();
            setState(() {
              _supplierCtrl.text = cleanSupplier;
              _activeFormatName = cleanSupplier;
            });
            if (isPdf) {
              _importPdfFile(mapping, filePath);
            } else {
              _pickAndImport(mapping, filePath);
            }
          },
          onEdit: (mapping, index) {
            Provider.of<MdiController>(context, listen: false).closeWindow("format_manager_import");
            if (isPdf) {
              _importPdfFile(mapping, filePath);
            } else {
              _pickAndImport(mapping, filePath);
            }
          },
          onAddNew: (newIsPdf) {
            Provider.of<MdiController>(context, listen: false).closeWindow("format_manager_import");
            if (newIsPdf || isPdf) {
              _importPdfFile(null, filePath);
            } else {
              _pickAndImport(ImportMapping.defaultMapping(), filePath);
            }
          },
        ),
      ),
    );
  }

  void _importExcel() async {
    final p = Provider.of<PharmacyProvider>(context, listen: false);

    ImportMapping? mapping;
    if (_activeFormatName != null && _activeFormatName!.trim().isNotEmpty) {
      String cleanActive = _activeFormatName!
          .replaceAll(' - EXCEL', '')
          .replaceAll(' - PDF', '')
          .trim()
          .toLowerCase();

      // 1. Check for format matching the selected Wholesaler name
      mapping = p.importMappings.cast<ImportMapping?>().firstWhere(
        (m) {
          if (m == null) return false;
          String cleanM = m.name
              .replaceAll(' - EXCEL', '')
              .replaceAll(' - PDF', '')
              .trim()
              .toLowerCase();
          return cleanM == cleanActive;
        },
        orElse: () => null,
      );
    }

    // 2. Fallback to default format if no custom format exists
    mapping ??= ImportMapping.defaultMapping();

    // 3. Open file picker directly without asking for format again
    _pickAndImport(mapping);
  }

  void _pickAndImport([ImportMapping? mapping, String? filePath]) async {
    try {
      String? path = filePath ?? _lastUploadedFilePath;
      if (path == null) {
        FilePickerResult? result = await FilePicker.pickFiles(
          type: FileType.custom, allowedExtensions: ['xlsx', 'xls', 'csv', 'pdf'],
        );
        if (result != null && result.files.single.path != null) {
          path = result.files.single.path!;
        }
      }

      if (path != null) {
        _lastUploadedFilePath = path;
        if (!mounted) return;
        final p = Provider.of<PharmacyProvider>(context, listen: false);

        final file = File(path);
        final fileNameWithExt = file.uri.pathSegments.last;
        final fileNameWithoutExt = fileNameWithExt.contains('.')
            ? fileNameWithExt.substring(0, fileNameWithExt.lastIndexOf('.'))
            : fileNameWithExt;

        // Extract invoice text/number after last '-', '_', or '/' from right side
        final cleanSupInv = _extractInvoiceFromFileName(fileNameWithoutExt);

        setState(() {
          // Only auto-fill if supplier invoice number is currently empty
          if (_supInvNoCtrl.text.trim().isEmpty) {
            _supInvNoCtrl.text = cleanSupInv;
            _isAutoGeneratedSupInv = true; // Track that it's auto-filled
          }
        });

        ImportMapping activeMapping = mapping ??
            _findExcelMappingForSupplier(p, _activeFormatName ?? _supplierCtrl.text) ??
            ImportMapping.defaultMapping();

        if (activeMapping.name.isNotEmpty && activeMapping.name != "Default") {
          String cleanFormatName = activeMapping.name
              .replaceAll(' - EXCEL', '')
              .replaceAll(' - PDF', '')
              .replaceAll(' - excel', '')
              .replaceAll(' - pdf', '')
              .trim();
          if (cleanFormatName.isNotEmpty) {
            setState(() {
              _activeFormatName = cleanFormatName;
              _supplierCtrl.text = cleanFormatName;
            });
          }
        }

        if (path.toLowerCase().endsWith('.pdf')) {
          _importPdfFile(activeMapping, path);
          return;
        }

        final importedItems = await p.importPurchaseExcel(path, mapping: activeMapping);

        if (importedItems.isNotEmpty) {
          final unknownItems = importedItems.where((it) => it.id == "UNKNOWN").toList();
          final validItems = importedItems.where((it) => it.id != "UNKNOWN").toList();

          // Prepare complete items list so all Excel rows load into table grid instantly!
          List<PurchaseItem> itemsToLoadInGrid = List.from(validItems);
          for (var unk in unknownItems) {
            String unkName = (unk.productName.isNotEmpty ? unk.productName : unk.externalName).trim().toLowerCase();
            bool exists = itemsToLoadInGrid.any((v) => (v.productName.isNotEmpty ? v.productName : v.externalName).trim().toLowerCase() == unkName && v.batch == unk.batch);
            if (!exists) {
              itemsToLoadInGrid.add(unk);
            }
          }

          // 1. POPULATE ALL EXCEL/PDF ITEMS INTO THE PURCHASE ENTRY GRID INSTANTLY!
          _finalizeImportAfterMapping(null, importedItems, itemsToLoadInGrid);

          // 2. Open Product Mapping Helper if unknown products exist
          if (unknownItems.isNotEmpty) {
            final Map<String, PurchaseItem> uniqueMap = {};
            for (var item in unknownItems) {
              String key = "${item.externalName.toLowerCase().trim()}|${item.externalCode.trim()}";
              uniqueMap.putIfAbsent(key, () => item);
            }
            final uniqueUnknown = uniqueMap.values.toList();

            if (mounted) {
              Provider.of<MdiController>(context, listen: false).openWindow(
                MdiWindow(
                  id: "mapping_unknown_${activeMapping.name}",
                  title: "Link Unknown Products (${activeMapping.name})",
                  width: 950,
                  height: 540,
                  content: ProductMappingDialog(
                    wholesalerName: activeMapping.name,
                    unknownItems: uniqueUnknown,
                    provider: p,
                    onImportRequested: (mappedItems) {
                      Provider.of<MdiController>(context, listen: false).closeWindow("mapping_unknown_${activeMapping.name}");
                      if (mappedItems != null && mappedItems.isNotEmpty) {
                        _finalizeImportAfterMapping(mappedItems, importedItems, validItems);
                      }
                    },
                  ),
                ),
              );
            }
          }
        } else if (mapping == null) {
          // If auto-detection didn't yield items and no mapping was specified, open DynamicExcelMappingDialog
          final excelData = await p.getExcelDataForPreview(path);
          final List<String> headers = (excelData['headers'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [];

          if (!mounted) return;
          Provider.of<MdiController>(context, listen: false).openWindow(
            MdiWindow(
              id: "auto_mapping_dialog",
              title: "Define Excel Column Mappings",
              width: 600,
              height: 600,
              content: DynamicExcelMappingDialog(
                excelHeaders: headers,
                filePath: path,
                provider: p,
                initialMapping: mapping,
                onImportComplete: (newMapping) async {
                  Provider.of<MdiController>(context, listen: false).closeWindow("auto_mapping_dialog");
                  setState(() => _activeFormatName = newMapping.name.replaceAll(' - EXCEL', '').replaceAll(' - PDF', ''));
                  _pickAndImport(newMapping, path);
                },
              ),
            ),
          );
        } else {
          // Mapping was specified and saved
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text("Format mapping saved successfully!"),
                backgroundColor: Colors.green,
              ),
            );
          }
        }
      }
    } catch (e) {
      if (mounted) _showFastDialog(title: "Import Error", content: e.toString());
    }
  }

  String _extractInvoiceFromFileName(String fileNameWithoutExt) {
    String text = fileNameWithoutExt.trim();
    int lastIndex = text.lastIndexOf(RegExp(r'[\-_/]'));
    if (lastIndex != -1 && lastIndex < text.length - 1) {
      text = text.substring(lastIndex + 1);
    }
    return text.replaceAll(RegExp(r'[^a-zA-Z0-9/]'), '').toUpperCase();
  }

  void _importPdfFile([ImportMapping? initialMap, String? pdfPath]) async {
    final p = Provider.of<PharmacyProvider>(context, listen: false);

    String? pickedPath = pdfPath;
    if (pickedPath == null) {
      FilePickerResult? result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf'],
      );

      if (result == null || result.files.single.path == null) return;
      pickedPath = result.files.single.path!;
    }

    if (!mounted) return;

    final file = File(pickedPath);
    if (!file.existsSync()) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Selected PDF file does not exist: $pickedPath"), backgroundColor: Colors.red),
      );
      return;
    }

    final fileNameWithExt = file.uri.pathSegments.last;
      final fileNameWithoutExt = fileNameWithExt.contains('.')
          ? fileNameWithExt.substring(0, fileNameWithExt.lastIndexOf('.'))
          : fileNameWithExt;

      setState(() {
        if (_supInvNoCtrl.text.trim().isEmpty) {
          final cleanSupInv = _extractInvoiceFromFileName(fileNameWithoutExt);
          _supInvNoCtrl.text = cleanSupInv;
          _isAutoGeneratedSupInv = true;
        }
      });

    ImportMapping? mapping = initialMap ?? _findPdfMappingForSupplier(p, _activeFormatName ?? _supplierCtrl.text);
    if (mapping != null) {
      String cleanFormatName = mapping.name
          .replaceAll(' - EXCEL', '')
          .replaceAll(' - PDF', '')
          .replaceAll(' - excel', '')
          .replaceAll(' - pdf', '')
          .trim();
      setState(() {
        _activeFormatName = cleanFormatName;
        _supplierCtrl.text = cleanFormatName;
      });
    }

    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PdfVisualMapperDialog(
        currentSupplier: _supplierCtrl.text.trim().isNotEmpty
            ? _supplierCtrl.text.trim()
            : (_activeFormatName ?? ''),
        initialFilePath: pickedPath,
        initialMapping: mapping,
        onImportReady: (newMapping, headers, rows, isSilent) {
          _populateGridFromImportedRows(headers, rows);
        },
      ),
    );
  }

  void _calculateTotals() => _calculateFooter();

  String _sanitizeProductName(String rawName) {
    if (rawName.isEmpty) return "UNKNOWN PRODUCT";

    // Remove leading numbers, amounts (e.g. 513.78), or commas
    String cleaned = rawName.replaceAll(RegExp(r'^\d+(\.\d+)?\s*,?\s*'), '');

    // Remove store name or common headers if accidentally caught in the text block
    cleaned = cleaned.replaceAll(RegExp(r'SAHAKAR MEDICALS.*', caseSensitive: false), '');
    cleaned = cleaned.replaceAll(RegExp(r'GREEN SPECIALITIES.*', caseSensitive: false), '');

    // Trim extra spaces and leading symbols
    cleaned = cleaned.replaceAll(RegExp(r'^[\s,.-]+'), '').trim();

    return cleaned.isNotEmpty ? cleaned.toUpperCase() : rawName.toUpperCase();
  }

  void _populateGridFromImportedRows(List<String> headers, List<List<dynamic>> rows) async {
    if (rows.isEmpty) return;
    unawaited(_askImportStockEffect());

    final p = Provider.of<PharmacyProvider>(context, listen: false);
    final String currentSupplier = _supplierCtrl.text.trim().isNotEmpty
        ? _supplierCtrl.text.trim()
        : (_activeFormatName ?? 'General');

    double parseNum(dynamic val) {
      if (val == null) return 0.0;
      String clean = val.toString().replaceAll(RegExp(r'[^0-9.]'), '').trim();
      double parsed = double.tryParse(clean) ?? 0.0;
      return double.parse(parsed.toStringAsFixed(2));
    }

    int parseInt(dynamic val) => parseNum(val).toInt();

    // 1. Parse raw vendor entries
    List<Map<String, dynamic>> parsedEntries = [];
    Set<String> vendorItemsToMap = {};

    for (var row in rows) {
      Map<String, dynamic> rowMap = {};
      for (int i = 0; i < headers.length; i++) {
        if (i < row.length) {
          rowMap[headers[i]] = row[i];
        }
      }

      // Read exclusively from the assigned "Product" header column
      String vendorName = (rowMap['Product'] ?? '').toString().trim();
      if (vendorName.isEmpty) {
        vendorName = (rowMap['Item Name'] ?? rowMap['Particulars'] ?? '').toString().trim();
      }

      // If vendorName is empty or purely numeric (e.g. "307422"), find actual medicine description from rowMap
      if (vendorName.isEmpty || double.tryParse(vendorName) != null || RegExp(r'^\d+$').hasMatch(vendorName)) {
        for (var entry in rowMap.entries) {
          String headerKey = entry.key.trim().toLowerCase();
          if (headerKey.contains('code') || headerKey.contains('id') || headerKey.contains('hsn') ||
              headerKey.contains('batch') || headerKey.contains('mrp') || headerKey.contains('rate') ||
              headerKey.contains('qty') || headerKey.contains('total') || headerKey.contains('amount') ||
              headerKey.contains('disc') || headerKey.contains('gst')) {
            continue; // Skip code/id/hsn/batch/mrp/rate/qty/total/amount/disc/gst columns
          }
          if (headerKey.contains('name') || headerKey.contains('product') || headerKey.contains('description') || headerKey.contains('item') || headerKey.contains('particulars')) {
            String val = entry.value?.toString().trim() ?? "";
            if (val.isNotEmpty &&
                double.tryParse(val) == null &&
                val.length < 45 &&
                !val.contains(',') &&
                !val.toLowerCase().contains('sahakar') &&
                !val.toLowerCase().contains('total') &&
                RegExp(r'[a-zA-Z]').hasMatch(val)) {
              vendorName = val;
              break;
            }
          }
        }
      }

      // Fallback if no explicit text header matched: pick the first non-numeric text column
      if (vendorName.isEmpty || double.tryParse(vendorName) != null || RegExp(r'^\d+$').hasMatch(vendorName)) {
        vendorName = rowMap.values.firstWhere(
          (v) => v != null &&
                 v.toString().trim().isNotEmpty &&
                 double.tryParse(v.toString().trim()) == null &&
                 v.toString().trim().length < 45 &&
                 !v.toString().contains(',') &&
                 !v.toString().toLowerCase().contains('sahakar') &&
                 !v.toString().toLowerCase().contains('total') &&
                 RegExp(r'[a-zA-Z]').hasMatch(v.toString()),
          orElse: () => vendorName.isNotEmpty ? vendorName : "UNKNOWN ITEM",
        ).toString().trim();
      }

      vendorName = _sanitizeProductName(vendorName);

      // Discard buyer/header lines
      String lowerV = vendorName.toLowerCase();
      if (lowerV.contains('sahakar') ||
          lowerV.contains('customer') ||
          lowerV.contains('grand total') ||
          lowerV.contains('sub total') ||
          lowerV.isEmpty) {
        continue;
      }

      // Strip leading price or rate artifacts if combined into one column
      if (vendorName.contains(',') && RegExp(r'^\d+(\.\d+)?\s*,').hasMatch(vendorName)) {
        vendorName = vendorName.substring(vendorName.indexOf(',') + 1).trim();
      }

      vendorItemsToMap.add(vendorName);
      parsedEntries.add(rowMap);
    }

    if (parsedEntries.isEmpty) return;

    // 2. Check and prompt Product Mapping Dialog for unknown wholesaler descriptions
    Map<String, ProductMapping> resolvedMappings = {};
    for (String vName in vendorItemsToMap) {
      final matchingRow = parsedEntries.firstWhere(
        (r) => (r['Product'] ?? r['Item'] ?? r['Description'] ?? r['Particulars'] ?? '').toString().trim() == vName,
        orElse: () => {},
      );
      String vCode = (matchingRow['Product Code'] ?? matchingRow['Code'] ?? '').toString().trim();

      ProductMapping? mappingObj = p.findProductMapping(currentSupplier, vName, vCode);
      if (mappingObj != null) {
        resolvedMappings[vName] = mappingObj;
      }
    }

    List<String> unmappedList = vendorItemsToMap.where((name) => !resolvedMappings.containsKey(name)).toList();
    List<PurchaseItem>? userMappedItems;

    if (unmappedList.isNotEmpty) {
      final List<PurchaseItem> unknownItems = unmappedList.map((name) {
        final matchingRow = parsedEntries.firstWhere(
          (r) => (r['Product'] ?? r['Item'] ?? r['Description'] ?? r['Particulars'] ?? '').toString().trim() == name,
          orElse: () => {},
        );

        dynamic rawCode;
        dynamic rawBatch;
        dynamic rawMrp;

        for (var entry in matchingRow.entries) {
          String k = entry.key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
          if (rawCode == null && (k.contains('code') || k.contains('id'))) {
            rawCode = entry.value;
          }
          if (rawBatch == null && k.contains('batch')) {
            rawBatch = entry.value;
          }
          if (rawMrp == null && k.contains('mrp')) {
            rawMrp = entry.value;
          }
        }

        String code = (rawCode ?? matchingRow['Product Code'] ?? matchingRow['Code'] ?? '').toString().trim();
        String batch = (rawBatch ?? matchingRow['Batch'] ?? matchingRow['Batch No'] ?? '').toString().trim();
        double mrpVal = parseNum(rawMrp ?? matchingRow['Mrp'] ?? matchingRow['MRP']);

        return PurchaseItem(
          productName: name,
          externalName: name,
          externalCode: code,
          batch: batch,
          mrp: mrpVal,
          id: "UNKNOWN",
        );
      }).toList();

      bool? mappingDone = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => Dialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: ProductMappingDialog(
            wholesalerName: currentSupplier,
            unknownItems: unknownItems,
            provider: p,
            onImportRequested: (mapped) {
              userMappedItems = mapped;
              if (Navigator.canPop(ctx)) {
                Navigator.of(ctx).pop(mapped != null);
              }
            },
          ),
        ),
      );

      if (mappingDone != true) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text("Import canceled: Product mapping not completed."), backgroundColor: Colors.orange),
          );
        }
        return;
      }

      for (String vName in vendorItemsToMap) {
        final matchingRow = parsedEntries.firstWhere(
          (r) => (r['Product'] ?? r['Item'] ?? r['Description'] ?? r['Particulars'] ?? '').toString().trim() == vName,
          orElse: () => {},
        );
        String vCode = (matchingRow['Product Code'] ?? matchingRow['Code'] ?? '').toString().trim();

        ProductMapping? mappingObj = p.findProductMapping(currentSupplier, vName, vCode);
        if (mappingObj != null) {
          resolvedMappings[vName] = mappingObj;
        }
      }
    }

    // 3. Build PurchaseItem entries using resolved Master Product names
    List<PurchaseItemData> newItems = [];

    for (var rowMap in parsedEntries) {
      String rawVendorName = (rowMap['Product'] ?? rowMap['Item'] ?? rowMap['Description'] ?? rowMap['Particulars'] ?? '').toString().trim();
      String rawVendorCode = (rowMap['Product Code'] ?? rowMap['Code'] ?? '').toString().trim();

      ProductMapping? mappingObj = resolvedMappings[rawVendorName] ?? p.findProductMapping(currentSupplier, rawVendorName, rawVendorCode);
      Product? matchedProduct;

      if (mappingObj != null) {
        if (mappingObj.productId.isNotEmpty) {
          matchedProduct = p.productMaster.cast<Product?>().firstWhere(
            (pm) => pm?.id == mappingObj.productId,
            orElse: () => null,
          );
        }
        if (matchedProduct == null && mappingObj.internalName.isNotEmpty) {
          String cleanInternal = mappingObj.internalName.trim().toUpperCase();
          matchedProduct = p.productMaster.cast<Product?>().firstWhere(
            (pm) => pm?.name.trim().toUpperCase() == cleanInternal,
            orElse: () => null,
          );
        }
      }

      if (matchedProduct == null && userMappedItems != null) {
        final userMapped = userMappedItems!.cast<PurchaseItem?>().firstWhere(
          (m) {
            if (m == null) return false;
            String norm(String s) => s.trim().toUpperCase().replaceAll(RegExp(r'\s+'), ' ');
            return norm(m.externalName) == norm(rawVendorName) || (m.externalCode.isNotEmpty && m.externalCode == rawVendorCode);
          },
          orElse: () => null,
        );
        if (userMapped != null && userMapped.productName.isNotEmpty) {
          String cleanName = userMapped.productName.trim().toUpperCase();
          matchedProduct = p.productMaster.cast<Product?>().firstWhere(
            (pm) => pm?.id == userMapped.id || pm?.name.trim().toUpperCase() == cleanName,
            orElse: () => null,
          );
        }
      }

      if (matchedProduct == null && rawVendorName.isNotEmpty) {
        String cleanRaw = rawVendorName.trim().toUpperCase();
        matchedProduct = p.productMaster.cast<Product?>().firstWhere(
          (pm) => pm?.name.trim().toUpperCase() == cleanRaw,
          orElse: () => null,
        );
      }

      String resolvedProductName = matchedProduct?.name ??
          (mappingObj?.internalName.isNotEmpty == true ? mappingObj!.internalName : rawVendorName);
      String resolvedProductId = matchedProduct?.id ?? (mappingObj?.productId ?? "");

      int qty = parseInt(rowMap['Qty']);
      int fqty = parseInt(rowMap['Fqty']);
      if (qty <= 0 && fqty <= 0) qty = 1;
      double prate = parseNum(rowMap['Prate'] ?? rowMap['Rate'] ?? rowMap['P.Rate']);
      double mrp = parseNum(rowMap['Mrp'] ?? rowMap['MRP'] ?? rowMap['M.R.P']);
      if (mrp <= 0) mrp = matchedProduct != null && matchedProduct.mrp > 0 ? matchedProduct.mrp : prate;
      int pack = parseInt(rowMap['Packing'] ?? rowMap['Pack']);
      if (pack <= 0) pack = matchedProduct != null && matchedProduct.packSize > 0 ? matchedProduct.packSize : 1;

      double gross = prate * qty;

      // Discount Sync
      double discPercent = parseNum(rowMap['Disc %'] ?? rowMap['DisPer'] ?? rowMap['Discount %']);
      double discAmt = parseNum(rowMap['Disc Amt'] ?? rowMap['DiscAmt'] ?? rowMap['Disc'] ?? rowMap['Discount']);
      if (discAmt > 0 && discPercent == 0 && gross > 0) {
        discPercent = double.parse(((discAmt / gross) * 100.0).toStringAsFixed(2));
      } else if (discPercent > 0 && discAmt == 0 && gross > 0) {
        discAmt = double.parse((gross * (discPercent / 100.0)).toStringAsFixed(2));
      }

      double net = gross - discAmt;
      if (net < 0) net = 0.0;

      // GST Sync
      double cgstPercent = parseNum(rowMap['CGST %'] ?? rowMap['CGST']);
      double sgstPercent = parseNum(rowMap['SGST %'] ?? rowMap['SGST']);
      double gstPercent = 0.0;

      if (cgstPercent > 0 && sgstPercent > 0) {
        gstPercent = TaxCalculator.roundGstPercent(cgstPercent + sgstPercent);
      } else if (cgstPercent > 0) {
        gstPercent = TaxCalculator.roundGstPercent(cgstPercent * 2);
      } else if (sgstPercent > 0) {
        gstPercent = TaxCalculator.roundGstPercent(sgstPercent * 2);
      } else {
        gstPercent = TaxCalculator.roundGstPercent(parseNum(rowMap['GST %'] ?? rowMap['TaxPer (Total)'] ?? rowMap['GST'] ?? rowMap['Tax %']));
      }

      if (gstPercent <= 0 && matchedProduct != null && matchedProduct.gstPercent > 0) {
        gstPercent = matchedProduct.gstPercent;
      }
      double gstAmt = parseNum(rowMap['GST Amt'] ?? rowMap['GSTAmt']);
      double cgstAmt = parseNum(rowMap['CGST Amt']);
      double sgstAmt = parseNum(rowMap['SGST Amt']);
      if (cgstAmt > 0 || sgstAmt > 0) gstAmt = cgstAmt + sgstAmt;

      if (gstAmt > 0 && gstPercent == 0 && net > 0) {
        gstPercent = TaxCalculator.roundGstPercent(double.parse(((gstAmt / net) * 100.0).toStringAsFixed(2)));
      } else if (gstPercent > 0 && gstAmt == 0 && net > 0) {
        gstAmt = double.parse((net * (gstPercent / 100.0)).toStringAsFixed(2));
      }

      // Scheme Discount Sync
      double sDiscPercent = parseNum(rowMap['S.Disc %'] ?? rowMap['SDisc%']);
      if (sDiscPercent <= 0 && matchedProduct != null && matchedProduct.sDiscPercent > 0) {
        sDiscPercent = matchedProduct.sDiscPercent;
      }
      double sDiscAmt = parseNum(rowMap['S.Amt'] ?? rowMap['SAmt']);
      if (sDiscAmt > 0 && sDiscPercent == 0 && net > 0) {
        sDiscPercent = double.parse(((sDiscAmt / net) * 100.0).toStringAsFixed(2));
      } else if (sDiscPercent > 0 && sDiscAmt == 0 && net > 0) {
        sDiscAmt = double.parse((net * (sDiscPercent / 100.0)).toStringAsFixed(2));
      }

      String rackVal = (rowMap['Rack'] ?? '').toString();
      if (rackVal.isEmpty && matchedProduct != null && matchedProduct.rack.isNotEmpty) {
        rackVal = matchedProduct.rack;
      }
      String hsnVal = (rowMap['Product Code'] ?? rowMap['Code'] ?? rowMap['HSN'] ?? '').toString();
      if (hsnVal.isEmpty && matchedProduct != null && matchedProduct.hsnCode.isNotEmpty) {
        hsnVal = matchedProduct.hsnCode;
      }

      String rawExp = (rowMap['Exp'] ?? rowMap['Expiry'] ?? '--/--').toString();
      String normExp = normalizeExpiry(rawExp);
      if ((normExp == "--/--" || normExp.isEmpty) && resolvedProductName.isNotEmpty) {
        String bestExp = _getBestExpiryForProduct(resolvedProductId, resolvedProductName);
        if (bestExp != "--/--") normExp = bestExp;
      }

      final it = PurchaseItemData()
        ..productId = resolvedProductId
        ..productName = resolvedProductName
        ..batch = (rowMap['Batch'] ?? '').toString()
        ..hsncode = hsnVal
        ..expiry = normExp
        ..qty = qty
        ..fQty = fqty
        ..packin = pack
        ..pRate = prate
        ..mrp = mrp
        ..discPercent = discPercent
        ..discAmt = discAmt
        ..gstPercent = gstPercent
        ..gstAmt = gstAmt
        ..sDiscPercent = sDiscPercent
        ..sDiscAmt = sDiscAmt
        ..rack = rackVal;

      it.recalculate(isGstMode: _gstMode == 1);
      it.syncControllers();
      newItems.add(it);
    }

    if (newItems.isNotEmpty) {
      setState(() {
        _resetGridAndInvoiceFieldsForImport();

        if (_activeFormatName != null && _activeFormatName!.trim().isNotEmpty) {
          _supplierCtrl.text = _activeFormatName!;
        }

        for (var item in newItems) {
          _discountInteractedRows.add(item.uuid);
          _items.add(item);
        }

        for (int i = 0; i < _items.length; i++) {
          _calculateItem(i);
        }

        _isDirty = true;
        _calculateTotals();
      });

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("Imported ${newItems.length} mapped products into Purchase Grid!"),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  void _processPastedClipboardData() async {
    try {
      ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
      if (data != null && data.text != null && data.text!.trim().isNotEmpty) {
        final text = data.text!.trim();
        final rows = text.split(RegExp(r'\r?\n')).where((r) => r.trim().isNotEmpty).toList();
        if (rows.isNotEmpty) {
          final delimiter = text.contains('\t') ? '\t' : (text.contains(',') ? ',' : '');
          if (delimiter.isNotEmpty && rows[0].split(delimiter).length >= 2) {
            _processRawPastedText(text);
            return;
          }
        }
      }
      _showManualPasteWindow();
    } catch (e) {
      _showManualPasteWindow();
    }
  }

  void _showManualPasteWindow() {
    final p = Provider.of<PharmacyProvider>(context, listen: false);

    Provider.of<MdiController>(context, listen: false).openWindow(
      MdiWindow(
        id: "manual_paste_window",
        title: "Manual Excel Paste & Table Preview",
        width: 950,
        height: 650,
        content: ManualPasteTableWidget(
          provider: p,
          onImport: (newItems) {
            Provider.of<MdiController>(context, listen: false).closeWindow("manual_paste_window");
            if (newItems.isNotEmpty) {
              setState(() {
                if (_items.length == 1 && _items.first.productName.isEmpty) {
                  _items.clear();
                  _items.addAll(newItems);
                } else {
                  _items.addAll(newItems);
                }
                _isDirty = true;
                _calculateTotals();
              });

              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text("Imported ${newItems.length} products into Purchase Grid!"),
                  backgroundColor: Colors.green,
                ),
              );
            }
          },
          onCancel: () {
            Provider.of<MdiController>(context, listen: false).closeWindow("manual_paste_window");
          },
        ),
      ),
    );
  }

  void _importPastedRows(ImportMapping mapping, List<String> headers, List<List<dynamic>> dataRows) async {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    List<PurchaseItem> items = [];


    String cleanWholesalerName = (mapping.name.isEmpty || mapping.name == "Default")
        ? (_activeFormatName ?? "General")
        : mapping.name.replaceAll(' - PDF', '').replaceAll(' - EXCEL', '').trim().toUpperCase();



    final productIdMap = {for (var p in p.productMaster) p.id: p};
    final productNameMap = {for (var p in p.productMaster) p.name.trim().toUpperCase(): p};

    for (var row in dataRows) {
      if (row.isEmpty) continue;

      String extract(String appField) {
        List<String> keywords = [];
        if (mapping.fieldMappings.containsKey(appField) && mapping.fieldMappings[appField]!.isNotEmpty) {
          keywords.addAll(mapping.fieldMappings[appField]!);
        }
        final defaultKw = ImportMapping.defaultMapping().fieldMappings[appField];
        if (defaultKw != null) {
          for (var d in defaultKw) {
            if (!keywords.contains(d)) keywords.add(d);
          }
        }

        for (var k in keywords) {
          final cleanK = k.toLowerCase().replaceAll(RegExp(r'[\s._%\-]'), '');
          if (cleanK.isEmpty) continue;

          int colIdx = headers.indexWhere((h) {
            final rawH = h.trim().toLowerCase();
            if (appField == 'Mrp' && (rawH.contains('vaton') || rawH.contains('vat_on') || rawH.contains('tax_on') || rawH.contains('taxonsch') || rawH.contains('discon'))) {
              return false;
            }
            if (appField == 'Product') {
              if (rawH.contains('code') ||
                  rawH.contains('id') ||
                  rawH.contains('party') ||
                  rawH.contains('customer') ||
                  rawH.contains('buyer')) {
                return false;
              }
            }
            final cleanH = h.toLowerCase().replaceAll(RegExp(r'[\r\n\s._%\-]'), '');
            return cleanH == cleanK || (cleanH.isNotEmpty && (cleanH.startsWith(cleanK) || cleanK.startsWith(cleanH)));
          });
          if (colIdx != -1 && colIdx < row.length) {
            String val = row[colIdx]?.toString().trim() ?? "";
            if (val.isNotEmpty) return val;
          }
        }
        return "";
      }

      String rawProductName = extract('Product');
      String rawProductCode = extract('Product Code');
      if (rawProductName.isEmpty && rawProductCode.isEmpty && extract('Batch').isEmpty) continue;

      ProductMapping? foundMapping = p.findProductMapping(cleanWholesalerName, rawProductName, rawProductCode);
      Product? matchedProduct;

      if (foundMapping != null) {
        if (foundMapping.productId.isNotEmpty) {
          matchedProduct = productIdMap[foundMapping.productId];
        }
        if (matchedProduct == null && foundMapping.internalName.isNotEmpty) {
          matchedProduct = productNameMap[foundMapping.internalName.trim().toUpperCase()];
        }

        if (foundMapping.externalCode.isEmpty && rawProductCode.isNotEmpty) {
          p.saveProductMapping(ProductMapping(
            id: foundMapping.id,
            wholesalerName: foundMapping.wholesalerName,
            externalCode: rawProductCode,
            externalName: foundMapping.externalName,
            internalName: foundMapping.internalName,
            productId: foundMapping.productId,
          ));
        }
      }

      if (matchedProduct == null && rawProductName.isNotEmpty) {
        matchedProduct = productNameMap[rawProductName.trim().toUpperCase()];
      }

      double parseDouble(String v) => double.tryParse(v.replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0.0;
      int parseInt(String v) => double.tryParse(v.replaceAll(RegExp(r'[^0-9.]'), ''))?.toInt() ?? 0;

      double totalTax = parseDouble(extract('TaxPer (Total)'));
      double cgst = parseDouble(extract('CGST'));
      double sgst = parseDouble(extract('SGST'));

      double finalGstPercent = totalTax;
      if (cgst > 0 && sgst > 0) {
        finalGstPercent = TaxCalculator.roundGstPercent(cgst + sgst);
      } else if (cgst > 0) {
        finalGstPercent = TaxCalculator.roundGstPercent(cgst * 2);
      } else if (sgst > 0) {
        finalGstPercent = TaxCalculator.roundGstPercent(sgst * 2);
      }

      String resolvedProductId = "UNKNOWN";
      String resolvedProductName = rawProductName;
      int resolvedPackin = parseInt(extract('Packing'));
      double resolvedGst = finalGstPercent;
      double resolvedSDisc = parseDouble(extract('Sdisc'));
      String resolvedRack = "";
      String resolvedHsn = extract('HSN');

      if (matchedProduct != null) {
        resolvedProductId = matchedProduct.id;
        resolvedProductName = matchedProduct.name;
        if (resolvedPackin <= 0) resolvedPackin = matchedProduct.packSize;
        if (resolvedGst <= 0) resolvedGst = matchedProduct.gstPercent;
        if (resolvedSDisc <= 0) resolvedSDisc = matchedProduct.sDiscPercent;
        resolvedRack = matchedProduct.rack;
        if (resolvedHsn.isEmpty) resolvedHsn = matchedProduct.hsnCode;
      } else if (foundMapping != null && foundMapping.productId.isNotEmpty) {
        resolvedProductId = foundMapping.productId;
        resolvedProductName = foundMapping.internalName.trim().isNotEmpty ? foundMapping.internalName.trim() : rawProductName;
      } else if (foundMapping != null && foundMapping.internalName.trim().isNotEmpty) {
        resolvedProductName = foundMapping.internalName.trim();
      }

      double extractedMrp = parseDouble(extract('Mrp'));
      if (extractedMrp <= 0 && matchedProduct != null && matchedProduct.mrp > 0) {
        extractedMrp = matchedProduct.mrp;
      }

      items.add(PurchaseItem(
        id: resolvedProductId,
        productName: resolvedProductName.isNotEmpty ? resolvedProductName : (rawProductCode.isNotEmpty ? "CODE: $rawProductCode" : "BATCH: ${extract('Batch')}"),
        externalName: rawProductName,
        externalCode: rawProductCode,
        batch: extract('Batch'),
        expiry: extract('Exp'),
        qty: parseInt(extract('Qty')),
        fQty: parseInt(extract('Fqty')),
        pRate: parseDouble(extract('Prate')),
        mrp: extractedMrp,
        discPercent: parseDouble(extract('DisPer')),
        gstPercent: TaxCalculator.roundGstPercent(resolvedGst > 0 ? resolvedGst : 12.0),
        sDiscPercent: resolvedSDisc,
        packin: resolvedPackin > 0 ? resolvedPackin : 1,
        hsnCode: resolvedHsn,
        rack: resolvedRack,
      ));
    }

    if (items.isEmpty) {
      _showFastDialog(title: "Import", content: "No items could be mapped.");
      return;
    }

    final unknownItems = items.where((it) => it.id == "UNKNOWN").toList();
    final validItems = items.where((it) => it.id != "UNKNOWN").toList();

    if (unknownItems.isNotEmpty) {
      final Map<String, PurchaseItem> uniqueMap = {};
      for (var item in unknownItems) {
        String key = "${item.externalName.toLowerCase().trim()}|${item.externalCode.trim()}";
        uniqueMap.putIfAbsent(key, () => item);
      }
      final uniqueUnknown = uniqueMap.values.toList();

      if (!mounted) return;
      Provider.of<MdiController>(context, listen: false).openWindow(
        MdiWindow(
          id: "mapping_unknown_pasted_$cleanWholesalerName",
          title: "Link Unknown Products ($cleanWholesalerName)",
          width: 950,
          height: 540,
          content: ProductMappingDialog(
            wholesalerName: cleanWholesalerName,
            unknownItems: uniqueUnknown,
            provider: p,
            onImportRequested: (mappedItems) {
              Provider.of<MdiController>(context, listen: false).closeWindow("mapping_unknown_pasted_$cleanWholesalerName");
              _finalizeImportAfterMapping(mappedItems, items, validItems);
            },
          ),
        ),
      );
      return;
    }

    _finalizeImportAfterMapping(null, items, validItems);
  }

  Future<void> _resetPage({bool force = false}) async {
    if (_isResetting) return;
    _isResetting = true;

    try {
      final p = Provider.of<PharmacyProvider>(context, listen: false);

      // Protect against losing unsaved edits
      if (!force && hasUnsavedChanges()) {
        bool? discard = await _promptDiscardChanges();
        if (discard != true) return; // User chose to stay
        await p.clearPurchaseDraft();
      }

      if (!mounted) return;
      _closeAllDropdowns();
      FocusScope.of(context).unfocus();

      final oldItems = List<PurchaseItemData>.from(_items);
      final oldNextItem = _nextItem;

      String nextNo = "";
      try {
        final freshNext = await p.getNextPurchaseEntryNo().timeout(const Duration(milliseconds: 1500), onTimeout: () => "");
        nextNo = cleanEntryNo(freshNext.isNotEmpty ? freshNext : p.getNextPurchaseEntryNoSync());
      } catch (_) {
        nextNo = cleanEntryNo(p.getNextPurchaseEntryNoSync());
      }
      if (nextNo.isEmpty || nextNo == "0") {
        nextNo = "1";
      }

      if (mounted) {
        setState(() {
          _items.clear();
          _gridCtrls.clear();
          _gridFocusNodes.clear();

          _isExistingEntry = false;
          _isDeleted = false;
          _isDirty = false; // Reset dirty flag
          _hasResolvedGstMismatches = false;
          _isAutoGeneratedSupInv = false;
          _originalLoadedEntry = null; // Clear audit snapshot
          _entryTerminalId = "";
          _loadedEntryUpdatedAt = "";
          _importStockEffect = null;

          _entryNoCtrl.text = formatSaleDisplayNo(nextNo);

          _errorCells.clear();
          _discountInteractedRows.clear();
          _nextItem = PurchaseItemData();

          _supplierCtrl.clear();
          _doneByCtrl.clear();
          _supInvNoCtrl.clear();
          _invTotalCtrl.clear();
          _remarksCtrl.clear();
          _poNoCtrl.clear();
          _paymentMode = 1;
          _dueDate = DateTime.now().add(const Duration(days: 30));

          _footerDiscPctCtrl.text = "0";
          _footerDiscAmtCtrl.text = "0.00";
          _otherChargePctCtrl.text = "0";
          _otherChargeAmtCtrl.text = "0.00";
          _lessCrNoteCtrl.text = "0.00";
          _calculateFooter();
        });

        _moveFocus(-1, 0);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          for (var it in oldItems) {
            try { it.dispose(); } catch (_) {}
          }
          try { oldNextItem.dispose(); } catch (_) {}
        });
      }
    } finally {
      _isResetting = false;
    }
  }

  void _closeAllDropdowns() {
    _searchList.value = [];
    _batchList.value = [];
    _supplierSearchList.value = [];
    _doneBySearchList.value = [];
    _searchIdx.value = 0;
    _isSelectingFromDropdown = false;
  }

  void _navigateEntry(String dir) async {
    // 0. Mutex lock against rapid clicks, ghost touch, and multi-triggers
    if (_isNavigating || _isLoading || _isSaving || _isDeleting || _isProcessing) return;
    _isNavigating = true;
    if (mounted) setState(() {});

    try {
      if (dir == 'next' && !_isExistingEntry) {
        _showFastDialog(
          title: "Navigation Blocked",
          content: "Save Entry #${_entryNoCtrl.text} first before moving to the next entry.",
        );
        return;
      }

      // ---> THE FIX: Protect against losing unsaved edits <---
      if (hasUnsavedChanges()) {
        bool? discard = await _promptDiscardChanges();
        if (!mounted || discard != true) {
          return; // User chose to stay
        }
      }

      if (!mounted) return;

      // ---> THE FIX: Kill dropdowns before navigating <---
      _closeAllDropdowns();

      final p = Provider.of<PharmacyProvider>(context, listen: false);
      final String targetFy = _originalLoadedEntry?.financialYear ?? p.selectedFinancialYear;
      Map<String, dynamic>? data;

      if (!_isExistingEntry) {
        PureCloudService.invalidateNavCache();
        p.invalidateNavCache('purchase_entries');
      }

      if (PureCloudService.instance.isActive) {
        try {
          data = await PureCloudService.instance.navigateCloudDocument(
            table: 'purchase_entries',
            currentEntry: _entryNoCtrl.text,
            direction: dir,
            fy: targetFy,
            isExistingEntry: _isExistingEntry,
          ).timeout(const Duration(seconds: 4));
        } catch (_) {}
      }

      data ??= await p.navigateInvoice(
        _entryNoCtrl.text,
        dir,
        isPurchase: true,
        targetFinancialYear: targetFy,
        isExistingEntry: _isExistingEntry,
      ).timeout(const Duration(seconds: 4), onTimeout: () => null);

      if (!mounted) return;
      if (data != null) {
        if (data['is_blank'] == true) {
          _resetPage(force: true);
          _entryNoCtrl.text = formatSaleDisplayNo(data['entry_no'].toString());
        } else {
          await _loadPurchaseData(data['entry_no'].toString(), initialData: data, skipUnsavedCheck: true);
        }
      } else if (dir == 'next') {
        _showFastDialog(title: "Navigation Limit", content: "MAX ENTRY LIMIT REACHED");
      } else if (dir == 'prev') {
        _showFastDialog(title: "Navigation Limit", content: "FIRST RECORD REACHED (Entry #${_entryNoCtrl.text})");
      }
    } finally {
      if (mounted) {
        setState(() => _isNavigating = false);
      }
    }
  }



  Future<void> _loadPurchaseData(String invNo, {Map<String, dynamic>? initialData, bool skipUnsavedCheck = false}) async {
    AppLogger.instance.info("UI_NAVIGATION", "[PURCHASE_OPENED] Opened Purchase Entry #${formatSaleDisplayNo(invNo)} ($invNo)");

    if (!skipUnsavedCheck && hasUnsavedChanges()) {
      bool? discard = await _promptDiscardChanges();
      if (!mounted) return;
      if (discard != true) return;
    }

    try {
      final p = Provider.of<PharmacyProvider>(context, listen: false);
      Map<String, dynamic>? data = initialData;
      if (data == null) {
        // 1. Instant Local-First RAM/SQLite lookup (< 0.1ms)
        data = await p.navigateInvoice(invNo, 'find', isPurchase: true);

        // 2. Non-blocking cloud lookup if not found locally (including deleted)
        if (PureCloudService.instance.isActive && data == null) {
          try {
            data = await PureCloudService.instance.findDocument(
              'purchase_entries',
              invNo,
              fy: p.selectedFinancialYear,
              includeDeleted: true,
            );
          } catch (_) {}
        }
      }

      // 1. If data is found in DB or Cloud
      if (data != null && data['is_blank'] != true) {
        final loadedEntry = Map<String, dynamic>.from(data);
        List<Map<String, dynamic>> items = [];
        if (PureCloudService.instance.isActive) {
          try {
            items = await PureCloudService.instance.findDocumentItems('purchase_items', 'entry_no', loadedEntry['entry_no'].toString()).timeout(const Duration(seconds: 4));
          } catch (_) {}
        }
        if (items.isEmpty) {
          items = await p.getInvoiceItems(loadedEntry['entry_no']?.toString() ?? '', isPurchase: true).timeout(const Duration(seconds: 4), onTimeout: () => []);
        }
        setState(() {
          _isExistingEntry = true;
          _isDeleted = (loadedEntry['is_deleted'] == 1 || loadedEntry['is_deleted'] == true || loadedEntry['is_deleted'] == '1');
          _isImported = (loadedEntry['is_imported'] == 1 || loadedEntry['is_imported'] == true || loadedEntry['is_imported'] == '1');
          _isAutoGeneratedSupInv = false;

          String rawEntry = cleanEntryNo(loadedEntry['entry_no']?.toString() ?? invNo);
          _entryNoCtrl.text = formatSaleDisplayNo(rawEntry);
          _entryTerminalId = loadedEntry['terminal_id']?.toString() ?? '';
          _loadedEntryUpdatedAt = loadedEntry['updated_at']?.toString() ?? loadedEntry['date']?.toString() ?? DateTime.now().toIso8601String();
          _date = DateTime.tryParse(loadedEntry['date']?.toString() ?? '') ?? DateTime.now();
          _paymentMode = (loadedEntry['payment_mode'] == 'CASH' || loadedEntry['payment_status'] == 1) ? 2 : 1;
          int days = (loadedEntry['days'] as num?)?.toInt() ?? 0;
          _dueDate = days > 0 ? _date.add(Duration(days: days)) : _date;
          _supplierCtrl.text = loadedEntry['supplier_name']?.toString() ?? "";
          _supInvNoCtrl.text = cleanInvoiceNo(loadedEntry['sup_inv_no']?.toString() ?? '');
          _doneByCtrl.text = loadedEntry['done_by']?.toString() ?? "";

          final double loadedInvTot = (loadedEntry['inv_total'] as num?)?.toDouble() ?? 0.0;
          final double loadedGrandTot = (loadedEntry['grand_total'] as num?)?.toDouble() ?? 0.0;
          _invTotalCtrl.text = (loadedInvTot > 0 ? loadedInvTot : loadedGrandTot).toString();
          _remarksCtrl.text = loadedEntry['remarks']?.toString() ?? "";

          for (var it in _items) {
            it.dispose();
          }
          _nextItem.dispose();

          _items.clear();
          _discountInteractedRows.clear();
          _nextItem = PurchaseItemData();

          int origIdx = 0;
          for (var m in items) {
            int dbQty = int.tryParse(m['qty']?.toString() ?? "0") ?? 0;
            int dbFQty = int.tryParse(m['f_qty']?.toString() ?? "0") ?? 0;
            int dbPackin = int.tryParse(m['packin']?.toString() ?? "1") ?? 1;

            int originalLoose = (dbQty + dbFQty) * dbPackin;
            int currentStock = 0;
            try {
              final pId = m['product_id']?.toString() ?? '';
              final pName = (m['product_name'] ?? '').toString().trim().toUpperCase();
              final targetBatch = (m['batch'] ?? '').toString().trim().toUpperCase();
              final batchMatch = p.productBatchMap["$pId|$targetBatch"] ?? p.productBatchMap["$pName|$targetBatch"];
              if (batchMatch != null) {
                currentStock = batchMatch.stock;
              } else {
                final matches = p.getBatchesForProduct(pId, pName);
                final match = matches.firstWhere((prod) => prod.batch.trim().toUpperCase() == targetBatch, orElse: () => Product(id: "", name: "", batch: "", stock: 0));
                currentStock = match.stock;
              }
            } catch (_) {}

            int consumed = originalLoose - currentStock;
            bool consumedFlag = consumed > 0;
            int minReq = consumedFlag ? (consumed / dbPackin).ceil() : 0;

            final it = PurchaseItemData()
              ..originalIndex = origIdx++
              ..isConsumed = consumedFlag
              ..consumedLooseUnits = consumed
              ..minStripsRequired = minReq
              ..productId = m['product_id']?.toString() ?? ""
              ..productName = m['product_name'] ?? ""
              ..batch = m['batch'] ?? ""
              ..rack = (m['rack']?.toString() ?? "").isNotEmpty ? m['rack'] : (m['master_rack']?.toString() ?? "")
              ..hsncode = (m['hsn_code']?.toString() ?? "").isNotEmpty ? m['hsn_code'] : (m['master_hsn']?.toString() ?? "")
              ..expiry = normalizeExpiry(m['expiry'] ?? "")
              ..packin = dbPackin
              ..qty = dbQty
              ..fQty = dbFQty
              ..mrp = double.tryParse(m['mrp']?.toString() ?? "0") ?? 0.0
              ..pRate = double.tryParse(m['p_rate']?.toString() ?? "0") ?? 0.0
              ..sRate = double.tryParse(m['s_rate']?.toString() ?? "0") ?? 0.0
              ..lCost = double.tryParse(m['l_cost']?.toString() ?? "0") ?? 0.0
              ..discPercent = double.tryParse(m['disc_percent']?.toString() ?? "0") ?? 0.0
              ..sDiscPercent = (double.tryParse(m['s_disc_percent']?.toString() ?? "0") ?? 0.0) != 0.0
                  ? (double.tryParse(m['s_disc_percent']?.toString() ?? "0") ?? 0.0)
                  : (double.tryParse(m['master_s_disc']?.toString() ?? "0") ?? 0.0)
              ..gstPercent = TaxCalculator.roundGstPercent(double.tryParse(m['gst_percent']?.toString() ?? "0") ?? 0.0);

            it.recalculate(isGstMode: _gstMode == 1);
            it.syncControllers();

            if (it.discPercent != 0) {
              _discountInteractedRows.add(it.uuid);
            }
            _items.add(it);
          }
          _isBulkUpdating = true;
          for (int i = 0; i < _items.length; i++) {
            _calculateItem(i);
          }
          _isBulkUpdating = false;
          _calculateFooter();

          _originalLoadedEntry = PurchaseEntry(
            entryNo: _entryNoCtrl.text,
            financialYear: loadedEntry['financial_year']?.toString() ?? p.selectedFinancialYear,
            date: _date,
            supplierName: _supplierCtrl.text.trim(),
            supInvNo: _supInvNoCtrl.text.trim(),
            supInvDate: _supInvDate,
            doneBy: _doneByCtrl.text.trim(),
            remarks: _remarksCtrl.text.trim(),
            discount: double.tryParse(_footerDiscAmtCtrl.text) ?? 0.0,
            otherCharge: double.tryParse(_otherChargeAmtCtrl.text) ?? 0.0,
            items: _items.where((it) => it.productName.trim().isNotEmpty).map((it) => PurchaseItem(
              id: it.productId,
              productName: it.productName,
              batch: it.batch,
              expiry: it.expiry,
              packin: it.packin,
              qty: it.qty,
              fQty: it.fQty,
              mrp: it.mrp,
              pRate: it.pRate,
              discPercent: it.discPercent,
              discAmt: it.discAmt,
              gstPercent: it.gstPercent,
              total: it.total,
              sRate: it.sRate,
              lCost: it.lCost,
              rack: it.rack,
              hsnCode: it.hsncode,
            )).toList(),
            grandTotal: _grandTotalNotifier.value,
            terminalId: _entryTerminalId,
            updatedAt: _loadedEntryUpdatedAt,
            isDeleted: _isDeleted,
          );

          _highlightedRowIndices.clear();
          if (widget.highlightProduct != null && widget.highlightProduct!.trim().isNotEmpty) {
            final target = widget.highlightProduct!.trim().toUpperCase();
            for (int i = 0; i < _items.length; i++) {
              final pName = _items[i].productName.trim().toUpperCase();
              if (pName.isNotEmpty && (pName == target || pName.contains(target) || target.contains(pName))) {
                _highlightedRowIndices.add(i);
              }
            }
          }
          _isDirty = false;
        });

        if (_highlightedRowIndices.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _moveFocus(_highlightedRowIndices.first, 1);
            }
          });
        }
      } else if (mounted) {
        // 2. Unsaved/Blank New Entry
        FocusScope.of(context).unfocus();
        setState(() {
          _isExistingEntry = false;
          _isDeleted = false;
          _isDirty = false;
          _isImported = false;
          _isAutoGeneratedSupInv = false;
          _originalLoadedEntry = null;
          _entryTerminalId = "";
          _loadedEntryUpdatedAt = "";
          _importStockEffect = null;

          String rawEntry = invNo.trim();
          if (rawEntry.contains('_')) {
            rawEntry = rawEntry.substring(rawEntry.indexOf('_') + 1);
          }
          _entryNoCtrl.text = rawEntry;

          for (var it in _items) {
            it.dispose();
          }
          _nextItem.dispose();
          _items.clear();
          _nextItem = PurchaseItemData();
          _discountInteractedRows.clear();
          _supplierCtrl.clear();
          _doneByCtrl.clear();
          _supInvNoCtrl.clear();
          _invTotalCtrl.clear();
          _remarksCtrl.clear();
          _poNoCtrl.clear();
          _footerDiscPctCtrl.text = "0";
          _footerDiscAmtCtrl.text = "0.00";
          _otherChargePctCtrl.text = "0";
          _otherChargeAmtCtrl.text = "0.00";
          _lessCrNoteCtrl.text = "0.00";
          _calculateFooter();
          _isDirty = false;
        });
      }
    } catch (e, stack) {
      AppLogger.instance.error("UI_ERROR", "Error loading purchase data for $invNo: $e\n$stack");
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _showFastDialog({required String title, required String content}) async {
    if (_isDialogOpen) return;
    if (mounted) setState(() => _isDialogOpen = true);
    try {
      await AppDialogs.showFastDialog(context: context, title: title, content: content);
    } finally {
      if (mounted) {
        setState(() => _isDialogOpen = false);
        if (_focusedRowIndex >= 0 && _focusedRowIndex <= _items.length) {
          _moveFocus(_focusedRowIndex, 1);
        }
      }
    }
  }

  void _showFindDialog() {
    final TextEditingController entryNoCtrl = TextEditingController();
    final TextEditingController supplierCtrl = TextEditingController();
    final TextEditingController supInvCtrl = TextEditingController();
    final ValueNotifier<List<Map<String, dynamic>>> searchResults = ValueNotifier([]);
    final ValueNotifier<bool> isSearching = ValueNotifier(false);
    final SearchDebouncer findDebouncer = SearchDebouncer(milliseconds: 180);
    int querySeq = 0;

    void runQuery({bool immediate = false}) {
      Future<void> execute() async {
        final seq = ++querySeq;
        isSearching.value = true;
        try {
          final results = await PharmacyConvergenceHelper.searchPurchasesIncludingDeleted(
            supplier: supplierCtrl.text,
            supInvNo: supInvCtrl.text,
            entryNo: entryNoCtrl.text,
          );
          if (!mounted || seq != querySeq) return;
          searchResults.value = results;
        } finally {
          if (mounted && seq == querySeq) {
            isSearching.value = false;
          }
        }
      }

      if (immediate) {
        findDebouncer.cancel();
        execute();
      } else {
        findDebouncer.run(execute);
      }
    }

    runQuery(immediate: true);

    setState(() => _isDialogOpen = true);
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: const Row(
            children: [
              Icon(Icons.search, color: Colors.blue, size: 24),
              SizedBox(width: 8),
              Text("Search Purchase Entry", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ],
          ),
          content: SizedBox(
            width: 700,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: entryNoCtrl,
                          autofocus: true,
                          decoration: const InputDecoration(
                            labelText: "Entry No",
                            prefixIcon: Icon(Icons.receipt_long, size: 18),
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (_) => runQuery(),
                          onSubmitted: (v) {
                            if (v.trim().isNotEmpty) Navigator.pop(ctx, v.trim());
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: supplierCtrl,
                          decoration: const InputDecoration(
                            labelText: "Wholesaler / Supplier",
                            prefixIcon: Icon(Icons.local_shipping, size: 18),
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (_) => runQuery(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: supInvCtrl,
                          decoration: const InputDecoration(
                            labelText: "Sup. Inv No",
                            prefixIcon: Icon(Icons.numbers, size: 18),
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (_) => runQuery(),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    height: 240,
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.blue.shade800, width: 1.5),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Column(
                      children: [
                        Container(
                          height: 30,
                          color: Colors.blue.shade900,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: const Row(
                            children: [
                              SizedBox(width: 80, child: Text("Entry No", style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
                              SizedBox(width: 60, child: Text("PC", style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
                              SizedBox(width: 85, child: Text("Date", style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
                              Expanded(flex: 3, child: Text("Wholesaler", style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
                              Expanded(flex: 2, child: Text("Sup Inv", style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
                              SizedBox(width: 85, child: Text("Total", textAlign: TextAlign.right, style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
                            ],
                          ),
                        ),
                        Expanded(
                          child: ValueListenableBuilder<bool>(
                            valueListenable: isSearching,
                            builder: (ctx, loading, _) {
                              if (loading) {
                                return const Center(child: CircularProgressIndicator(strokeWidth: 2));
                              }
                              return ValueListenableBuilder<List<Map<String, dynamic>>>(
                                valueListenable: searchResults,
                                builder: (ctx, list, _) {
                                  if (list.isEmpty) {
                                    return const Center(child: Text("No matching purchase entries", style: TextStyle(color: Colors.grey)));
                                  }
                                  return ListView.builder(
                                    padding: EdgeInsets.zero,
                                    itemCount: list.length,
                                    itemBuilder: (ctx, i) {
                                      final row = list[i];
                                      final String en = cleanEntryNo(row['entry_no']?.toString() ?? '');
                                      final String pcId = row['terminal_id']?.toString() ?? '';
                                      final bool isRowDeleted = (row['is_deleted'] == 1 || row['is_deleted'] == true || row['is_deleted'] == '1');
                                      String dtStr = "";
                                      try {
                                        final dt = DateTime.tryParse(row['date']?.toString() ?? '');
                                        if (dt != null) dtStr = DateFormat('dd/MM/yyyy').format(dt);
                                      } catch (_) {}
                                      final String supName = row['supplier_name']?.toString() ?? '';
                                      final String supInv = row['sup_inv_no']?.toString() ?? '';
                                      final double tot = (row['grand_total'] as num?)?.toDouble() ?? 0.0;

                                      return InkWell(
                                        onTap: () => Navigator.pop(ctx, en),
                                        child: DeletedEntryStyle.strikethroughRow(
                                          isDeleted: isRowDeleted,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                            decoration: BoxDecoration(
                                              color: isRowDeleted
                                                  ? Colors.transparent
                                                  : (i % 2 == 0 ? Colors.white : Colors.blue.shade50.withValues(alpha: 0.4)),
                                              border: Border(bottom: BorderSide(color: Colors.grey.shade200, width: 0.5)),
                                            ),
                                            child: Row(
                                              children: [
                                                SizedBox(
                                                  width: 80,
                                                  child: Row(
                                                    mainAxisSize: MainAxisSize.min,
                                                    children: [
                                                      Flexible(
                                                        child: Text(
                                                          en,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: DeletedEntryStyle.textStyle(
                                                            isDeleted: isRowDeleted,
                                                            fontSize: 12,
                                                            fontWeight: FontWeight.bold,
                                                            color: Colors.blue,
                                                          ),
                                                        ),
                                                      ),
                                                      if (isRowDeleted) ...[
                                                        const SizedBox(width: 2),
                                                        DeletedEntryStyle.deletedBadge(),
                                                      ],
                                                    ],
                                                  ),
                                                ),
                                                SizedBox(
                                                  width: 60,
                                                  child: Align(
                                                    alignment: Alignment.centerLeft,
                                                    child: DeletedEntryStyle.terminalBadge(pcId, isDeleted: isRowDeleted),
                                                  ),
                                                ),
                                                SizedBox(width: 85, child: Text(dtStr, style: DeletedEntryStyle.textStyle(isDeleted: isRowDeleted, fontSize: 12, fontWeight: FontWeight.w600))),
                                                Expanded(flex: 3, child: Text(supName, overflow: TextOverflow.ellipsis, style: DeletedEntryStyle.textStyle(isDeleted: isRowDeleted, fontSize: 12, fontWeight: FontWeight.bold))),
                                                Expanded(flex: 2, child: Text(supInv, overflow: TextOverflow.ellipsis, style: DeletedEntryStyle.textStyle(isDeleted: isRowDeleted, fontSize: 12, fontWeight: FontWeight.w600))),
                                                SizedBox(width: 85, child: Text("₹${tot.toStringAsFixed(2)}", textAlign: TextAlign.right, style: DeletedEntryStyle.textStyle(isDeleted: isRowDeleted, fontSize: 12, fontWeight: FontWeight.bold))),
                                              ],
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  );
                                },
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("CANCEL")),
            ElevatedButton(
              onPressed: () {
                if (entryNoCtrl.text.trim().isNotEmpty) {
                  Navigator.pop(ctx, entryNoCtrl.text.trim());
                } else {
                  runQuery(immediate: true);
                }
              },
              child: const Text("SEARCH"),
            ),
          ],
        );
      },
    ).then((val) {
      if (mounted) setState(() => _isDialogOpen = false);
      findDebouncer.cancel();
      if (val != null && val.toString().isNotEmpty) _loadPurchaseData(val.toString());
    });
  }

  void _showDeleteConfirm() async {
    if (_isDeleting || _isSaving || _isLoading || _isProcessing) return;
    if (!_isExistingEntry || _isDeleted || _isImported) return;
    if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
    if (!mounted) return;
    _isDeleting = true;

    try {
      final p = Provider.of<PharmacyProvider>(context, listen: false);
      await p.syncInventoryFromDb();
      if (!mounted) return;

      final cleanCurrent = cleanEntryNo(_entryNoCtrl.text);
      if (cleanCurrent.isEmpty) return;

      // Same server calendar day -> direct (NO PIN). Prior day -> Master Password PIN.
      final allowed = await PharmacyConvergenceHelper.verifyDeletePermission(
        context,
        p,
        entryDate: _date,
        fromAnalysisOrReport: false,
        entryLabel: 'Purchase #$cleanCurrent',
      );
      if (!mounted || !allowed) return;

      final res = await AppDialogs.showConfirmDialog(
        context: context,
        title: "Delete Entry?",
        content: "Are you sure you want to soft-delete Purchase Entry #$cleanCurrent?\nOriginal items and totals will remain visible with a red strikethrough, and you can restore it anytime via Edit (no PIN).",
        isDangerous: true,
      );

      if (res == true && mounted) {
        DbHelper.setBillingActive(true);
        try {
          await PharmacyConvergenceHelper.voidDocumentOnlineFirst(
            context,
            p,
            table: 'purchase_entries',
            entryNo: cleanCurrent,
            expectedUpdatedAt: _loadedEntryUpdatedAt,
            productNameHint: _items.isNotEmpty ? _items.first.productName : '',
          );
          if (mounted) {
            await _loadPurchaseData(cleanCurrent, skipUnsavedCheck: true);
            await _refreshRecentPurchasesList();
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text("Purchase Entry #$cleanCurrent marked as DELETED.")),
              );
            }
          }
        } on BlockingEntriesException catch (blk) {
          if (mounted) {
            await PharmacyConvergenceHelper.showBlockingEntriesDialog(context, blk);
          }
        } finally {
          DbHelper.setBillingActive(false);
        }
      }
    } catch (e) {
      if (mounted) {
        _showFastDialog(
          title: "Delete Blocked",
          content: e.toString().replaceAll("Exception: ", ""),
        );
      }
    } finally {
      _isDeleting = false;
    }
  }

  void _printPurchase() {
    if (_isDeleted) {
      _showFastDialog(
        title: "Print Locked",
        content: "Cannot print a deleted purchase entry. Click Edit to modify & restore it first.",
      );
      return;
    }
    _exportToPdf();
  }

  void _exportToPdf() async {
    if (_isDeleted) {
      _showFastDialog(
        title: "PDF Locked",
        content: "Cannot generate PDF for a deleted purchase entry. Click Edit to modify & restore it first.",
      );
      return;
    }
    if (_items.isEmpty) return;
    final pharma = Provider.of<PharmacyProvider>(context, listen: false);

    final entry = PurchaseEntry(
      entryNo: _entryNoCtrl.text.isEmpty ? "DRAFT" : _entryNoCtrl.text,
      date: _date,
      supplierName: _supplierCtrl.text,
      supInvNo: cleanInvoiceNo(_supInvNoCtrl.text),
      supInvDate: _supInvDate,
      items: _items.where((it) => it.productName.isNotEmpty).map((it) => PurchaseItem(
        id: it.productId,
        productName: it.productName, batch: it.batch, expiry: it.expiry,
        packin: it.packin, qty: it.qty, fQty: it.fQty, mrp: it.mrp, pRate: it.pRate,
        gross: it.gross, discPercent: it.discPercent, discAmt: it.discAmt, net: it.net,
        gstPercent: it.gstPercent, gstAmt: it.gstAmt, total: it.total, rack: it.rack,
        hsnCode: it.hsncode, sDiscPercent: it.sDiscPercent, sRate: it.sRate, lCost: it.lCost,
      )).toList(),
      subTotal: double.tryParse(_subTotalCtrl.text) ?? 0.0,
      discount: double.tryParse(_footerDiscAmtCtrl.text) ?? 0.0,
      grandTotal: _grandTotalNotifier.value,
    );

    await printWithCurrentProfile(
      context: context,
      invoice: entry,
      companyProfile: pharma.companyProfile,
      a4PdfBuilder: () async => await InvoicePdfGenerator.buildPurchasePdf(entry, pharma.companyProfile, isAutoGenerated: _isAutoGeneratedSupInv),
      isAutoGeneratedSupInv: _isAutoGeneratedSupInv,
    );
  }

  void _exportToExcel() async {
    final validItems = _items.where((it) => it.productName.trim().isNotEmpty).toList();
    if (validItems.isEmpty) {
      AppDialogs.showFastDialog(context: context, title: "Export Excel", content: "No items in the current purchase entry to export.");
      return;
    }
    try {
      final p = Provider.of<PharmacyProvider>(context, listen: false);
      String entryNoStr = _entryNoCtrl.text.isEmpty ? "DRAFT" : _entryNoCtrl.text.replaceAll('/', '_');
      String? result = await FilePicker.saveFile(
        dialogTitle: 'Save Purchase Excel',
        fileName: 'purchase_$entryNoStr.xlsx',
        type: FileType.custom,
        allowedExtensions: ['xlsx'],
      );

      if (result != null) {
        final entry = PurchaseEntry(
          entryNo: _entryNoCtrl.text.isEmpty ? "DRAFT" : _entryNoCtrl.text,
          date: _date,
          supplierName: _supplierCtrl.text,
          supInvNo: cleanInvoiceNo(_supInvNoCtrl.text),
          supInvDate: _supInvDate,
          items: validItems.map((it) => PurchaseItem(
            id: it.productId,
            productName: it.productName, batch: it.batch, expiry: it.expiry,
            packin: it.packin, qty: it.qty, fQty: it.fQty, mrp: it.mrp, pRate: it.pRate,
            gross: it.gross, discPercent: it.discPercent, discAmt: it.discAmt, net: it.net,
            gstPercent: it.gstPercent, gstAmt: it.gstAmt, total: it.total, rack: it.rack,
            hsnCode: it.hsncode, sDiscPercent: it.sDiscPercent, sRate: it.sRate, lCost: it.lCost,
          )).toList(),
          subTotal: double.tryParse(_subTotalCtrl.text) ?? 0.0,
          discount: double.tryParse(_footerDiscAmtCtrl.text) ?? 0.0,
          grandTotal: _grandTotalNotifier.value,
        );
        await p.exportSinglePurchaseToExcel(result, entry);
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Purchase Entry Exported successfully!"), backgroundColor: Colors.green));
      }
    } catch (e) {
      if (mounted) AppDialogs.showFastDialog(context: context, title: "Export Error", content: "Export failed: $e");
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    final currentFY = p.selectedFinancialYear;
    final purchases = p.purchases;
    final String currentSupplier = _supplierCtrl.text.trim().toLowerCase();
    final String currentSupInvNo = cleanInvoiceNo(_supInvNoCtrl.text.trim()).toLowerCase();
    final String currentEntryNo = cleanEntryNo(_entryNoCtrl.text.trim());

    bool isDuplicateSupInv = false;
    if (currentSupplier.isNotEmpty && currentSupInvNo.isNotEmpty && purchases.isNotEmpty) {
      isDuplicateSupInv = purchases.any((pur) {
        if (cleanEntryNo(pur.entryNo) == currentEntryNo) return false;
        final purSup = pur.supplierName.trim().toLowerCase();
        final purInv = cleanInvoiceNo(pur.supInvNo.trim()).toLowerCase();
        final purFY = pur.financialYear.isNotEmpty ? pur.financialYear : currentFY;
        return purSup == currentSupplier && purInv == currentSupInvNo && purFY == currentFY;
      });
    }

    return PopScope(
      canPop: _items.isEmpty,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_items.isNotEmpty) {
          AppDialogs.showConfirmDialog(
            context: context,
            title: "Unsaved Purchase Items",
            content: "You have unsaved items in the purchase grid. Exit without saving?",
          ).then((exit) {
            if (exit == true && context.mounted) {
              Navigator.of(context).pop();
            }
          });
        }
      },
      child: Focus(
        focusNode: _rootFocus,
        onKeyEvent: (node, event) {
          bool handled = _handleKeyEvent(event);
          return handled ? KeyEventResult.handled : KeyEventResult.ignored;
        },
        child: FocusScope(
          child: Scaffold(
            backgroundColor: AppColors.of(context).background,
            body: Stack(
              clipBehavior: Clip.none,
              children: [
              Column(children: [
                _buildTopToolbar(),
                if (_isImported)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    color: const Color(0xFF1E3A8A),
                    child: Row(
                      children: [
                        const Icon(Icons.lock_rounded, color: Colors.cyanAccent, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            "🔒 HISTORICAL IMPORTED ENTRY: Purchase Entry #${_entryNoCtrl.text} is locked (Read-Only). Use Stock Adjustment for inventory changes.",
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13, letterSpacing: 0.5),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(color: const Color(0xFF1E1B4B), borderRadius: BorderRadius.circular(4), border: Border.all(color: Colors.cyanAccent)),
                          child: const Text("READ-ONLY", style: TextStyle(color: Colors.cyanAccent, fontWeight: FontWeight.bold, fontSize: 11)),
                        ),
                      ],
                    ),
                  ),
                if (_isDeleted)
                  DeletedEntryStyle.deletedEntryBanner(
                    label: 'Purchase Entry',
                    entryNo: _entryNoCtrl.text,
                    terminalId: _entryTerminalId,
                    onEditRestore: () => _promptSave(forceEdit: true),
                  ),
                StockStartBanner(date: _date),
                PurchaseHeader(
                  entryNo: _entryNoCtrl.text,
                  entryNavBox: _entryNavBox(),
                  paymentMode: _paymentMode,
                  onPaymentModeChanged: (v) { _markDirty(); setState(() => _paymentMode = v); },
                  supplierCtrl: _supplierCtrl,
                  supplierFocus: _supplierFocus,
                  supplierLayer: _supplierLayer,
                  onSupplierChanged: (val) { _markDirty(); _startSupplierSearch(val); },
                  dueDate: _dueDate,
                  onDueDateChanged: (d) { _markDirty(); setState(() => _dueDate = d); },
                  doneByCtrl: _doneByCtrl,
                  doneByFocus: _doneByFocus,
                  doneByLayer: _doneByLayer,
                  onDoneByChanged: (val) { _markDirty(); _startDoneBySearch(val); },
                  gstMode: _gstMode,
                  onGstModeChanged: (v) { _markDirty(); setState(() => _gstMode = v); },
                  date: _date,
                  onDateChanged: (d) { _markDirty(); setState(() => _date = d); },
                  supInvDate: _supInvDate,
                  onSupInvDateChanged: (d) { _markDirty(); setState(() => _supInvDate = d); },
                  supInvNoCtrl: _supInvNoCtrl,
                  supInvNoFocus: _supInvNoFocus,
                  isAutoGeneratedSupInv: _isAutoGeneratedSupInv,
                  isDuplicateSupInv: isDuplicateSupInv,
                  onSupInvNoChanged: (val) {
                    _markDirty();
                    if (_isAutoGeneratedSupInv) {
                      setState(() => _isAutoGeneratedSupInv = false);
                    }
                  },
                  invTotalCtrl: _invTotalCtrl,
                  invTotalFocus: _invTotalFocus,
                  onHeaderSubmitted: (row, col) => _onFieldSubmitted(row, col),
                  formatSelector: _buildFormatSelector(),
                  smartPasteZone: _buildSmartPasteZone(),
                ),
                Expanded(child: LayoutBuilder(builder: (ctx, con) {
                  final double availableWidth = con.maxWidth;
                  if (!_hasCustomColWidths && availableWidth > 0) {
                    double defaultSum = 0;
                    _colWidths.forEach((k, v) => defaultSum += v);
                    if (defaultSum > 0) {
                      double scale = availableWidth / defaultSum;
                      if (scale < 1.0) {
                        _colWidths[0] = (30 * scale).clamp(22.0, 30.0);
                        _colWidths[1] = (220 * scale).clamp(120.0, 350.0);
                        _colWidths[2] = (90 * scale).clamp(55.0, 90.0);
                        _colWidths[3] = (40 * scale).clamp(28.0, 40.0);
                        _colWidths[4] = (70 * scale).clamp(45.0, 70.0);
                        _colWidths[5] = (50 * scale).clamp(38.0, 50.0);
                        _colWidths[6] = (35 * scale).clamp(26.0, 35.0);
                        _colWidths[7] = (55 * scale).clamp(38.0, 55.0);
                        _colWidths[8] = (55 * scale).clamp(38.0, 55.0);
                        _colWidths[9] = (65 * scale).clamp(45.0, 65.0);
                        _colWidths[10] = (65 * scale).clamp(45.0, 65.0);
                        _colWidths[11] = (75 * scale).clamp(50.0, 75.0);
                        _colWidths[12] = (38 * scale).clamp(28.0, 38.0);
                        _colWidths[13] = (65 * scale).clamp(45.0, 65.0);
                        _colWidths[14] = (75 * scale).clamp(50.0, 75.0);
                        _colWidths[15] = (38 * scale).clamp(28.0, 38.0);
                        _colWidths[16] = (54 * scale).clamp(38.0, 54.0);
                        _colWidths[17] = (85 * scale).clamp(60.0, 85.0);
                        _colWidths[18] = (42 * scale).clamp(30.0, 42.0);
                        _colWidths[19] = (52 * scale).clamp(38.0, 52.0);
                        _colWidths[20] = (75 * scale).clamp(50.0, 75.0);
                        _colWidths[21] = (75 * scale).clamp(50.0, 75.0);
                        _colWidths[22] = 48.0;
                      } else {
                        double fixedTotal = 0;
                        _colWidths.forEach((k, v) { if (k != 1) fixedTotal += v; });
                        if (availableWidth > fixedTotal + 220) {
                          _colWidths[1] = availableWidth - fixedTotal;
                        }
                      }
                    }
                  }

                  double finalTw = 0;
                  _colWidths.forEach((_, v) => finalTw += v);
                  if (finalTw < availableWidth) finalTw = availableWidth;

                  return _safeScrollbar(
                    controller: _gridScrollCtrl, thumbVisibility: true,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal, controller: _gridScrollCtrl,
                      child: SizedBox(
                        width: finalTw,
                        height: con.maxHeight,
                        child: Column(children: [
                          _buildGridHeader(),
                          Expanded(child: _buildGrid()),
                          _buildGridSummary(),
                        ])),
                    ),
                  );
                })),
                PurchaseFooter(
                  recentPurchasesList: _recentPurchasesList(),
                  purchaseHistoryList: _purchaseHistoryList(),
                  historyProductName: _historyProductName,
                  remarksCtrl: _remarksCtrl,
                  remarksFocus: _remarksFocus,
                  totalCalculationSection: _totalCalculationSection(),
                  section1Headers: const [
                    {'title': 'Entry', 'flex': 2},
                    {'title': 'PC', 'flex': 2, 'align': Alignment.center},
                    {'title': 'Wholesale', 'flex': 3},
                    {'title': 'Amount', 'flex': 2, 'align': Alignment.centerRight},
                  ],
                ),
                _buildShortcutLegend(),
              ]),
              Positioned.fill(child: _buildOverlays()),
            ]),
          ),
        ),
      ),
    );
  }

  void _showSyncSettingsDialog() {
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDlgState) {
          final config = ServerConfigService.instance;
          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.sync_rounded, color: Colors.teal),
                SizedBox(width: 8),
                Text("Save & Cloud Sync Settings"),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    "Instant Storage + Background Cloud Sync",
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  subtitle: const Text(
                    "Saves entries to local storage immediately and syncs to cloud in background without showing loading screen.",
                    style: TextStyle(fontSize: 11),
                  ),
                  value: config.bgSyncOnSave,
                  activeThumbColor: Colors.teal,
                  onChanged: (val) async {
                    await config.setBgSyncOnSave(val);
                    setDlgState(() {});
                  },
                ),
                const Divider(),
                const Text(
                  "CLOUD STATUS",
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.grey),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(
                      config.isConnected ? Icons.cloud_done_rounded : Icons.cloud_off_rounded,
                      color: config.isConnected ? Colors.green : Colors.orange,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      config.isConnected ? "Cloud Server Connected" : "Offline / Standby Mode",
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: config.isConnected ? Colors.green.shade800 : Colors.orange.shade800,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              TextButton.icon(
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text("Sync Pending Records Now"),
                onPressed: () {
                  SupabaseSyncService.instance.triggerInstantSync();
                  Navigator.pop(ctx);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text("Sync cycle triggered in background")),
                  );
                },
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text("Close"),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showManualAndLegendDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: Colors.blue.shade100, shape: BoxShape.circle),
              child: const Icon(Icons.info_outline_rounded, color: Colors.blue, size: 24),
            ),
            const SizedBox(width: 12),
            const Text("ℹ️ Indicator Legend & Calculation Manual", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          ],
        ),
        content: SizedBox(
          width: 580,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text("COLOR INDICATORS LEGEND", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Colors.blueGrey, letterSpacing: 1.2)),
                const SizedBox(height: 10),
                _legendTile(Colors.white, Colors.red.shade800, "Red Text on White Background", "Low Margin Alert (< 23.7% pure profit margin)"),
                _legendTile(Colors.white, Colors.blue.shade800, "Blue Text with ▲ / ▼", "Price / MRP Changed compared to Product Master"),

                _legendTile(Colors.red.shade100, Colors.red.shade900, "Red Row Highlight", "Negative Margin (P.Rate >= MRP) or Expired Stock"),
                const SizedBox(height: 12),
                const Text("EXPIRY COLOR SLABS", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: Colors.blueGrey)),
                const SizedBox(height: 6),
                _legendTile(Colors.red.shade900, Colors.white, "Dark Red 🔴", "Expired or ≤ 3 Months Shelf Life"),
                _legendTile(Colors.red.shade700, Colors.white, "Red 🔴", "≤ 6 Months Shelf Life (Distributor Return Warning)"),
                _legendTile(Colors.orange.shade800, Colors.white, "Orange 🟧", "≤ 1 Year / 12 Months Shelf Life"),
                _legendTile(Colors.amber.shade700, Colors.white, "Yellow 🟨", "≤ 1.5 Years / 18 Months Shelf Life"),
                _legendTile(Colors.lightGreen.shade700, Colors.white, "Light Green 🟢", "≤ 2 Years / 24 Months Shelf Life"),
                _legendTile(Colors.green.shade700, Colors.white, "Green 🟢", "≤ 3 Years / 36 Months Shelf Life"),
                _legendTile(Colors.teal.shade800, Colors.white, "Dark Green 🟢", "> 3 Years / > 36 Months Shelf Life"),
                const SizedBox(height: 20),
                const Divider(),
                const SizedBox(height: 12),
                const Text("CALCULATION FORMULAS", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Colors.blueGrey, letterSpacing: 1.2)),
                const SizedBox(height: 10),
                _formulaTile("Effective Purchase Rate (with FQTY)", "(Purchase Rate × Paid Qty) / (Paid Qty + Free Qty)"),
                _formulaTile("Pure Margin % (No Discount)", "((MRP - Effective P.Rate) / MRP) × 100"),
                _formulaTile("Net Margin % (With L.Cost)", "((MRP - Landed Cost) / Landed Cost) × 100"),
                _formulaTile("Net Landed Cost", "(Purchase Rate - Discount) + GST Tax Amount"),
                _formulaTile("GST Tax Amount", "Net Amount × (GST % / 100)"),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("CLOSE", style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Widget _legendTile(Color bg, Color fg, String title, String desc) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.grey.shade300)),
      child: Row(
        children: [
          Text(title, style: TextStyle(fontWeight: FontWeight.bold, color: fg, fontSize: 12)),
          const SizedBox(width: 12),
          Expanded(child: Text(desc, style: const TextStyle(fontSize: 11, color: Colors.black87))),
        ],
      ),
    );
  }

  Widget _formulaTile(String title, String formula) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: Colors.grey.shade50, borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.grey.shade200)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Colors.blueGrey)),
          const SizedBox(height: 4),
          SelectableText(formula, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, fontFamily: 'monospace', color: Colors.blue.shade900)),
        ],
      ),
    );
  }

  void _showPurchaseItemMathBreakdown(PurchaseItemData item) {
    double baseRate = item.pRate;
    int qty = item.qty;
    int fQty = item.fQty;
    double effRate = item.effectivePRate;
    double discPct = item.discPercent;
    double discAmt = item.discAmt;
    double netAmt = item.net;
    double gstPct = item.gstPercent;
    double gstAmt = item.gstAmt;
    int totalUnits = qty + fQty;
    double lCost = item.lCost > 0 ? item.lCost : ((netAmt + gstAmt) / (totalUnits > 0 ? totalUnits : 1));
    double mrp = item.mrp;
    double pureMargin = item.profitPctNoDisc;
    double netMargin = lCost > 0 ? ((mrp - lCost) / lCost) * 100.0 : 0.0;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: Colors.teal.shade100, shape: BoxShape.circle),
              child: const Icon(Icons.calculate_rounded, color: Colors.teal, size: 24),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text("Line Calculation: ${item.productName}", style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
            ),
          ],
        ),
        content: SizedBox(
          width: 500,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _mathRow("Entered Purchase Rate (P.Rate)", "₹${baseRate.toStringAsFixed(2)}", isBold: true),
              _mathRow("Paid Qty: $qty | Free Qty (FQTY): $fQty", "Total Units: $totalUnits"),
              if (fQty > 0)
                _mathRow("Effective Purchase Rate (with FQTY)", "₹${effRate.toStringAsFixed(2)}", isBold: true, color: Colors.teal.shade900),
              _mathRow("- Discount ($discPct%)", "-₹${discAmt.toStringAsFixed(2)}", color: Colors.red.shade700),
              const Divider(),
              _mathRow("Net Amount (before tax)", "₹${netAmt.toStringAsFixed(2)}"),
              _mathRow("+ GST Tax ($gstPct%)", "+₹${gstAmt.toStringAsFixed(2)}", color: Colors.teal.shade800),
              const Divider(),
              _mathRow("Landed Cost per Unit (L.Cost)", "₹${lCost.toStringAsFixed(2)}", isBold: true, color: Colors.blue.shade900),
              _mathRow("Maximum Retail Price (MRP)", "₹${mrp.toStringAsFixed(2)}", isBold: true),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: item.isNegativeMargin ? Colors.red.shade100 : (item.isLowMargin ? Colors.amber.shade100 : Colors.teal.shade50),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: item.isNegativeMargin ? Colors.red.shade400 : (item.isLowMargin ? Colors.amber.shade400 : Colors.teal.shade200)),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        const Text("Pure Margin % (no disc):", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        const Spacer(),
                        Text("${pureMargin.toStringAsFixed(2)}%", style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: item.isNegativeMargin ? Colors.red.shade900 : (item.isLowMargin ? Colors.orange.shade900 : Colors.teal.shade800))),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        const Text("Net Margin % (with L.Cost):", style: TextStyle(fontSize: 12, color: Colors.blueGrey)),
                        const Spacer(),
                        Text("${netMargin.toStringAsFixed(2)}%", style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.blueGrey)),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("CLOSE", style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Widget _mathRow(String label, String value, {bool isBold = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Text(label, style: TextStyle(fontSize: 12, fontWeight: isBold ? FontWeight.bold : FontWeight.normal, color: color ?? Colors.black87)),
          const Spacer(),
          Text(value, style: TextStyle(fontSize: 12, fontWeight: isBold ? FontWeight.bold : FontWeight.w600, color: color ?? Colors.black87)),
        ],
      ),
    );
  }

  bool _hasMeaningfulEdits() {
    if (!_isExistingEntry) return false;
    if (_originalLoadedEntry == null) return _isDirty;

    if (_supplierCtrl.text.trim().toUpperCase() != _originalLoadedEntry!.supplierName.trim().toUpperCase()) return true;
    if (_supInvNoCtrl.text.trim().toUpperCase() != _originalLoadedEntry!.supInvNo.trim().toUpperCase()) return true;
    if (_doneByCtrl.text.trim().toUpperCase() != _originalLoadedEntry!.doneBy.trim().toUpperCase()) return true;
    if (_remarksCtrl.text.trim().toUpperCase() != _originalLoadedEntry!.remarks.trim().toUpperCase()) return true;

    double currentDisc = double.tryParse(_footerDiscAmtCtrl.text) ?? 0.0;
    if ((currentDisc - _originalLoadedEntry!.discount).abs() > 0.01) return true;

    double currentOther = double.tryParse(_otherChargeAmtCtrl.text) ?? 0.0;
    if ((currentOther - _originalLoadedEntry!.otherCharge).abs() > 0.01) return true;

    final validItems = _items.where((it) => it.productName.trim().isNotEmpty).toList();
    final origItems = _originalLoadedEntry!.items;
    if (validItems.length != origItems.length) return true;

    for (int i = 0; i < validItems.length; i++) {
      final it = validItems[i];
      if (it.originalIndex < 0 || it.originalIndex >= origItems.length) return true;
      final orig = origItems[it.originalIndex];

      if (it.productName.trim().toUpperCase() != orig.productName.trim().toUpperCase()) return true;
      if (it.batch.trim().toUpperCase() != orig.batch.trim().toUpperCase()) return true;
      if (it.expiry.trim() != orig.expiry.trim()) return true;
      if (it.qty != orig.qty) return true;
      if (it.fQty != orig.fQty) return true;
      if (it.packin != orig.packin) return true;
      if ((it.mrp - orig.mrp).abs() > 0.01) return true;
      if ((it.pRate - orig.pRate).abs() > 0.01) return true;
      if ((it.discPercent - orig.discPercent).abs() > 0.01) return true;
      if ((it.gstPercent - orig.gstPercent).abs() > 0.01) return true;
    }

    return false;
  }

  @override
  bool hasUnsavedChanges() {
    double total = _grandTotalNotifier.value;
    if (total <= 0) {
      total = double.tryParse(_grandTotalCtrl.text) ?? 0.0;
    }
    if (total <= 0) {
      total = _items.fold(0.0, (s, i) => s + i.total);
    }
    // If grand total is 0 or less, NEVER show unsaved changes popup
    if (total <= 0) return false;

    if (_isExistingEntry) {
      return _hasMeaningfulEdits();
    } else {
      bool hasSupplier = _supplierCtrl.text.trim().isNotEmpty;
      bool hasSupInv = _supInvNoCtrl.text.trim().isNotEmpty;
      bool hasItems = _items.any((it) => it.productName.trim().isNotEmpty || it.qty > 0 || it.fQty > 0 || it.total > 0) ||
                      _nextItem.productName.trim().isNotEmpty;
      return _isDirty || hasSupplier || hasSupInv || hasItems;
    }
  }

  @override
  void showDifferences() {
    if (mounted) {
      setState(() {});
    }
  }

  // DIRTY STATE INTERCEPTOR
  Future<bool?> _promptDiscardChanges() async {
    if (!hasUnsavedChanges()) return true;

    final result = await showUnsavedChangesDialog(context);
    if (result == UnsavedDialogResult.showDifference) {
      showDifferences();
      return false;
    } else if (result == UnsavedDialogResult.discard) {
      return true;
    } else {
      return false;
    }
  }

  Widget _buildTopToolbar() {
    final bool isOfflineLocked = ServerConfigService.instance.isOfflineModeSelected || !ServerConfigService.instance.isConnected;
    bool canSave = !isOfflineLocked && !_isDeleted && !_isImported && !_isExistingEntry;
    bool canEdit = !isOfflineLocked && _isExistingEntry && !_isImported; // Deleted entries CAN be edited (no PIN)
    bool canDelete = !isOfflineLocked && _isExistingEntry && !_isDeleted && !_isImported;
    bool canPrint = !_isDeleted;
    final c = AppColors.of(context);

    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(color: c.cardBg, border: Border(bottom: BorderSide(color: c.border, width: 0.5))),
      child: Row(
        children: [
          Text("PURCHASE ENTRY", style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16, color: c.primaryText)),
          if (_isDeleted) ...[
            const SizedBox(width: 8),
            DeletedEntryStyle.deletedBadge(compact: false),
          ],
          if (isOfflineLocked)
            Container(
              margin: const EdgeInsets.only(left: 8),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(color: Colors.orange.shade800, borderRadius: BorderRadius.circular(4)),
              child: const Text("OFFLINE (READ-ONLY)", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 10)),
            ),
          Expanded(
            child: Align(
              alignment: Alignment.center,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _topActionBtn(Icons.add_box_rounded, "New (F1)", const Color(0xFF2196F3), onTap: _resetPage),
                    _topActionBtn(
                      Icons.check_circle_rounded,
                      "Save (F6)",
                      canSave ? const Color(0xFF4CAF50) : Colors.grey.shade400,
                      textColor: canSave ? null : Colors.grey.shade400,
                      onTap: () async {
                        if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
                        if (canSave) {
                          _savePurchase(isEdit: false);
                        } else if (_isExistingEntry) {
                          if (!mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text("Save is for NEW entries only. Use Edit to modify an existing purchase.")),
                          );
                        }
                      },
                    ),
                    _topActionBtn(
                      Icons.edit_document,
                      _isDeleted ? "Edit & Restore (No PIN)" : "Edit",
                      canEdit ? (_isDeleted ? Colors.deepOrange : Colors.orange) : Colors.grey.shade400,
                      textColor: canEdit ? null : Colors.grey.shade400,
                      onTap: () async {
                        if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
                        if (canEdit) {
                          _promptSave(forceEdit: true);
                        } else if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text("Select an existing purchase entry to edit."),
                              duration: Duration(seconds: 2),
                            ),
                          );
                        }
                      },
                    ),
                    if (_isExistingEntry && _originalLoadedEntry != null) ...[
                      _topActionBtn(
                        Icons.restore_rounded,
                        "Reset Edits",
                        Colors.deepOrange,
                        onTap: () async {
                          final confirmReset = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text("Reset All Edits?"),
                              content: const Text("This will discard all unsaved modifications and restore the original entry."),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text("Cancel")),
                                ElevatedButton(
                                  style: ElevatedButton.styleFrom(backgroundColor: Colors.deepOrange, foregroundColor: Colors.white),
                                  onPressed: () => Navigator.pop(ctx, true),
                                  child: const Text("Reset Edits"),
                                ),
                              ],
                            ),
                          );
                          if (confirmReset == true) {
                            _loadPurchaseData(_originalLoadedEntry!.entryNo);
                          }
                        },
                      ),
                    ],
                    _topActionBtn(Icons.search_rounded, "Find (F3)", const Color(0xFF3F51B5), onTap: _showFindDialog),
                    _topActionBtn(Icons.print_rounded, "Print (F12)", canPrint ? const Color(0xFF607D8B) : Colors.grey.shade400, textColor: canPrint ? null : Colors.grey.shade400, onTap: canPrint ? _printPurchase : null),
                    _topActionBtn(Icons.picture_as_pdf_rounded, "PDF", canPrint ? const Color(0xFFE53935) : Colors.grey.shade400, textColor: canPrint ? null : Colors.grey.shade400, onTap: canPrint ? _exportToPdf : null),
                    _topActionBtn(Icons.file_download_outlined, "Export", const Color(0xFF2E7D32), onTap: _exportToExcel),
                    _topActionBtn(
                      Icons.delete_forever_rounded,
                      "Del",
                      canDelete ? const Color(0xFFD32F2F) : Colors.grey.shade400,
                      textColor: canDelete ? null : Colors.grey.shade400,
                      onTap: () async {
                        if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
                        if (canDelete) _showDeleteConfirm();
                      },
                    ),
                    _topActionBtn(Icons.sync_rounded, "Sync Settings", Colors.teal, onTap: _showSyncSettingsDialog),
                    _topActionBtn(Icons.info_outline_rounded, "Info & Guide", Colors.indigo, onTap: _showManualAndLegendDialog),
                    const SizedBox(width: 8),
                    PopupMenuButton<String>(
                      icon: const Icon(Icons.more_vert, color: Colors.blueGrey),
                      tooltip: "More Options",
                      onSelected: (val) {
                        if (val == 'import') _importExcel();
                        if (val == 'export_pdf' && canPrint) _exportToPdf();
                        if (val == 'sync_settings') _showSyncSettingsDialog();
                      },
                      itemBuilder: (ctx) => [
                        const PopupMenuItem(value: 'import', child: Row(children: [Icon(Icons.file_upload_outlined, size: 18, color: Colors.teal), SizedBox(width: 8), Text("Import File (Excel / PDF)")])),
                        if (canPrint)
                          const PopupMenuItem(value: 'export_pdf', child: Row(children: [Icon(Icons.picture_as_pdf_rounded, size: 18, color: Colors.red), SizedBox(width: 8), Text("Export PDF / Print")])),
                        const PopupMenuItem(value: 'sync_settings', child: Row(children: [Icon(Icons.sync_rounded, size: 18, color: Colors.blue), SizedBox(width: 8), Text("Sync Settings (Storage + Cloud BG)")])),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          const SyncHealthBadge(),
        ],
      ),
    );
  }

  Widget _topActionBtn(IconData icon, String label, Color color, {Color? textColor, VoidCallback? onTap}) {
    bool isBusy = _isSaving || _isLoading || _isDeleting || _isProcessing;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Tooltip(
        message: label,
        child: InkWell(
          onTap: isBusy ? null : onTap,
          borderRadius: BorderRadius.circular(6),
          child: Container(
            padding: const EdgeInsets.all(4),
            child: Icon(icon, size: 26, color: isBusy ? Colors.grey : color),
          ),
        ),
      ),
    );
  }

  Widget _buildFormatSelector() {
    return Consumer<PharmacyProvider>(
      builder: (context, p, child) {
        final uniqueNames = {
          ...p.importMappings.map((m) => m.name.replaceAll(' - EXCEL', '').replaceAll(' - PDF', '')),
          ...p.suppliers
        }.toList();

        return Container(
          height: 28,
          padding: const EdgeInsets.only(left: 6, right: 4),
          decoration: BoxDecoration(
            border: Border.all(color: Colors.blueGrey.shade300),
            borderRadius: BorderRadius.circular(4),
            color: Colors.blueGrey.shade50,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 170,
                height: 28,
                child: Autocomplete<String>(
                  initialValue: TextEditingValue(text: _activeFormatName ?? ""),
                  displayStringForOption: (String option) => option,
                  optionsBuilder: (TextEditingValue textEditingValue) {
                    String query = textEditingValue.text.trim().toLowerCase();
                    if (query.isEmpty) {
                      return const Iterable<String>.empty(); // Only show dropdown with at least 1 text!
                    }

                    List<String> startsWithList = [];
                    List<String> containsList = [];

                    for (var name in uniqueNames) {
                      String lower = name.trim().toLowerCase();
                      if (lower.startsWith(query)) {
                        startsWithList.add(name); // Starting text has full priority!
                      } else if (lower.contains(query)) {
                        containsList.add(name);
                      }
                    }

                    startsWithList.sort();
                    containsList.sort();

                    return [...startsWithList, ...containsList];
                  },
                  onSelected: (String val) {
                    String cleanSupplier = val
                        .replaceAll(' - EXCEL', '')
                        .replaceAll(' - PDF', '')
                        .replaceAll(' - excel', '')
                        .replaceAll(' - pdf', '')
                        .trim();

                    setState(() {
                      _activeFormatName = cleanSupplier;
                      if (cleanSupplier.isNotEmpty) {
                        _supplierCtrl.text = cleanSupplier;
                      }
                      _resetGridAndInvoiceFieldsForImport();
                    });

                    ImportMapping? mapping = _findExcelMappingForSupplier(p, cleanSupplier) ?? _findPdfMappingForSupplier(p, cleanSupplier);
                    if (mapping != null) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text("Selected format '${mapping.name}'. Parsing invoice..."),
                          backgroundColor: Colors.blue,
                          duration: const Duration(seconds: 2),
                        ),
                      );
                      _pickAndImport(mapping, _lastUploadedFilePath);
                    } else {
                      _pickAndImport(null, _lastUploadedFilePath);
                    }
                  },
                  fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
                    return TextField(
                      controller: controller,
                      focusNode: focusNode,
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.black87),
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: "Select Format",
                        hintStyle: TextStyle(fontSize: 11, color: Colors.black54),
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.symmetric(horizontal: 2, vertical: 6),
                      ),
                      onChanged: (val) {
                        if (val.trim().isEmpty) {
                          setState(() {
                            _activeFormatName = null;
                          });
                        }
                      },
                    );
                  },
                ),
              ),
              const SizedBox(width: 4),
              Container(width: 1, height: 16, color: Colors.blueGrey.shade200),
              const SizedBox(width: 4),
              InkWell(
                onTap: () => _showFormatTypePicker(p),
                child: const Icon(Icons.add, size: 18, color: Colors.blueGrey),
              ),
              const SizedBox(width: 4),
              Container(width: 1, height: 16, color: Colors.blueGrey.shade200),
              const SizedBox(width: 4),
              InkWell(
                onTap: () => _showUnifiedFormatManagerDialog(p),
                child: Icon(Icons.format_list_bulleted, size: 18, color: Colors.blueGrey.shade700),
              ),
              const SizedBox(width: 4),
              Container(width: 1, height: 16, color: Colors.blueGrey.shade200),
              const SizedBox(width: 4),
              Tooltip(
                message: "Purchase Color Validation Rules",
                child: InkWell(
                  onTap: () => showPurchaseRuleConfigDialog(context),
                  child: Icon(Icons.palette_outlined, size: 18, color: Colors.amber.shade800),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _promptSave({bool forceEdit = false}) async {
    if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
    if (!mounted) return;
    if (!_isExistingEntry && !forceEdit) {
      _savePurchase(isEdit: false);
      return;
    }

    final res = await AppDialogs.showConfirmDialog(
      context: context,
      title: _isDeleted ? "Edit & Restore Purchase?" : "Update Purchase?",
      content: _isDeleted
          ? "Modify & restore deleted Purchase Entry #${_entryNoCtrl.text}?"
          : "Do you want to update this existing Purchase Entry?",
      yesLabel: _isDeleted ? "EDIT & RESTORE" : "UPDATE",
      noLabel: "CANCEL",
    );
    if (res == true) {
      _savePurchase(isEdit: true);
    } else {
      _footerDiscPctFocus.requestFocus();
    }
  }

  Widget _calcRow(String label, TextEditingController ctrl, {TextEditingController? pct, FocusNode? pctFocus, FocusNode? amtFocus, bool readOnly = false, VoidCallback? onSubmitted}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: Row(children: [
        Expanded(child: Text(label, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w500))),
        const SizedBox(width: 4),
        if (pct != null) ...[
          SizedBox(
              width: 45, height: 21,
              child: TextField(
                  controller: pct, focusNode: pctFocus, textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11),
                  onSubmitted: (_) => onSubmitted?.call(),
                  decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 2), suffixText: "%")
              )
          ),
          const SizedBox(width: 6)
        ],
        SizedBox(
            width: 100, height: 21,
            child: TextField(
                controller: ctrl, focusNode: amtFocus, readOnly: readOnly, textAlign: TextAlign.right,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                onSubmitted: (_) => onSubmitted?.call(),
                decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 2))
            )
        ),
      ]),
    );
  }

  Widget _entryNavBox() => Row(children: [
    FluentNavButton(
      icon: Icons.chevron_left_rounded,
      tooltip: "Previous Entry (Page Up / Left)",
      isBusy: _isNavigating,
      width: 22,
      height: 22,
      onTap: _isNavigating ? null : () => _navigateEntry('prev'),
    ),
    const SizedBox(width: 3),
    Container(
      width: 58, height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _isDeleted ? const Color(0xFFFEF2F2) : Colors.blue.shade50,
        border: Border.all(
          color: _isNavigating ? Colors.blue.shade600 : (_isDeleted ? const Color(0xFF7F1D1D) : Colors.blue.shade300),
          width: (_isDeleted || _isNavigating) ? 1.4 : 1.0,
        ),
        borderRadius: BorderRadius.circular(3),
      ),
      child: _isNavigating
          ? SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 1.6, valueColor: AlwaysStoppedAnimation<Color>(Colors.blue.shade700)),
            )
          : TextField(
              controller: _entryNoCtrl,
              textAlign: TextAlign.center,
              style: DeletedEntryStyle.textStyle(
                isDeleted: _isDeleted,
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: Colors.blue,
              ),
              decoration: const InputDecoration(
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
              onSubmitted: (val) {
                if (val.trim().isNotEmpty) {
                  _loadPurchaseData(val.trim());
                }
              },
            ),
    ),
    if (_entryTerminalId.trim().isNotEmpty) ...[
      const SizedBox(width: 4),
      const SizedBox.shrink() /* PC badge hidden on entry pages; shown in reports */,
    ],
    const SizedBox(width: 3),
    FluentNavButton(
      icon: Icons.chevron_right_rounded,
      tooltip: "Next Entry (Page Down / Right)",
      isBusy: _isNavigating,
      width: 22,
      height: 22,
      onTap: _isNavigating ? null : () => _navigateEntry('next'),
    ),
  ]);

  Widget _buildOverlays() {
    return ListenableBuilder(
      listenable: Listenable.merge([_searchList, _batchList, _supplierSearchList, _doneBySearchList]),
      builder: (ctx, _) {
        Widget child = const SizedBox();
        if (_supplierSearchList.value.isNotEmpty) {
          child = _listOverlay(_supplierSearchList, _supplierLayer, isSupplier: true);
        } else if (_doneBySearchList.value.isNotEmpty) {
          child = _listOverlay(_doneBySearchList, _doneByLayer, isDoneBy: true);
        } else if (_isSelectingBatch && _batchList.value.isNotEmpty) {
          child = _listOverlay(_batchList, _batchLayer, isBatch: true);
        } else if (_searchList.value.isNotEmpty) {
          child = _listOverlay(_searchList, _searchLayer);
        } else if (_batchList.value.isNotEmpty) {
          child = _listOverlay(_batchList, _batchLayer, isBatch: true);
        }
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Align(
              alignment: Alignment.topLeft,
              child: child,
            ),
          ],
        );
      },
    );
  }

  Widget _buildShortcutLegend() => Container(height: 32, padding: const EdgeInsets.symmetric(horizontal: 12), decoration: BoxDecoration(color: Colors.grey.shade900, border: const Border(top: BorderSide(color: Colors.amber, width: 2))), child: ListView(scrollDirection: Axis.horizontal, children: [_shortcutTag("F2", "New"), _shortcutTag("F6", "Save"), _shortcutTag("F12", "Print"), _shortcutTag("Enter/Tab", "Next"), _shortcutTag("S+Enter", "Prev"), _shortcutTag("Arrows", "Nav"), _shortcutTag("C+Z", "Undo"), _shortcutTag("C+Del", "Del Row"), _shortcutTag("Esc", "Close")]));
  Widget _shortcutTag(String key, String label) => Padding(padding: const EdgeInsets.only(right: 15), child: Row(children: [Text(key, style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.w900, fontSize: 10)), const SizedBox(height: 4), Text(label, style: const TextStyle(color: Colors.white, fontSize: 10))]));

  String _getActiveProductName() {
    final p = Provider.of<PharmacyProvider>(context, listen: false);

    // 1. If dropdown is open, grab the highlighted item!
    if (_searchList.value.isNotEmpty) {
      return _searchList.value[_searchIdx.value].name;
    }
    // 2. Otherwise, grab the text from the current row
    int row = _focusedRowIndex;
    String name = "";
    if (row >= 0 && row < _items.length) {
      name = _items[row].productName;
      if (name.isEmpty) name = _getGridCtrl(row, 1).text;
    } else if (row == _items.length) {
      name = _getGridCtrl(row, 1).text;
    }

    if (name.trim().isNotEmpty) {
      // Resolve to master name if it's a partial match
      final matches = p.searchProducts(name.trim(), includeGenerics: false);
      if (matches.isNotEmpty) {
        return matches.first.name;
      }
    }

    return name;
  }

  String _getActiveProductId() {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    if (_searchList.value.isNotEmpty) {
      final safeIdx = _searchIdx.value.clamp(0, _searchList.value.length - 1);
      return _searchList.value[safeIdx].id;
    }
    int row = _focusedRowIndex;
    if (row >= 0 && row < _items.length && _items[row].productId.trim().isNotEmpty) {
      return _items[row].productId.trim();
    }
    final name = _getActiveProductName().trim();
    if (name.isNotEmpty) {
      final matches = p.searchProducts(name, includeGenerics: false);
      if (matches.isNotEmpty) return matches.first.id;
    }
    return "";
  }

  void _openHistoryWindow(String productName, bool isSales, {String? productId}) {
    if (productName.trim().isEmpty) return;
    final resolvedId = (productId != null && productId.trim().isNotEmpty)
        ? productId.trim()
        : _getActiveProductId();
    spawnOSWindow(
      isSales ? "sales_history" : "purchase_history",
      productName.trim(),
      productId: resolvedId.isNotEmpty ? resolvedId : null,
    );
  }

  Widget _listOverlay<T>(ValueNotifier<List<T>> notifier, LayerLink link, {bool isBatch = false, bool isSupplier = false, bool isDoneBy = false}) {
    return ValueListenableBuilder<List<T>>(
      valueListenable: notifier,
      builder: (ctx, list, _) {
        if (list.isEmpty) return const SizedBox();
        final double dropWidth = isDoneBy ? 200.0 : (isSupplier ? 320.0 : 1250.0);
        final double yOffset = (isSupplier || isDoneBy) ? 28.0 : 30.0;
        final double maxDropHeight = (isSupplier || isDoneBy) ? 220.0 : 250.0;

        return CompositedTransformFollower(
          link: link,
          showWhenUnlinked: false,
          offset: Offset(0, yOffset),
          child: Align(
            alignment: Alignment.topLeft,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (_) {
                _isSelectingFromDropdown = true;
              },
              child: Material(
                elevation: 16,
                shadowColor: Colors.black45,
                color: Colors.white,
                borderRadius: BorderRadius.circular(4),
                child: Container(
                  width: dropWidth,
                  // STRICT BOUNDS: Forces the popup to stay compact under the input box!
                  constraints: BoxConstraints(
                    maxWidth: dropWidth,
                    maxHeight: maxDropHeight,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: isBatch ? Colors.teal : Colors.blue.shade900,
                      width: 1.5,
                    ),
                  ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!isSupplier && !isDoneBy)
                      GestureDetector(
                        onTapDown: (_) => _startFastScroll(true),
                        onTapUp: (_) => _stopFastScroll(),
                        onTapCancel: () => _stopFastScroll(),
                        child: Container(
                          height: 24,
                          width: double.infinity,
                          color: isBatch ? Colors.teal : Colors.blue.shade900,
                          child: Row(
                            children: isBatch
                                ? const [
                                    _Hdr("Batch", width: 150),
                                    _Hdr("Stock", width: 80, align: TextAlign.right),
                                    _Hdr("Packing", width: 80, align: TextAlign.right),
                                    _Hdr("Expiry", width: 90, align: TextAlign.center),
                                    _Hdr("MRP", width: 90, align: TextAlign.right),
                                    _Hdr("Sales Price", width: 100, align: TextAlign.right),
                                    _Hdr("Disc%", width: 70, align: TextAlign.right),
                                    _Hdr("PcsMrp", width: 80, align: TextAlign.right),
                                    _Hdr("/PcsPrice", width: 90, align: TextAlign.right),
                                    _Hdr("LCWT", width: 90, align: TextAlign.right),
                                    _Hdr("Profit%", flex: 1, align: TextAlign.right),
                                  ]
                                : const [
                                    _Hdr("Name", width: 380),
                                    _Hdr("Stock", width: 60, align: TextAlign.right),
                                    _Hdr("Packin", width: 50, align: TextAlign.right),
                                    _Hdr("MRP", width: 65, align: TextAlign.right),
                                    _Hdr("PRate", width: 65, align: TextAlign.right),
                                    _Hdr("Rack", width: 45),
                                    _Hdr("Cat", width: 40),
                                    _Hdr("Patent", width: 80),
                                    _Hdr("Generic Name", width: 110),
                                    _Hdr("Use", flex: 1),
                                  ],
                          ),
                        ),
                      ),
                    // SCROLLABLE BODY IS CLAMPED TO REMAINING POPUP HEIGHT
                    Flexible(
                      child: _safeScrollbar(
                        controller: _dropdownScrollCtrl,
                        thumbVisibility: true,
                        child: ListView.builder(
                          controller: _dropdownScrollCtrl,
                          padding: EdgeInsets.zero,
                          shrinkWrap: true,
                          itemCount: list.length,
                          itemBuilder: (ctx, i) {
                            return ValueListenableBuilder<int>(
                              valueListenable: _searchIdx,
                              builder: (ctx, idx, _) {
                                bool sel = i == idx;
                                Color bgColor = sel ? Colors.blue.shade50 : Colors.white;

                                if (isSupplier || isDoneBy) {
                                  return MouseRegion(
                                    onHover: (event) {
                                      if (event.kind == PointerDeviceKind.mouse && event.delta != Offset.zero) {
                                        _searchIdx.value = i;
                                      }
                                    },
                                    child: InkWell(
                                      onTap: () {
                                        if (isSupplier) {
                                          _onSupplierSelected(list[i] as String);
                                        } else {
                                          _onDoneBySelected(list[i] as String);
                                        }
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                        decoration: BoxDecoration(
                                          color: bgColor,
                                          border: Border(bottom: BorderSide(color: Colors.grey.shade200, width: 0.5)),
                                        ),
                                        child: Text(
                                          list[i] as String,
                                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                                        ),
                                      ),
                                    ),
                                  );
                                }

                                final p = list[i] as Product;
                                Color fontColor = Colors.black;

                                if (isBatch) {
                                  ExpiryStyle? expStyle = _getExpiryStyle(p.expiry);
                                  bgColor = expStyle?.bgColor ?? _getBatchBgColor(p.expiry);
                                  fontColor = expStyle?.textColor ?? Colors.white;
                                  if (sel) bgColor = Color.alphaBlend(Colors.teal.shade200.withValues(alpha: 0.5), bgColor);
                                }

                                double ps = p.packSize == 0 ? 1 : p.packSize.toDouble();
                                double pcsMrp = p.mrp / ps;
                                double pcsPrice = p.salePrice / ps;
                                double profit = p.purchaseRate > 0 ? ((p.salePrice - p.purchaseRate) / p.purchaseRate) * 100 : 0.0;

                                return MouseRegion(
                                  onHover: (event) {
                                    if (event.kind == PointerDeviceKind.mouse && event.delta != Offset.zero) {
                                      _searchIdx.value = i;
                                    }
                                  },
                                  child: InkWell(
                                    onTap: () {
                                      if (isBatch) {
                                        _finalizeBatchSelection(p);
                                      } else {
                                        _onProductSelected(p);
                                      }
                                    },
                                    child: Container(
                                    height: 28,
                                    decoration: BoxDecoration(
                                      color: sel ? Colors.blue.shade50 : Colors.white,
                                      border: Border(bottom: BorderSide(color: Colors.grey.shade300, width: 0.5)),
                                    ),
                                    child: Row(
                                      children: isBatch
                                          ? [
                                              _GridCell(cleanBatch(p.batch), width: 150, fontWeight: FontWeight.bold, color: Colors.black),
                                              _GridCell(p.stock.toString(), width: 80, align: TextAlign.right, fontWeight: FontWeight.bold, color: Colors.black),
                                              _GridCell(p.packSize.toString(), width: 80, align: TextAlign.right, color: Colors.black),
                                              _GridCell(p.expiry, width: 90, align: TextAlign.center, fontWeight: FontWeight.bold, color: fontColor, bgColor: bgColor),
                                              _GridCell(p.mrp.toStringAsFixed(2), width: 90, align: TextAlign.right, color: Colors.black),
                                              _GridCell(p.salePrice.toStringAsFixed(2), width: 100, align: TextAlign.right, color: Colors.black),
                                              _GridCell(p.sDiscPercent.toStringAsFixed(2), width: 70, align: TextAlign.right, color: Colors.black),
                                              _GridCell(pcsMrp.toStringAsFixed(2), width: 80, align: TextAlign.right, color: Colors.black),
                                              _GridCell(pcsPrice.toStringAsFixed(2), width: 90, align: TextAlign.right, color: Colors.black),
                                              _GridCell(p.purchaseRate.toStringAsFixed(2), width: 90, align: TextAlign.right, color: Colors.black),
                                              _GridCell(profit.toStringAsFixed(2), flex: 1, align: TextAlign.right, color: Colors.black),
                                            ]
                                          : (p.id == "NEW"
                                              ? [
                                                  _GridCell("+ CREATE NEW MEDICINE: '${p.name}'", flex: 1, fontWeight: FontWeight.bold, color: Colors.blue.shade900),
                                                ]
                                              : [
                                                  _GridCell(p.name, width: 380, fontWeight: FontWeight.bold),
                                                  _GridCell(p.stock.toString(), width: 60, align: TextAlign.right, color: Colors.blue.shade700, fontWeight: FontWeight.bold),
                                                  _GridCell(p.packSize.toString(), width: 50, align: TextAlign.right),
                                                  _GridCell(p.mrp.toStringAsFixed(2), width: 65, align: TextAlign.right),
                                                  _GridCell(p.purchaseRate.toStringAsFixed(2), width: 65, align: TextAlign.right),
                                                  _GridCell(p.rack, width: 45),
                                                  _GridCell(p.category.length > 3 ? p.category.substring(0, 3).toUpperCase() : p.category, width: 40),
                                                  _GridCell(p.manufacturer, width: 80),
                                                  _GridCell(p.genericName.isNotEmpty ? p.genericName : (Provider.of<PharmacyProvider>(context, listen: false).getProductById(p.id)?.genericName ?? Provider.of<PharmacyProvider>(context, listen: false).getProductMasterByName(p.name)?.genericName ?? ""), width: 110),
                                                  _GridCell(p.use.isNotEmpty ? p.use : (Provider.of<PharmacyProvider>(context, listen: false).getProductById(p.id)?.use ?? Provider.of<PharmacyProvider>(context, listen: false).getProductMasterByName(p.name)?.use ?? ""), flex: 1),
                                                ]),
                                    ),
                                  ),
                                ),
                              );
                              },
                            );
                          },
                        ),
                      ),
                    ),
                    if (!isSupplier && !isDoneBy)
                      GestureDetector(
                        onTapDown: (_) => _startFastScroll(false),
                        onTapUp: (_) => _stopFastScroll(),
                        onTapCancel: () => _stopFastScroll(),
                        child: Container(
                          height: 12,
                          width: double.infinity,
                          color: Colors.blue.shade900.withValues(alpha: 0.15),
                          child: const Icon(Icons.keyboard_arrow_down, size: 12, color: Colors.blueGrey),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
  }
}

class _Hdr extends StatelessWidget {
  final String title;
  final String? tooltip;
  final double? width;
  final int? flex;
  final TextAlign align;
  final bool isLocked;
  final int? colIndex;
  final Function(int index, double delta)? onResize;

  const _Hdr(
    this.title, {
    this.tooltip,
    this.width,
    this.flex,
    this.align = TextAlign.left,
    this.isLocked = false,
    this.colIndex,
    this.onResize,
  });

  @override
  Widget build(BuildContext context) {
    final String msg = tooltip ?? title;
    Widget child = Container(
      width: width,
      alignment: align == TextAlign.left
          ? Alignment.centerLeft
          : (align == TextAlign.center ? Alignment.center : Alignment.centerRight),
      padding: const EdgeInsets.only(left: 6, right: 2),
      decoration: BoxDecoration(
        color: isLocked ? const Color(0xFF263238) : null,
        border: const Border(right: BorderSide(color: Colors.white24, width: 0.5)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                color: isLocked ? const Color(0xFFECEFF1) : Colors.white,
                fontSize: 9,
                fontWeight: FontWeight.bold,
              ),
              overflow: TextOverflow.ellipsis,
              textAlign: align,
            ),
          ),
          if (colIndex != null && onResize != null)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: (details) {
                onResize!(colIndex!, details.delta.dx);
              },
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                child: Container(
                  width: 8,
                  height: double.infinity,
                  color: Colors.transparent,
                ),
              ),
            ),
        ],
      ),
    );

    if (msg.isNotEmpty) {
      child = ERPTooltip(message: msg, child: child);
    }
    return flex != null ? Expanded(flex: flex!, child: child) : child;
  }
}

class _GridCell extends StatelessWidget {
  final String text; final double? width; final int? flex; final TextAlign align; final Color? color; final FontWeight? fontWeight; final Color? bgColor; final bool isDeleted;
  const _GridCell(this.text, {this.width, this.flex, this.align = TextAlign.left, this.color, this.fontWeight, this.bgColor, this.isDeleted = false});
  @override Widget build(BuildContext context) {
    final c = AppColors.of(context);
    Widget child = Container(
      width: width,
      alignment: align == TextAlign.left ? Alignment.centerLeft : (align == TextAlign.center ? Alignment.center : Alignment.centerRight),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(color: bgColor, border: Border(right: BorderSide(color: c.border, width: 0.5))),
      child: Text(
        text,
        style: DeletedEntryStyle.textStyle(
          isDeleted: isDeleted,
          fontSize: 12,
          color: color ?? c.primaryText,
          fontWeight: fontWeight ?? FontWeight.normal,
        ),
        overflow: TextOverflow.ellipsis,
      ),
    );
    return flex != null ? Expanded(flex: flex!, child: child) : child;
  }
}

class _ExpiryFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    String text = newValue.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (text.length > 4) text = text.substring(0, 4);

    String res = "";
    for (int i = 0; i < text.length; i++) {
      if (i == 0) {
        int d = int.tryParse(text[i]) ?? 0;
        if (d > 1) {
          res = "0$d/";
          continue;
        }
      }
      if (i == 1) {
        if (text[0] == '1') {
          int d = int.tryParse(text[i]) ?? 0;
          if (d > 2) text = "${text[0]}2";
        }
      }
      res += text[i];
      if (i == 1 && text.length > 2) res += "/";
    }

    return TextEditingValue(
      text: res,
      selection: TextSelection.collapsed(offset: res.length),
    );
  }
}

class ManualPasteTableWidget extends StatefulWidget {
  final PharmacyProvider provider;
  final Function(List<PurchaseItemData>) onImport;
  final VoidCallback onCancel;

  const ManualPasteTableWidget({
    super.key,
    required this.provider,
    required this.onImport,
    required this.onCancel,
  });

  @override
  State<ManualPasteTableWidget> createState() => _ManualPasteTableWidgetState();
}

class _ManualPasteTableWidgetState extends State<ManualPasteTableWidget> {
  final TextEditingController _textCtrl = TextEditingController();
  bool _isTableMode = false;
  List<Map<String, TextEditingController>> _tableRows = [];

  @override
  void dispose() {
    _textCtrl.dispose();
    for (var row in _tableRows) {
      for (var ctrl in row.values) {
        ctrl.dispose();
      }
    }
    super.dispose();
  }

  String _fmt(double val) {
    if (val % 1 == 0) return val.toInt().toString();
    return val.toStringAsFixed(2);
  }

  double _calculateRowTotal(Map<String, TextEditingController> r) {
    int qty = int.tryParse(r['qty']?.text ?? '') ?? 0;
    int fqty = int.tryParse(r['fqty']?.text ?? '') ?? 0;
    int pack = int.tryParse(r['pack']?.text ?? '') ?? 1;
    double mrp = double.tryParse(r['mrp']?.text ?? '') ?? 0.0;
    double prate = double.tryParse(r['prate']?.text ?? '') ?? 0.0;
    double disc = double.tryParse(r['disc']?.text ?? '') ?? 0.0;
    double gst = double.tryParse(r['gst']?.text ?? '') ?? 12.0;
    double sdisc = double.tryParse(r['sdisc']?.text ?? '') ?? 0.0;

    final it = PurchaseItemData()
      ..packin = pack > 0 ? pack : 1
      ..qty = (qty + fqty) > 0 ? qty : 1
      ..fQty = fqty
      ..mrp = mrp > 0 ? mrp : prate
      ..pRate = prate
      ..discPercent = disc
      ..gstPercent = gst
      ..sDiscPercent = sdisc;

    it.recalculate(isGstMode: false);
    return it.total;
  }

  double _calculateRowProfit(Map<String, TextEditingController> r) {
    int qty = int.tryParse(r['qty']?.text ?? '') ?? 0;
    int fqty = int.tryParse(r['fqty']?.text ?? '') ?? 0;
    int pack = int.tryParse(r['pack']?.text ?? '') ?? 1;
    double mrp = double.tryParse(r['mrp']?.text ?? '') ?? 0.0;
    double prate = double.tryParse(r['prate']?.text ?? '') ?? 0.0;
    double disc = double.tryParse(r['disc']?.text ?? '') ?? 0.0;
    double gst = double.tryParse(r['gst']?.text ?? '') ?? 12.0;
    double sdisc = double.tryParse(r['sdisc']?.text ?? '') ?? 0.0;

    final it = PurchaseItemData()
      ..packin = pack > 0 ? pack : 1
      ..qty = (qty + fqty) > 0 ? qty : 1
      ..fQty = fqty
      ..mrp = mrp > 0 ? mrp : prate
      ..pRate = prate
      ..discPercent = disc
      ..gstPercent = gst
      ..sDiscPercent = sdisc;

    it.recalculate(isGstMode: false);
    if (it.lCost > 0 && it.mrp > 0) {
      return ((it.mrp - it.lCost) / it.lCost) * 100.0;
    }
    return 0.0;
  }

  void _parseTextToTable() {
    String text = _textCtrl.text.trim();
    if (text.isEmpty) return;

    final rows = text.split(RegExp(r'\r?\n')).where((r) => r.trim().isNotEmpty).toList();
    if (rows.isEmpty) return;

    String delimiter = rows[0].contains('\t') ? '\t' : (rows[0].contains(',') ? ',' : '   ');
    List<String> headers = rows[0].split(delimiter).map((h) => h.trim().replaceAll('"', '')).toList();

    List<Map<String, TextEditingController>> parsedRows = [];

    int startIndex = (headers.any((h) => h.toLowerCase().contains('product') || h.toLowerCase().contains('item'))) ? 1 : 0;

    for (int i = startIndex; i < rows.length; i++) {
      List<String> cells = rows[i].split(delimiter).map((c) => c.trim().replaceAll('"', '')).toList();
      if (cells.isEmpty || (cells.length == 1 && cells[0].isEmpty)) continue;

      String getVal(List<String> keys) {
        for (var k in keys) {
          int idx = headers.indexWhere((h) => h.toLowerCase().replaceAll(RegExp(r'[\s._%\-]'), '') == k.toLowerCase().replaceAll(RegExp(r'[\s._%\-]'), ''));
          if (idx != -1 && idx < cells.length) return cells[idx];
        }
        return "";
      }

      String prod = getVal(['product', 'item', 'name', 'particulars']);
      if (prod.isEmpty && cells.isNotEmpty) prod = cells[0];

      String batch = getVal(['batch', 'batchno']);
      if (batch.isEmpty && cells.length > 1) batch = cells[1];

      String exp = getVal(['exp', 'expiry']);
      if (exp.isEmpty && cells.length > 2) exp = cells[2];

      String pack = getVal(['packing', 'pack', 'packin']);
      if (pack.isEmpty && cells.length > 3) pack = cells[3];

      String qty = getVal(['qty', 'quantity']);
      if (qty.isEmpty && cells.length > 4) qty = cells[4];

      String fqty = getVal(['fqty', 'free', 'f.qty']);
      if (fqty.isEmpty && cells.length > 5) fqty = cells[5];

      String prate = getVal(['prate', 'p.rate', 'rate', 'cost']);
      if (prate.isEmpty && cells.length > 6) prate = cells[6];

      String mrp = getVal(['mrp']);
      if (mrp.isEmpty && cells.length > 7) mrp = cells[7];

      String disper = getVal(['disper', 'disc%', 'discount']);
      if (disper.isEmpty && cells.length > 8) disper = cells[8];

      String taxper = getVal(['taxper', 'gst', 'gst%', 'tax%']);
      if (taxper.isEmpty && cells.length > 9) taxper = cells[9];

      String sdisc = getVal(['sdisc', 's.disc', 'special discount']);
      if (sdisc.isEmpty && cells.length > 10) sdisc = cells[10];

      parsedRows.add({
        'product': TextEditingController(text: prod),
        'batch': TextEditingController(text: batch),
        'exp': ExpiryTextEditingController(text: exp),
        'pack': TextEditingController(text: pack.isEmpty ? '1' : pack),
        'qty': TextEditingController(text: qty.isEmpty ? '1' : qty),
        'fqty': TextEditingController(text: fqty.isEmpty ? '0' : fqty),
        'mrp': TextEditingController(text: mrp.isEmpty ? '0' : mrp),
        'prate': TextEditingController(text: prate.isEmpty ? '0' : prate),
        'disc': TextEditingController(text: disper.isEmpty ? '0' : disper),
        'gst': TextEditingController(text: taxper.isEmpty ? '12' : taxper),
        'sdisc': TextEditingController(text: sdisc.isEmpty ? '0' : sdisc),
      });
    }

    setState(() {
      _tableRows = parsedRows;
      _isTableMode = true;
    });
  }

  void _addNewRow() {
    setState(() {
      _tableRows.add({
        'product': TextEditingController(),
        'batch': TextEditingController(),
        'exp': ExpiryTextEditingController(),
        'pack': TextEditingController(text: '1'),
        'qty': TextEditingController(text: '1'),
        'fqty': TextEditingController(text: '0'),
        'mrp': TextEditingController(text: '0'),
        'prate': TextEditingController(text: '0'),
        'disc': TextEditingController(text: '0'),
        'gst': TextEditingController(text: '12'),
        'sdisc': TextEditingController(text: '0'),
      });
    });
  }

  void _finishImport() {
    List<PurchaseItemData> items = [];
    for (var r in _tableRows) {
      final prodCtrl = r['product'];
      final batchCtrl = r['batch'];
      final expCtrl = r['exp'];
      final packCtrl = r['pack'];
      final qtyCtrl = r['qty'];
      final fqtyCtrl = r['fqty'];
      final mrpCtrl = r['mrp'];
      final prateCtrl = r['prate'];
      final discCtrl = r['disc'];
      final gstCtrl = r['gst'];
      final sdiscCtrl = r['sdisc'];

      if (prodCtrl == null) continue;
      String prodName = prodCtrl.text.trim();
      if (prodName.isEmpty) continue;

      int qty = int.tryParse(qtyCtrl?.text ?? '') ?? 0;
      int fqty = int.tryParse(fqtyCtrl?.text ?? '') ?? 0;
      int pack = int.tryParse(packCtrl?.text ?? '') ?? 1;
      double mrp = double.tryParse(mrpCtrl?.text ?? '') ?? 0.0;
      double prate = double.tryParse(prateCtrl?.text ?? '') ?? 0.0;
      double disc = double.tryParse(discCtrl?.text ?? '') ?? 0.0;
      double gst = double.tryParse(gstCtrl?.text ?? '') ?? 12.0;
      double sdisc = double.tryParse(sdiscCtrl?.text ?? '') ?? 0.0;

      Product? matched;
      try {
        matched = widget.provider.productMaster.firstWhere(
          (p) => p.name.toLowerCase().trim() == prodName.toLowerCase().trim(),
        );
      } catch (_) {}

      final it = PurchaseItemData()
        ..productId = matched?.id ?? "UNKNOWN"
        ..productName = matched?.name ?? prodName
        ..batch = batchCtrl?.text.trim() ?? ''
        ..expiry = normalizeExpiry((expCtrl?.text.trim().isNotEmpty ?? false) ? expCtrl!.text.trim() : '--/--')
        ..packin = pack > 0 ? pack : 1
        ..qty = (qty + fqty) > 0 ? qty : 1
        ..fQty = fqty
        ..mrp = mrp > 0 ? mrp : prate
        ..pRate = prate
        ..discPercent = disc
        ..gstPercent = gst > 0 ? gst : (matched?.gstPercent ?? 12.0)
        ..sDiscPercent = sdisc
        ..rack = matched?.rack ?? ""
        ..hsncode = matched?.hsnCode ?? "";

      it.recalculate(isGstMode: false);
      it.syncControllers();
      items.add(it);
    }

    widget.onImport(items);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.white,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            color: Colors.blue.shade800,
            child: Row(
              children: [
                const Icon(Icons.paste, color: Colors.white),
                const SizedBox(width: 10),
                const Text("MANUAL DATA PASTE & INTERACTIVE TABLE", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                const Spacer(),
                if (_isTableMode)
                  TextButton.icon(
                    onPressed: () => setState(() => _isTableMode = false),
                    icon: const Icon(Icons.edit_note, color: Colors.white, size: 16),
                    label: const Text("Edit Raw Text", style: TextStyle(color: Colors.white, fontSize: 12)),
                  ),
              ],
            ),
          ),
          Expanded(
            child: !_isTableMode ? _buildRawPaste() : _buildTable(),
          ),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.grey.shade100,
              border: Border(top: BorderSide(color: Colors.grey.shade300)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: widget.onCancel,
                  child: const Text("CANCEL"),
                ),
                const SizedBox(width: 12),
                ElevatedButton.icon(
                  onPressed: _isTableMode ? _finishImport : _parseTextToTable,
                  icon: Icon(_isTableMode ? Icons.check_circle : Icons.table_chart),
                  label: Text(_isTableMode ? "IMPORT INTO PURCHASE GRID" : "PREVIEW TABLE"),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.blue.shade700,
                    foregroundColor: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRawPaste() {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text("Paste your Excel rows here (including headers):", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
          const SizedBox(height: 8),
          Expanded(
            child: TextField(
              controller: _textCtrl,
              maxLines: null,
              expands: true,
              style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
              decoration: InputDecoration(
                hintText: "Copy from Excel and Paste here (Ctrl+V)...",
                border: OutlineInputBorder(borderSide: BorderSide(color: Colors.blue.shade200)),
                filled: true,
                fillColor: Colors.grey.shade50,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              ElevatedButton.icon(
                onPressed: _parseTextToTable,
                icon: const Icon(Icons.table_chart_rounded),
                label: const Text("PREVIEW & EDIT IN TABLE"),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green.shade700,
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTable() {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          color: Colors.blue.shade50,
          child: Row(
            children: [
              const Text("Review and edit imported rows before adding to purchase grid:", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.blueGrey)),
              const Spacer(),
              ElevatedButton.icon(
                onPressed: _addNewRow,
                icon: const Icon(Icons.add, size: 14),
                label: const Text("Add Row", style: TextStyle(fontSize: 11)),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.blue.shade600, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4)),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SingleChildScrollView(
              child: DataTable(
                headingRowHeight: 32,
                dataRowMinHeight: 34,
                dataRowMaxHeight: 38,
                columns: const [
                  DataColumn(label: Text("Product Name", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("Batch", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("Exp", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("Pack", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("Qty", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("F.Qty", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("MRP", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("P.Rate", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("Disc%", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("GST%", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("S.Disc%", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("Total", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("Profit", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  DataColumn(label: Text("Action", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                ],
                rows: List.generate(_tableRows.length, (index) {
                  final r = _tableRows[index];
                  return DataRow(cells: [
                    DataCell(SizedBox(
                      width: 220,
                      child: Autocomplete<Product>(
                        optionsBuilder: (TextEditingValue textEditingValue) {
                          if (textEditingValue.text.trim().isEmpty) {
                            return const Iterable<Product>.empty();
                          }
                          return widget.provider.searchProducts(textEditingValue.text.trim(), includeGenerics: false);
                        },
                        displayStringForOption: (Product option) => option.name,
                        onSelected: (Product selection) {
                          setState(() {
                            r['product']!.text = selection.name;
                            r['mrp']!.text = selection.mrp.toString();
                            r['prate']!.text = selection.purchaseRate.toString();
                            r['pack']!.text = selection.packSize.toString();
                            r['gst']!.text = selection.gstPercent.toString();
                          });
                        },
                        fieldViewBuilder: (context, textController, focusNode, onFieldSubmitted) {
                          if (textController.text != r['product']!.text) {
                            textController.text = r['product']!.text;
                          }
                          return TextField(
                            controller: textController,
                            focusNode: focusNode,
                            style: const TextStyle(fontSize: 12),
                            decoration: const InputDecoration(border: InputBorder.none, isDense: true),
                            onChanged: (v) {
                              r['product']!.text = v;
                            },
                          );
                        },
                      ),
                    )),
                    DataCell(SizedBox(width: 90, child: TextField(controller: r['batch'], style: const TextStyle(fontSize: 12), decoration: const InputDecoration(border: InputBorder.none, isDense: true)))),
                    DataCell(SizedBox(width: 65, child: TextField(controller: r['exp'], style: const TextStyle(fontSize: 12), decoration: const InputDecoration(border: InputBorder.none, isDense: true)))),
                    DataCell(SizedBox(width: 45, child: TextField(controller: r['pack'], onChanged: (_) => setState(() {}), style: const TextStyle(fontSize: 12), decoration: const InputDecoration(border: InputBorder.none, isDense: true)))),
                    DataCell(SizedBox(width: 45, child: TextField(controller: r['qty'], onChanged: (_) => setState(() {}), style: const TextStyle(fontSize: 12), decoration: const InputDecoration(border: InputBorder.none, isDense: true)))),
                    DataCell(SizedBox(width: 45, child: TextField(controller: r['fqty'], onChanged: (_) => setState(() {}), style: const TextStyle(fontSize: 12), decoration: const InputDecoration(border: InputBorder.none, isDense: true)))),
                    DataCell(SizedBox(width: 70, child: TextField(controller: r['mrp'], onChanged: (_) => setState(() {}), style: const TextStyle(fontSize: 12), decoration: const InputDecoration(border: InputBorder.none, isDense: true)))),
                    DataCell(SizedBox(width: 70, child: TextField(controller: r['prate'], onChanged: (_) => setState(() {}), style: const TextStyle(fontSize: 12), decoration: const InputDecoration(border: InputBorder.none, isDense: true)))),
                    DataCell(SizedBox(width: 45, child: TextField(controller: r['disc'], onChanged: (_) => setState(() {}), style: const TextStyle(fontSize: 12), decoration: const InputDecoration(border: InputBorder.none, isDense: true)))),
                    DataCell(SizedBox(width: 45, child: TextField(controller: r['gst'], onChanged: (_) => setState(() {}), style: const TextStyle(fontSize: 12), decoration: const InputDecoration(border: InputBorder.none, isDense: true)))),
                    DataCell(SizedBox(width: 50, child: TextField(controller: r['sdisc'], onChanged: (_) => setState(() {}), style: const TextStyle(fontSize: 12), decoration: const InputDecoration(border: InputBorder.none, isDense: true)))),
                    DataCell(SizedBox(
                      width: 75,
                      child: Text(
                        _fmt(_calculateRowTotal(r)),
                        textAlign: TextAlign.right,
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.blue),
                      ),
                    )),
                    DataCell(SizedBox(
                      width: 65,
                      child: Text(
                        "${_calculateRowProfit(r).toStringAsFixed(2)}%",
                        textAlign: TextAlign.right,
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.green),
                      ),
                    )),
                    DataCell(
                      IconButton(
                        icon: const Icon(Icons.delete, color: Colors.red, size: 16),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () {
                          setState(() {
                            _tableRows.removeAt(index);
                          });
                        },
                      ),
                    ),
                  ]);
                }),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
