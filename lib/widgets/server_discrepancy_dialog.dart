import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/pharmacy_convergence_helper.dart';
import '../providers/pharmacy_provider.dart';
import '../services/discrepancy_audit_service.dart';
import '../services/supabase_sync_service.dart';
import '../utils/theme_constants.dart';
import 'pin_unlock_dialog.dart';

class ServerDiscrepancyDialog extends StatefulWidget {
  final String initialCategoryKey;

  const ServerDiscrepancyDialog({
    super.key,
    this.initialCategoryKey = 'sales_invoices',
  });

  static Future<void> show(BuildContext context, {String initialCategoryKey = 'sales_invoices'}) {
    return showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => ServerDiscrepancyDialog(initialCategoryKey: initialCategoryKey),
    );
  }

  @override
  State<ServerDiscrepancyDialog> createState() => _ServerDiscrepancyDialogState();
}

class _ServerDiscrepancyDialogState extends State<ServerDiscrepancyDialog> {
  late String _selectedCategory;
  bool _showOnlyDiscrepancies = false;
  bool _isLoading = false;
  List<DiscrepancyRecord> _records = [];

  // Draggable & Resizable State
  Offset _dialogPosition = const Offset(0, 0);
  Size _dialogSize = const Size(1150, 720);

  final _categories = [
    {'key': 'sales_invoices', 'label': 'Sales Invoices & Counter Bills', 'icon': Icons.point_of_sale_rounded},
    {'key': 'purchase_entries', 'label': 'Purchase Inward Entries', 'icon': Icons.shopping_bag_rounded},
    {'key': 'stock_batches', 'label': 'Active Stock Batches (Inventory)', 'icon': Icons.layers_rounded},
    {'key': 'sales_return_invoices', 'label': 'Sales Return Receipts', 'icon': Icons.assignment_return_rounded},
    {'key': 'purchase_return_entries', 'label': 'Purchase Return Entries', 'icon': Icons.unarchive_rounded},
    {'key': 'product_master', 'label': 'Registered Products (Product Master)', 'icon': Icons.inventory_2_rounded},
  ];

  @override
  void initState() {
    super.initState();
    _selectedCategory = widget.initialCategoryKey;
    _loadDiscrepancies();
  }

  String _formatDateStr(String dateStr) {
    if (dateStr.isEmpty || dateStr == '-') return '-';
    if (dateStr.contains('T')) {
      final dt = DateTime.tryParse(dateStr);
      if (dt != null) {
        return DateFormat('dd/MM/yyyy hh:mm a').format(dt);
      }
    }
    return dateStr;
  }

  Future<void> _reconcileCategoryBiDirectionally() async {
    if (!await PharmacyConvergenceHelper.guardOnlineMutation(context, opKey: 'reconcile_category_$_selectedCategory')) {
      return;
    }
    if (!mounted) return;
    final pharmacy = Provider.of<PharmacyProvider>(context, listen: false);
    final authorized = await PinUnlockDialog.show(
      context,
      pharmacy,
      title: 'Confirm 2-Way Reconciliation',
      message: 'Enter Master Password to merge discrepancies for "$_selectedCategory".',
    );
    if (!authorized || !mounted) return;

    setState(() => _isLoading = true);
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(content: Text('⚡ Running Smart 2-Way Reconciliation on all discrepancies...'), duration: Duration(seconds: 2)),
    );
    try {
      final count = await DiscrepancyAuditService.instance.reconcileCategoryBiDirectionally(_selectedCategory);
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('✅ Smart 2-Way Merge completed ($count records reconciled)!'), backgroundColor: Colors.green.shade800),
      );
    } catch (e) {
      debugPrint('Reconcile category error: $e');
    } finally {
      if (mounted) await _loadDiscrepancies(syncFirst: false);
    }
  }

  Future<void> _reconcileSingleRecord(DiscrepancyRecord record) async {
    if (!await PharmacyConvergenceHelper.guardOnlineMutation(context, opKey: 'reconcile_single_${record.primaryKey}')) {
      return;
    }
    if (!mounted) return;
    setState(() => _isLoading = true);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('⚡ Reconciling entry #${record.primaryKey}...'), duration: const Duration(seconds: 1)),
    );
    try {
      final ok = await DiscrepancyAuditService.instance.reconcileRecordBiDirectionally(record);
      if (!mounted) return;
      if (ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('✅ Entry #${record.primaryKey} reconciled and merged successfully!'), backgroundColor: Colors.green.shade800),
        );
      }
    } catch (e) {
      debugPrint('Reconcile record error: $e');
    } finally {
      if (mounted) await _loadDiscrepancies(syncFirst: false);
    }
  }

  Future<void> _loadDiscrepancies({bool syncFirst = true}) async {
    if (!mounted) return;
    setState(() => _isLoading = true);
    if (syncFirst) {
      try {
        final pharmacy = Provider.of<PharmacyProvider>(context, listen: false);
        await SupabaseSyncService.instance.syncAllPendingCloudRecords(pharmacy: pharmacy);
      } catch (_) {}
    }
    final results = await DiscrepancyAuditService.instance.fetchDiscrepancies(
      categoryKey: _selectedCategory,
      showOnlyDiscrepancies: _showOnlyDiscrepancies,
    );
    if (!mounted) return;
    setState(() {
      _records = results;
      _isLoading = false;
    });
  }

  // --- Visual Sales / Purchase Entry Form Replica Inspector Modal ---
  void _showRecordDetailModal(int initialIndex) {
    int currentIndex = initialIndex;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          final record = _records[currentIndex];
          final fmt = NumberFormat('#,##,##0.00');

          void goToPrevious() {
            if (currentIndex > 0) {
              setModalState(() => currentIndex--);
            }
          }

          void goToNext() {
            if (currentIndex < _records.length - 1) {
              setModalState(() => currentIndex++);
            }
          }

          // Extract Field Mismatches
          DiscrepancyField? mobField;
          DiscrepancyField? custField;
          DiscrepancyField? agentField;
          DiscrepancyField? subtotalField;
          DiscrepancyField? discountField;
          DiscrepancyField? roundOffField;
          DiscrepancyField? grandTotalField;

          for (var f in record.fields) {
            if (f.fieldName == 'mobile' || f.fieldName == 'phone') mobField = f;
            if (f.fieldName == 'customer') custField = f;
            if (f.fieldName == 'agent') agentField = f;
            if (f.fieldName == 'subtotal') subtotalField = f;
            if (f.fieldName == 'discount_amount') discountField = f;
            if (f.fieldName == 'round_off') roundOffField = f;
            if (f.fieldName == 'net_amount' || f.fieldName == 'grand_total') grandTotalField = f;
          }

          final String mobVal = (record.localData['mobile'] ?? record.localData['phone'] ?? record.serverData['mobile'] ?? record.serverData['phone'] ?? mobField?.localValue ?? '-').toString();
          final bool isMobMismatch = (mobField?.isMismatch ?? false);
          final bool isCustMismatch = (custField?.isMismatch ?? false) || record.isMissingOnServer || record.isMissingLocally;
          final bool isSubtotalMismatch = subtotalField?.isMismatch ?? false;
          final bool isGrandTotalMismatch = (grandTotalField?.isMismatch ?? false) || record.isMissingOnServer || record.isMissingLocally;
          final c = AppColors.of(context);

          return Focus(
            autofocus: true,
            onKeyEvent: (node, event) {
              if (event is KeyDownEvent) {
                if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                  goToPrevious();
                  return KeyEventResult.handled;
                } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                  goToNext();
                  return KeyEventResult.handled;
                }
              }
              return KeyEventResult.ignored;
            },
            child: Dialog(
              backgroundColor: c.cardBg,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: c.border),
              ),
              insetPadding: const EdgeInsets.all(20),
              child: Container(
                width: 1050,
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Header Bar with Title & Entry Counter
                    Row(
                      children: [
                        const Icon(Icons.receipt_long_rounded, color: Colors.blue, size: 24),
                        const SizedBox(width: 8),
                        Text(
                          'Entry Replica Inspector: ${record.title}',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: c.primaryText),
                        ),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                          decoration: BoxDecoration(
                            color: c.isDark ? Colors.blue.withValues(alpha: 0.18) : Colors.blue.shade50,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: c.isDark ? Colors.blue.shade400 : Colors.blue.shade200),
                          ),
                          child: Text(
                            'Entry ${currentIndex + 1} of ${_records.length}',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                              color: c.isDark ? Colors.lightBlueAccent : Colors.blue.shade900,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Top Warning Banner if Missing on Server or Local
                    if (record.isMissingOnServer)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.red.shade300),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 22),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                '🔴 RECORD NOT UPLOADED TO CLOUD SERVER (Exists on Local PC, Missing on Supabase Server)',
                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Colors.red.shade900),
                              ),
                            ),
                          ],
                        ),
                      )
                    else if (record.isMissingLocally)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.red.shade300),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.error_outline_rounded, color: Colors.red, size: 22),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                '🔴 RECORD MISSING ON LOCAL DATABASE (Exists on Supabase Server, Missing in Local PC)',
                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Colors.red.shade900),
                              ),
                            ),
                          ],
                        ),
                      ),

                    // Top Entry Form Header Fields (Replica of Sales Entry Screen)
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: c.headerBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.border),
                      ),
                      child: Row(
                        children: [
                          Expanded(child: _formBox(c, 'Entry No:', record.primaryKey)),
                          const SizedBox(width: 8),
                          Expanded(child: _formBox(c, 'Acc / Mode:', record.paymentMode)),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: _formBox(
                              c,
                              'Patient / Customer:',
                              record.customer,
                              isRed: isCustMismatch,
                              subNote: isCustMismatch && custField != null ? 'Server: ${custField.serverValue ?? 'NOT ON SERVER'}' : null,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: _formBox(
                              c,
                              'Mob / Phone:',
                              mobVal.isEmpty ? '-' : mobVal,
                              isRed: isMobMismatch,
                              subNote: isMobMismatch && mobField != null ? 'Server: ${mobField.serverValue ?? '-'}' : null,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: _formBox(c, 'Date & Time:', _formatDateStr(record.date)),
                          ),
                          const SizedBox(width: 8),
                          Expanded(child: _formBox(c, 'Doctor:', record.doctor)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _formBox(c, 'Agent / Staff:', record.agent, isRed: agentField?.isMismatch ?? false),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Middle Line Items Data Grid (Replica of Entry Form Table)
                    Text('Line Items (Products & Batches):', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.primaryText)),
                    const SizedBox(height: 6),
                    Container(
                      height: 220,
                      decoration: BoxDecoration(
                        border: Border.all(color: c.border),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: record.itemRows.isEmpty
                            ? Center(
                                child: Text('No item details available for this record.', style: TextStyle(color: c.secondaryText, fontSize: 12)),
                              )
                            : SingleChildScrollView(
                                child: Table(
                                  border: TableBorder.all(color: c.border.withValues(alpha: 0.5)),
                                  columnWidths: const {
                                    0: FlexColumnWidth(0.5),  // #
                                    1: FlexColumnWidth(2.5),  // PRODUCT NAME
                                    2: FlexColumnWidth(1.1),  // BATCH
                                    3: FlexColumnWidth(1.0),  // EXPIRY
                                    4: FlexColumnWidth(1.1),  // QTY
                                    5: FlexColumnWidth(1.0),  // F.QTY
                                    6: FlexColumnWidth(1.1),  // MRP
                                    7: FlexColumnWidth(1.1),  // RATE
                                    8: FlexColumnWidth(1.1),  // DISC %
                                    9: FlexColumnWidth(1.5),  // TOTAL AMOUNT
                                  },
                                  children: [
                                    TableRow(
                                      decoration: BoxDecoration(color: c.tableHeaderBg),
                                      children: [
                                        Padding(padding: const EdgeInsets.all(6), child: Text('#', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: c.primaryText))),
                                        Padding(padding: const EdgeInsets.all(6), child: Text('PRODUCT NAME', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: c.primaryText))),
                                        Padding(padding: const EdgeInsets.all(6), child: Text('BATCH', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: c.primaryText))),
                                        Padding(padding: const EdgeInsets.all(6), child: Text('EXPIRY', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: c.primaryText))),
                                        Padding(padding: const EdgeInsets.all(6), child: Text('QTY', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: c.primaryText))),
                                        Padding(padding: const EdgeInsets.all(6), child: Text('F.QTY', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: c.primaryText))),
                                        Padding(padding: const EdgeInsets.all(6), child: Text('MRP', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: c.primaryText))),
                                        Padding(padding: const EdgeInsets.all(6), child: Text('RATE', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: c.primaryText))),
                                        Padding(padding: const EdgeInsets.all(6), child: Text('DISC %', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: c.primaryText))),
                                        Padding(padding: const EdgeInsets.all(6), child: Text('TOTAL AMOUNT', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: c.primaryText))),
                                      ],
                                    ),
                                    ...record.itemRows.asMap().entries.map((entry) {
                                      final iIdx = entry.key;
                                      final item = entry.value;
                                      final bool isItemRed = item.isMismatch || record.isMissingOnServer || record.isMissingLocally;

                                      final bool isQtyDiff = (item.qtyLoc - item.qtySrv).abs() > 0.01;
                                      final bool isFQtyDiff = (item.fQtyLoc - item.fQtySrv).abs() > 0.01;
                                      final bool isDiscDiff = (item.discPercentLoc - item.discPercentSrv).abs() > 0.01;
                                      final bool isTotalDiff = (item.totalLoc - item.totalSrv).abs() > 0.01;
                                      final Color mismatchColor = c.isDark ? Colors.red.shade200 : Colors.red.shade900;

                                      return TableRow(
                                        decoration: BoxDecoration(
                                          color: isItemRed
                                              ? (c.isDark ? Colors.red.withValues(alpha: 0.14) : Colors.red.shade50)
                                              : c.surface,
                                        ),
                                        children: [
                                          Padding(padding: const EdgeInsets.all(6), child: Text('${iIdx + 1}', style: TextStyle(fontSize: 11, color: c.primaryText))),
                                          Padding(padding: const EdgeInsets.all(6), child: Text(item.productName, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: c.primaryText))),
                                          Padding(padding: const EdgeInsets.all(6), child: Text(item.batchNumber, style: TextStyle(fontSize: 11, color: c.primaryText))),
                                          Padding(padding: const EdgeInsets.all(6), child: Text(item.expiryDate, style: TextStyle(fontSize: 11, color: c.primaryText))),
                                          Padding(
                                            padding: const EdgeInsets.all(6),
                                            child: Text(
                                              isQtyDiff ? '${item.qtyLoc} (Srv: ${item.qtySrv})' : '${item.qtyLoc}',
                                              style: TextStyle(fontWeight: FontWeight.bold, color: isQtyDiff ? mismatchColor : c.primaryText, fontSize: 11),
                                            ),
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.all(6),
                                            child: Text(
                                              isFQtyDiff ? '${item.fQtyLoc} (Srv: ${item.fQtySrv})' : '${item.fQtyLoc}',
                                              style: TextStyle(fontSize: 11, color: isFQtyDiff ? mismatchColor : c.primaryText),
                                            ),
                                          ),
                                          Padding(padding: const EdgeInsets.all(6), child: Text('₹${fmt.format(item.mrpLoc)}', style: TextStyle(fontSize: 11, color: c.primaryText))),
                                          Padding(padding: const EdgeInsets.all(6), child: Text('₹${fmt.format(item.rateLoc)}', style: TextStyle(fontSize: 11, color: c.primaryText))),
                                          Padding(
                                            padding: const EdgeInsets.all(6),
                                            child: Text(
                                              isDiscDiff ? '${item.discPercentLoc}% (Srv: ${item.discPercentSrv}%)' : '${item.discPercentLoc}%',
                                              style: TextStyle(fontSize: 11, color: isDiscDiff ? mismatchColor : c.primaryText),
                                            ),
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.all(6),
                                            child: Text(
                                              isTotalDiff
                                                  ? '₹${fmt.format(item.totalLoc)} (Srv: ₹${fmt.format(item.totalSrv)})'
                                                  : '₹${fmt.format(item.totalLoc)}',
                                              style: TextStyle(fontWeight: FontWeight.bold, color: isTotalDiff ? mismatchColor : c.primaryText, fontSize: 11),
                                            ),
                                          ),
                                        ],
                                      );
                                    }),
                                  ],
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Bottom Summary & Financial Totals Bar (Replica of Entry Form Totals)
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: c.headerBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.border),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _totalSummaryTile(
                            c,
                            'Sub Total',
                            subtotalField?.localValue ?? grandTotalField?.localValue ?? 0,
                            subtotalField?.serverValue ?? grandTotalField?.serverValue ?? 0,
                            isRed: isSubtotalMismatch,
                          ),
                          _totalSummaryTile(
                            c,
                            'Discount',
                            discountField?.localValue ?? 0,
                            discountField?.serverValue ?? 0,
                          ),
                          _totalSummaryTile(
                            c,
                            'Round Off',
                            roundOffField?.localValue ?? 0,
                            roundOffField?.serverValue ?? 0,
                          ),
                          _totalSummaryTile(
                            c,
                            'Grand Total',
                            grandTotalField?.localValue ?? 0,
                            grandTotalField?.serverValue ?? 0,
                            isRed: isGrandTotalMismatch,
                            isBoldLarge: true,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Bottom Navigation Buttons Bar
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            ElevatedButton.icon(
                              onPressed: currentIndex > 0 ? goToPrevious : null,
                              icon: const Icon(Icons.arrow_back_rounded, size: 16),
                              label: const Text('Previous (<)'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.blueGrey,
                                foregroundColor: Colors.white,
                              ),
                            ),
                            const SizedBox(width: 10),
                            ElevatedButton.icon(
                              onPressed: currentIndex < _records.length - 1 ? goToNext : null,
                              icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                              label: const Text('Next (>)'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.blue,
                                foregroundColor: Colors.white,
                              ),
                            ),
                          ],
                        ),
                        Row(
                          children: [
                            ElevatedButton.icon(
                              onPressed: () async {
                                Navigator.pop(ctx);
                                _reconcileSingleRecord(record);
                              },
                              icon: const Icon(Icons.bolt_rounded, size: 16, color: Colors.white),
                              label: const Text('⚡ RECONCILE & MERGE THIS ENTRY', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.amber.shade900,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                            ),
                            const SizedBox(width: 12),
                            TextButton(
                              onPressed: () => Navigator.pop(ctx),
                              child: const Text('CLOSE', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _formBox(AppThemeColors c, String label, String value, {bool isRed = false, String? subNote}) {
    final redBg = c.isDark ? Colors.red.withValues(alpha: 0.2) : Colors.red.shade100;
    final redText = c.isDark ? Colors.red.shade200 : Colors.red.shade900;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: isRed ? redBg : c.surface,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: isRed ? Colors.red.shade400 : c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 10, color: isRed ? redText : c.secondaryText, fontWeight: FontWeight.bold)),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: isRed ? redText : c.primaryText),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (subNote != null)
            Text(
              subNote,
              style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: c.isDark ? Colors.red.shade300 : Colors.red.shade800),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
    );
  }

  Widget _totalSummaryTile(AppThemeColors c, String label, dynamic locVal, dynamic srvVal, {bool isRed = false, bool isBoldLarge = false}) {
    final fmt = NumberFormat('#,##,##0.00');
    final locNum = num.tryParse(locVal.toString()) ?? 0;
    final srvNum = num.tryParse(srvVal.toString()) ?? 0;
    final redBg = c.isDark ? Colors.red.withValues(alpha: 0.2) : Colors.red.shade100;
    final redText = c.isDark ? Colors.red.shade200 : Colors.red.shade900;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: isRed ? redBg : c.surface,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: isRed ? Colors.red.shade400 : c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 10, color: isRed ? redText : c.secondaryText, fontWeight: FontWeight.bold)),
          const SizedBox(height: 2),
          Text(
            '₹${fmt.format(locNum)}',
            style: TextStyle(
              fontSize: isBoldLarge ? 14 : 12,
              fontWeight: FontWeight.bold,
              color: isRed ? redText : c.primaryText,
            ),
          ),
          if (isRed)
            Text(
              '(Server: ₹${fmt.format(srvNum)})',
              style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: c.isDark ? Colors.red.shade300 : Colors.red.shade800),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final activeCat = _categories.firstWhere((c) => c['key'] == _selectedCategory, orElse: () => _categories.first);
    final fmt = NumberFormat('#,##,###.##');
    final int mismatchCount = _records.where((r) => r.hasDiscrepancy).length;

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: Transform.translate(
        offset: _dialogPosition,
        child: Container(
          width: _dialogSize.width,
          height: _dialogSize.height,
          decoration: BoxDecoration(
            color: c.cardBg,
            borderRadius: BorderRadius.circular(16),
            boxShadow: const [
              BoxShadow(color: Colors.black26, blurRadius: 20, spreadRadius: 4),
            ],
            border: Border.all(color: c.border),
          ),
          child: Stack(
            children: [
              // Dialog Main Content
              Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Draggable Header Bar
                    GestureDetector(
                      onPanUpdate: (details) {
                        setState(() {
                          _dialogPosition += details.delta;
                        });
                      },
                      behavior: HitTestBehavior.opaque,
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Icon(Icons.drag_indicator_rounded, color: c.secondaryText, size: 22),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: c.isDark ? Colors.red.withValues(alpha: 0.18) : Colors.red.shade50,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: c.isDark ? Colors.red.shade700 : Colors.red.shade200),
                              ),
                              child: const Icon(Icons.youtube_searched_for_rounded, color: Colors.red, size: 22),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Cloud Server vs. Local PC Discrepancy & Hole Audit (Movable & Resizable)',
                                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: c.primaryText),
                                  ),
                                  Text(
                                    'Inspection & reconciliation workspace • Drag header to move • Drag bottom-right corner to resize',
                                    style: TextStyle(fontSize: 11, color: c.secondaryText),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              onPressed: () => Navigator.pop(context),
                              icon: Icon(Icons.close_rounded, color: c.secondaryText),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Controls Bar
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      decoration: BoxDecoration(
                        color: c.headerBg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.border),
                      ),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            Text('Category:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: c.primaryText)),
                            const SizedBox(width: 12),
                            DropdownButton<String>(
                              value: _selectedCategory,
                              underline: const SizedBox(),
                              dropdownColor: c.surface,
                              style: TextStyle(color: c.primaryText),
                              icon: Icon(Icons.arrow_drop_down_rounded, color: c.secondaryText),
                              items: _categories.map((cat) {
                                return DropdownMenuItem<String>(
                                  value: cat['key'] as String,
                                  child: Row(
                                    children: [
                                      Icon(cat['icon'] as IconData, size: 18, color: c.isDark ? Colors.lightBlueAccent : Colors.blue.shade800),
                                      const SizedBox(width: 8),
                                      Text(cat['label'] as String, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: c.primaryText)),
                                    ],
                                  ),
                                );
                              }).toList(),
                              onChanged: (val) {
                                if (val != null && val != _selectedCategory) {
                                  setState(() => _selectedCategory = val);
                                  _loadDiscrepancies();
                                }
                              },
                            ),
                            const SizedBox(width: 24),
                            FilterChip(
                              selected: _showOnlyDiscrepancies,
                              showCheckmark: true,
                              avatar: const Icon(Icons.filter_alt_rounded, size: 16),
                              label: Text('🔥 Show Red Only ($mismatchCount)', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                              selectedColor: Colors.red.shade100,
                              checkmarkColor: Colors.red.shade800,
                              onSelected: (val) {
                                setState(() => _showOnlyDiscrepancies = val);
                                _loadDiscrepancies(syncFirst: false);
                              },
                            ),
                            const SizedBox(width: 10),
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.amber.shade900,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                              icon: const Icon(Icons.bolt_rounded, size: 16),
                              label: const Text('⚡ SMART 2-WAY MERGE', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
                              onPressed: _isLoading ? null : () => _reconcileCategoryBiDirectionally(),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.red.shade800,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                              icon: const Icon(Icons.cleaning_services_rounded, size: 16),
                              label: const Text('RESET CLOUD & RE-EXPORT', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
                              onPressed: _isLoading ? null : () async {
                                if (!await PharmacyConvergenceHelper.guardOnlineMutation(context, opKey: 'purge_resync_$_selectedCategory')) {
                                  return;
                                }
                                if (!context.mounted) return;
                                final pharmacy = Provider.of<PharmacyProvider>(context, listen: false);
                                final authorized = await PinUnlockDialog.show(
                                  context,
                                  pharmacy,
                                  title: 'Authorize Cloud Purge',
                                  message: 'Enter Master Password to purge remote records for "$_selectedCategory" and re-export.',
                                );
                                if (!authorized || !context.mounted) return;

                                final confirm = await showDialog<bool>(
                                  context: context,
                                  builder: (dialogCtx) => AlertDialog(
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                    title: const Row(
                                      children: [
                                        Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 28),
                                        SizedBox(width: 10),
                                        Text('Purge Remote Cloud & Re-Export?', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                                      ],
                                    ),
                                    content: Text(
                                      'This will purge duplicate/stale records in Supabase Cloud for "$_selectedCategory" and re-export your local PC catalog to Supabase Cloud Server.',
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(dialogCtx, false),
                                        child: const Text('CANCEL'),
                                      ),
                                      ElevatedButton(
                                        style: ElevatedButton.styleFrom(backgroundColor: Colors.red.shade700, foregroundColor: Colors.white),
                                        onPressed: () => Navigator.pop(dialogCtx, true),
                                        child: const Text('YES, PURGE & RE-EXPORT', style: TextStyle(fontWeight: FontWeight.bold)),
                                      ),
                                    ],
                                  ),
                                );

                                if (confirm == true) {
                                  if (!context.mounted) return;
                                  final messenger = ScaffoldMessenger.of(context);
                                  setState(() => _isLoading = true);
                                  messenger.showSnackBar(
                                    const SnackBar(content: Text('⚡ Purging remote cloud entries and re-uploading local catalog...'), duration: Duration(seconds: 3)),
                                  );
                                  try {
                                    await SupabaseSyncService.instance.purgeAndReSyncCategory(_selectedCategory);
                                  } catch (e) {
                                    debugPrint('Error during purge and re-sync: $e');
                                  } finally {
                                    if (mounted) {
                                      await _loadDiscrepancies(syncFirst: false);
                                    }
                                  }
                                }
                              },
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.teal.shade700,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                              icon: const Icon(Icons.cloud_download_rounded, size: 16),
                              label: const Text('PULL & FIX DISCREPANCIES', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
                              onPressed: _isLoading ? null : () async {
                                if (!await PharmacyConvergenceHelper.guardOnlineMutation(context, opKey: 'pull_fix_$_selectedCategory')) {
                                  return;
                                }
                                if (!context.mounted) return;
                                final pharmacy = Provider.of<PharmacyProvider>(context, listen: false);
                                final authorized = await PinUnlockDialog.show(
                                  context,
                                  pharmacy,
                                  title: 'Authorize Cloud Pull',
                                  message: 'Enter Master Password to pull missing records for "$_selectedCategory" from cloud.',
                                );
                                if (!authorized || !context.mounted) return;

                                setState(() => _isLoading = true);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('⚡ Pulling missing records from cloud server...'), duration: Duration(seconds: 2)),
                                );
                                Set<String>? categoryFilter;
                                if (_selectedCategory == 'sales_invoices') categoryFilter = {'sales'};
                                if (_selectedCategory == 'purchase_entries') categoryFilter = {'purchases'};
                                if (_selectedCategory == 'stock_batches') categoryFilter = {'batches'};
                                if (_selectedCategory == 'sales_return_invoices') categoryFilter = {'sales_returns'};
                                if (_selectedCategory == 'purchase_return_entries') categoryFilter = {'purchase_returns'};
                                if (_selectedCategory == 'product_master') categoryFilter = {'products'};

                                try {
                                  await SupabaseSyncService.instance.syncPendingCloudSalesAndPurchases(pharmacy: pharmacy);
                                  await SupabaseSyncService.instance.syncAllPendingData(
                                    forceFull: true,
                                    isExportMode: false,
                                    isManualTransfer: true,
                                    selectedCategories: categoryFilter,
                                  );
                                } finally {
                                  if (mounted) {
                                    await _loadDiscrepancies(syncFirst: false);
                                  }
                                }
                              },
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              tooltip: 'Refresh Audit Data',
                              icon: const Icon(Icons.refresh_rounded, color: Colors.blue),
                              onPressed: _loadDiscrepancies,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),

                    // Summary Counts
                    Row(
                      children: [
                        Text(
                          'Total Entries: ${_records.length}',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: c.primaryText),
                        ),
                        const SizedBox(width: 16),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: c.isDark
                                ? (mismatchCount == 0 ? Colors.green.withValues(alpha: 0.18) : Colors.red.withValues(alpha: 0.18))
                                : (mismatchCount == 0 ? Colors.green.shade50 : Colors.red.shade50),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: mismatchCount == 0 ? Colors.green.shade400 : Colors.red.shade400),
                          ),
                          child: Text(
                            mismatchCount == 0
                                ? '✅ All Entries Match Perfectly'
                                : '⚠️ $mismatchCount Non-Matching / Missing Entry Holes Detected',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                              color: c.isDark
                                  ? (mismatchCount == 0 ? Colors.greenAccent : Colors.redAccent)
                                  : (mismatchCount == 0 ? Colors.green.shade800 : Colors.red.shade800),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    // Main Table View
                    Expanded(
                      child: _isLoading
                          ? const Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  CircularProgressIndicator(),
                                  SizedBox(height: 12),
                                  Text('Comparing Local SQLite vs Supabase Cloud...', style: TextStyle(color: Colors.grey)),
                                ],
                              ),
                            )
                          : _records.isEmpty
                              ? Center(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(Icons.check_circle_outline_rounded, size: 56, color: Colors.green.shade400),
                                      const SizedBox(height: 12),
                                      Text(
                                        'No Records Found!',
                                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: c.secondaryText),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'No entries available for ${activeCat['label']}.',
                                        style: TextStyle(color: c.secondaryText, fontSize: 13),
                                      ),
                                    ],
                                  ),
                                )
                              : Container(
                                  decoration: BoxDecoration(
                                    border: Border.all(color: c.border),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: SingleChildScrollView(
                                      child: SingleChildScrollView(
                                        scrollDirection: Axis.horizontal,
                                        child: DataTable(
                                          headingRowColor: WidgetStateProperty.all(c.tableHeaderBg),
                                          dataRowMaxHeight: 52,
                                          columns: [
                                            DataColumn(label: Text('INV / ENTRY NO', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.primaryText))),
                                            DataColumn(label: Text('DATE & TIME', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.primaryText))),
                                            DataColumn(label: Text('CUSTOMER / PARTY', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.primaryText))),
                                            DataColumn(label: Text('AGENT / STAFF', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.primaryText))),
                                            DataColumn(label: Text('TOTAL AMOUNT', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.primaryText))),
                                            DataColumn(label: Text('LOCAL STATUS', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.primaryText))),
                                            DataColumn(label: Text('SERVER STATUS', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.primaryText))),
                                            DataColumn(label: Text('ACTION', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.primaryText))),
                                          ],
                                          rows: _records.asMap().entries.map((entry) {
                                            final idx = entry.key;
                                            final rec = entry.value;

                                            DiscrepancyField? totalField;
                                            try {
                                              totalField = rec.fields.firstWhere(
                                                (f) =>
                                                    f.fieldName == 'net_amount' ||
                                                    f.fieldName == 'grand_total' ||
                                                    f.fieldName == 'total_amount' ||
                                                    f.fieldName == 'quantity',
                                              );
                                            } catch (_) {}

                                            final bool isTotalMismatch = totalField?.isMismatch ?? false;
                                            final srvAmt = totalField?.serverValue;
                                            final locAmt = totalField?.localValue;

                                            return DataRow(
                                              color: WidgetStateProperty.all(
                                                rec.hasDiscrepancy
                                                    ? Colors.red.withValues(alpha: c.isDark ? 0.14 : 0.08)
                                                    : c.surface,
                                              ),
                                              cells: [
                                                DataCell(
                                                  Text(
                                                    rec.primaryKey,
                                                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.primaryText),
                                                  ),
                                                ),
                                                DataCell(
                                                  Text(
                                                    _formatDateStr(rec.date),
                                                    style: TextStyle(fontSize: 11, color: c.primaryText),
                                                  ),
                                                ),
                                                DataCell(
                                                  Text(
                                                    rec.customer,
                                                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.primaryText),
                                                  ),
                                                ),
                                                DataCell(
                                                  Text(
                                                    rec.agent,
                                                    style: TextStyle(fontSize: 12, color: c.primaryText),
                                                  ),
                                                ),
                                                DataCell(
                                                  isTotalMismatch
                                                      ? Container(
                                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                          decoration: BoxDecoration(
                                                            color: c.isDark ? Colors.red.withValues(alpha: 0.22) : Colors.red.shade100,
                                                            borderRadius: BorderRadius.circular(6),
                                                            border: Border.all(color: Colors.red.shade400),
                                                          ),
                                                          child: Column(
                                                            crossAxisAlignment: CrossAxisAlignment.start,
                                                            mainAxisSize: MainAxisSize.min,
                                                            children: [
                                                              Text(
                                                                srvAmt is num ? '₹${fmt.format(srvAmt)}' : '${srvAmt ?? '0'}',
                                                                style: TextStyle(fontWeight: FontWeight.bold, color: c.isDark ? Colors.red.shade200 : Colors.red.shade900, fontSize: 11),
                                                              ),
                                                              Text(
                                                                locAmt is num ? '(Local ₹${fmt.format(locAmt)})' : '(Local ${locAmt ?? '0'})',
                                                                style: TextStyle(fontWeight: FontWeight.bold, color: c.isDark ? Colors.red.shade300 : Colors.red.shade800, fontSize: 10),
                                                              ),
                                                            ],
                                                          ),
                                                        )
                                                      : Text(
                                                          srvAmt is num
                                                              ? '₹${fmt.format(srvAmt)}'
                                                              : locAmt is num
                                                                  ? '₹${fmt.format(locAmt)}'
                                                                  : '${srvAmt ?? locAmt ?? '₹0.00'}',
                                                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.primaryText),
                                                        ),
                                                ),
                                                DataCell(
                                                  rec.isMissingLocally
                                                      ? Container(
                                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                          decoration: BoxDecoration(
                                                            color: Colors.red.shade100,
                                                            borderRadius: BorderRadius.circular(6),
                                                            border: Border.all(color: Colors.red.shade400),
                                                          ),
                                                          child: const Text('NOT ON LOCAL [RED]', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.red)),
                                                        )
                                                      : const Text('Local: Synced', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.green)),
                                                ),
                                                DataCell(
                                                  rec.isMissingOnServer
                                                      ? Container(
                                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                          decoration: BoxDecoration(
                                                            color: Colors.red.shade100,
                                                            borderRadius: BorderRadius.circular(6),
                                                            border: Border.all(color: Colors.red.shade400),
                                                          ),
                                                          child: const Text('NOT ON SERVER [RED]', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.red)),
                                                        )
                                                      : const Text('Server: Synced', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.green)),
                                                ),
                                                DataCell(
                                                  IconButton(
                                                    tooltip: 'Inspect Entry Form Replica',
                                                    icon: const Icon(Icons.visibility_rounded, color: Colors.blue, size: 20),
                                                    onPressed: () => _showRecordDetailModal(idx),
                                                  ),
                                                ),
                                              ],
                                            );
                                          }).toList(),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                    ),
                  ],
                ),
              ),

              // Bottom Right Resizable Drag Handle
              Positioned(
                right: 0,
                bottom: 0,
                child: GestureDetector(
                  onPanUpdate: (details) {
                    setState(() {
                      _dialogSize = Size(
                        (_dialogSize.width + details.delta.dx).clamp(750.0, 1600.0),
                        (_dialogSize.height + details.delta.dy).clamp(480.0, 1000.0),
                      );
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    color: Colors.transparent,
                    child: const Icon(
                      Icons.aspect_ratio_rounded,
                      size: 18,
                      color: Colors.grey,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
