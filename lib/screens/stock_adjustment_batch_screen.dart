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
import '../widgets/deleted_entry_style.dart';
import '../utils/app_formatters.dart';
import '../utils/search_debouncer.dart';
import '../utils/theme_constants.dart';
import '../utils/report_pdf_generator.dart';
import '../utils/printer_service.dart';
import '../utils/unsaved_handler.dart';
import '../widgets/app_strict_autocomplete.dart';
import '../widgets/erp_grid_text_field.dart';

class StockAdjustmentBatchScreen extends StatefulWidget {
  final String? initialEntryNo;
  const StockAdjustmentBatchScreen({super.key, this.initialEntryNo});

  @override
  State<StockAdjustmentBatchScreen> createState() => _StockAdjustmentBatchScreenState();
}

class _StockAdjustmentBatchScreenState extends State<StockAdjustmentBatchScreen> with AutomaticKeepAliveClientMixin implements UnsavedHandler {
  double _getGrandTotal() {
    double total = 0.0;
    for (var row in _rows) {
      if (row.selectedBatch != null && row.physicalCtrl.text.isNotEmpty) {
        int physicalQty = int.tryParse(row.physicalCtrl.text) ?? row.selectedBatch!.stock;
        int systemStock = row.selectedBatch!.stock;
        if (_isExistingEntry && !_loadedFromDeleted) systemStock -= row.savedVariance;
        int variance = physicalQty - systemStock;
        if (variance != 0) {
          int pSize = row.selectedBatch!.packSize > 0 ? row.selectedBatch!.packSize : 1;
          double unitCost = row.selectedBatch!.landingCost / pSize;
          // Net valuation difference must reflect signed financial impact (+ for surplus, - for shrinkage)
          total += (variance * unitCost);
        }
      }
    }
    return total;
  }

  bool _hasMeaningfulEdits() {
    if (!_isExistingEntry) return false;
    if (_originalLoadedAdj == null) return _isDirty;

    if (_reasonCtrl.text.trim().toUpperCase() != _originalLoadedAdj!.reason.trim().toUpperCase()) return true;
    if (_doneByCtrl.text.trim().toUpperCase() != _originalLoadedAdj!.doneBy.trim().toUpperCase()) return true;

    final origItems = _originalLoadedAdj!.items;
    final currentValidRows = _rows.where((r) => r.selectedBatch != null && r.physicalCtrl.text.trim().isNotEmpty).toList();

    if (currentValidRows.length != origItems.length) return true;

    for (int i = 0; i < origItems.length; i++) {
      final orig = origItems[i];
      final currRow = currentValidRows[i];
      final currProduct = currRow.selectedBatch!;
      final currPhysical = int.tryParse(currRow.physicalCtrl.text.trim()) ?? currProduct.stock;

      if (currProduct.id != orig.product.id) return true;
      if (currProduct.batch.trim().toUpperCase() != orig.product.batch.trim().toUpperCase()) return true;
      if (currPhysical != orig.qty) return true;
    }

    return false;
  }

  @override
  bool hasUnsavedChanges() {
    if (_getGrandTotal() <= 0) return false;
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
  @override
  bool get wantKeepAlive => true;

  final TextEditingController _entryNoCtrl = TextEditingController();
  final TextEditingController _dateCtrl = TextEditingController();
  final TextEditingController _doneByCtrl = TextEditingController(text: "ADMIN");
  final FocusNode _doneByFocus = FocusNode();
  final TextEditingController _reasonCtrl = TextEditingController(text: "PHYSICAL STOCK VERIFICATION");
  final FocusNode _reasonFocus = FocusNode();

  final FocusNode _globalFocus = FocusNode();
  final ScrollController _scrollController = ScrollController();

  final List<_AdjustmentRow> _rows = [];

  bool _isExistingEntry = false;
  bool _isDeleted = false;
  bool _loadedFromDeleted = false;
  bool _isLoading = false;
  bool _isDirty = false;
  String _entryTerminalId = "";
  String _loadedEntryUpdatedAt = "";
  StockAdjustment? _originalLoadedAdj;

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
      if (row.selectedBatch != null) {
        if (row.physicalCtrl.text.trim().isNotEmpty) {
          return true;
        }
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
          "You have made changes to this saved adjustment.\nIf you leave now, your edits will be lost.\n\nDo you want to discard your changes?",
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
    UnsavedChangesRegistry.register("STOCK ADJUSTMENT", this);
    ServerConfigService.instance.addListener(_onConfigChanged);
    _dateCtrl.text = DateFormat('dd/MM/yyyy').format(DateTime.now());

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.initialEntryNo != null && widget.initialEntryNo!.trim().isNotEmpty) {
        _loadAdjustmentData(widget.initialEntryNo!.trim());
      } else {
        _resetPage();
      }
    });
  }

  void _onConfigChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ServerConfigService.instance.removeListener(_onConfigChanged);
    UnsavedChangesRegistry.unregister("STOCK ADJUSTMENT");
    _entryNoCtrl.dispose();
    _dateCtrl.dispose();
    _doneByCtrl.dispose();
    _doneByFocus.dispose();
    _reasonCtrl.dispose();
    _reasonFocus.dispose();
    _globalFocus.dispose();
    for (var row in _rows) {
      row.dispose();
    }
    _scrollController.dispose();
    super.dispose();
  }

  void _resetPage() async {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    // ---> THE FIX: Protect against losing unsaved edits <---
    if (_isExistingEntry && _isDirty) {
      bool? discard = await _promptDiscardChanges();
      if (discard != true) return; // User chose to stay
    }
    final nextNo = await p.getNextAdjustmentNo();
    
    if (mounted) {
      setState(() {
        _isExistingEntry = false;
        _isDeleted = false;
        _loadedFromDeleted = false;
        _isDirty = false;
        _entryTerminalId = "";
        _loadedEntryUpdatedAt = "";
        _originalLoadedAdj = null;
        _entryNoCtrl.text = formatSaleDisplayNo(nextNo);
        _dateCtrl.text = DateFormat('dd/MM/yyyy').format(DateTime.now());
        _doneByCtrl.text = "ADMIN";
        _reasonCtrl.text = "PHYSICAL STOCK VERIFICATION";
        for (var row in _rows) {
          row.dispose();
        }
        _rows.clear();
        _addNewRow();
      });
    }
  }

  void _addNewRow() {
    setState(() {
      final row = _AdjustmentRow();
      _rows.add(row);
      Future.delayed(const Duration(milliseconds: 50), () {
        if (mounted) _moveFocus(_rows.length - 1, 0);
      });
    });
  }

  void _moveFocus(int rowIdx, int colIdx) {
    if (rowIdx < 0 || rowIdx >= _rows.length) return;
    final row = _rows[rowIdx];
    if (colIdx == 0) {
      row.productFocus.requestFocus();
    } else if (colIdx == 1) {
      row.batchFocus.requestFocus();
    } else if (colIdx == 2) {
      row.physicalFocus.requestFocus();
    }
  }

  void _navigateEntry(String dir, {String? searchNo}) async {
    final p = Provider.of<PharmacyProvider>(context, listen: false);
    // ---> THE FIX: Protect against losing unsaved edits <---
    if (_isExistingEntry && _isDirty) {
      bool? discard = await _promptDiscardChanges();
      if (discard != true) return; // User chose to stay
    }

    if (!_isExistingEntry) {
      PureCloudService.invalidateNavCache();
      p.invalidateNavCache('stock_adjustments');
    }

    setState(() => _isLoading = true);

    try {
      String targetNo = searchNo ?? _entryNoCtrl.text;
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
          _resetPage();
          String cleanNo = data['entry_no'].toString();
          _entryNoCtrl.text = formatSaleDisplayNo(cleanNo);
          setState(() {});
        } else {
          _loadAdjustmentData(data['entry_no'].toString(), data: data);
        }
      } else {
        if (dir == 'next') {
          _showDialog("Navigation Limit", "MAX ENTRY LIMIT REACHED");
        } else if (dir == 'prev') {
          _showDialog("Navigation Limit", "FIRST RECORD REACHED (Entry #1)");
        } else if (dir == 'find') {
          _showDialog("Not Found", "Entry $targetNo not found.");
          _entryNoCtrl.text = _isExistingEntry ? _entryNoCtrl.text : formatSaleDisplayNo(await p.getNextAdjustmentNo());
        }
      }
    } catch (e) {
      debugPrint("Navigation Error: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _loadAdjustmentData(String entryNo, {Map<String, dynamic>? data}) async {
    final provider = Provider.of<PharmacyProvider>(context, listen: false);
    setState(() => _isLoading = true);

    try {
      final dbData = data ??
          await PureCloudService.instance.findDocument(
            'stock_adjustments',
            entryNo,
            fy: provider.selectedFinancialYear,
            includeDeleted: true,
          ) ??
          await provider.navigateInvoice(entryNo, 'find', isAdjustment: true);

      final String actualNo = dbData != null
          ? (dbData['entry_no']?.toString() ?? entryNo)
          : entryNo;

      final adj = provider.adjustments.cast<StockAdjustment?>().firstWhere(
        (a) => a?.entryNo == actualNo || a?.entryNo == entryNo,
        orElse: () => null,
      );

      final List<StockAdjustmentItem> resolvedItems = (adj != null && adj.items.isNotEmpty)
          ? adj.items
          : await PharmacyConvergenceHelper.loadStockAdjustmentItemsForDisplay(provider, actualNo);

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
        _loadedFromDeleted = isDel;
        _isDirty = false;
        _entryNoCtrl.text = formatSaleDisplayNo(actualNo);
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

        for (var row in _rows) {
          row.dispose();
        }
        _rows.clear();

        if (resolvedItems.isNotEmpty) {
          for (var item in resolvedItems) {
            final row = _AdjustmentRow();
            row.selectedBatch = item.product;
            row.selectedProduct = item.product;
            row.productCtrl.text = item.product.name;
            row.batchCtrl.text = cleanBatch(item.product.batch);
            row.expiryCtrl.text = item.product.expiry;
            // For deleted entries, stock was reverted on void, so physical = currentStock + savedVariance
            final int displayPhysical = isDel
                ? (item.product.stock + item.qty)
                : item.product.stock;
            row.physicalCtrl.text = displayPhysical.toString();
            row.savedVariance = item.qty;
            _rows.add(row);
          }
        }
        _addNewRow();

        final DateTime parsedDate = DateFormat('dd/MM/yyyy').tryParse(_dateCtrl.text.trim()) ?? DateTime.now();
        _originalLoadedAdj = StockAdjustment(
          entryNo: actualNo,
          date: adj?.date ?? parsedDate,
          doneBy: _doneByCtrl.text.trim(),
          reason: _reasonCtrl.text.trim(),
          items: resolvedItems
              .map((item) => StockAdjustmentItem(
                    product: item.product.clone(),
                    qty: item.qty,
                    purchaseRate: item.purchaseRate,
                    total: item.total,
                  ))
              .toList(),
          grandTotal: adj?.grandTotal ?? ((dbData?['grand_total'] as num?)?.toDouble() ?? 0.0),
          isDeleted: isDel,
          terminalId: _entryTerminalId,
          updatedAt: _loadedEntryUpdatedAt,
        );
      });
    } catch (e) {
      _showDialog("Error", "Could not load data: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  bool _isSaving = false;
  bool _isDeleting = false;

  void _saveAdjustments({bool isEdit = false}) async {
    if (_isSaving || _isLoading) return;
    if (!isEdit && _isExistingEntry) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Save (F10) is for NEW entries only. Use Edit to update an existing adjustment.")),
      );
      return;
    }
    if (isEdit && !_isExistingEntry) return;

    if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
    if (!mounted) return;

    _isSaving = true;
    setState(() {});
    FocusScope.of(context).unfocus();

    try {
      DbHelper.setBillingActive(true);
      final provider = Provider.of<PharmacyProvider>(context, listen: false);

      // No PIN needed when editing & restoring a soft-deleted entry
      if (provider.securityToggles['require_pin_stock_adjustments'] == true && !(isEdit && _isDeleted)) {
        _isSaving = false;
        if (mounted) setState(() {});
        bool isUnlocked = await PinUnlockDialog.show(
          context,
          provider,
          title: "Authorization Required",
          message: "Enter Master PIN to save stock adjustments.",
        );
        if (!mounted) return;
        if (!isUnlocked) return;
        _isSaving = true;
        if (mounted) setState(() {});
      }

      if (!mounted) return;

      // One row per batch: two rows for the same batch would each be worked out against the same
      // system stock and then added together, giving a result that matches neither count.
      final seenBatchRows = <String, int>{};
      for (final row in _rows) {
        if (row.selectedBatch == null || row.physicalCtrl.text.trim().isEmpty) continue;
        final key = '${row.selectedBatch!.id.trim()}|${row.selectedBatch!.batch.trim().toLowerCase()}';
        seenBatchRows[key] = (seenBatchRows[key] ?? 0) + 1;
      }
      if (seenBatchRows.values.any((n) => n > 1)) {
        _showDialog("Duplicate Batch", "The same product batch is entered on more than one row. Keep one row per batch with the final counted quantity.");
        return;
      }

      // Stock may have moved (a sale on another counter) since the row was picked. The variance is
      // physical - system stock, so it must be worked out against the stock as it is now.
      final movedRows = <String>[];
      try {
        final dbNow = await DbHelper.instance.database;
        for (final row in _rows) {
          final b = row.selectedBatch;
          if (b == null || row.physicalCtrl.text.trim().isEmpty) continue;
          final live = await dbNow.rawQuery(
            'SELECT IFNULL(SUM(current_stock), 0) AS s FROM stock_batches WHERE product_id = ? AND LOWER(TRIM(batch_number)) = ?',
            [b.id.trim(), b.batch.trim().toLowerCase()],
          );
          final liveStock = (live.first['s'] as num?)?.toInt() ?? b.stock;
          if (liveStock != b.stock) {
            movedRows.add("${b.name} (${b.batch}): was ${b.stock}, now $liveStock");
            b.stock = liveStock;
          }
        }
      } catch (e) {
        debugPrint('Stock adjustment: live stock check skipped: $e');
      }
      if (!mounted) return;
      if (movedRows.isNotEmpty) {
        _showDialog("Stock Changed", "Stock changed on another counter while you were counting:\n\n${movedRows.join('\n')}\n\nThe system stock has been refreshed. Check your counted quantities and press Save again.");
        return;
      }

      List<StockAdjustmentItem> adjustmentItems = [];

      for (var row in _rows) {
        if (row.selectedBatch != null && row.physicalCtrl.text.isNotEmpty) {
          String exp = row.expiryCtrl.text.trim();
          if (exp.isNotEmpty && exp != "--/--") {
            final parts = exp.split(RegExp(r'[-/]'));
            if (parts.length == 2) {
              int? month = int.tryParse(parts[0]);
              int? year = int.tryParse(parts[1]);
              if (month == null || month < 1 || month > 12 || year == null) {
                _showDialog("Invalid Expiry", "Invalid expiry month ($exp) for '${row.selectedBatch!.name}'. Must be between 01 and 12.");
                row.expiryFocus.requestFocus();
                return;
              }
            } else {
              _showDialog("Invalid Expiry", "Expiry must follow MM/YY format for '${row.selectedBatch!.name}'.");
              row.expiryFocus.requestFocus();
              return;
            }
          }

          int physicalQty = int.tryParse(row.physicalCtrl.text) ?? row.selectedBatch!.stock;
          int systemStock = row.selectedBatch!.stock;
          if (isEdit && !_loadedFromDeleted) {
            systemStock -= row.savedVariance;
          }

          int variance = physicalQty - systemStock;

          if (variance != 0) {
            int pSize = row.selectedBatch!.packSize > 0 ? row.selectedBatch!.packSize : 1;
            double unitCost = row.selectedBatch!.landingCost / pSize;

            adjustmentItems.add(StockAdjustmentItem(
              product: row.selectedBatch!,
              qty: variance,
              purchaseRate: row.selectedBatch!.landingCost,
              total: variance * unitCost,
            ));
          }
        }
      }

      if (adjustmentItems.isEmpty) {
        _showDialog("Empty", "No variance detected. Physical stock matches system stock exactly.");
        return;
      }

      bool hasError = false;
      for (var row in _rows) {
        row.hasProductError = false;
        row.hasBatchError = false;
        row.hasPhysicalError = false;

        if (row.productCtrl.text.isNotEmpty) {
          if (row.selectedBatch == null || row.batchCtrl.text.isEmpty) {
            row.hasBatchError = true;
            hasError = true;
          }
          if (row.physicalCtrl.text.isEmpty) {
            row.hasPhysicalError = true;
            hasError = true;
          }
        }
      }

      if (hasError) {
        setState(() {});
        _showDialog("Validation Error", "Please fill in the missing fields highlighted in red.");
        return;
      }

      if (!mounted) return;

      if (isEdit) {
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
                  _isDeleted ? "Restore & Update Adjustment" : "Update Stock Adjustment",
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                ),
              ],
            ),
            content: Text(
              _isDeleted
                  ? "This adjustment is currently DELETED.\nSaving edits will RESTORE Adjustment #${_entryNoCtrl.text} and apply the updated stock variances.\n\nNo Master PIN is required. Continue?"
                  : "Are you sure you want to update Adjustment #${_entryNoCtrl.text}?\nAll modifications will be saved to your stock.",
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
                  _isDeleted ? "Restore & Save" : "Update Adjustment",
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        );
        if (!mounted) return;
        if (confirmed != true) return;
      }

      String targetEntryNo = isEdit ? _entryNoCtrl.text : "";
      if (!isEdit) {
        String requested = cleanEntryNo(_entryNoCtrl.text);
        try {
          // The server assigns the final number atomically at save time (no client pre-allocation).
          final bool taken = await provider.isEntryTaken('stock_adjustments', requested);
          if (taken || requested.isEmpty || requested == "AUTO") {
            requested = await provider.resolveGuaranteedNextEntryNo('stock_adjustments', requested.isNotEmpty ? requested : "1", checkCloud: false);
          }
        } catch (_) {}

        targetEntryNo = requested;
        _entryNoCtrl.text = formatSaleDisplayNo(requested);
      }

      if (!mounted) return;
      setState(() => _isLoading = true);
      final adj = StockAdjustment(
        entryNo: targetEntryNo,
        date: DateFormat('dd/MM/yyyy').tryParse(_dateCtrl.text.trim()) ?? DateTime.now(),
        doneBy: _doneByCtrl.text.trim().isEmpty ? "ADMIN" : _doneByCtrl.text.trim(),
        reason: _reasonCtrl.text.trim().isEmpty ? "PHYSICAL STOCK VERIFICATION" : _reasonCtrl.text.trim(),
        items: adjustmentItems,
        grandTotal: adjustmentItems.fold(0.0, (sum, item) => sum + item.total),
        financialYear: provider.selectedFinancialYear,
      );

      final res = await PharmacyConvergenceHelper.saveOrEditStockAdjustment(
        context,
        provider,
        adj,
        isEditMode: isEdit,
        expectedUpdatedAt: _loadedEntryUpdatedAt,
        editReason: _isDeleted ? 'Restored & Edited from Stock Adjustment' : 'Edited from Stock Adjustment',
      );
      final assignedNo = res['entry_no']?.toString() ?? targetEntryNo;
      final restored = res['restored_from_deleted'] == true;

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          backgroundColor: Colors.green,
          content: Text(restored
              ? "Deleted Adjustment #$assignedNo Restored & Updated!"
              : (isEdit ? "Adjustment #$assignedNo Updated!" : "Adjustment #$assignedNo Saved!")),
        ));
        _isDirty = false;
        _resetPage();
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

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      backgroundColor: AppColors.of(context).background,
      body: Focus(
        focusNode: _globalFocus,
        autofocus: true,
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent || event is KeyRepeatEvent) {
            if (event.logicalKey == LogicalKeyboardKey.f10) {
              if (_isExistingEntry) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text("Save shortcut (F10) is for NEW entries only. Use Edit to update.")),
                );
              } else {
                _saveAdjustments(isEdit: false);
              }
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.f2) {
              _resetPage();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.f3) {
              _showFindDialog();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.f12) {
              if (!_isDeleted) _printAdjustmentReport();
              return KeyEventResult.handled;
            }
          }
          return KeyEventResult.ignored;
        },
        child: Stack(
          children: [
            Column(
              children: [
                _buildToolbar(),
                _buildHeaderFields(),
                Expanded(child: _buildBatchGrid()),
                _buildFooterShortcuts(),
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
          decoration: BoxDecoration(color: Colors.white, border: Border(bottom: BorderSide(color: Colors.grey.shade300))),
          child: Row(
            children: [
              const Text("PHYSICAL STOCK ADJUSTMENT", style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16, color: Colors.black87)),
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
              _actionBtn(Icons.add_circle, "New (F2)", Colors.blue, onTap: _resetPage),
              _actionBtn(
                Icons.check_circle,
                "Save (F10)",
                canSave ? Colors.green : Colors.grey.shade400,
                textColor: canSave ? Colors.black87 : Colors.grey.shade400,
                onTap: () async {
                  if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
                  if (canSave) {
                    _saveAdjustments(isEdit: false);
                  } else if (_isExistingEntry && mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text("Save is for NEW entries only. Use Edit to update an existing adjustment.")),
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
                    _saveAdjustments(isEdit: true);
                  } else if (mounted) {
                    _showDialog("Locked", "This is a new entry. Click 'Save' instead.");
                  }
                },
              ),
              _actionBtn(
                Icons.delete,
                "Delete",
                canDelete ? Colors.red : Colors.grey.shade400,
                textColor: canDelete ? Colors.black87 : Colors.grey.shade400,
                onTap: () async {
                  if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
                  if (canDelete) {
                    _confirmDeleteCurrentEntry();
                  } else if (mounted) {
                    if (_isDeleted) {
                      _showDialog("Read Only", "This entry is already deleted.");
                    } else {
                      _showDialog("Delete", "No saved entry loaded to delete.");
                    }
                  }
                },
              ),
              _actionBtn(Icons.search_rounded, "Find (F3)", const Color(0xFF3F51B5), onTap: _showFindDialog),
              _actionBtn(
                Icons.print,
                "Print",
                canPrint ? Colors.blueGrey : Colors.grey.shade400,
                textColor: canPrint ? Colors.black87 : Colors.grey.shade400,
                onTap: canPrint ? _printAdjustmentReport : null,
              ),
            ],
          ),
        ),
        if (_isDeleted)
          DeletedEntryStyle.deletedEntryBanner(
            label: 'Stock Adjustment',
            entryNo: _entryNoCtrl.text,
            terminalId: _entryTerminalId,
            onEditRestore: () => _saveAdjustments(isEdit: true),
          ),
      ],
    );
  }

  void _confirmDeleteCurrentEntry() async {
    if (_isDeleting || _isLoading) return;
    _isDeleting = true;

    try {
      final entryNo = _entryNoCtrl.text.trim();
      if (entryNo.isEmpty || !_isExistingEntry || _isDeleted) {
        _showDialog("Delete", "No saved entry loaded to delete.");
        return;
      }

      if (!await PharmacyConvergenceHelper.guardOnlineMutation(context)) return;
      if (!mounted) return;

      final pharmacyProvider = Provider.of<PharmacyProvider>(context, listen: false);
      final entryDate = DateFormat('dd/MM/yyyy').tryParse(_dateCtrl.text.trim()) ?? DateTime.now();
      final hasPerm = await PharmacyConvergenceHelper.verifyDeletePermission(
        context,
        pharmacyProvider,
        entryDate: entryDate,
        fromAnalysisOrReport: false,
        entryLabel: 'Stock Adjustment #$entryNo',
      );
      if (!hasPerm || !mounted) return;

      final confirmed = await AppDialogs.showConfirmDialog(
        context: context,
        title: "Confirm Delete",
        content: "Are you sure you want to soft-delete Stock Adjustment #$entryNo?\nOriginal items and totals remain visible with a deleted badge, and physical stock changes will be reverted.",
        isDangerous: true,
      );

      if (confirmed == true && mounted) {
        setState(() => _isLoading = true);
        DbHelper.setBillingActive(true);
        try {
          final firstProdName = _rows.where((r) => r.selectedBatch != null).firstOrNull?.selectedBatch?.name ?? '';
          await PharmacyConvergenceHelper.voidDocumentOnlineFirst(
            context,
            pharmacyProvider,
            table: 'stock_adjustments',
            entryNo: entryNo,
            expectedUpdatedAt: _loadedEntryUpdatedAt,
            productNameHint: firstProdName,
          );
          if (mounted) {
            _isDirty = false;
            _loadAdjustmentData(entryNo);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text("Stock Adjustment #$entryNo marked as DELETED"), backgroundColor: Colors.red),
            );
          }
        } on BlockingEntriesException catch (blk) {
          if (mounted) {
            await PharmacyConvergenceHelper.showBlockingEntriesDialog(context, blk);
          }
        } catch (e) {
          if (mounted) {
            _showDialog("Delete Error", e.toString());
          }
        } finally {
          DbHelper.setBillingActive(false);
          if (mounted) setState(() => _isLoading = false);
        }
      }
    } finally {
      _isDeleting = false;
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
            Text("Find Stock Adjustment Entry", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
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

  void _printAdjustmentReport() async {
    final validRows = _rows.where((r) => r.selectedBatch != null && r.physicalCtrl.text.trim().isNotEmpty).toList();
    if (validRows.isEmpty) {
      _showDialog("Print", "No items to print in stock adjustment voucher.");
      return;
    }
    final provider = Provider.of<PharmacyProvider>(context, listen: false);
    final company = provider.companyProfile;
    List<List<String>> tableData = [];
    int index = 1;
    for (var r in validRows) {
      final p = r.selectedBatch!;
      int physical = int.tryParse(r.physicalCtrl.text.trim()) ?? p.stock;
      int systemStock = p.stock;
      if (_isExistingEntry && !_loadedFromDeleted) systemStock -= r.savedVariance;
      int variance = physical - systemStock;
      tableData.add([
        "$index",
        p.name,
        p.batch,
        "$systemStock",
        "$physical",
        variance == 0 ? "0" : (variance > 0 ? "+$variance" : "$variance"),
        p.landingCost.toStringAsFixed(2),
      ]);
      index++;
    }

    try {
      final doc = await ReportPdfGenerator.buildReportPdf(
        title: "STOCK ADJUSTMENT VOUCHER #${_entryNoCtrl.text}",
        subtitle: "Date: ${_dateCtrl.text} | Total Items: ${validRows.length}",
        company: company,
        headers: ["#", "Product Name", "Batch", "System Stock", "Physical Stock", "Variance", "Unit Cost"],
        data: tableData,
      );
      if (mounted) {
        PrinterService.showProfessionalPreview(
          context: context,
          doc: doc,
          title: "Stock Adjustment Voucher Preview",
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
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text("Done By:", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              const SizedBox(width: 8),
              SizedBox(
                width: 130,
                height: 28,
                child: AppStrictAutocomplete(
                  controller: _doneByCtrl,
                  focusNode: _doneByFocus,
                  getItems: () => Provider.of<PharmacyProvider>(context, listen: false).doneByNames,
                  defaultOption: "ADMIN",
                  isStrict: false,
                  height: 28,
                  onValueChanged: (val) {
                    _markDirty();
                  },
                ),
              ),
            ],
          ),
          const SizedBox(width: 20),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text("Reason:", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              const SizedBox(width: 8),
              SizedBox(
                width: 220,
                height: 28,
                child: AppStrictAutocomplete(
                  controller: _reasonCtrl,
                  focusNode: _reasonFocus,
                  getItems: () => [
                    "PHYSICAL STOCK VERIFICATION",
                    "EXPIRED STOCK REMOVAL",
                    "DAMAGE / BREAKAGE",
                    "SUPPLIER PACKING CORRECTION",
                    "THEFT / LOSS",
                    "ANNUAL AUDIT RECONCILIATION",
                  ],
                  defaultOption: "PHYSICAL STOCK VERIFICATION",
                  isStrict: false,
                  height: 28,
                  onValueChanged: (val) {
                    _markDirty();
                  },
                ),
              ),
            ],
          ),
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

  Widget _buildBatchGrid() {
    return Container(
      margin: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Colors.grey.shade400)),
      child: Column(
        children: [
          Container(
            height: 35,
            color: const Color(0xFF4A4A4A),
            child: const Row(
              children: [
                _Hdr("SL", width: 40, align: TextAlign.center),
                _Hdr("PRODUCT", flex: 40),
                _Hdr("BATCH NO", flex: 20),
                _Hdr("PACK", flex: 8, align: TextAlign.center),
                _Hdr("EXPIRY", flex: 10, align: TextAlign.center),
                _Hdr("MRP", flex: 10, align: TextAlign.right),
                _Hdr("PRATE", flex: 10, align: TextAlign.right),
                _Hdr("SYSTEM STOCK", flex: 10, align: TextAlign.right),
                _Hdr("PHYSICAL COUNT", flex: 10, align: TextAlign.center),
                _Hdr("VARIANCE", flex: 10, align: TextAlign.right),
                _Hdr("L.COST DIFF", flex: 12, align: TextAlign.right),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              itemExtent: 32.0,
              itemCount: _rows.length,
              itemBuilder: (context, i) => RepaintBoundary(child: _buildRow(i, _rows[i])),
            ),
          ),
          _buildGridFooter(),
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

  ({Color bg, Color text})? _evalStockAdjustmentRuleStyle(PharmacyProvider provider, _AdjustmentRow row, String field) {
    final rules = provider.getValidationRules("STOCK_ADJUSTMENT");
    if (rules.isEmpty) return null;

    final p = row.selectedProduct;
    if (p == null) return null;

    for (var rule in rules) {
      if (!rule.enabled) continue;

      bool appliesToCol = false;
      if (rule.fieldA == "Expiry (Months)" && field == "expiry") appliesToCol = true;
      if (rule.fieldA == "Qty" && field == "qty") appliesToCol = true;

      if (!appliesToCol) continue;

      double valA = 0.0;
      switch (rule.fieldA) {
        case "Expiry (Months)":
          valA = _getExpiryMonths(row.expiryCtrl.text.isNotEmpty ? row.expiryCtrl.text : (row.selectedBatch?.expiry ?? p.expiry));
          break;
        case "Qty":
          valA = double.tryParse(row.physicalCtrl.text) ?? 0.0;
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

  Widget _buildRow(int index, _AdjustmentRow row) {
    // PART 2 FIX: Wrapped in AnimatedBuilder to stop full screen lag when typing
    return AnimatedBuilder(
      animation: row.physicalCtrl,
      builder: (context, child) {
        final p = row.selectedBatch;
        final provider = Provider.of<PharmacyProvider>(context, listen: false);

        final expStyle = _evalStockAdjustmentRuleStyle(provider, row, "expiry");
        final qtyStyle = _evalStockAdjustmentRuleStyle(provider, row, "qty");
        
        int systemStock = (p?.stock ?? 0);
        if (_isExistingEntry && !_loadedFromDeleted) {
          systemStock -= row.savedVariance;
        }
        
        int physical = int.tryParse(row.physicalCtrl.text) ?? (p?.stock ?? 0);
        int variance = physical - systemStock;

        final rowContainer = Container(
          height: 40,
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: Colors.grey.shade200))),
          child: Row(
            children: [
              _Cell((index + 1).toString(), width: 40, align: TextAlign.center, isDeleted: _isDeleted),
              
              Expanded(
                flex: 40,
                child: Container(
                  decoration: BoxDecoration(
                    color: row.hasProductError ? Colors.red.shade100 : null,
                    border: Border(right: BorderSide(color: Colors.grey.shade300))
                  ),
                  child: _ProductSearchCell(
                    controller: row.productCtrl,
                    focusNode: row.productFocus,
                    onSelected: (prod) {
                      _markDirty();
                      setState(() {
                        row.selectedProduct = prod;
                        row.productCtrl.text = prod.name;
                        row.batchFocus.requestFocus();
                      });
                    },
                  ),
                ),
              ),

              Expanded(
                flex: 20,
                child: Container(
                  decoration: BoxDecoration(
                    color: row.hasBatchError ? Colors.red.shade100 : null,
                    border: Border(right: BorderSide(color: Colors.grey.shade300))
                  ),
                  child: _BatchSearchCell(
                    controller: row.batchCtrl,
                    focusNode: row.batchFocus,
                    productId: row.selectedProduct?.id ?? "",
                    onSelected: (batch) {
                      _markDirty();
                      setState(() {
                        row.selectedBatch = batch;
                        row.batchCtrl.text = cleanBatch(batch.batch);
                        row.expiryCtrl.text = batch.expiry;
                        row.physicalCtrl.text = batch.stock.toString();
                        row.physicalFocus.requestFocus();
                      });
                    },
                  ),
                ),
              ),

              _Cell(p?.packSize.toString() ?? "0", flex: 8, align: TextAlign.center, color: Colors.blueGrey, isDeleted: _isDeleted),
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
                    onNavigatePrevious: () => row.batchFocus.requestFocus(),
                    onNavigateNext: () => row.physicalFocus.requestFocus(),
                    onChanged: (v) {
                       _markDirty();
                       if (row.selectedBatch != null) row.selectedBatch!.expiry = v;
                    },
                    onSubmitted: (_) => row.physicalFocus.requestFocus(),
                  ),
                ),
              ),
              _Cell(p?.mrp.toStringAsFixed(2) ?? "0.00", flex: 10, align: TextAlign.right, isDeleted: _isDeleted),
              _Cell(p?.purchaseRate.toStringAsFixed(2) ?? "0.00", flex: 10, align: TextAlign.right, isDeleted: _isDeleted),
              _Cell(systemStock.toString(), flex: 10, align: TextAlign.right, fontWeight: FontWeight.bold, color: Colors.blueGrey, isDeleted: _isDeleted),

              Expanded(
                flex: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  child: ErpGridTextField(
                    controller: row.physicalCtrl,
                    focusNode: row.physicalFocus,
                    textAlign: TextAlign.center,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    style: DeletedEntryStyle.textStyle(
                      isDeleted: _isDeleted,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: qtyStyle?.text ?? Colors.black,
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: "Qty",
                      hintStyle: const TextStyle(fontSize: 10, color: Colors.grey),
                      border: const OutlineInputBorder(),
                      contentPadding: const EdgeInsets.symmetric(vertical: 6),
                      fillColor: row.hasPhysicalError ? Colors.red.shade100 : (qtyStyle?.bg ?? Colors.yellow.shade50),
                      filled: true,
                    ),
                    onNavigatePrevious: () => row.expiryFocus.requestFocus(),
                    onNavigateNext: () {
                      if (index < _rows.length - 1) {
                        _rows[index + 1].productFocus.requestFocus();
                      } else {
                        _addNewRow();
                      }
                    },
                    onChanged: (_) {
                      _markDirty();
                      setState(() {});
                    },
                    onSubmitted: (_) {
                      setState(() {});
                      if (index == _rows.length - 1) {
                        _addNewRow();
                      } else {
                        _moveFocus(index + 1, 0);
                      }
                    },
                  ),
                ),
              ),

              Expanded(
                flex: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  alignment: Alignment.centerRight,
                  child: Text(
                    variance == 0 ? "0" : (variance > 0 ? "+$variance" : "$variance"),
                    style: DeletedEntryStyle.textStyle(
                      isDeleted: _isDeleted,
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                      color: variance == 0 ? Colors.grey : (variance > 0 ? Colors.green : Colors.red),
                    ),
                  ),
                ),
              ),

              Builder(
                builder: (context) {
                  double lCostImpact = 0;
                  if (p != null) {
                    int pSize = p.packSize <= 0 ? 1 : p.packSize;
                    lCostImpact = (p.landingCost / pSize) * variance;
                  }
                  return _Cell(
                    lCostImpact.toStringAsFixed(2),
                    flex: 12,
                    align: TextAlign.right,
                    color: lCostImpact == 0 ? Colors.grey : (lCostImpact > 0 ? Colors.green : Colors.red),
                    fontWeight: FontWeight.bold,
                    isDeleted: _isDeleted,
                  );
                }
              ),
            ],
          ),
        );
        return DeletedEntryStyle.strikethroughRow(
          isDeleted: _isDeleted && p != null,
          child: rowContainer,
        );
      }
    );
  }

  Widget _buildGridFooter() {
    int totalVariance = 0;
    for (var row in _rows) {
      if (row.selectedBatch != null) {
        int systemStock = row.selectedBatch!.stock;
        if (_isExistingEntry && !_loadedFromDeleted) {
          systemStock -= row.savedVariance;
        }
        int physical = int.tryParse(row.physicalCtrl.text) ?? row.selectedBatch!.stock;
        totalVariance += (physical - systemStock);
      }
    }

    return Container(
      height: 35,
      color: _isDeleted ? DeletedEntryStyle.glowBg : Colors.grey.shade100,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          const Text("Total Items: ", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
          Text(
            _rows.where((r) => r.selectedBatch != null).length.toString(),
            style: DeletedEntryStyle.textStyle(
              isDeleted: _isDeleted,
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: Colors.blue,
            ),
          ),
          const SizedBox(width: 24),
          const Text("Net Variance: ", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
          Text(
            totalVariance.toString(),
            style: DeletedEntryStyle.textStyle(
              isDeleted: _isDeleted,
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: totalVariance >= 0 ? Colors.green : Colors.red,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooterShortcuts() {
    return Container(
      height: 30,
      color: const Color(0xFF2C3E50),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: const Row(
        children: [
          _Shortcut("F2", "New Entry"),
          _Shortcut("F3", "Find Entry"),
          _Shortcut("F10", "Save New"),
          _Shortcut("F12", "Print"),
          _Shortcut("ESC", "Cancel"),
        ],
      ),
    );
  }
}

class _Shortcut extends StatelessWidget {
  final String keyName; final String action;
  const _Shortcut(this.keyName, this.action);
  @override Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 24),
      child: Row(
        children: [
          Container(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1), decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(3)), child: Text(keyName, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold))),
          const SizedBox(width: 6),
          Text(action, style: const TextStyle(color: Colors.white70, fontSize: 10)),
        ],
      ),
    );
  }
}

class _AdjustmentRow {
  final TextEditingController productCtrl = TextEditingController();
  final FocusNode productFocus = FocusNode();
  final TextEditingController batchCtrl = TextEditingController();
  final FocusNode batchFocus = FocusNode();
  final TextEditingController physicalCtrl = TextEditingController();
  final FocusNode physicalFocus = FocusNode();
  final TextEditingController expiryCtrl = ExpiryTextEditingController();
  final FocusNode expiryFocus = FocusNode();
  
  Product? selectedProduct;
  Product? selectedBatch;
  int savedVariance = 0; 
  int snapshotSystemStock = 0;
  
  // Cell error trackers
  bool hasProductError = false;
  bool hasBatchError = false;
  bool hasPhysicalError = false;

  _AdjustmentRow() {
    physicalFocus.addListener(() {
      if (physicalFocus.hasFocus) {
        physicalCtrl.selection = TextSelection(
          baseOffset: 0,
          extentOffset: physicalCtrl.text.length,
        );
      }
    });
  }

  void dispose() {
    productCtrl.dispose();
    productFocus.dispose();
    batchCtrl.dispose();
    batchFocus.dispose();
    physicalCtrl.dispose();
    physicalFocus.dispose();
    expiryCtrl.dispose();
    expiryFocus.dispose();
  }
}

class _Hdr extends StatelessWidget {
  final String title; final double? width; final int? flex; final TextAlign align;
  const _Hdr(this.title, {this.width, this.flex, this.align = TextAlign.left});
  @override Widget build(BuildContext context) {
    Widget child = Container(
      width: width, 
      alignment: align == TextAlign.left ? Alignment.centerLeft : (align == TextAlign.right ? Alignment.centerRight : Alignment.center), 
      padding: const EdgeInsets.symmetric(horizontal: 8), 
      decoration: const BoxDecoration(border: Border(right: BorderSide(color: Colors.white12))),
      child: Text(title, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w900))
    );
    return flex != null ? Expanded(flex: flex!, child: child) : child;
  }
}

class _Cell extends StatelessWidget {
  final String text; final double? width; final int? flex; final TextAlign align; final Color? color; final FontWeight fontWeight; final bool isDeleted;
  const _Cell(this.text, {this.width, this.flex, this.align = TextAlign.left, this.color, this.fontWeight = FontWeight.w600, this.isDeleted = false});
  @override Widget build(BuildContext context) {
    Widget child = Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: align == TextAlign.left ? Alignment.centerLeft : (align == TextAlign.right ? Alignment.centerRight : Alignment.center),
      decoration: BoxDecoration(border: Border(right: BorderSide(color: Colors.grey.shade200))),
      child: Text(
        text,
        style: DeletedEntryStyle.textStyle(
          isDeleted: isDeleted,
          fontSize: 11,
          fontWeight: fontWeight,
          color: color ?? Colors.black87,
        ),
        overflow: TextOverflow.ellipsis,
      ),
    );
    return flex != null ? Expanded(flex: flex!, child: child) : child;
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

  void _showOverlay() {
    if (_overlayEntry == null) {
      _overlayEntry = _createOverlayEntry();
      Overlay.of(context).insert(_overlayEntry!);
    }
  }

  void _hideOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
    _selectedIndex = 0;
  }

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocusChange);
  }

  @override
  void dispose() {
    _hideOverlay(); // <-- This kills the invisible ghost touch layer
    widget.focusNode.removeListener(_onFocusChange);
    super.dispose();
  }

  void _onFocusChange() {
    if (widget.focusNode.hasFocus) {
      Future.delayed(const Duration(milliseconds: 10), () {
        if (!mounted) return;
        
        if (widget.controller.text.isNotEmpty) {
          // Select whole text on focus
          widget.controller.selection = TextSelection(
            baseOffset: 0, 
            extentOffset: widget.controller.text.length
          );
          // Do NOT trigger dropdown if there's already a value
        } else {
          // Trigger dropdown only if empty
          _triggerProductSearch();
        }
      });
    } else {
      _hideOverlay();
    }
  }

  void _triggerProductSearch() {
    if (!mounted) return;
    final provider = Provider.of<PharmacyProvider>(context, listen: false);
    _results = provider.searchProducts(widget.controller.text, includeGenerics: true);
    _selectedIndex = 0;
    
    // Always show if results exist
    if (_results.isNotEmpty) {
      _showOverlay();
    }
  }

  void _onProductChosen(Product p) {
    widget.onSelected(p);
    _hideOverlay();
  }

  OverlayEntry _createOverlayEntry() {
    RenderBox renderBox = context.findRenderObject() as RenderBox;
    var size = renderBox.size;
    return OverlayEntry(
      builder: (context) => StatefulBuilder(
        builder: (context, setPopupState) => Positioned(
          width: 950,
          child: CompositedTransformFollower(
            link: _layerLink, showWhenUnlinked: false, offset: Offset(0, size.height),
            // ---> THE FIX: TapRegion instantly kills the overlay if you click outside! <---
            child: Listener(
              behavior: HitTestBehavior.opaque,
              child: Material(
                elevation: 8,
                child: Container(
                  constraints: const BoxConstraints(maxHeight: 300),
                  decoration: BoxDecoration(border: Border.all(color: const Color(0xFF0D47A1)), color: Colors.white),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        height: 30,
                        color: const Color(0xFF0D47A1),
                        child: const Row(
                          children: [
                            _HdrSmall("Name", flex: 8),
                            _HdrSmall("Stock", flex: 1, align: TextAlign.right),
                            _HdrSmall("Packin", flex: 1, align: TextAlign.right),
                            _HdrSmall("MRP", flex: 1, align: TextAlign.right),
                            _HdrSmall("PRate", flex: 1, align: TextAlign.right),
                            _HdrSmall("Rack", flex: 1, align: TextAlign.center),
                            _HdrSmall("Cat", flex: 1, align: TextAlign.center),
                            _HdrSmall("Paten", flex: 1, align: TextAlign.center),
                          ],
                        ),
                      ),
                      Flexible(
                        child: _results.isEmpty
                            ? const Padding(padding: EdgeInsets.all(8), child: Text("No results found"))
                            : ListView.builder(
                          shrinkWrap: true, padding: EdgeInsets.zero, itemCount: _results.length,
                          itemBuilder: (ctx, i) {
                            final p = _results[i];
                            final isSelected = i == _selectedIndex;
                            return GestureDetector(
                              onTap: () => _onProductChosen(p),
                              child: Container(
                                height: 30,
                                decoration: BoxDecoration(
                                  color: isSelected ? Colors.blue.shade50 : Colors.white,
                                  border: Border(bottom: BorderSide(color: Colors.grey.shade200))
                                ),
                                child: Row(
                                  children: [
                                    _CellSmall(p.name, flex: 8, fontWeight: FontWeight.bold),
                                    _CellSmall(p.stock.toString(), flex: 1, align: TextAlign.right, color: Colors.blue.shade700, fontWeight: FontWeight.bold),
                                    _CellSmall(p.packSize.toString(), flex: 1, align: TextAlign.right),
                                    _CellSmall(p.mrp.toStringAsFixed(2), flex: 1, align: TextAlign.right),
                                    _CellSmall(p.purchaseRate.toStringAsFixed(2), flex: 1, align: TextAlign.right),
                                    _CellSmall(p.rack, flex: 1, align: TextAlign.center),
                                    _CellSmall(p.category.length > 3 ? p.category.substring(0,3).toUpperCase() : p.category.toUpperCase(), flex: 1, align: TextAlign.center),
                                    _CellSmall(p.patent.length > 3 ? p.patent.substring(0,3).toUpperCase() : p.patent.toUpperCase(), flex: 1, align: TextAlign.center),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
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
              if (event.logicalKey == LogicalKeyboardKey.arrowDown && _overlayEntry != null) {
                if (_results.isNotEmpty) {
                  setState(() { _selectedIndex = (_selectedIndex + 1).clamp(0, _results.length - 1); _overlayEntry?.markNeedsBuild(); });
                }
                return KeyEventResult.handled;
              } else if (event.logicalKey == LogicalKeyboardKey.arrowUp && _overlayEntry != null) {
                if (_results.isNotEmpty) {
                  setState(() { _selectedIndex = (_selectedIndex - 1).clamp(0, _results.length - 1); _overlayEntry?.markNeedsBuild(); });
                }
                return KeyEventResult.handled;
              } else if ((event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter) && _overlayEntry != null) {
                if (_results.isNotEmpty) {
                  _onProductChosen(_results[_selectedIndex]);
                  return KeyEventResult.handled;
                }
              } else if (event.logicalKey == LogicalKeyboardKey.escape) {
                _hideOverlay();
                return KeyEventResult.handled;
              } else if (event.logicalKey == LogicalKeyboardKey.arrowRight && _overlayEntry == null) {
                final state = context.findAncestorStateOfType<_StockAdjustmentBatchScreenState>();
                final index = state?._rows.indexWhere((r) => r.productFocus == widget.focusNode);
                if (index != null && index != -1) state?._moveFocus(index, 1);
                return KeyEventResult.handled;
              } else if (event.logicalKey == LogicalKeyboardKey.arrowDown && _overlayEntry == null) {
                _triggerProductSearch();
                if (_results.isNotEmpty) {
                  return KeyEventResult.handled;
                }
                final state = context.findAncestorStateOfType<_StockAdjustmentBatchScreenState>();
                final index = state?._rows.indexWhere((r) => r.productFocus == widget.focusNode);
                if (index != null && index != -1) state?._moveFocus(index + 1, 0);
                return KeyEventResult.handled;
              } else if (event.logicalKey == LogicalKeyboardKey.arrowUp && _overlayEntry == null) {
                final state = context.findAncestorStateOfType<_StockAdjustmentBatchScreenState>();
                final index = state?._rows.indexWhere((r) => r.productFocus == widget.focusNode);
                if (index != null && index != -1) state?._moveFocus(index - 1, 0);
                return KeyEventResult.handled;
              }
            }
            return KeyEventResult.ignored;
          },
          child: TextField(
            controller: widget.controller, focusNode: widget.focusNode,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            decoration: const InputDecoration(isDense: true, border: InputBorder.none, contentPadding: EdgeInsets.zero),
            onTap: () {
              if (widget.controller.text.isNotEmpty) {
                widget.controller.selection = TextSelection(baseOffset: 0, extentOffset: widget.controller.text.length);
                _hideOverlay();
              }
            },
            onChanged: (v) {
              if (v.isEmpty || !mounted || !widget.focusNode.hasFocus) {
                setState(() { _results = []; _hideOverlay(); });
                return;
              }
              final provider = Provider.of<PharmacyProvider>(context, listen: false);
              setState(() {
                _results = provider.searchProducts(v, includeGenerics: true);
                _selectedIndex = 0;
                if (_results.isEmpty) {
                  _hideOverlay();
                } else if (_overlayEntry == null) {
                  _showOverlay();
                } else {
                  _overlayEntry?.markNeedsBuild();
                }
              });
            },
            onSubmitted: (v) {
              if (_overlayEntry != null && _results.isNotEmpty) { 
                _onProductChosen(_results[_selectedIndex]);
              }
            },
          ),
        ),
      ),
    );
  }
}

class _BatchSearchCell extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final String productId;
  final Function(Product) onSelected;
  const _BatchSearchCell({required this.controller, required this.focusNode, required this.productId, required this.onSelected});
  @override State<_BatchSearchCell> createState() => _BatchSearchCellState();
}

class _BatchSearchCellState extends State<_BatchSearchCell> {
  OverlayEntry? _overlayEntry;
  final LayerLink _layerLink = LayerLink();
  List<Product> _results = [];
  int _selectedIndex = 0;

  void _showOverlay() {
    if (_overlayEntry == null) {
      _overlayEntry = _createOverlayEntry();
      Overlay.of(context).insert(_overlayEntry!);
    }
  }

  void _hideOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
    _selectedIndex = 0;
  }

  DateTime? _parseExpiry(String expiry) {
    if (expiry.isEmpty) return null;
    try {
      final parts = expiry.split('/');
      if (parts.length == 2) {
        int m = int.parse(parts[0]);
        int y = int.parse(parts[1]) + 2000;
        return DateTime(y, m, 1);
      }
    } catch (_) {}
    return null;
  }

  OverlayEntry _createOverlayEntry() {
    RenderBox renderBox = context.findRenderObject() as RenderBox;
    var size = renderBox.size;
    return OverlayEntry(
      builder: (context) => StatefulBuilder(
        builder: (context, setPopupState) => Positioned(
          width: 800,
          child: CompositedTransformFollower(
            link: _layerLink, showWhenUnlinked: false, offset: Offset(0, size.height),
            // ---> THE FIX: TapRegion <---
            child: Listener(
              behavior: HitTestBehavior.opaque,
              child: Material(
                elevation: 8,
                child: Container(
                  constraints: const BoxConstraints(maxHeight: 300),
                  decoration: BoxDecoration(border: Border.all(color: Colors.teal.shade300), color: Colors.white),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        height: 30,
                        color: Colors.teal,
                        child: const Row(
                          children: [
                            _HdrSmall("Batch", flex: 3),
                            _HdrSmall("Stock", flex: 2, align: TextAlign.right),
                            _HdrSmall("Packing", flex: 2, align: TextAlign.right),
                            _HdrSmall("Expiry", flex: 2, align: TextAlign.center),
                            _HdrSmall("MRP", flex: 2, align: TextAlign.right),
                            _HdrSmall("S.PRICE", flex: 2, align: TextAlign.right),
                            _HdrSmall("Disc%", flex: 2, align: TextAlign.right),
                          ],
                        ),
                      ),
                      Flexible(
                        child: _results.isEmpty
                            ? const Padding(padding: EdgeInsets.all(8), child: Text("No batches available"))
                            : ListView.builder(
                          shrinkWrap: true, padding: EdgeInsets.zero, itemCount: _results.length,
                          itemBuilder: (ctx, i) {
                            final p = _results[i];
                            final isSelected = i == _selectedIndex;
                            return GestureDetector(
                              onTap: () { widget.onSelected(p); _hideOverlay(); },
                              child: Container(
                                height: 30,
                                decoration: BoxDecoration(
                                  color: isSelected ? Colors.blue.shade50 : Colors.white,
                                  border: Border(bottom: BorderSide(color: Colors.grey.shade200))
                                ),
                                child: Row(
                                  children: [
                                    _CellSmall(cleanBatch(p.batch), flex: 3, fontWeight: FontWeight.bold),
                                    _CellSmall(p.stock.toString(), flex: 2, align: TextAlign.right, fontWeight: FontWeight.bold),
                                    _CellSmall(p.packSize.toString(), flex: 2, align: TextAlign.right),
                                    _CellSmall(p.expiry, flex: 2, align: TextAlign.center, color: Colors.teal.shade700, fontWeight: FontWeight.bold),
                                    _CellSmall(p.mrp.toStringAsFixed(2), flex: 2, align: TextAlign.right),
                                    _CellSmall(p.salePrice.toStringAsFixed(2), flex: 2, align: TextAlign.right),
                                    _CellSmall(p.sDiscPercent.toStringAsFixed(2), flex: 2, align: TextAlign.right),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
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
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocusChange);
  }

  @override
  void dispose() {
    _hideOverlay(); // <-- This kills the second ghost touch layer
    widget.focusNode.removeListener(_onFocusChange);
    super.dispose();
  }

  void _onFocusChange() {
    if (widget.focusNode.hasFocus) {
      _tryOpenBatchDropdown();
    } else {
      _hideOverlay();
    }
  }

  void _tryOpenBatchDropdown([int retryCount = 0]) {
    if (!mounted || !widget.focusNode.hasFocus) return;
    
    if (widget.productId.isNotEmpty) {
      if (widget.controller.text.isNotEmpty) {
        // Select whole text on focus
        widget.controller.selection = TextSelection(
          baseOffset: 0, 
          extentOffset: widget.controller.text.length
        );
        // Do NOT open dropdown automatically if a value exists
      } else {
        // It's empty, so trigger the search and show dropdown
        _triggerBatchSearch();
      }
    } else if (retryCount < 10) {
      // If parent ID is not yet propagated, wait a bit and retry
      Future.delayed(const Duration(milliseconds: 30), () => _tryOpenBatchDropdown(retryCount + 1));
    }
  }

  void _triggerBatchSearch() {
    if (!mounted) return;
    if (widget.productId.isNotEmpty) {
      final provider = Provider.of<PharmacyProvider>(context, listen: false);
      // Fetch all batches, filter by current text if any
      final q = widget.controller.text.toLowerCase();
      _results = provider.products.where((it) => 
        it.id == widget.productId && it.stock > 0 &&
        (q.isEmpty || it.batch.toLowerCase().contains(q))
      ).toList();
      
      _results.sort((a, b) {
        final d1 = _parseExpiry(a.expiry) ?? DateTime(2099);
        final d2 = _parseExpiry(b.expiry) ?? DateTime(2099);
        return d1.compareTo(d2);
      });
      
      _selectedIndex = 0;
      if (_overlayEntry == null) {
        _showOverlay();
      } else {
        _overlayEntry?.markNeedsBuild();
      }
    }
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
              if (event.logicalKey == LogicalKeyboardKey.arrowDown && _overlayEntry != null) {
                if (_results.isNotEmpty) {
                  setState(() { _selectedIndex = (_selectedIndex + 1).clamp(0, _results.length - 1); _overlayEntry?.markNeedsBuild(); });
                }
                return KeyEventResult.handled;
              } else if (event.logicalKey == LogicalKeyboardKey.arrowUp && _overlayEntry != null) {
                if (_results.isNotEmpty) {
                  setState(() { _selectedIndex = (_selectedIndex - 1).clamp(0, _results.length - 1); _overlayEntry?.markNeedsBuild(); });
                }
                return KeyEventResult.handled;
              } else if (event.logicalKey == LogicalKeyboardKey.escape) {
                _hideOverlay();
                return KeyEventResult.handled;
              } else if (event.logicalKey == LogicalKeyboardKey.arrowRight && _overlayEntry == null) {
                final state = context.findAncestorStateOfType<_StockAdjustmentBatchScreenState>();
                final index = state?._rows.indexWhere((r) => r.batchFocus == widget.focusNode);
                if (index != null && index != -1) state?._moveFocus(index, 2);
                return KeyEventResult.handled;
              } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft && _overlayEntry == null) {
                final state = context.findAncestorStateOfType<_StockAdjustmentBatchScreenState>();
                final index = state?._rows.indexWhere((r) => r.batchFocus == widget.focusNode);
                if (index != null && index != -1) state?._moveFocus(index, 0);
                return KeyEventResult.handled;
              } else if (event.logicalKey == LogicalKeyboardKey.arrowDown && _overlayEntry == null) {
                final state = context.findAncestorStateOfType<_StockAdjustmentBatchScreenState>();
                final index = state?._rows.indexWhere((r) => r.batchFocus == widget.focusNode);
                if (index != null && index != -1) state?._moveFocus(index + 1, 1);
                return KeyEventResult.handled;
              } else if (event.logicalKey == LogicalKeyboardKey.arrowUp && _overlayEntry == null) {
                final state = context.findAncestorStateOfType<_StockAdjustmentBatchScreenState>();
                final index = state?._rows.indexWhere((r) => r.batchFocus == widget.focusNode);
                if (index != null && index != -1) state?._moveFocus(index - 1, 1);
                return KeyEventResult.handled;
              }
            }
            return KeyEventResult.ignored;
          },
          child: TextField(
            controller: widget.controller, focusNode: widget.focusNode,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            decoration: const InputDecoration(isDense: true, border: InputBorder.none, contentPadding: EdgeInsets.zero),
            onTap: () {
              if (widget.controller.text.isNotEmpty) {
                widget.controller.selection = TextSelection(baseOffset: 0, extentOffset: widget.controller.text.length);
                _hideOverlay();
              } else {
                _triggerBatchSearch();
              }
            },
            onChanged: (v) {
              if (widget.productId.isNotEmpty) {
                final provider = Provider.of<PharmacyProvider>(context, listen: false);
                final q = v.toLowerCase();
                _results = provider.products.where((it) => 
                  it.id == widget.productId && 
                  it.stock > 0 && 
                  it.batch.toLowerCase().contains(q)
                ).toList();
                _results.sort((a, b) {
                  final d1 = _parseExpiry(a.expiry) ?? DateTime(2099);
                  final d2 = _parseExpiry(b.expiry) ?? DateTime(2099);
                  return d1.compareTo(d2);
                });
                if (_overlayEntry == null) _showOverlay();
                _overlayEntry?.markNeedsBuild();
              }
            },
            onSubmitted: (v) {
              if (_overlayEntry != null && _results.isNotEmpty) { 
                widget.onSelected(_results[_selectedIndex]);
                _hideOverlay();
              }
            },
          ),
        ),
      ),
    );
  }
}

class _HdrSmall extends StatelessWidget {
  final String title; final int flex; final TextAlign align;
  const _HdrSmall(this.title, {required this.flex, this.align = TextAlign.left});
  @override Widget build(BuildContext context) {
    return Expanded(flex: flex, child: Container(padding: const EdgeInsets.symmetric(horizontal: 4), alignment: align == TextAlign.left ? Alignment.centerLeft : (align == TextAlign.right ? Alignment.centerRight : Alignment.center), child: Text(title, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold))));
  }
}

class _CellSmall extends StatelessWidget {
  final String text; final int flex; final TextAlign align; final Color? color; final FontWeight fontWeight;
  const _CellSmall(this.text, {required this.flex, this.align = TextAlign.left, this.color, this.fontWeight = FontWeight.normal});
  @override Widget build(BuildContext context) {
    return Expanded(flex: flex, child: Container(padding: const EdgeInsets.symmetric(horizontal: 4), alignment: align == TextAlign.left ? Alignment.centerLeft : (align == TextAlign.right ? Alignment.centerRight : Alignment.center), decoration: BoxDecoration(border: Border(right: BorderSide(color: Colors.grey.shade100))), child: Text(text, style: TextStyle(fontSize: 11, color: color ?? Colors.black87, fontWeight: fontWeight), overflow: TextOverflow.ellipsis)));
  }
}
