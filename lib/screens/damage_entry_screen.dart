import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../providers/pharmacy_provider.dart';
import '../providers/pharmacy_convergence_helper.dart';
import '../database/db_helper.dart';
import '../services/server_config_service.dart';
import '../services/pure_cloud_service.dart';
import '../services/blocking_dependency_service.dart';

import '../utils/app_dialogs.dart';
import '../widgets/pin_unlock_dialog.dart';
import '../widgets/stock_start_banner.dart';
import '../widgets/deleted_entry_style.dart';
import '../utils/app_formatters.dart';
import '../utils/search_debouncer.dart';
import '../utils/theme_constants.dart';
import '../utils/report_pdf_generator.dart';
import '../utils/printer_service.dart';
import '../utils/unsaved_handler.dart';
import '../widgets/erp_grid_text_field.dart';
import '../utils/tax_calculator.dart';

class DamageEntryScreen extends StatefulWidget {
  final String? initialReason;
  const DamageEntryScreen({super.key, this.initialReason});

  @override
  State<DamageEntryScreen> createState() => _DamageEntryScreenState();
}

class _StockRow {
  final FocusNode nameFocus = FocusNode();
  final FocusNode qtyFocus = FocusNode();
  final FocusNode expiryFocus = FocusNode();
  final TextEditingController nameCtrl = TextEditingController();
  final TextEditingController qtyCtrl = TextEditingController();
  final TextEditingController expiryCtrl = ExpiryTextEditingController();
  Product? product;

  void dispose() {
    nameFocus.dispose();
    qtyFocus.dispose();
    expiryFocus.dispose();
    nameCtrl.dispose();
    qtyCtrl.dispose();
    expiryCtrl.dispose();
  }
}

class _DamageEntryScreenState extends State<DamageEntryScreen> implements UnsavedHandler {
  String _originalDoneBy = "";
  String _originalReason = "";
  List<Map<String, dynamic>> _originalItemSnapshots = [];

  bool _hasMeaningfulEdits() {
    if (!_isExistingEntry) return false;

    if (_doneByCtrl.text.trim().toUpperCase() != _originalDoneBy.toUpperCase()) return true;
    if (_reasonCtrl.text.trim().toUpperCase() != _originalReason.toUpperCase()) return true;

    final validRows = _rows
        .where((r) => r.product != null && (int.tryParse(r.qtyCtrl.text.trim()) ?? 0) > 0)
        .toList();

    if (validRows.length != _originalItemSnapshots.length) return true;

    for (int i = 0; i < validRows.length; i++) {
      final r = validRows[i];
      final snap = _originalItemSnapshots[i];

      final pName = r.product!.name.trim().toUpperCase();
      final batch = r.product!.batch.trim().toUpperCase();
      final qty = int.tryParse(r.qtyCtrl.text.trim()) ?? 0;

      if (pName != snap['productName']) return true;
      if (batch != (snap['batchUpper'] ?? snap['batch'])) return true;
      if (qty != snap['qty']) return true;
    }

    return false;
  }

  @override
  bool hasUnsavedChanges() {
    int grandTotalPaise = 0;
    for (var row in _rows) {
      grandTotalPaise += _calculateTotalPaise(row);
    }
    if (grandTotalPaise <= 0) return false;

    if (_isExistingEntry) {
      return _hasMeaningfulEdits();
    } else {
      return _hasValidItems();
    }
  }

  @override
  void showDifferences() {
    _promptDiscardChanges();
  }
  final TextEditingController _entryNoCtrl = TextEditingController();
  final TextEditingController _dateCtrl = TextEditingController();
  final TextEditingController _doneByCtrl = TextEditingController(text: "ADMIN");
  final TextEditingController _reasonCtrl = TextEditingController();
  bool _isDeleted = false;
  String _entryTerminalId = "";
  String _loadedEntryUpdatedAt = "";

  final Map<int, String> _columnFilters = {};
  final List<_StockRow> _rows = [];
  final ScrollController _scrollController = ScrollController();

  bool _isExistingEntry = false;
  bool _isLoading = false;
  bool _isDirty = false;
  bool _isSaving = false;

  // ---> NEW: DIRTY STATE INTERCEPTOR <---
  void _markDirty() {
    if (_isLoading) return;
    if (_isExistingEntry && !_isDirty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _isDirty = true);
      });
    }
  }

  bool _hasValidItems() {
    if (_isExistingEntry) return _hasMeaningfulEdits();

    for (var row in _rows) {
      if (row.product != null) {
        final qty = (int.tryParse(row.qtyCtrl.text.trim()) ?? 0).abs();
        if (qty > 0) return true;
      }
    }
    return false;
  }

  Future<bool?> _promptDiscardChanges() async {
    if (!hasUnsavedChanges()) return true;

    return await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 28),
            SizedBox(width: 10),
            Text("Unsaved Edits Detected", style: TextStyle(fontWeight: FontWeight.bold)),
          ],
        ),
        content: const Text(
          "You have made changes to this saved damage entry.\nIf you leave now, your edits will be lost.\n\nDo you want to discard your changes?",
          style: TextStyle(fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false), // Stay
            child: const Text("STAY ON THIS PAGE", style: TextStyle(fontWeight: FontWeight.bold, color: Colors.blueGrey)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true), // Discard
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text("DISCARD EDITS", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    UnsavedChangesRegistry.register("DAMAGE ENTRY", this);
    ServerConfigService.instance.addListener(_onConfigChanged);
    _reasonCtrl.text = widget.initialReason?.toUpperCase() ?? "DAMAGED";
    _dateCtrl.text = DateFormat('dd/MM/yyyy').format(DateTime.now());

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resetPage();
    });
  }

  void _addNewRow() {
    setState(() {
      final row = _StockRow();
      _rows.add(row);
      Future.delayed(const Duration(milliseconds: 50), () {
        if (mounted) row.nameFocus.requestFocus();
      });
    });
  }

  void _onConfigChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ServerConfigService.instance.removeListener(_onConfigChanged);
    UnsavedChangesRegistry.unregister("DAMAGE ENTRY");
    _entryNoCtrl.dispose();
    _dateCtrl.dispose();
    _doneByCtrl.dispose();
    _reasonCtrl.dispose();
    for (var row in _rows) {
      row.dispose();
    }
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _resetPage() async {
    // ---> THE FIX: Protect against losing unsaved edits <---
    if (_isExistingEntry && _isDirty) {
      bool? discard = await _promptDiscardChanges();
      if (discard != true) return; // User chose to stay
    }
    if (!mounted) return;

    final p = Provider.of<PharmacyProvider>(context, listen: false);
    final nextNo = await p.getNextAdjustmentNo();
    if (mounted) {
      final oldRows = List<_StockRow>.from(_rows);
      setState(() {
        _isExistingEntry = false;
        _isDeleted = false;
        _isDirty = false;
        _entryTerminalId = "";
        _loadedEntryUpdatedAt = "";
        _originalDoneBy = "";
        _originalReason = "";
        _originalItemSnapshots = [];
        _entryNoCtrl.text = nextNo;
        _dateCtrl.text = DateFormat('dd/MM/yyyy').format(DateTime.now());
        _doneByCtrl.text = "ADMIN";
        _reasonCtrl.text = widget.initialReason?.toUpperCase() ?? "DAMAGED";
        _rows.clear();
        _addNewRow();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (var row in oldRows) {
          row.dispose();
        }
      });
    }
  }

  // NAVIGATION LOGIC (Like Sales Screen)
  void _navigateEntry(String dir, {String? searchNo}) async {
    // ---> THE FIX: Protect against losing unsaved edits <---
    if (_isExistingEntry && _isDirty) {
      bool? discard = await _promptDiscardChanges();
      if (discard != true) return; // User chose to stay
    }
    if (!mounted) return;

    final p = Provider.of<PharmacyProvider>(context, listen: false);
    if (!_isExistingEntry) {
      PureCloudService.invalidateNavCache();
      p.invalidateNavCache('stock_adjustments');
    }

    setState(() => _isLoading = true);

    try {
      String targetNo = searchNo ?? _entryNoCtrl.text;
      final nextNo = await p.getNextAdjustmentNo();
      if (targetNo == nextNo && (dir == 'prev' || dir == 'last')) {
        dir = 'last';
      }

      Map<String, dynamic>? data;
      if (dir == 'find') {
        data = await PureCloudService.instance.findDocument(
          'stock_adjustments',
          targetNo,
          fy: p.selectedFinancialYear,
          includeDeleted: true,
        );
      }
      data ??= await p.navigateInvoice(
        targetNo,
        dir,
        isAdjustment: true,
        isExistingEntry: _isExistingEntry,
      );

      if (data != null) {
        if (data['is_blank'] == true) {
          await _resetPage();
          if (mounted) {
            setState(() => _entryNoCtrl.text = data!['entry_no'].toString());
          }
        } else {
          _loadDamageData(data['entry_no'].toString(), data: data);
        }
      } else {
        if (dir == 'next') {
          _isExistingEntry ? await _resetPage() : _showDialog("Navigation", "NO MORE RECORDS TO SHOW");
        } else if (dir == 'prev') {
          _showDialog("Navigation", "FIRST RECORD REACHED");
        } else if (dir == 'find') {
          _showDialog("Not Found", "Entry $targetNo not found.");
          _entryNoCtrl.text = _isExistingEntry ? _entryNoCtrl.text : await p.getNextAdjustmentNo();
        }
      }
    } catch (e) {
      debugPrint("Navigation Error: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _loadDamageData(String entryNo, {Map<String, dynamic>? data}) async {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    setState(() => _isLoading = true);

    try {
      final dbData = data ??
          await PureCloudService.instance.findDocument(
            'stock_adjustments',
            entryNo,
            fy: p.selectedFinancialYear,
            includeDeleted: true,
          ) ??
          await p.navigateInvoice(entryNo, 'find', isAdjustment: true);

      final String actualNo = dbData != null
          ? (dbData['entry_no']?.toString() ?? entryNo)
          : entryNo;

      final adj = p.adjustments.cast<StockAdjustment?>().firstWhere(
        (a) => a?.entryNo == actualNo || a?.entryNo == entryNo,
        orElse: () => null,
      );

      final List<StockAdjustmentItem> resolvedItems = (adj != null && adj.items.isNotEmpty)
          ? adj.items
          : await PharmacyConvergenceHelper.loadStockAdjustmentItemsForDisplay(p, actualNo);

      bool isDel = false;
      if (dbData != null) {
        isDel = (dbData['is_deleted'] == 1 || dbData['is_deleted'] == true || dbData['is_deleted'] == '1');
      } else if (adj != null) {
        isDel = adj.isDeleted;
      }

      if (!mounted) return;
      setState(() {
        _isExistingEntry = true;
        _isDeleted = isDel;
        _isDirty = false;
        _entryNoCtrl.text = actualNo;
        _entryTerminalId = dbData?['terminal_id']?.toString() ?? adj?.terminalId ?? '';
        _loadedEntryUpdatedAt = dbData?['updated_at']?.toString() ?? dbData?['date']?.toString() ?? adj?.updatedAt ?? '';

        if (dbData != null) {
          _dateCtrl.text = DateFormat('dd/MM/yyyy').format(DateTime.tryParse(dbData['date']?.toString() ?? '') ?? DateTime.now());
          _doneByCtrl.text = dbData['done_by']?.toString() ?? '';
          _reasonCtrl.text = dbData['reason']?.toString() ?? '';
        } else if (adj != null) {
          _dateCtrl.text = DateFormat('dd/MM/yyyy').format(adj.date);
          _doneByCtrl.text = adj.doneBy;
          _reasonCtrl.text = adj.reason;
        }

        final oldRows = List<_StockRow>.from(_rows);
        _rows.clear();

        if (resolvedItems.isNotEmpty) {
          for (var item in resolvedItems) {
            final row = _StockRow();
            row.product = item.product;
            row.nameCtrl.text = item.product.name;
            row.qtyCtrl.text = item.qty.abs().toString();
            row.expiryCtrl.text = item.product.expiry;
            _rows.add(row);
          }
        }
        _addNewRow(); // Always allow adding items (supports Edit & Restore on deleted entries)

        _originalDoneBy = _doneByCtrl.text.trim();
        _originalReason = _reasonCtrl.text.trim();
        _originalItemSnapshots = _rows
            .where((r) => r.product != null && (int.tryParse(r.qtyCtrl.text.trim()) ?? 0) > 0)
            .map((r) => {
                  'productId': r.product!.id,
                  'productName': r.product!.name.trim().toUpperCase(),
                  'batch': r.product!.batch.trim().toLowerCase(),
                  'batchUpper': r.product!.batch.trim().toUpperCase(),
                  'qty': int.tryParse(r.qtyCtrl.text.trim()) ?? 0,
                })
            .toList();

        WidgetsBinding.instance.addPostFrameCallback((_) {
          for (var row in oldRows) {
            row.dispose();
          }
        });
      });
    } catch (e) {
      _showDialog("Error", "Could not load data: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }



  void _save({bool isEdit = false}) async {
    if (_isSaving) return;
    if (!isEdit && _isExistingEntry) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Save is for NEW entries only. Use Edit to modify an existing entry.")),
      );
      return;
    }
    if (isEdit && !_isExistingEntry) return;

    if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
    if (!mounted) return;

    _isSaving = true;
    setState(() {});

    try {
      final validRows = _rows.where((r) => r.product != null && (int.tryParse(r.qtyCtrl.text.trim()) ?? 0) > 0).toList();
      if (validRows.isEmpty) {
        _showDialog("Cannot Save Empty Entry", "Please add at least one item with valid quantity before saving.");
        return;
      }

      final provider = Provider.of<PharmacyProvider>(context, listen: false);
      List<StockAdjustmentItem> items = [];
      int grandTotalPaise = 0;

      // Aggregate row quantities by Product ID + Batch across all table rows
      final Map<String, int> aggregateQtyByBatch = {};
      final Map<String, Product> productByBatch = {};

      for (var row in _rows) {
        if (row.product != null && row.qtyCtrl.text.isNotEmpty) {
          int rawQty = int.tryParse(row.qtyCtrl.text.trim()) ?? 0;
          int qty = rawQty.abs();
          if (qty == 0) continue;

          // Strict Expiry Validator Check
          String exp = row.expiryCtrl.text.trim();
          if (exp.isNotEmpty && exp != "--/--") {
            final parts = exp.split(RegExp(r'[-/]'));
            if (parts.length == 2) {
              int? month = int.tryParse(parts[0]);
              int? year = int.tryParse(parts[1]);
              if (month == null || month < 1 || month > 12 || year == null) {
                _showDialog("Invalid Expiry", "Invalid expiry month ($exp) for '${row.product!.name}'. Must be between 01 and 12.");
                row.expiryFocus.requestFocus();
                return;
              }
            } else {
              _showDialog("Invalid Expiry", "Expiry must follow MM/YY format for '${row.product!.name}'.");
              row.expiryFocus.requestFocus();
              return;
            }
          }

          final key = "${row.product!.id}|${row.product!.batch.toLowerCase().trim()}";
          aggregateQtyByBatch[key] = (aggregateQtyByBatch[key] ?? 0) + qty;
          productByBatch[key] = row.product!;
        }
      }

      // Add back previously written-off quantities ONLY if editing an active (non-deleted) entry
      final Map<String, int> prevActiveQtyByBatch = {};
      if (isEdit && !_isDeleted) {
        for (final snap in _originalItemSnapshots) {
          final pId = snap['productId']?.toString() ?? '';
          final bLower = (snap['batch']?.toString() ?? '').toLowerCase().trim();
          final q = (snap['qty'] as int?) ?? 0;
          if (pId.isNotEmpty && q > 0) {
            final k = '$pId|$bLower';
            prevActiveQtyByBatch[k] = (prevActiveQtyByBatch[k] ?? 0) + q;
          }
        }
      }

      // Validate aggregated shelf stock limits across all multi-row duplicates
      for (var entry in aggregateQtyByBatch.entries) {
        final prod = productByBatch[entry.key]!;
        int totalQty = entry.value;
        int availableShelfStock = prod.stock + (prevActiveQtyByBatch[entry.key] ?? 0);
        if (totalQty > availableShelfStock) {
          _showDialog(
            "Insufficient Stock",
            "Cannot write off $totalQty total units of '${prod.name}' (Batch: '${prod.batch}'). Only $availableShelfStock units available on shelf."
          );
          return;
        }
      }

      // Build adjustment items using exact Integer Paise calculations
      for (var row in _rows) {
        if (row.product != null && row.qtyCtrl.text.isNotEmpty) {
          int rawQty = int.tryParse(row.qtyCtrl.text.trim()) ?? 0;
          int qty = rawQty.abs();
          if (qty == 0) continue;

          int unitCostPaise = _getLooseUnitCostPaise(row.product);
          int totalPaise = unitCostPaise * qty;

          items.add(StockAdjustmentItem(
            product: row.product!,
            qty: -qty, // Strictly negative for stock deduction
            purchaseRate: row.product!.purchaseRate,
            total: totalPaise / 100.0,
          ));
          grandTotalPaise += totalPaise;
        }
      }

      if (items.isEmpty) {
        _showDialog("Empty", "Please add at least one item to save.");
        return;
      }

      if (isEdit) {
        if (mounted) {
          final confirmed = await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (ctx) => AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              title: Row(
                children: [
                  Icon(_isDeleted ? Icons.restore_from_trash : Icons.save_rounded,
                      color: _isDeleted ? Colors.deepOrange : Colors.blue, size: 28),
                  const SizedBox(width: 10),
                  Text(
                    _isDeleted ? "Restore & Update Damage Entry" : "Update Damage Entry",
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                  ),
                ],
              ),
              content: Text(
                _isDeleted
                    ? "This entry is currently DELETED.\nSaving edits will RESTORE Damage Entry #${_entryNoCtrl.text} and deduct the updated write-off quantities from stock.\n\nNo Master PIN is required. Continue?"
                    : "Are you sure you want to update Entry #${_entryNoCtrl.text}?\nAll modifications will be saved to your stock.",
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
                  child: Text(
                    _isDeleted ? "Restore & Save" : "Update Entry",
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          );
          if (!mounted) return;
          if (confirmed != true) return;
        }
      }

      // 1. SECURITY CHECK: PIN for new/active Damage Entries (No PIN needed to edit/restore deleted entry)
      if (provider.securityToggles['require_pin_write_off'] == true && !(isEdit && _isDeleted)) {
        if (!context.mounted) return;
        bool isUnlocked = await PinUnlockDialog.show(
            context,
            provider,
            title: "Auth Required",
            message: "Enter Master Password to authorize this stock write-off."
        );
        if (!mounted) return;
        if (!isUnlocked) return;
      }

      String targetEntryNo = isEdit ? _entryNoCtrl.text : "";
      if (!isEdit) {
        String requested = cleanEntryNo(_entryNoCtrl.text);
        try {
          provider.releaseEntryNo(requested);
          // The server assigns the final number atomically at save time (no client pre-allocation).
          final bool taken = await provider.isEntryTaken('stock_adjustments', requested);
          if (taken || requested.isEmpty || requested == "AUTO") {
            requested = await provider.resolveGuaranteedNextEntryNo('stock_adjustments', requested.isNotEmpty ? requested : "1", checkCloud: false);
          }
        } catch (_) {}

        targetEntryNo = requested;
        _entryNoCtrl.text = requested;
      }

      final adj = StockAdjustment(
        entryNo: targetEntryNo,
        date: DateFormat('dd/MM/yyyy').tryParse(_dateCtrl.text.trim()) ?? DateTime.now(),
        doneBy: _doneByCtrl.text.trim().isEmpty ? "ADMIN" : _doneByCtrl.text.trim(),
        reason: _reasonCtrl.text.trim().isEmpty ? "DAMAGED" : _reasonCtrl.text.trim(),
        items: items,
        grandTotal: grandTotalPaise / 100.0,
        financialYear: provider.selectedFinancialYear,
      );

      if (!mounted) return;
      setState(() => _isLoading = true);
      DbHelper.setBillingActive(true);
      final res = await PharmacyConvergenceHelper.saveOrEditStockAdjustment(
        context,
        provider,
        adj,
        isEditMode: isEdit,
        expectedUpdatedAt: _loadedEntryUpdatedAt,
        editReason: _isDeleted ? 'Restored & Edited from Damage Entry' : 'Edited from Damage Entry',
      );
      final assignedNo = res['entry_no']?.toString() ?? targetEntryNo;
      final restored = res['restored_from_deleted'] == true;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          backgroundColor: Colors.green,
          content: Text(restored
              ? "Deleted Damage Entry #$assignedNo Restored & Updated!"
              : (isEdit ? "Entry #$assignedNo Updated!" : "Damage Entry #$assignedNo Saved!")),
        ));
        _isDirty = false;
        await _resetPage(); // Jump to new page after saving
      }
    } on BlockingEntriesException catch (blk) {
      if (mounted) {
        await PharmacyConvergenceHelper.showBlockingEntriesDialog(context, blk);
      }
    } catch (e) {
      if (mounted) {
        _showDialog("Save Blocked", "Failed to save: $e");
      }
    } finally {
      DbHelper.setBillingActive(false);
      if (mounted) {
        setState(() {
          _isSaving = false;
          _isLoading = false;
        });
      } else {
        _isSaving = false;
        _isLoading = false;
      }
    }
  }

  void _showDialog(String title, String content) {
    AppDialogs.showFastDialog(context: context, title: title, content: content);
  }

  int _lastFocusedRowIndex = -1;

  int get _focusedRowIndex {
    for (int i = 0; i < _rows.length; i++) {
      if (_rows[i].nameFocus.hasFocus ||
          _rows[i].qtyFocus.hasFocus ||
          _rows[i].expiryFocus.hasFocus) {
        _lastFocusedRowIndex = i;
        return i;
      }
    }
    if (_lastFocusedRowIndex >= 0 && _lastFocusedRowIndex < _rows.length) {
      return _lastFocusedRowIndex;
    }
    return -1;
  }

  void _handleCtrlDelete() {
    int idx = _focusedRowIndex;
    if (idx >= 0 && idx < _rows.length) {
      _deleteRow(idx);
    }
  }

  void _deleteRow(int index) {
    if (index < 0 || index >= _rows.length) return;

    _markDirty();
    final removed = _rows[index];
    setState(() {
      _rows.removeAt(index);

      if (_rows.isEmpty) {
        _addNewRow();
      } else {
        int nextIndex = index >= _rows.length ? _rows.length - 1 : index;
        _lastFocusedRowIndex = nextIndex;
        Future.delayed(const Duration(milliseconds: 50), () {
          if (mounted && nextIndex >= 0 && nextIndex < _rows.length && _rows[nextIndex].nameFocus.canRequestFocus) {
            _rows[nextIndex].nameFocus.requestFocus();
          }
        });
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      removed.dispose();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent) {
          final isCtrl = HardwareKeyboard.instance.isControlPressed;
          if (event.logicalKey == LogicalKeyboardKey.f2) {
            if (_isExistingEntry) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text("Save shortcut (F2) is for NEW entries only. Use Edit to update.")),
              );
            } else {
              _save(isEdit: false);
            }
            return KeyEventResult.handled;
          } else if (event.logicalKey == LogicalKeyboardKey.f3) {
            _resetPage();
            return KeyEventResult.handled;
          } else if (event.logicalKey == LogicalKeyboardKey.f12) {
            if (!_isDeleted) _printDamageReport();
            return KeyEventResult.handled;
          } else if (isCtrl && event.logicalKey == LogicalKeyboardKey.delete) {
            _handleCtrlDelete();
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
          backgroundColor: AppColors.of(context).background,
          body: Stack(
          children: [
            Column(
              children: [
                _buildToolbar(),
                _buildHeaderFields(),
                Expanded(child: _buildTable()),
                _buildFooter(),
              ],
            ),
            if (_isLoading)
              Container(color: Colors.black12, child: const Center(child: CircularProgressIndicator())),
          ],
        ),
      ),
    );
  }

  Widget _buildToolbar() {
    final bool isOfflineBlocked = ServerConfigService.instance.isOfflineModeSelected ||
        !ServerConfigService.instance.isConnected;

    bool canSave = !isOfflineBlocked && !_isExistingEntry && !_isDeleted;
    bool canEdit = !isOfflineBlocked && _isExistingEntry;
    bool canDelete = !isOfflineBlocked && _isExistingEntry && !_isDeleted;
    bool canPrint = !_isDeleted;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border(bottom: BorderSide(color: Colors.grey.shade300)),
          ),
          child: Row(
            children: [
              const Text("DAMAGE ENTRY", style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16, color: Colors.black87)),
              if (_isDeleted) ...[
                const SizedBox(width: 8),
                DeletedEntryStyle.deletedBadge(compact: false),
              ],
              if (isOfflineBlocked)
                Container(
                  margin: const EdgeInsets.only(left: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: Colors.orange.shade800, borderRadius: BorderRadius.circular(4)),
                  child: const Text("OFFLINE (READ-ONLY)", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 10)),
                ),
              const Spacer(),
              _actionBtn(Icons.add_circle, "New (F3)", Colors.blue, onTap: _resetPage),
              _actionBtn(
                Icons.check_circle,
                "Save (F2)",
                canSave ? Colors.green : Colors.grey.shade400,
                textColor: canSave ? Colors.black87 : Colors.grey.shade400,
                onTap: () async {
                  if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
                  if (canSave) {
                    _save(isEdit: false);
                  } else if (_isExistingEntry && mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text("Save is for NEW entries only. Use Edit to update an existing entry.")),
                    );
                  }
                },
              ),
              _actionBtn(
                Icons.edit,
                _isDeleted ? "Edit & Restore (No PIN)" : "Edit",
                canEdit ? (_isDeleted ? Colors.deepOrange : Colors.orange) : Colors.grey.shade400,
                textColor: canEdit ? Colors.black87 : Colors.grey.shade400,
                onTap: () async {
                  if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
                  if (canEdit) {
                    _save(isEdit: true);
                  } else if (mounted) {
                    _showDialog("Locked", "This is a new entry. Click 'Save' instead.");
                  }
                },
              ),
              _actionBtn(Icons.search_rounded, "Find", const Color(0xFF3F51B5), onTap: _showFindDialog),
              _actionBtn(
                Icons.print,
                "Print",
                canPrint ? Colors.blueGrey : Colors.grey.shade400,
                textColor: canPrint ? Colors.black87 : Colors.grey.shade400,
                onTap: canPrint ? _printDamageReport : null,
              ),
              _actionBtn(
                Icons.delete_forever_rounded,
                "Del",
                canDelete ? Colors.red : Colors.grey.shade400,
                textColor: canDelete ? Colors.black87 : Colors.grey.shade400,
                onTap: () async {
                  if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
                  if (canDelete) _confirmDeleteCurrentEntry();
                },
              ),
            ],
          ),
        ),
        if (_isDeleted)
          DeletedEntryStyle.deletedEntryBanner(
            label: 'Damage Entry',
            entryNo: _entryNoCtrl.text,
            terminalId: _entryTerminalId,
            onEditRestore: () => _save(isEdit: true),
          ),
      ],
    );
  }

  void _confirmDeleteCurrentEntry() async {
    if (_isLoading) return;
    final entryNo = _entryNoCtrl.text.trim();
    if (entryNo.isEmpty || !_isExistingEntry || _isDeleted) {
      _showDialog("Delete", "No saved damage entry loaded to delete.");
      return;
    }

    if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
    if (!mounted) return;

    final provider = Provider.of<PharmacyProvider>(context, listen: false);
    final entryDate = DateFormat('dd/MM/yyyy').tryParse(_dateCtrl.text.trim()) ?? DateTime.now();
    final hasPerm = await PharmacyConvergenceHelper.verifyDeletePermission(
      context,
      provider,
      entryDate: entryDate,
      fromAnalysisOrReport: false,
      entryLabel: 'Damage Entry #$entryNo',
    );
    if (!hasPerm || !mounted) return;

    final confirmed = await AppDialogs.showConfirmDialog(
      context: context,
      title: "Delete Damage Entry?",
      content: "Are you sure you want to soft-delete Damage Entry #$entryNo?\nOriginal items and totals remain visible with a deleted badge, and stock will be restored.",
      isDangerous: true,
    );

    if (confirmed == true && mounted) {
      setState(() => _isLoading = true);
      DbHelper.setBillingActive(true);
      try {
        final firstProductName = _rows.where((r) => r.product != null).firstOrNull?.product?.name ?? '';
        await PharmacyConvergenceHelper.voidDocumentOnlineFirst(
          context,
          provider,
          table: 'stock_adjustments',
          entryNo: entryNo,
          expectedUpdatedAt: _loadedEntryUpdatedAt,
          productNameHint: firstProductName,
        );
        if (mounted) {
          _isDirty = false;
          _loadDamageData(entryNo);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text("Damage Entry #$entryNo marked as DELETED"), backgroundColor: Colors.red),
          );
        }
      } on BlockingEntriesException catch (blk) {
        if (mounted) {
          await PharmacyConvergenceHelper.showBlockingEntriesDialog(context, blk);
        }
      } catch (e) {
        if (mounted) _showDialog("Delete Failed", e.toString());
      } finally {
        DbHelper.setBillingActive(false);
        if (mounted) setState(() => _isLoading = false);
      }
    }
  }

  void _showFindDialog() async {
    if (_isExistingEntry && _isDirty) {
      bool? discard = await _promptDiscardChanges();
      if (discard != true) return;
    }
    if (!mounted) return;

    final TextEditingController entryNoCtrl = TextEditingController();
    final TextEditingController reasonCtrl = TextEditingController();
    final TextEditingController doneByCtrl = TextEditingController();
    final ValueNotifier<List<Map<String, dynamic>>> searchResults = ValueNotifier([]);
    final ValueNotifier<bool> isSearching = ValueNotifier(false);
    final SearchDebouncer findDebouncer = SearchDebouncer(milliseconds: 180);
    int querySeq = 0;

    void runQuery({bool immediate = false}) {
      Future<void> execute() async {
        final seq = ++querySeq;
        isSearching.value = true;
        try {
          final results = await PharmacyConvergenceHelper.searchStockAdjustmentsIncludingDeleted(
            entryNo: entryNoCtrl.text,
            reason: reasonCtrl.text,
            doneBy: doneByCtrl.text,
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

    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: const Row(
          children: [
            Icon(Icons.search, color: Colors.blue, size: 24),
            SizedBox(width: 8),
            Text("Find Damage / Adjustment Entry", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          ],
        ),
        content: SizedBox(
          width: 720,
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
                      controller: reasonCtrl,
                      decoration: const InputDecoration(
                        labelText: "Reason",
                        prefixIcon: Icon(Icons.description, size: 18),
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => runQuery(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: doneByCtrl,
                      decoration: const InputDecoration(
                        labelText: "Done By",
                        prefixIcon: Icon(Icons.person, size: 18),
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
                          SizedBox(width: 90, child: Text("Entry No", style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
                          SizedBox(width: 65, child: Text("PC", style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
                          SizedBox(width: 85, child: Text("Date", style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
                          Expanded(flex: 3, child: Text("Reason", style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
                          Expanded(flex: 2, child: Text("Done By", style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
                          SizedBox(width: 90, child: Text("Total", textAlign: TextAlign.right, style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ValueListenableBuilder<bool>(
                        valueListenable: isSearching,
                        builder: (ctx, loading, _) {
                          if (loading) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
                          return ValueListenableBuilder<List<Map<String, dynamic>>>(
                            valueListenable: searchResults,
                            builder: (ctx, list, _) {
                              if (list.isEmpty) {
                                return const Center(child: Text("No matching entries", style: TextStyle(color: Colors.grey)));
                              }
                              return ListView.builder(
                                padding: EdgeInsets.zero,
                                itemCount: list.length,
                                itemBuilder: (ctx, i) {
                                  final row = list[i];
                                  final String rawEn = row['entry_no']?.toString() ?? '';
                                  final String en = cleanEntryNo(rawEn);
                                  final String pcId = row['terminal_id']?.toString() ?? '';
                                  final bool isRowDeleted = (row['is_deleted'] == 1 || row['is_deleted'] == true || row['is_deleted'] == '1');
                                  String dtStr = "";
                                  try {
                                    final dt = DateTime.tryParse(row['date']?.toString() ?? '');
                                    if (dt != null) dtStr = DateFormat('dd/MM/yyyy').format(dt);
                                  } catch (_) {}
                                  final String reason = row['reason']?.toString() ?? '';
                                  final String doneBy = row['done_by']?.toString() ?? '';
                                  final double tot = (row['grand_total'] as num?)?.toDouble() ?? 0.0;

                                  return InkWell(
                                    onTap: () => Navigator.pop(ctx, rawEn),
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
                                              width: 90,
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
                                                      ),
                                                    ),
                                                  ),
                                                  if (isRowDeleted) ...[
                                                    const SizedBox(width: 4),
                                                    DeletedEntryStyle.deletedBadge(),
                                                  ],
                                                ],
                                              ),
                                            ),
                                            SizedBox(
                                              width: 65,
                                              child: DeletedEntryStyle.terminalBadge(pcId, isDeleted: isRowDeleted),
                                            ),
                                            SizedBox(
                                              width: 85,
                                              child: Text(dtStr, style: DeletedEntryStyle.textStyle(isDeleted: isRowDeleted, fontSize: 11.5, fontWeight: FontWeight.normal)),
                                            ),
                                            Expanded(
                                              flex: 3,
                                              child: Text(reason, overflow: TextOverflow.ellipsis, style: DeletedEntryStyle.textStyle(isDeleted: isRowDeleted, fontSize: 12, fontWeight: FontWeight.w500)),
                                            ),
                                            Expanded(
                                              flex: 2,
                                              child: Text(doneBy, overflow: TextOverflow.ellipsis, style: DeletedEntryStyle.textStyle(isDeleted: isRowDeleted, fontSize: 11.5, fontWeight: FontWeight.normal)),
                                            ),
                                            SizedBox(
                                              width: 90,
                                              child: Text(
                                                "₹${tot.toStringAsFixed(2)}",
                                                textAlign: TextAlign.right,
                                                style: DeletedEntryStyle.textStyle(
                                                  isDeleted: isRowDeleted,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.bold,
                                                  color: Colors.blue.shade900,
                                                ),
                                              ),
                                            ),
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
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("Cancel")),
          ElevatedButton(
            onPressed: () {
              if (entryNoCtrl.text.trim().isNotEmpty) {
                Navigator.pop(ctx, entryNoCtrl.text.trim());
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.blue.shade900, foregroundColor: Colors.white),
            child: const Text("Load Entry"),
          ),
        ],
      ),
    );

    findDebouncer.dispose();
    entryNoCtrl.dispose();
    reasonCtrl.dispose();
    doneByCtrl.dispose();
    searchResults.dispose();
    isSearching.dispose();

    if (selected != null && selected.isNotEmpty && mounted) {
      _navigateEntry('find', searchNo: selected);
    }
  }

  void _printDamageReport() async {
    final validRows = _rows.where((r) => r.product != null && r.qtyCtrl.text.trim().isNotEmpty).toList();
    if (validRows.isEmpty) {
      _showDialog("Print", "No items to print in damage entry voucher.");
      return;
    }
    final provider = Provider.of<PharmacyProvider>(context, listen: false);
    final company = provider.companyProfile;
    List<List<String>> tableData = [];
    int index = 1;
    for (var r in validRows) {
      final p = r.product!;
      int qty = int.tryParse(r.qtyCtrl.text.trim()) ?? 0;
      int unitCostPaise = _getLooseUnitCostPaise(p);
      int lossValuePaise = unitCostPaise * qty;
      tableData.add([
        "$index",
        p.name,
        p.batch,
        r.expiryCtrl.text.trim().isNotEmpty ? r.expiryCtrl.text.trim() : p.expiry,
        "$qty",
        TaxCalculator.toRupeesString(unitCostPaise),
        TaxCalculator.toRupeesString(lossValuePaise),
      ]);
      index++;
    }

    try {
      final doc = await ReportPdfGenerator.buildReportPdf(
        title: "DAMAGE ENTRY VOUCHER #${_entryNoCtrl.text}",
        subtitle: "Entry Date: ${_dateCtrl.text} | Total Items: ${validRows.length}",
        company: company,
        headers: ["#", "Product Name", "Batch", "Expiry", "Qty", "Unit Cost", "Loss Value"],
        data: tableData,
      );
      if (mounted) {
        PrinterService.showProfessionalPreview(
          context: context,
          doc: doc,
          title: "Damage Entry Voucher Preview",
        );
      }
    } catch (e) {
      if (mounted) _showDialog("Print Error", e.toString());
    }
  }

  Widget _actionBtn(IconData icon, String label, Color color, {Color? textColor, VoidCallback? onTap}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 16, color: color),
      label: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: textColor ?? Colors.black87)),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        side: BorderSide(color: Colors.grey.shade300),
        backgroundColor: Colors.white,
      ),
    ),
  );

  Widget _buildHeaderFields() {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: _dateCtrl,
        builder: (_, v, __) => StockStartBanner(date: DateFormat('dd/MM/yyyy').tryParse(v.text.trim()) ?? DateTime.now()),
      ),
      _buildHeaderFieldsCore(),
    ]);
  }

  Widget _buildHeaderFieldsCore() {
    return Container(
      padding: const EdgeInsets.all(16),
      color: _isDeleted ? DeletedEntryStyle.glowBg : const Color(0xFFE8EAF6),
      child: Row(
        children: [
          const Text("Entry No:", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
          const SizedBox(width: 8),
          Container(
            width: 120,
            height: 28,
            decoration: BoxDecoration(
              border: Border.all(
                color: _isDeleted ? DeletedEntryStyle.glowBorder : Colors.blue.shade200,
                width: _isDeleted ? 1.5 : 1.0,
              ),
              borderRadius: BorderRadius.circular(4),
              color: _isDeleted ? const Color(0xFFFEE2E2) : Colors.white,
              boxShadow: _isDeleted
                  ? [
                      BoxShadow(
                        color: Colors.red.withValues(alpha: 0.2),
                        blurRadius: 6,
                      ),
                    ]
                  : null,
            ),
            child: Row(
              children: [
                InkWell(onTap: () => _navigateEntry('prev'), child: Container(width: 24, alignment: Alignment.center, color: Colors.grey.shade200, child: const Icon(Icons.chevron_left, size: 16))),
                Expanded(
                  child: TextField(
                    controller: _entryNoCtrl,
                    textAlign: TextAlign.center,
                    style: DeletedEntryStyle.textStyle(
                      isDeleted: _isDeleted,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.black87,
                    ),
                    decoration: const InputDecoration(border: InputBorder.none, isDense: true, contentPadding: EdgeInsets.symmetric(vertical: 8)),
                    onSubmitted: (v) => _navigateEntry('find', searchNo: v),
                  ),
                ),
                InkWell(onTap: () => _navigateEntry('next'), child: Container(width: 24, alignment: Alignment.center, color: Colors.grey.shade200, child: const Icon(Icons.chevron_right, size: 16))),
              ],
            ),
          ),
          if (_entryTerminalId.isNotEmpty) ...[
            const SizedBox(width: 6),
            const SizedBox.shrink() /* PC badge hidden on entry pages; shown in reports */,
          ],
          const SizedBox(width: 20),
          _field("Date:", _dateCtrl, width: 100),
          const SizedBox(width: 20),
          _field("Done By:", _doneByCtrl, width: 120),
          const Spacer(),
          _field("Reason:", _reasonCtrl, width: 250),
        ],
      ),
    );
  }

  Widget _field(String label, TextEditingController ctrl, {double? width}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
        const SizedBox(width: 8),
        SizedBox(
          width: width,
          height: 28,
          child: TextField(
            controller: ctrl,
            style: DeletedEntryStyle.textStyle(
              isDeleted: _isDeleted,
              fontSize: 12,
              fontWeight: FontWeight.normal,
              color: Colors.black,
            ),
            onChanged: (_) => _markDirty(),
            decoration: const InputDecoration(
              isDense: true,
              contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              border: OutlineInputBorder(),
              fillColor: Colors.white,
              filled: true,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTable() {
    final filteredIndices = <int>[];
    for (int i = 0; i < _rows.length; i++) {
      bool match = true;
      _columnFilters.forEach((colIdx, filter) {
        if (filter.isEmpty) return;
        String val = "";
        final row = _rows[i];
        switch (colIdx) {
          case 0: val = row.nameCtrl.text; break;
          case 1: val = cleanBatch(row.product?.batch ?? ""); break;
          case 5: val = row.product?.supplier ?? ""; break;
        }
        if (!val.toLowerCase().contains(filter.toLowerCase())) {
          match = false;
        }
      });
      if (match) filteredIndices.add(i);
    }

    return Container(
      margin: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Colors.grey.shade400)),
      child: Column(
        children: [
          _buildTableHeader(),
          _buildFilterRow(),
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              itemExtent: 30.0,
              itemCount: filteredIndices.length,
              itemBuilder: (ctx, i) => RepaintBoundary(child: _buildTableRow(filteredIndices[i])),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterRow() {
    return Container(
      height: 25,
      decoration: BoxDecoration(color: Colors.white, border: Border(bottom: BorderSide(color: Colors.grey.shade300))),
      child: Row(
        children: [
          const SizedBox(width: 40), // Slno
          _filterCell(0, flex: 4), // Name
          _filterCell(1, flex: 1.5), // Batch
          const _EmptyFilterCell(flex: 1), // Expiry
          const _EmptyFilterCell(flex: 0.8), // Packing
          const _EmptyFilterCell(flex: 0.8), // Qty
          _filterCell(5, flex: 2), // Supplier
          const _EmptyFilterCell(flex: 1), // L.Cost
          const _EmptyFilterCell(flex: 1), // Total
          const SizedBox(width: 30),
        ],
      ),
    );
  }

  Widget _filterCell(int colIdx, {double? width, double? flex}) {
    Widget child = Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(border: Border(right: BorderSide(color: Colors.grey.shade300))),
      child: Row(
        children: [
          const Icon(Icons.filter_alt, size: 10, color: Colors.grey),
          Expanded(
            child: TextField(
              style: const TextStyle(fontSize: 10),
              decoration: const InputDecoration(isDense: true, border: InputBorder.none, contentPadding: EdgeInsets.zero, hintText: "Filter...", hintStyle: TextStyle(fontSize: 10, color: Colors.grey)),
              onChanged: (v) { setState(() { _columnFilters[colIdx] = v; }); },
            ),
          ),
        ],
      ),
    );
    if (flex != null) return Expanded(flex: (flex * 10).toInt(), child: child);
    return child;
  }

  Widget _buildTableHeader() {
    return Container(
      height: 30,
      decoration: BoxDecoration(color: Colors.grey.shade200, border: Border(bottom: BorderSide(color: Colors.grey.shade400))),
      child: const Row(
        children: [
          _TableCell("Slno", width: 40, isHeader: true),
          _TableCell("Name", flex: 4, isHeader: true),
          _TableCell("Batch", flex: 1.5, isHeader: true),
          _TableCell("Expiry", flex: 1, isHeader: true),
          _TableCell("Packing", flex: 0.8, isHeader: true),
          _TableCell("Qty", flex: 0.8, isHeader: true),
          _TableCell("Supplier", flex: 2, isHeader: true),
          _TableCell("L.Cost", flex: 1, isHeader: true),
          _TableCell("Total", flex: 1, isHeader: true),
          SizedBox(width: 30),
        ],
      ),
    );
  }

  double _getExpiryMonths(String expStr) {
    if (expStr.isEmpty) return 999.0;
    final parts = expStr.split('/');
    if (parts.length != 2) return 999.0;
    final m = int.tryParse(parts[0]);
    final y = int.tryParse(parts[1]);
    if (m == null || y == null) return 999.0;
    final fullYear = y < 100 ? 2000 + y : y;
    final now = DateTime.now();
    final expDate = DateTime(fullYear, m, 1);
    final diffMonths = (expDate.year - now.year) * 12 + (expDate.month - now.month);
    return diffMonths.toDouble();
  }

  ({Color bg, Color text})? _evalDamageRuleStyle(PharmacyProvider provider, _StockRow row, String field) {
    final rules = provider.getValidationRules("DAMAGE");
    if (rules.isEmpty) return null;

    final p = row.product;
    if (p == null) return null;

    for (var rule in rules) {
      if (!rule.enabled) continue;

      bool appliesToCol = false;
      if (rule.fieldA == "Expiry (Months)" && field == "expiry") appliesToCol = true;
      if (rule.fieldA == "Qty" && field == "qty") appliesToCol = true;
      if (rule.fieldA == "Pack Size" && field == "pack") appliesToCol = true;

      if (!appliesToCol) continue;

      double valA = 0.0;
      switch (rule.fieldA) {
        case "Expiry (Months)":
          valA = _getExpiryMonths(row.expiryCtrl.text.isNotEmpty ? row.expiryCtrl.text : p.expiry);
          break;
        case "Qty":
          valA = double.tryParse(row.qtyCtrl.text) ?? 0.0;
          break;
        case "Pack Size":
          valA = p.packSize.toDouble();
          break;
        default:
          valA = 0.0;
      }

      if (valA <= 0 && rule.fieldA != "Expiry (Months)") continue;

      double valB = double.tryParse(rule.fieldB) ?? 0.0;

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

  Widget _buildTableRow(int index) {
    final row = _rows[index];
    final p = row.product;
    final provider = Provider.of<PharmacyProvider>(context, listen: false);

    final expStyle = _evalDamageRuleStyle(provider, row, "expiry");
    final qtyStyle = _evalDamageRuleStyle(provider, row, "qty");
    final packStyle = _evalDamageRuleStyle(provider, row, "pack");

    final rowWidget = Container(
      height: 30,
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: Colors.grey.shade200))),
      child: Row(
        children: [
          _TableCell("${index + 1}", width: 40, isDeleted: _isDeleted),
          Expanded(
            flex: 40,
            child: Container(
              decoration: BoxDecoration(border: Border(right: BorderSide(color: Colors.grey.shade300))),
              child: _ProductSearchCell(
                controller: row.nameCtrl,
                focusNode: row.nameFocus,
                onSelected: (prod) {
                  _markDirty();
                  setState(() {
                    row.product = prod;
                    row.nameCtrl.text = prod.name;
                    row.expiryCtrl.text = prod.expiry;
                    row.qtyFocus.requestFocus();
                  });
                },
              ),
            ),
          ),
          _TableCell(cleanBatch(p?.batch ?? ""), flex: 1.5, isDeleted: _isDeleted),
          Expanded(
            flex: 10,
            child: Container(
              decoration: BoxDecoration(color: expStyle?.bg, border: Border(right: BorderSide(color: Colors.grey.shade300))),
              child: ErpGridTextField(
                controller: row.expiryCtrl,
                focusNode: row.expiryFocus,
                textAlign: TextAlign.center,
                style: DeletedEntryStyle.textStyle(
                  isDeleted: _isDeleted,
                  fontSize: 12,
                  fontWeight: FontWeight.normal,
                  color: expStyle?.text ?? Colors.black,
                ),
                decoration: const InputDecoration(isDense: true, border: InputBorder.none, contentPadding: EdgeInsets.symmetric(vertical: 8)),
                inputFormatters: [ExpiryFormatter()],
                onNavigatePrevious: () => row.nameFocus.requestFocus(),
                onNavigateNext: () => row.qtyFocus.requestFocus(),
                onChanged: (v) {
                   _markDirty(); // <--- ADD THIS LINE
                   if (row.product != null) row.product!.expiry = v;
                },
                onSubmitted: (_) => row.qtyFocus.requestFocus(),
              ),
            ),
          ),
          _TableCell(p?.packSize.toString() ?? "", flex: 0.8, bg: packStyle?.bg, textColor: packStyle?.text, isDeleted: _isDeleted),
          Expanded(
            flex: 8,
            child: Container(
              decoration: BoxDecoration(color: qtyStyle?.bg, border: Border(right: BorderSide(color: Colors.grey.shade300))),
              child: ErpGridTextField(
                controller: row.qtyCtrl,
                focusNode: row.qtyFocus,
                keyboardType: TextInputType.number,
                textAlign: TextAlign.center,
                style: DeletedEntryStyle.textStyle(
                  isDeleted: _isDeleted,
                  fontSize: 12,
                  fontWeight: FontWeight.normal,
                  color: qtyStyle?.text ?? Colors.black,
                ),
                decoration: const InputDecoration(isDense: true, border: InputBorder.none, contentPadding: EdgeInsets.symmetric(vertical: 8)),
                onNavigatePrevious: () => row.expiryFocus.requestFocus(),
                onNavigateNext: () {
                  if (index < _rows.length - 1) {
                    _rows[index + 1].nameFocus.requestFocus();
                  } else {
                    _addNewRow();
                  }
                },
                onChanged: (_) {
                  _markDirty(); // <--- ADD THIS LINE
                  setState((){});
                },
                onSubmitted: (v) {
                  if (index == _rows.length - 1) {
                    _addNewRow();
                  } else {
                    _rows.last.nameFocus.requestFocus();
                  }
                },
              ),
            ),
          ),
          _TableCell(p?.supplier ?? "", flex: 2, isDeleted: _isDeleted),
          _TableCell(_getLooseUnitCost(p).toStringAsFixed(2), flex: 1, textAlign: TextAlign.right, isDeleted: _isDeleted),
          _TableCell(_calculateTotal(row).toStringAsFixed(2), flex: 1, textAlign: TextAlign.right, isDeleted: _isDeleted),
          SizedBox(
            width: 30,
            child: IconButton(
              icon: const Icon(Icons.close, color: Colors.red, size: 16),
              padding: EdgeInsets.zero,
              onPressed: () => _deleteRow(index),
            ),
          ),
        ],
      ),
    );
    return DeletedEntryStyle.strikethroughRow(
      isDeleted: _isDeleted && p != null,
      child: rowWidget,
    );
  }

  int _getLooseUnitCostPaise(Product? p) {
    if (p == null) return 0;
    int pSize = p.packSize > 0 ? p.packSize : 1;
    double baseRate = p.landingCost > 0
        ? p.landingCost
        : (p.purchaseRate > 0 ? p.purchaseRate : p.mrp);
    int baseRatePaise = TaxCalculator.toPaise(baseRate);
    // Explicit half-up rounding eliminates decimal paise truncation
    return (baseRatePaise / pSize).round();
  }

  double _getLooseUnitCost(Product? p) {
    return _getLooseUnitCostPaise(p) / 100.0;
  }

  int _calculateTotalPaise(_StockRow row) {
    if (row.product == null) return 0;
    int qty = (int.tryParse(row.qtyCtrl.text.trim()) ?? 0).abs();
    return _getLooseUnitCostPaise(row.product) * qty;
  }

  double _calculateTotal(_StockRow row) {
    return _calculateTotalPaise(row) / 100.0;
  }

  Widget _buildFooter() {
    double totalQty = 0;
    int grandTotalPaise = 0;
    for (var row in _rows) {
      int qty = (int.tryParse(row.qtyCtrl.text.trim()) ?? 0).abs();
      totalQty += qty;
      grandTotalPaise += _calculateTotalPaise(row);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      color: _isDeleted ? DeletedEntryStyle.glowBg : Colors.white,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          _footerStat("Total Qty", totalQty.toStringAsFixed(0)),
          const SizedBox(width: 40),
          _footerStat("Grand Total", TaxCalculator.toRupeesString(grandTotalPaise), isAmount: true),
        ],
      ),
    );
  }

  Widget _footerStat(String label, String val, {bool isAmount = false}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(label, style: const TextStyle(fontSize: 10, color: Colors.grey, fontWeight: FontWeight.bold)),
        Text(
          isAmount ? "₹ $val" : val,
          style: DeletedEntryStyle.textStyle(
            isDeleted: _isDeleted,
            fontSize: 16,
            fontWeight: FontWeight.w900,
            color: isAmount ? Colors.blue.shade900 : Colors.black87,
          ),
        ),
      ],
    );
  }
}

class _EmptyFilterCell extends StatelessWidget {
  final double? flex;
  const _EmptyFilterCell({this.flex});
  @override Widget build(BuildContext context) {
    Widget child = Container(decoration: BoxDecoration(border: Border(right: BorderSide(color: Colors.grey.shade300))));
    return flex != null ? Expanded(flex: (flex! * 10).toInt(), child: child) : child;
  }
}

class _TableCell extends StatelessWidget {
  final String text; final double? width; final double? flex; final bool isHeader; final TextAlign textAlign; final Color? bg; final Color? textColor; final bool isDeleted;
  const _TableCell(this.text, {this.width, this.flex, this.isHeader = false, this.textAlign = TextAlign.left, this.bg, this.textColor, this.isDeleted = false});
  @override Widget build(BuildContext context) {
    final c = AppColors.of(context);
    Widget child = Container(
      width: width, padding: const EdgeInsets.symmetric(horizontal: 4), alignment: textAlign == TextAlign.left ? Alignment.centerLeft : Alignment.centerRight,
      decoration: BoxDecoration(color: bg, border: Border(right: BorderSide(color: c.border))),
      child: Text(
        text,
        style: isHeader
            ? TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: textColor ?? c.primaryText)
            : DeletedEntryStyle.textStyle(
                isDeleted: isDeleted,
                fontSize: 12,
                fontWeight: FontWeight.normal,
                color: textColor ?? c.secondaryText,
              ),
        overflow: TextOverflow.ellipsis,
      ),
    );
    return flex != null ? Expanded(flex: (flex! * 10).toInt(), child: child) : child;
  }
}

class _ProductSearchCell extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final Function(Product) onSelected;
  const _ProductSearchCell({required this.controller, required this.focusNode, required this.onSelected});
  @override State<_ProductSearchCell> createState() => _ProductSearchCellState();
}

class _ProductSearchCellState extends State<_ProductSearchCell> {
  OverlayEntry? _overlayEntry;
  final LayerLink _layerLink = LayerLink();
  List<Product> _results = [];
  int _selectedIndex = 0;
  final SearchDebouncer _debouncer = SearchDebouncer(milliseconds: 120);

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocusChange);
  }

  // CODE MASTER FIX: Kills the ghost touch overlay when the screen is closed!
  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChange);
    _debouncer.dispose();
    _hideOverlay();
    super.dispose();
  }

  void _onFocusChange() {
    if (widget.focusNode.hasFocus) {
      if (widget.controller.text.isNotEmpty) {
        widget.controller.selection = TextSelection(
          baseOffset: 0,
          extentOffset: widget.controller.text.length,
        );
      }
    } else {
      _hideOverlay();
    }
  }

  List<Product> _searchProductsAndBatches(PharmacyProvider provider, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return [];

    final allStockBatches = provider.products;
    final List<Product> batchMatches = [];

    for (final b in allStockBatches) {
      final nameLower = b.name.trim().toLowerCase();
      final aliasLower = b.alias.trim().toLowerCase();
      final batchLower = b.batch.trim().toLowerCase();

      if (nameLower.contains(q) ||
          (aliasLower.isNotEmpty && aliasLower.contains(q)) ||
          (batchLower.isNotEmpty && batchLower.contains(q))) {
        batchMatches.add(b);
      }
    }

    if (batchMatches.isNotEmpty) {
      batchMatches.sort((a, b) {
        final aStart = a.name.trim().toLowerCase().startsWith(q);
        final bStart = b.name.trim().toLowerCase().startsWith(q);
        if (aStart != bStart) return aStart ? -1 : 1;

        final aStockPos = a.stock > 0;
        final bStockPos = b.stock > 0;
        if (aStockPos != bStockPos) return aStockPos ? -1 : 1;

        return b.stock.compareTo(a.stock);
      });
      return batchMatches.take(20).toList();
    }

    final masterMatches = provider.searchProducts(q, includeGenerics: false);
    final List<Product> resolvedMatches = [];

    for (final master in masterMatches) {
      final fefoBatch = provider.getAutoFefoBatch(master.name);
      if (fefoBatch != null) {
        resolvedMatches.add(fefoBatch);
      } else {
        final anyBatch = provider.products.where((p) => p.id == master.id).firstOrNull;
        if (anyBatch != null) {
          resolvedMatches.add(anyBatch);
        } else {
          resolvedMatches.add(master);
        }
      }
    }

    return resolvedMatches.take(20).toList();
  }

  void _showOverlay() {
    _overlayEntry = _createOverlayEntry();
    Overlay.of(context).insert(_overlayEntry!);
  }

  void _hideOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
    _selectedIndex = 0;
  }

  OverlayEntry _createOverlayEntry() {
    if (!mounted) return OverlayEntry(builder: (_) => const SizedBox.shrink());
    final renderObj = context.findRenderObject();
    if (renderObj == null || !renderObj.attached || renderObj is! RenderBox || !renderObj.hasSize) {
      return OverlayEntry(builder: (_) => const SizedBox.shrink());
    }
    RenderBox renderBox = renderObj;
    var size = renderBox.size;
    return OverlayEntry(
      builder: (context) => StatefulBuilder(
        builder: (context, setPopupState) => Positioned(
          width: 500,
          child: CompositedTransformFollower(
            link: _layerLink, showWhenUnlinked: false, offset: Offset(0, size.height),
            // ---> THE FIX: TapRegion kills the overlay if you click outside! <---
              child: Listener(
                behavior: HitTestBehavior.opaque,
                child: Material(
                  elevation: 8,
                  child: Container(
                    constraints: const BoxConstraints(maxHeight: 300),
                    decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade300), color: Colors.white),
                    child: _results.isEmpty
                        ? const Padding(padding: EdgeInsets.all(8), child: Text("No results found"))
                        : ListView.builder(
                      shrinkWrap: true, padding: EdgeInsets.zero, itemCount: _results.length,
                      itemBuilder: (ctx, i) {
                        final p = _results[i];
                        final isSelected = i == _selectedIndex;
                        return InkWell(
                          onTap: () { widget.onSelected(p); _hideOverlay(); },
                          child: Container(
                            color: isSelected ? Colors.blue.shade50 : Colors.transparent,
                            child: ListTile(
                              dense: true,
                              title: Text(p.name, style: TextStyle(fontWeight: isSelected ? FontWeight.bold : FontWeight.normal, fontSize: 12)),
                              subtitle: Text("Batch: ${cleanBatch(p.batch)} | Exp: ${p.expiry} | Stock: ${p.stock}", style: const TextStyle(fontSize: 10)),
                              trailing: Text("₹${p.purchaseRate}", style: const TextStyle(fontWeight: FontWeight.bold)),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      link: _layerLink,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Focus(
          onKeyEvent: (node, event) {
            if (event is KeyDownEvent || event is KeyRepeatEvent) {
              if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                if (_overlayEntry == null) {
                  final provider = Provider.of<PharmacyProvider>(context, listen: false);
                  final matches = _searchProductsAndBatches(provider, widget.controller.text);
                  if (matches.isNotEmpty) {
                    setState(() {
                      _results = matches;
                      _selectedIndex = 0;
                      _showOverlay();
                    });
                  }
                  return KeyEventResult.handled;
                } else if (_results.isNotEmpty) {
                  setState(() {
                    _selectedIndex = (_selectedIndex + 1).clamp(0, _results.length - 1);
                    _overlayEntry?.markNeedsBuild();
                  });
                  return KeyEventResult.handled;
                }
              } else if (event.logicalKey == LogicalKeyboardKey.arrowUp && _overlayEntry != null) {
                if (_results.isNotEmpty) {
                  setState(() {
                    _selectedIndex = (_selectedIndex - 1).clamp(0, _results.length - 1);
                    _overlayEntry?.markNeedsBuild();
                  });
                }
                return KeyEventResult.handled;
              } else if ((event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter) && _overlayEntry != null) {
                if (_results.isNotEmpty) {
                  widget.onSelected(_results[_selectedIndex]);
                  _hideOverlay();
                  return KeyEventResult.handled;
                }
              }
            }
            return KeyEventResult.ignored;
          },
          child: TextField(
            controller: widget.controller,
            focusNode: widget.focusNode,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            decoration: const InputDecoration(
              isDense: true,
              border: InputBorder.none,
              contentPadding: EdgeInsets.zero,
            ),
            onTap: () {
              _hideOverlay();
            },
            onChanged: (v) {
              if (v.isEmpty) {
                setState(() {
                  _results = [];
                  _hideOverlay();
                });
                return;
              }
              _debouncer.run(() {
                if (!mounted || !widget.focusNode.hasFocus) {
                  _hideOverlay();
                  return;
                }
                final provider = Provider.of<PharmacyProvider>(context, listen: false);
                final matches = _searchProductsAndBatches(provider, v);
                setState(() {
                  _results = matches;
                  _selectedIndex = 0;
                  if (matches.isEmpty) {
                    _hideOverlay();
                  } else if (_overlayEntry == null) {
                    _showOverlay();
                  } else {
                    _overlayEntry?.markNeedsBuild();
                  }
                });
              });
            },
            onSubmitted: (v) {
              if (_overlayEntry != null && _results.isNotEmpty) {
                widget.onSelected(_results[_selectedIndex]);
                _hideOverlay();
              } else if (_results.isNotEmpty) {
                widget.onSelected(_results[0]);
              }
            },
          ),
        ),
      ),
    );
  }
}