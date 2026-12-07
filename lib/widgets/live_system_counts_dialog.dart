import 'dart:async';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../database/db_helper.dart';
import '../providers/app_provider.dart';
import '../providers/pharmacy_convergence_helper.dart';
import '../providers/pharmacy_provider.dart';
import '../screens/server_settings_screen.dart';
import '../services/server_config_service.dart';
import '../services/supabase_sync_service.dart';
import 'pin_unlock_dialog.dart';

class LiveSystemCountsDialog extends StatefulWidget {
  const LiveSystemCountsDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog(
      context: context,
      builder: (ctx) => const LiveSystemCountsDialog(),
    );
  }

  @override
  State<LiveSystemCountsDialog> createState() => _LiveSystemCountsDialogState();
}

class _LiveSystemCountsDialogState extends State<LiveSystemCountsDialog> {
  bool _isLoading = true;
  List<Map<String, dynamic>> _items = [];

  @override
  void initState() {
    super.initState();
    _fetchCounts();
  }

  Future<int> _fetchServerCount(String endpoint, {String? queryFilter}) async {
    try {
      final config = ServerConfigService.instance;
      final cleanUrl = ServerConfigService.cleanServerUrl(config.supabaseUrl);
      final cleanKey = config.supabaseAnonKey.trim();
      if (cleanUrl.isEmpty || cleanKey.isEmpty) return -1;

      final headers = {
        'apikey': cleanKey,
        'Authorization': 'Bearer ${config.bearerToken}',
      };

      final String branchId = config.storeBranchId.trim().isEmpty
          ? 'MAIN_STORE'
          : config.storeBranchId.trim();
      final String branchFilter = 'branch_id=eq.${Uri.encodeQueryComponent(branchId)}';
      final String extraFilter = (queryFilter != null && queryFilter.isNotEmpty) ? '&$queryFilter' : '';
      final String combinedFilter = '&$branchFilter$extraFilter';

      final pkCol = (endpoint == 'sales_invoices' || endpoint == 'purchase_entries' || endpoint == 'sales_return_invoices' || endpoint == 'purchase_return_entries' || endpoint == 'stock_adjustments') ? 'entry_no' : 'id';
      final exactHeaders = Map<String, String>.from(headers)..['Prefer'] = 'count=exact';
      final exactUri = Uri.parse('$cleanUrl/rest/v1/$endpoint?select=$pkCol$combinedFilter&limit=1');
      var res = await http.get(exactUri, headers: exactHeaders).timeout(const Duration(seconds: 7));

      if (res.statusCode == 200 || res.statusCode == 206) {
        config.markServerActive();
        final contentRange = res.headers['content-range'] ?? '';
        if (contentRange.contains('/')) {
          final totalStr = contentRange.split('/').last.trim();
          final cnt = int.tryParse(totalStr);
          if (cnt != null && cnt >= 0) return cnt;
        }
      }

      final fallbackHeaders = Map<String, String>.from(headers)
        ..['Prefer'] = 'count=estimated'
        ..['Range'] = '0-0';
      final fallbackUri = Uri.parse('$cleanUrl/rest/v1/$endpoint?select=$pkCol$combinedFilter');
      final fallbackRes = await http.get(fallbackUri, headers: fallbackHeaders).timeout(const Duration(seconds: 7));
      if (fallbackRes.statusCode == 200 || fallbackRes.statusCode == 206) {
        config.markServerActive();
        final contentRange = fallbackRes.headers['content-range'] ?? '';
        if (contentRange.contains('/')) {
          final totalStr = contentRange.split('/').last.trim();
          final cnt = int.tryParse(totalStr);
          if (cnt != null && cnt >= 0) return cnt;
        }
      }
    } catch (e) {
      debugPrint('Error fetching server count ($endpoint): $e');
    }
    return -1;
  }

  Future<void> _fetchCounts() async {
    if (!mounted) return;
    final pharmacy = Provider.of<PharmacyProvider>(context, listen: false);
    final String activeFy = pharmacy.selectedFinancialYear.trim();
    setState(() => _isLoading = true);
    try {
      final db = await DbHelper.instance.database;

      final config = ServerConfigService.instance;
      if (!config.isConnected && config.supabaseUrl.isNotEmpty && config.supabaseAnonKey.isNotEmpty) {
        unawaited(config.checkConnectionNow(timeout: const Duration(seconds: 4)));
      }

      final String activeBranch = config.storeBranchId.trim().isEmpty
          ? 'MAIN_STORE'
          : config.storeBranchId.trim();

      Future<int> countLocalScoped(String table, {bool filterDeleted = false, bool filterFy = false}) async {
        final cols = await DbHelper.getTableColumns(db, table);
        final clauses = <String>[];
        final args = <dynamic>[];
        if (filterDeleted && cols.contains('is_deleted')) {
          clauses.add('IFNULL(is_deleted, 0) = 0');
        }
        if (cols.contains('branch_id')) {
          clauses.add("(branch_id = ? OR branch_id IS NULL OR branch_id = '')");
          args.add(activeBranch);
        }
        if (filterFy && activeFy.isNotEmpty && cols.contains('financial_year')) {
          clauses.add("(financial_year = ? OR financial_year IS NULL OR financial_year = '')");
          args.add(activeFy);
        }
        final whereSql = clauses.isEmpty ? '' : ' WHERE ${clauses.join(' AND ')}';
        try {
          final res = await db.rawQuery('SELECT COUNT(*) as cnt FROM $table$whereSql', args).timeout(
            const Duration(milliseconds: 1500),
            onTimeout: () => [],
          );
          if (res.isNotEmpty) return res.first['cnt'] as int? ?? 0;
        } catch (e) {
          debugPrint('Error fetching local count ($table): $e');
        }
        return 0;
      }

      final String fyQuery = activeFy.isNotEmpty
          ? '&or=(financial_year.eq.${Uri.encodeQueryComponent(activeFy)},financial_year.is.null,financial_year.eq.)'
          : '';

      final localCounts = await Future.wait([
        countLocalScoped('product_master'),
        countLocalScoped('stock_batches', filterFy: false),
        countLocalScoped('sales_invoices', filterDeleted: true, filterFy: true),
        countLocalScoped('purchase_entries', filterDeleted: true, filterFy: true),
        countLocalScoped('sales_return_invoices', filterDeleted: true, filterFy: true),
        countLocalScoped('purchase_return_entries', filterDeleted: true, filterFy: true),
        countLocalScoped('stock_adjustments', filterDeleted: true, filterFy: true),
        countLocalScoped('stock_write_offs', filterDeleted: true, filterFy: true),
        countLocalScoped('patients'),
        countLocalScoped('suppliers'),
        countLocalScoped('doctors'),
      ]).timeout(
        const Duration(seconds: 6),
        onTimeout: () => List.filled(11, 0),
      );

      final serverCounts = await Future.wait([
        _fetchServerCount('product_master'),
        _fetchServerCount('stock_batches'),
        _fetchServerCount('sales_invoices', queryFilter: 'entry_no=not.is.null&is_deleted=eq.0$fyQuery'),
        _fetchServerCount('purchase_entries', queryFilter: 'entry_no=not.is.null&is_deleted=eq.0$fyQuery'),
        _fetchServerCount('sales_return_invoices', queryFilter: 'is_deleted=eq.0$fyQuery'),
        _fetchServerCount('purchase_return_entries', queryFilter: 'is_deleted=eq.0$fyQuery'),
        _fetchServerCount('stock_adjustments', queryFilter: 'is_deleted=eq.0$fyQuery'),
        _fetchServerCount('stock_write_offs', queryFilter: fyQuery.isNotEmpty ? fyQuery.substring(1) : null),
        _fetchServerCount('patients'),
        _fetchServerCount('suppliers'),
        _fetchServerCount('doctors'),
      ]).timeout(
        const Duration(seconds: 14),
        onTimeout: () => List.filled(11, -1),
      );

      _items = [
        {'catKey': 'product_master', 'title': 'Registered Products (Product Master)', 'icon': Icons.inventory_2_rounded, 'local': localCounts[0], 'server': serverCounts[0], 'color': Colors.blue},
        {'catKey': 'stock_batches', 'title': 'Active Stock Batches (Inventory)', 'icon': Icons.layers_rounded, 'local': localCounts[1], 'server': serverCounts[1], 'color': Colors.indigo},
        {'catKey': 'sales_invoices', 'title': 'Sales Invoices & Counter Bills', 'icon': Icons.point_of_sale_rounded, 'local': localCounts[2], 'server': serverCounts[2], 'color': Colors.green},
        {'catKey': 'purchase_entries', 'title': 'Purchase Inward Entries', 'icon': Icons.shopping_bag_rounded, 'local': localCounts[3], 'server': serverCounts[3], 'color': Colors.teal},
        {'catKey': 'sales_return_invoices', 'title': 'Sales Return Receipts', 'icon': Icons.assignment_return_rounded, 'local': localCounts[4], 'server': serverCounts[4], 'color': Colors.amber},
        {'catKey': 'purchase_return_entries', 'title': 'Purchase Return Entries', 'icon': Icons.unarchive_rounded, 'local': localCounts[5], 'server': serverCounts[5], 'color': Colors.orange},
        {'catKey': 'stock_adjustments', 'title': 'Stock Adjustments', 'icon': Icons.tune_rounded, 'local': localCounts[6], 'server': serverCounts[6], 'color': Colors.cyan},
        {'catKey': 'stock_write_offs', 'title': 'Damage & Write-off Entries', 'icon': Icons.remove_shopping_cart_rounded, 'local': localCounts[7], 'server': serverCounts[7], 'color': Colors.red},
        {'catKey': 'patients', 'title': 'Customers & Patients Registry', 'icon': Icons.people_alt_rounded, 'local': localCounts[8], 'server': serverCounts[8], 'color': Colors.purple},
        {'catKey': 'suppliers', 'title': 'Wholesalers & Suppliers', 'icon': Icons.local_shipping_rounded, 'local': localCounts[9], 'server': serverCounts[9], 'color': Colors.deepOrange},
        {'catKey': 'doctors', 'title': 'Doctors Profiles', 'icon': Icons.medical_services_rounded, 'local': localCounts[10], 'server': serverCounts[10], 'color': Colors.pink},
      ];
    } catch (e) {
      debugPrint("Error fetching counts: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final fmt = NumberFormat('#,##,###');

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: Colors.teal.shade50, borderRadius: BorderRadius.circular(10)),
            child: Icon(Icons.cloud_sync_rounded, color: Colors.teal.shade700, size: 26),
          ),
          const SizedBox(width: 12),
          const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('LIVE SYSTEM DATA MONITOR', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
              Text('Instant comparison: Local PC Database vs Supabase Cloud', style: TextStyle(fontSize: 11, color: Colors.blueGrey)),
            ],
          ),
          const Spacer(),
          IconButton(
            icon: const Icon(Icons.refresh_rounded, size: 20),
            onPressed: _isLoading ? null : _fetchCounts,
            tooltip: "Refresh Live Counts",
          ),
        ],
      ),
      content: AnimatedBuilder(
        animation: SupabaseSyncService.instance,
        builder: (context, _) {
          final syncService = SupabaseSyncService.instance;
          return SizedBox(
            width: 700,
            height: 520,
            child: Column(
              children: [
                if (syncService.isSyncing)
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEFF6FF),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.blue.shade300, width: 1.2),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.blue),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                syncService.syncStatusMessage.isNotEmpty
                                    ? syncService.syncStatusMessage
                                    : 'Synchronizing with Cloud Server...',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                  color: Colors.blue.shade900,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Text(
                              '${(syncService.syncProgress * 100).toInt()}%',
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                fontSize: 13,
                                color: Colors.blue.shade900,
                              ),
                            ),
                            const SizedBox(width: 8),
                            InkWell(
                              onTap: () => syncService.cancelSync(),
                              borderRadius: BorderRadius.circular(4),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.red.shade100,
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(color: Colors.red.shade300),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.close_rounded, size: 12, color: Colors.red.shade900),
                                    const SizedBox(width: 2),
                                    Text('STOP', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900, color: Colors.red.shade900)),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: syncService.syncProgress > 0 ? syncService.syncProgress : null,
                            backgroundColor: Colors.blue.shade100,
                            valueColor: AlwaysStoppedAnimation<Color>(Colors.blue.shade700),
                            minHeight: 6,
                          ),
                        ),
                      ],
                    ),
                  ),
                Consumer<ServerConfigService>(
                  builder: (context, cfg, _) {
                    if (!cfg.isConnected && cfg.lastErrorMessage.isNotEmpty) {
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFEF2F2),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.red.shade200),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.wifi_off_rounded, color: Colors.red.shade700, size: 16),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Cloud Status: ${cfg.lastErrorMessage}',
                                style: TextStyle(fontSize: 11, color: Colors.red.shade900, fontWeight: FontWeight.w600),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            TextButton(
                              onPressed: () {
                                Navigator.of(context).pop();
                                final app = Provider.of<AppProvider>(context, listen: false);
                                app.addTab("Server Settings", const ServerSettingsScreen());
                              },
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                              ),
                              child: const Text('OPEN SERVER SETTINGS', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                            ),
                          ],
                        ),
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),
                Expanded(
                  child: _isLoading
                      ? const Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CircularProgressIndicator(),
                              SizedBox(height: 12),
                              Text("Pinging Supabase & querying local PC database...", style: TextStyle(fontSize: 12, color: Colors.grey)),
                            ],
                          ),
                        )
                      : ListView.separated(
                          itemCount: _items.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 6),
                          itemBuilder: (context, idx) {
                            final it = _items[idx];
                            final int local = it['local'] as int;
                            final int server = it['server'] as int;
                            final bool isSynced = server >= 0 && local == server;
                            final bool isCloudHigher = server > local;
                            final bool isLocalHigher = local > server && server >= 0;

                            Color statusColor = Colors.green;
                            String statusLabel = '100% IN SYNC';
                            if (server < 0) {
                              statusColor = Colors.grey;
                              statusLabel = 'OFFLINE / TIMEOUT';
                            } else if (isLocalHigher) {
                              statusColor = Colors.orange.shade800;
                              statusLabel = 'PC AHEAD (+${local - server})';
                            } else if (isCloudHigher) {
                              statusColor = Colors.blue.shade800;
                              statusLabel = 'CLOUD AHEAD (+${server - local})';
                            }

                            return Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              decoration: BoxDecoration(
                                color: isSynced ? const Color(0xFFF0FDF4) : const Color(0xFFFFFBEB),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: isSynced ? Colors.green.shade200 : Colors.amber.shade300,
                                  width: 1.2,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(it['icon'] as IconData, color: it['color'] as Color, size: 22),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(it['title'] as String, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                                        const SizedBox(height: 2),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: statusColor.withValues(alpha: 0.12),
                                            borderRadius: BorderRadius.circular(4),
                                          ),
                                          child: Text(statusLabel, style: TextStyle(color: statusColor, fontSize: 10, fontWeight: FontWeight.bold)),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.grey.shade300)),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.end,
                                          children: [
                                            const Text('LOCAL PC', style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.blueGrey)),
                                            Text(fmt.format(local), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: Colors.black87)),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.grey.shade300)),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.end,
                                          children: [
                                            const Text('CLOUD SERVER', style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.blueGrey)),
                                            Text(server >= 0 ? fmt.format(server) : 'Timeout', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: server >= 0 ? (server == local ? Colors.green.shade800 : Colors.blue.shade800) : Colors.grey)),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        },
      ),
      actions: [
        AnimatedBuilder(
          animation: SupabaseSyncService.instance,
          builder: (context, _) {
            final syncService = SupabaseSyncService.instance;
            final isBusy = syncService.isSyncing;
            return Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                ElevatedButton.icon(
                  onPressed: () async {
                    if (!await PharmacyConvergenceHelper.guardOnlineMutation(context, opKey: 'live_counts_push_all')) {
                      return;
                    }
                    if (!context.mounted) return;
                    final pharmacyProvider = Provider.of<PharmacyProvider>(context, listen: false);
                    final authorized = await PinUnlockDialog.show(
                      context,
                      pharmacyProvider,
                      title: 'Confirm Cloud Push',
                      message: 'Enter Master Password to push all local branch records to Supabase Cloud.',
                    );
                    if (!authorized || !context.mounted) return;

                    final scaffoldMessenger = ScaffoldMessenger.of(context);
                    if (syncService.isSyncing) {
                      syncService.cancelSync();
                      await Future.delayed(const Duration(milliseconds: 150));
                    }
                    scaffoldMessenger.showSnackBar(
                      const SnackBar(
                        content: Text('⚡ Pushing all local records (Catalog, Stock Batches & Invoices) to Supabase Cloud...'),
                        duration: Duration(seconds: 4),
                      ),
                    );
                    final success = await SupabaseSyncService.instance.forcePushAllData(forceFull: false);
                    await _fetchCounts();
                    if (!mounted) return;
                    scaffoldMessenger.showSnackBar(
                      SnackBar(
                        content: Text(success ? '🎉 All Local Data Pushed & 100% Synced to Cloud!' : '⚠️ Sync finished with some notices.'),
                        backgroundColor: success ? Colors.green.shade800 : Colors.amber.shade800,
                      ),
                    );
                  },
                  icon: isBusy
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.cloud_upload_rounded, size: 16),
                  label: Text(
                    isBusy ? 'TRANSFER IN PROGRESS...' : 'PUSH ALL LOCAL DATA TO CLOUD',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.indigo.shade700,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  onPressed: () async {
                    if (!await PharmacyConvergenceHelper.guardOnlineMutation(context, opKey: 'live_counts_pull_all')) {
                      return;
                    }
                    if (!context.mounted) return;
                    final pharmacyProvider = Provider.of<PharmacyProvider>(context, listen: false);
                    final authorized = await PinUnlockDialog.show(
                      context,
                      pharmacyProvider,
                      title: 'Confirm Cloud Pull',
                      message: 'Enter Master Password to pull cloud records into this PC.',
                    );
                    if (!authorized || !context.mounted) return;

                    final scaffoldMessenger = ScaffoldMessenger.of(context);
                    if (syncService.isSyncing) {
                      syncService.cancelSync();
                      await Future.delayed(const Duration(milliseconds: 300));
                    }
                    scaffoldMessenger.showSnackBar(
                      const SnackBar(
                        content: Text('📥 Pulling full data from Cloud into this PC...'),
                        duration: Duration(seconds: 4),
                      ),
                    );
                    final success = await SupabaseSyncService.instance.syncAllPendingData(
                      forceFull: true,
                      isExportMode: false,
                      isManualTransfer: true,
                    );
                    if (success) {
                      await pharmacyProvider.loadFromDatabase();
                      await pharmacyProvider.syncInventoryFromDb();
                    }
                    await _fetchCounts();
                    if (!mounted) return;
                    scaffoldMessenger.showSnackBar(
                      SnackBar(
                        content: Text(success ? '🎉 Downloaded full data from Cloud into this PC!' : '⚠️ Download finished with notices.'),
                        backgroundColor: success ? Colors.teal.shade800 : Colors.amber.shade800,
                      ),
                    );
                  },
                  icon: const Icon(Icons.cloud_download_rounded, size: 16),
                  label: const Text('PULL FROM CLOUD TO THIS PC', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.teal.shade700,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('CLOSE', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}
