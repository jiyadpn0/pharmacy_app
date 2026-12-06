import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../providers/pharmacy_provider.dart';
import '../providers/pharmacy_convergence_helper.dart';
import '../providers/app_provider.dart';
import '../services/server_config_service.dart';
import '../services/customer_ledger_service.dart';
import '../services/report_cache_service.dart';
import '../services/sync_event_bus.dart';
import '../widgets/pin_unlock_dialog.dart';
import '../widgets/app_date_picker.dart';
import '../widgets/erp_tooltip.dart';
import '../utils/search_debouncer.dart';
import '../utils/theme_constants.dart';

enum AggregationType { sum, min, max, count, average, none }

class CustomerLedgerScreen extends StatefulWidget {
  final String? initialPatient;
  const CustomerLedgerScreen({super.key, this.initialPatient});

  @override
  State<CustomerLedgerScreen> createState() => _CustomerLedgerScreenState();
}

class _CustomerLedgerScreenState extends State<CustomerLedgerScreen> {
  DateTime _startDate = DateTime.now().subtract(const Duration(days: 30));
  DateTime _endDate = DateTime.now();
  String _patientSearchQuery = "";
  String? _selectedPatient;
  bool _isLedgerView = false;
  final ScrollController _ledgerScrollCtrl = ScrollController();
  final SearchDebouncer _searchDebouncer = SearchDebouncer(milliseconds: 150);
  
  List<_LedgerRowData> _ledgerData = [];
  bool _isLoadingLedger = false;
  int? _selectedIndex;
  int? _lastTapIndex;
  DateTime? _lastTapTime;

  int _gridStatusFilter = 0; // 0: All, 1: Due, 2: Settled/Excess

  // Sorting state for ledger table
  String? _sortKey;
  bool _isAscending = true;
  final Map<String, AggregationType> _columnAggregations = {};

  Map<String, double> _balCache = {};
  Map<String, bool> _activeCache = {};
  List<String> _sortedPatients = [];
  StreamSubscription? _syncBusSub;

  @override
  void initState() {
    super.initState();
    if (widget.initialPatient != null) {
      _selectedPatient = widget.initialPatient;
      _isLedgerView = true;
      _fetchLedgerData();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _recomputePatientCache());

    _syncBusSub = SyncEventBus.instance.stream.listen((event) {
      if (!mounted) return;
      final table = (event is TableChangedEvent) ? event.tableName : event.toString();
      if (table == 'patients' || table == 'sales_invoices' || table == 'sales_items' || table == 'sales_payments' || table == 'patient_payments') {
        _recomputePatientCache();
        if (_selectedPatient != null && _isLedgerView) {
          _fetchLedgerData();
        }
      }
    });
  }

  @override
  void dispose() {
    _syncBusSub?.cancel();
    _searchDebouncer.dispose();
    _ledgerScrollCtrl.dispose();
    super.dispose();
  }

  void _recomputePatientCache() async {
    if (!mounted) return;
    final provider = Provider.of<PharmacyProvider>(context, listen: false);

    final bal = await CustomerLedgerService.instance.fetchAllPatientBalances();
    if (!mounted) return;

    final Map<String, bool> active = {};
    for (var p in provider.patients) {
      active[p] = false;
    }
    for (var s in provider.sales) {
      if (!s.isDeleted) active[s.patient] = true;
    }

    final list = provider.patients.where((p) => p.toUpperCase() != "GENERAL").toList();
    list.sort((a, b) {
      final balA = bal[a] ?? 0.0;
      final balB = bal[b] ?? 0.0;
      if (balA > 0 && balB <= 0) return -1;
      if (balB > 0 && balA <= 0) return 1;
      return balB.abs().compareTo(balA.abs());
    });

    setState(() {
      _balCache = bal;
      _activeCache = active;
      _sortedPatients = list;
    });
  }

  void _fetchLedgerData() async {
    if (_selectedPatient == null || !mounted) return;
    setState(() => _isLoadingLedger = true);
    final data = await CustomerLedgerService.instance.fetchPatientLedger(_selectedPatient!);
    if (!mounted) return;
    setState(() {
      _ledgerData = data.map((m) => _LedgerRowData(
        date: m['date'],
        reference: m['reference'] ?? '',
        debit: (m['debit'] as num?)?.toDouble() ?? 0.0,
        credit: (m['credit'] as num?)?.toDouble() ?? 0.0,
        type: m['type'] ?? '',
        method: m['method'] ?? '',
        invoice: m['invoice'] ?? '',
        remarks: m['remarks'] ?? '',
      )).toList();
      _isLoadingLedger = false;
    });
    _scrollToBottom();
  }

  void _scrollToBottom() {
    if (_ledgerScrollCtrl.hasClients) {
      Future.delayed(const Duration(milliseconds: 200), () {
        _ledgerScrollCtrl.animateTo(
          _ledgerScrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final provider = Provider.of<PharmacyProvider>(context);
    if (_sortedPatients.isEmpty && provider.patients.isNotEmpty) {
      final Map<String, double> bal = {
        for (var p in provider.patientMaster) p.name: p.currentBalance
      };
      final Map<String, bool> active = {};
      for (var p in provider.patients) {
        active[p] = false;
      }
      for (var s in provider.sales) {
        if (!s.isDeleted) active[s.patient] = true;
      }
      final list = provider.patients.where((p) => p.toUpperCase() != "GENERAL").toList();
      list.sort((a, b) {
        final balA = bal[a] ?? 0.0;
        final balB = bal[b] ?? 0.0;
        if (balA > 0 && balB <= 0) return -1;
        if (balB > 0 && balA <= 0) return 1;
        return balB.abs().compareTo(balA.abs());
      });
      _balCache = bal;
      _activeCache = active;
      _sortedPatients = list;
    }
    
    return Scaffold(
      backgroundColor: c.background,
      appBar: _isLedgerView ? null : _buildOverviewAppBar(c),
      body: _isLedgerView 
        ? _buildLedgerView(c, provider)
        : _buildOverviewGrid(c, provider),
    );
  }

  PreferredSizeWidget _buildOverviewAppBar(AppThemeColors c) {
    return AppBar(
      backgroundColor: c.cardBg,
      elevation: 0,
      leading: IconButton(
        icon: Icon(Icons.arrow_back, color: c.secondaryText),
        onPressed: () => Navigator.of(context).pop(),
      ),
      title: Text("CUSTOMER ACCOUNTS OVERVIEW", style: TextStyle(color: c.primaryText, fontWeight: FontWeight.bold, fontSize: 16)),
      actions: [
        _buildGridStatusFilter(c),
        const SizedBox(width: 20),
        Container(
          width: 250,
          margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
          child: TextField(
            style: TextStyle(color: c.primaryText, fontSize: 12),
            decoration: InputDecoration(
              hintText: "Search Patient / Customer...",
              hintStyle: TextStyle(color: c.secondaryText, fontSize: 12),
              prefixIcon: Icon(Icons.search, size: 18, color: c.secondaryText),
              isDense: true,
              filled: true,
              fillColor: c.inputBg,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: c.border)),
            ),
            onChanged: (v) {
              _searchDebouncer.run(() {
                if (mounted) setState(() => _patientSearchQuery = v);
              });
            },
          ),
        ),
      ],
    );
  }

  Widget _buildGridStatusFilter(AppThemeColors c) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _statusChip(c, "ALL", 0),
        const SizedBox(width: 8),
        _statusChip(c, "DUE", 1, color: Colors.red.shade400),
        const SizedBox(width: 8),
        _statusChip(c, "SETTLED", 2, color: Colors.green.shade500),
      ],
    );
  }

  Widget _statusChip(AppThemeColors c, String label, int val, {Color? color}) {
    bool isSelected = _gridStatusFilter == val;
    return ChoiceChip(
      label: Text(label, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: isSelected ? Colors.white : c.secondaryText)),
      selected: isSelected,
      selectedColor: color ?? Colors.blue.shade700,
      onSelected: (s) => setState(() => _gridStatusFilter = val),
      visualDensity: VisualDensity.compact,
    );
  }

  Widget _buildOverviewGrid(AppThemeColors c, PharmacyProvider provider) {
    final filteredPatients = _sortedPatients.where((p) {
      final queryMatch = p.toLowerCase().contains(_patientSearchQuery.toLowerCase());
      if (!queryMatch) return false;
      if (_gridStatusFilter == 0) return true;
      final balance = _balCache[p] ?? 0.0;
      if (_gridStatusFilter == 1) return balance > 0;
      if (_gridStatusFilter == 2) return balance <= 0 && (_activeCache[p] ?? false);
      return true;
    }).toList();

    return Padding(
      padding: const EdgeInsets.all(12.0),
      child: GridView.builder(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 8,
          childAspectRatio: 1.4,
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
        ),
        itemCount: filteredPatients.length,
        itemBuilder: (context, index) {
          final patientName = filteredPatients[index];
          final balance = _balCache[patientName] ?? 0.0;
          final bool active = _activeCache[patientName] ?? false;
          final bool isDebt = balance > 0;

          final Color boxColor = !active
              ? (c.isDark ? const Color(0xFF334155) : Colors.blueGrey.shade100)
              : (isDebt ? Colors.red.shade400 : Colors.green.shade500);

          return MouseRegion(
            cursor: SystemMouseCursors.click,
            child: InkWell(
              onTap: () {
                setState(() {
                  _selectedPatient = patientName;
                  _isLedgerView = true;
                });
                _fetchLedgerData();
              },
              borderRadius: BorderRadius.circular(12),
              child: Container(
                decoration: BoxDecoration(
                  color: boxColor,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: boxColor.withValues(alpha: 0.3),
                      blurRadius: 8,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text("${index + 1}",
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.6),
                                fontSize: 10,
                                fontWeight: FontWeight.bold)),
                        if (!active) Icon(Icons.info_outline, color: Colors.white.withValues(alpha: 0.6), size: 12),
                      ],
                    ),
                    Text(
                      patientName,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (active)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(20)),
                        child: Text(
                          "₹ ${balance.abs().toStringAsFixed(0)}",
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 15),
                        ),
                      )
                    else
                      const Text("No History", style: TextStyle(color: Colors.white54, fontSize: 11, fontStyle: FontStyle.italic)),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildLedgerView(AppThemeColors c, PharmacyProvider provider) {
    if (_isLoadingLedger) {
      return Scaffold(backgroundColor: c.background, body: const Center(child: CircularProgressIndicator()));
    }
    
    final List<_LedgerRowData> ledgerData = _ledgerData;
    ledgerData.sort((a, b) => a.date.compareTo(b.date));

    return Row(
      children: [
        _buildLedgerSidebar(c, provider),
        VerticalDivider(width: 1, color: c.border),
        Expanded(
          child: Column(
            children: [
              _buildLedgerHeader(c),
              _buildLedgerTableHeader(),
              Expanded(
                child: Container(
                  color: c.cardBg,
                  child: _buildLedgerRows(c, ledgerData, provider),
                ),
              ),
              Builder(
                builder: (ctx) {
                  final startOfDay = DateTime(_startDate.year, _startDate.month, _startDate.day, 0, 0, 0);
                  final endOfDay = DateTime(_endDate.year, _endDate.month, _endDate.day, 23, 59, 59);
                  double opDeb = 0.0;
                  double opCred = 0.0;
                  for (var r in ledgerData) {
                    if (r.date.isBefore(startOfDay)) {
                      opDeb += r.debit;
                      opCred += r.credit;
                    }
                  }
                  double opBal = opDeb - opCred;
                  List<_LedgerRowData> inRangeList = [];
                  if (opBal.abs() >= 0.01 || opDeb > 0 || opCred > 0) {
                    inRangeList.add(_LedgerRowData(
                      date: startOfDay,
                      reference: "OPENING B/F",
                      debit: opBal > 0 ? opBal : 0.0,
                      credit: opBal < 0 ? opBal.abs() : 0.0,
                      type: "OPENING",
                      isOpening: true,
                    ));
                  }
                  inRangeList.addAll(ledgerData.where((r) => !r.date.isBefore(startOfDay) && !r.date.isAfter(endOfDay)));
                  return _buildLedgerFooter(c, inRangeList);
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLedgerSidebar(AppThemeColors c, PharmacyProvider provider) {
    final filteredPatients = provider.patients
        .where((p) => p.toUpperCase() != "GENERAL" && p.toLowerCase().contains(_patientSearchQuery.toLowerCase()))
        .toList();

    return Container(
      width: 250,
      color: c.cardBg,
      child: Column(
        children: [
          Container(
            height: 50,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            color: Colors.blue.shade800,
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back, color: Colors.white, size: 20),
                  onPressed: () => setState(() => _isLedgerView = false),
                ),
                const Expanded(
                  child: Text("BACK TO GRID", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: TextField(
              style: TextStyle(color: c.primaryText, fontSize: 12),
              decoration: InputDecoration(hintText: "Search...", hintStyle: TextStyle(color: c.secondaryText, fontSize: 12), prefixIcon: Icon(Icons.search, size: 18, color: c.secondaryText), isDense: true, border: OutlineInputBorder(borderSide: BorderSide(color: c.border))),
              onChanged: (v) => setState(() => _patientSearchQuery = v),
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: filteredPatients.length,
              itemBuilder: (ctx, i) {
                final p = filteredPatients[i];
                bool isSelected = _selectedPatient == p;
                return ListTile(
                  title: Text(p, style: TextStyle(fontSize: 11, fontWeight: isSelected ? FontWeight.bold : FontWeight.normal, color: isSelected ? (c.isDark ? Colors.blueAccent : Colors.blue.shade800) : c.primaryText)),
                  selected: isSelected,
                  selectedTileColor: c.isDark ? Colors.blue.shade900.withValues(alpha: 0.3) : Colors.blue.shade50,
                  onTap: () {
                    setState(() => _selectedPatient = p);
                    _fetchLedgerData();
                  },
                  dense: true,
                  visualDensity: VisualDensity.compact,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLedgerHeader(AppThemeColors c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      decoration: BoxDecoration(
        color: c.cardBg,
        border: Border(bottom: BorderSide(color: c.border, width: 1)),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: c.isDark ? 0.2 : 0.03), blurRadius: 10, offset: const Offset(0, 4))],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: Colors.blue.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(12)),
            child: const Icon(Icons.account_circle_outlined, color: Colors.blueAccent, size: 24),
          ),
          const SizedBox(width: 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text((_selectedPatient ?? "UNKNOWN").toUpperCase(), style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18, letterSpacing: 0.5, color: c.primaryText)),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text("Customer Transaction Ledger", style: TextStyle(fontSize: 12, color: c.secondaryText, fontWeight: FontWeight.w500)),
                  _buildCloudStatusBadge(c),
                ],
              ),
            ],
          ),
          const Spacer(),
          _dateRangePicker(c),
          const SizedBox(width: 24),
          _actionButton("RECEIVE PAYMENT", Icons.payments_outlined, Colors.green, onTap: () => _showPaymentDialog()),
        ],
      ),
    );
  }

  Widget _actionButton(String label, IconData icon, Color color, {VoidCallback? onTap}) {
    return ElevatedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 18),
      label: Text(label, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
      style: ElevatedButton.styleFrom(
        backgroundColor: color,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        elevation: 0,
      ),
    );
  }

  Widget _buildCloudStatusBadge(AppThemeColors c) {
    final isServer = ServerConfigService.instance.isServerModeEnabled;
    final isConnected = ServerConfigService.instance.isConnected;
    final bool isLive = isServer && isConnected;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      margin: const EdgeInsets.only(left: 10),
      decoration: BoxDecoration(
        color: (isLive ? Colors.green : Colors.orange).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: (isLive ? Colors.green : Colors.orange).withValues(alpha: 0.4), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(isLive ? Icons.cloud_done : Icons.cloud_off, size: 12, color: isLive ? Colors.green : Colors.orange),
          const SizedBox(width: 4),
          Text(
            isLive ? "SUPABASE LIVE" : "OFFLINE PRE-LOADED",
            style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: isLive ? Colors.green : Colors.orange),
          ),
        ],
      ),
    );
  }

  void _showPaymentDialog({SupplierPayment? existing}) {
    final c = AppColors.of(context);
    final bool isEdit = existing != null;
    final TextEditingController amountCtrl = TextEditingController(text: isEdit ? existing.amount.toString() : "");
    final TextEditingController invoiceCtrl = TextEditingController(text: isEdit ? existing.invoiceNo : "");
    final TextEditingController remarksCtrl = TextEditingController(text: isEdit ? existing.remarks : "");
    final String termPrefix = ServerConfigService.instance.terminalPrefix;
    final TextEditingController noCtrl = TextEditingController(text: isEdit ? existing.id : "REC-${termPrefix.isNotEmpty ? '${termPrefix}_' : ''}${DateTime.now().millisecondsSinceEpoch}");
    DateTime paymentDate = isEdit ? existing.date : DateTime.now();
    String method = isEdit ? existing.paymentMethod : "CASH";

    bool isSaving = false;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: c.surface,
          title: Row(
            children: [
              Icon(isEdit ? Icons.edit : Icons.payment, color: isEdit ? Colors.orange : Colors.green),
              const SizedBox(width: 10),
              Text(isEdit ? "Edit Receipt Entry" : "New Receipt Entry", style: TextStyle(color: c.primaryText)),
            ],
          ),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(child: _dialogInput(c, "Receipt No", noCtrl, enabled: false)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: InkWell(
                        onTap: () async {
                          final picked = await showAppDatePicker(context: ctx, initialDate: paymentDate, firstDate: DateTime(2000), lastDate: DateTime(2100));
                          if (!ctx.mounted || !mounted) return;
                          if (picked != null) {
                            setDialogState(() {
                              paymentDate = picked;
                            });
                          }
                        },
                        child: _dialogFieldLabel(c, "Date", DateFormat('dd/MM/yyyy').format(paymentDate)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _dialogInput(c, "Received Amount (₹)", amountCtrl, isNum: true, autofocus: true),
                const SizedBox(height: 12),
                _dialogInput(c, "Invoice / Ref", invoiceCtrl),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text("Method: ", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.secondaryText)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: DropdownButton<String>(
                        value: method,
                        isExpanded: true,
                        dropdownColor: c.surface,
                        style: TextStyle(color: c.primaryText, fontSize: 13, fontWeight: FontWeight.bold),
                        items: ["CASH", "UPI", "CARD", "BANK"].map((e) => DropdownMenuItem(value: e, child: Text(e, style: TextStyle(color: c.primaryText)))).toList(),
                        onChanged: (v) => setDialogState(() => method = v!),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _dialogInput(c, "Remarks", remarksCtrl),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text("CANCEL", style: TextStyle(color: c.secondaryText))),
            ElevatedButton(
              onPressed: () async {
                if (amountCtrl.text.isEmpty || isSaving) return;
                if (!await PharmacyConvergenceHelper.guardOnlineMutation(
                  ctx,
                  opKey: 'save_customer_receipt',
                )) {
                  return;
                }
                if (!ctx.mounted || !mounted) return;
                setDialogState(() => isSaving = true);
                try {
                  final provider = Provider.of<PharmacyProvider>(context, listen: false);
                  final payObj = SupplierPayment(
                    id: noCtrl.text,
                    supplierName: _selectedPatient!,
                    date: paymentDate,
                    amount: double.tryParse(amountCtrl.text) ?? 0.0,
                    invoiceNo: invoiceCtrl.text,
                    paymentMethod: method,
                    remarks: remarksCtrl.text,
                  );
                  
                  if (isEdit) {
                    await provider.updatePatientPayment(payObj);
                  } else {
                    await provider.addPatientPayment(payObj);
                  }
                  ReportCacheService.instance.invalidate();
                  SyncEventBus.instance.notifyTableChanged('patient_payments');
                  SyncEventBus.instance.notifyTableChanged('patients');
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (!mounted) return;
                  _fetchLedgerData();
                  _recomputePatientCache();
                } finally {
                  if (ctx.mounted) setDialogState(() => isSaving = false);
                }
              },
              style: ElevatedButton.styleFrom(backgroundColor: isEdit ? Colors.orange : Colors.green, foregroundColor: Colors.white),
              child: Text(isEdit ? "UPDATE RECEIPT" : "SAVE RECEIPT"),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dialogInput(AppThemeColors c, String label, TextEditingController ctrl, {bool isNum = false, bool enabled = true, bool autofocus = false}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: c.secondaryText)),
        const SizedBox(height: 4),
        TextField(
          controller: ctrl,
          enabled: enabled,
          autofocus: autofocus,
          keyboardType: isNum ? TextInputType.number : TextInputType.text,
          decoration: InputDecoration(isDense: true, border: OutlineInputBorder(borderSide: BorderSide(color: c.border)), contentPadding: const EdgeInsets.all(8), fillColor: c.inputBg, filled: true),
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: c.primaryText),
        ),
      ],
    );
  }

  Widget _dialogFieldLabel(AppThemeColors c, String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: c.secondaryText)),
        const SizedBox(height: 4),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(border: Border.all(color: c.border), borderRadius: BorderRadius.circular(4), color: c.inputBg),
          child: Text(value, style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: c.primaryText)),
        ),
      ],
    );
  }

  Widget _dateRangePicker(AppThemeColors c) {
    return InkWell(
      onTap: () async {
        final DateTimeRange? picked = await showDateRangePicker(context: context, firstDate: DateTime(2000), lastDate: DateTime(2100), initialDateRange: DateTimeRange(start: _startDate, end: _endDate));
        if (!mounted) return;
        if (picked != null) {
          setState(() { _startDate = picked.start; _endDate = picked.end; });
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(color: Colors.blue.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(4), border: Border.all(color: Colors.blue.withValues(alpha: 0.3))),
        child: Row(
          children: [
            const Icon(Icons.calendar_month, size: 14, color: Colors.blueAccent),
            const SizedBox(width: 8),
            Text("${DateFormat('dd/MM/yy').format(_startDate)} - ${DateFormat('dd/MM/yy').format(_endDate)}", style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.blueAccent)),
          ],
        ),
      ),
    );
  }

  Widget _buildLedgerTableHeader() {
    return Container(
      height: 35,
      color: const Color(0xFF334155),
      child: Row(
        children: [
          _hCell("DATE", 'date', width: 100),
          _hCell("ENTRY NO / REF", 'entry', width: 150),
          _hCell("INVOICE NO", 'invoice', width: 120),
          _hCell("SALES (DR)", 'debit', flex: 1, align: TextAlign.right),
          _hCell("RECEIPT (CR)", 'credit', flex: 1, align: TextAlign.right),
          _hCell("BALANCE", 'balance', flex: 1, align: TextAlign.right),
          _hCell("ACT", 'act', width: 60, align: TextAlign.center),
        ],
      ),
    );
  }

  Widget _hCell(String t, String key, {double? width, int? flex, TextAlign align = TextAlign.left}) {
    bool isSorted = _sortKey == key;
    Widget child = InkWell(
      onTap: () {
        if (key == 'act') return;
        setState(() {
          if (_sortKey == key) {
            if (_isAscending) {
              _isAscending = false;
            } else {
              _sortKey = null;
              _isAscending = true;
            }
          } else {
            _sortKey = key;
            _isAscending = true;
          }
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: align == TextAlign.left ? Alignment.centerLeft : Alignment.centerRight,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                t,
                style: TextStyle(
                  color: isSorted ? Colors.amberAccent : Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (isSorted) ...[
              const SizedBox(width: 2),
              Icon(
                _isAscending ? Icons.arrow_upward : Icons.arrow_downward,
                size: 11,
                color: Colors.amberAccent,
              ),
            ],
          ],
        ),
      ),
    );
    if (width != null) return SizedBox(width: width, child: child);
    return Expanded(flex: flex ?? 1, child: child);
  }

  Widget _buildLedgerRows(AppThemeColors c, List<_LedgerRowData> originalData, PharmacyProvider provider) {
    List<_LedgerRowData> ledgerData = List.from(originalData);

    if (_sortKey != null) {
      ledgerData.sort((a, b) {
        int comp = 0;
        if (_sortKey == 'date') {
          comp = a.date.compareTo(b.date);
        } else if (_sortKey == 'entry') {
          comp = a.reference.toLowerCase().compareTo(b.reference.toLowerCase());
        } else if (_sortKey == 'invoice') {
          comp = a.invoice.toLowerCase().compareTo(b.invoice.toLowerCase());
        } else if (_sortKey == 'debit') {
          comp = a.debit.compareTo(b.debit);
        } else if (_sortKey == 'credit') {
          comp = a.credit.compareTo(b.credit);
        }
        return _isAscending ? comp : -comp;
      });
    }
    int tempBalancePaise = 0;
    int lastSettledIndex = -1;
    for (int i = 0; i < ledgerData.length; i++) {
      tempBalancePaise += (ledgerData[i].debit * 100).round();
      tempBalancePaise -= (ledgerData[i].credit * 100).round();
      if (tempBalancePaise == 0) {
        lastSettledIndex = i;
      }
    }

    final startOfDay = DateTime(_startDate.year, _startDate.month, _startDate.day, 0, 0, 0);
    final endOfDay = DateTime(_endDate.year, _endDate.month, _endDate.day, 23, 59, 59);

    double openingDebit = 0.0;
    double openingCredit = 0.0;
    for (var row in ledgerData) {
      if (row.date.isBefore(startOfDay)) {
        openingDebit += row.debit;
        openingCredit += row.credit;
      }
    }
    double openingBal = openingDebit - openingCredit;

    double runningBalance = 0;
    int runningBalancePaise = 0;
    List<Widget> visibleRows = [];

    // Prepend Brought-Forward Opening Balance if transactions occurred before start date
    if (openingBal.abs() >= 0.01 || openingDebit > 0 || openingCredit > 0) {
      runningBalance = openingBal;
      runningBalancePaise = (openingBal * 100).round();
      final opRow = _LedgerRowData(
        date: startOfDay,
        reference: "OPENING B/F",
        debit: openingBal > 0 ? openingBal : 0.0,
        credit: openingBal < 0 ? openingBal.abs() : 0.0,
        type: "OPENING",
        remarks: "Brought Forward Balance prior to ${DateFormat('dd/MM/yyyy').format(startOfDay)}",
        isOpening: true,
      );
      visibleRows.add(_buildGridRow(c, opRow, runningBalance, provider, openingBal > 0 ? Colors.redAccent : Colors.greenAccent, -1));
    }

    for (int i = 0; i < ledgerData.length; i++) {
      var row = ledgerData[i];
      if (row.date.isBefore(startOfDay)) continue;

      runningBalance += row.debit;
      runningBalance -= row.credit;
      runningBalancePaise += (row.debit * 100).round();
      runningBalancePaise -= (row.credit * 100).round();

      bool inRange = !row.date.isAfter(endOfDay);
      
      if (inRange) {
        Color balColor = c.primaryText; 
        if (i > lastSettledIndex && runningBalancePaise != 0) {
          balColor = runningBalancePaise > 0 ? Colors.redAccent : Colors.greenAccent;
        }
        visibleRows.add(_buildGridRow(c, row, runningBalance, provider, balColor, i));
      }
    }

    if (visibleRows.isEmpty) {
      return Center(child: Text("No records found for this period.", style: TextStyle(fontSize: 12, color: c.secondaryText)));
    }

    return ListView(
      controller: _ledgerScrollCtrl,
      children: visibleRows,
    );
  }

  Widget _buildGridRow(AppThemeColors c, _LedgerRowData data, double balance, PharmacyProvider provider, Color balColor, int index) {
    bool isPay = data.type == 'RECEIPT' || data.type == 'SALE RETURN';
    bool isAuto = data.reference.startsWith("AUTO-");
    bool isRecentReturn = data.type == 'SALE RETURN' && 
                          DateTime.now().difference(data.date).inDays <= 7;
    bool isSelected = index == _selectedIndex;

    String cleanBalance = balance.abs() < 0.01 ? "0.00" : balance.toStringAsFixed(2);
    
    return InkWell(
      onTap: () {
        final now = DateTime.now();
        setState(() => _selectedIndex = index);
        if (_lastTapIndex == index && _lastTapTime != null && now.difference(_lastTapTime!) < const Duration(milliseconds: 350)) {
          _lastTapTime = null;
          _lastTapIndex = null;
          String inv = data.invoice.isNotEmpty ? data.invoice : data.reference;
          if (inv.isNotEmpty) {
            Provider.of<AppProvider>(context, listen: false).openSales(invoiceNo: inv);
          }
        } else {
          _lastTapIndex = index;
          _lastTapTime = now;
        }
      },
      child: Container(
        height: 35,
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFBAE6FD) 
               : data.isOpening ? Colors.amber.withValues(alpha: 0.18)
               : (isRecentReturn ? Colors.tealAccent.withValues(alpha: 0.15) 
               : data.type == 'RECEIPT' ? Colors.green.withValues(alpha: 0.12) 
               : data.type == 'SALE RETURN' ? Colors.orange.withValues(alpha: 0.12)
               : c.cardBg),
          border: Border(
            bottom: BorderSide(color: isSelected ? Colors.blue.shade300 : c.border),
            left: isRecentReturn ? BorderSide(color: Colors.teal.shade400, width: 4) : BorderSide.none,
          )
        ),
        child: Row(
          children: [
            _cell(c, DateFormat('dd/MM/yy').format(data.date), width: 100),
            _cell(c, data.reference, width: 150, fontWeight: FontWeight.bold),
            _cell(c, data.invoice, width: 120, color: c.secondaryText, fontWeight: FontWeight.w500),
            _cell(c, data.debit > 0 ? data.debit.toStringAsFixed(2) : "", flex: 1, align: TextAlign.right),
            _cell(c, data.credit > 0 ? data.credit.toStringAsFixed(2) : "", flex: 1, align: TextAlign.right, fontWeight: FontWeight.bold),
            _cell(c, cleanBalance, flex: 1, align: TextAlign.right, color: balColor, fontWeight: FontWeight.bold),
            
            SizedBox(
              width: 60,
              child: (isPay && !isAuto && data.type != 'SALE RETURN') ? Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  InkWell(
                    onTap: () {
                      final payment = provider.patientPayments.firstWhere((p) => p.id == data.reference);
                      _showPaymentDialog(existing: payment);
                    },
                    child: const Icon(Icons.edit, size: 14, color: Colors.orange),
                  ),
                  const SizedBox(width: 8),
                  InkWell(
                    onTap: () => _showDeleteConfirm(data.reference),
                    child: const Icon(Icons.delete, size: 14, color: Colors.red),
                  ),
                ],
              ) : null,
            ),
          ],
        ),
      ),
    );
  }

  String _calculateAggregation(String colKey, AggregationType type, List<_LedgerRowData> ledgerData) {
    if (type == AggregationType.none || ledgerData.isEmpty) return "";
    if (type == AggregationType.count) return "${ledgerData.length}";

    List<double> values = [];
    double runningBal = 0.0;
    for (var row in ledgerData) {
      runningBal += row.debit;
      runningBal -= row.credit;
      if (colKey == 'debit') {
        values.add(row.debit);
      } else if (colKey == 'credit') {
        values.add(row.credit);
      } else if (colKey == 'balance') {
        values.add(runningBal);
      }
    }

    if (values.isEmpty) return "";

    switch (type) {
      case AggregationType.sum:
        return "₹${values.fold(0.0, (s, v) => s + v).toStringAsFixed(2)}";
      case AggregationType.min:
        return "₹${values.reduce((a, b) => a < b ? a : b).toStringAsFixed(2)}";
      case AggregationType.max:
        return "₹${values.reduce((a, b) => a > b ? a : b).toStringAsFixed(2)}";
      case AggregationType.average:
        return "₹${(values.fold(0.0, (s, v) => s + v) / values.length).toStringAsFixed(2)}";
      default:
        return "";
    }
  }

  void _showAggregationMenu(Offset position, String colKey, List<_LedgerRowData> ledgerData) {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    final currentAgg = _columnAggregations[colKey] ?? AggregationType.none;
    final resultStr = _calculateAggregation(colKey, currentAgg, ledgerData);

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

  Widget _buildLedgerFooter(AppThemeColors c, List<_LedgerRowData> ledgerData) {
    double totalDebit = 0;
    double totalCredit = 0;
    for (var r in ledgerData) {
      totalDebit += r.debit;
      totalCredit += r.credit;
    }
    double netBal = totalDebit - totalCredit;

    Widget footerCell(String colKey, String defaultVal, {double? width, int? flex, TextAlign align = TextAlign.left}) {
      final selectedAgg = _columnAggregations[colKey];
      String displayVal = defaultVal;
      if (selectedAgg != null && selectedAgg != AggregationType.none) {
        displayVal = _calculateAggregation(colKey, selectedAgg, ledgerData);
      }

      Widget childWidget = Container(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: align == TextAlign.left ? Alignment.centerLeft : Alignment.centerRight,
        child: Text(
          displayVal,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.blue),
          overflow: TextOverflow.ellipsis,
        ),
      );

      Widget inner = ERPTooltip(message: displayVal, child: childWidget);

      Widget cell = GestureDetector(
        onTapDown: (details) => _showAggregationMenu(details.globalPosition, colKey, ledgerData),
        onSecondaryTapDown: (details) => _showAggregationMenu(details.globalPosition, colKey, ledgerData),
        child: inner,
      );

      if (width != null) {
        return SizedBox(width: width, child: cell);
      }
      return Expanded(flex: flex ?? 1, child: cell);
    }

    return Container(
      height: 32,
      decoration: BoxDecoration(
        color: const Color(0xFFE8EAF6),
        border: Border(top: BorderSide(color: Colors.grey.shade400, width: 1)),
      ),
      child: Row(
        children: [
          footerCell('date', 'TOTAL', width: 100),
          footerCell('entry', '${ledgerData.length} Entries', width: 150),
          footerCell('invoice', '', width: 120),
          footerCell('debit', '₹${totalDebit.toStringAsFixed(2)}', flex: 1, align: TextAlign.right),
          footerCell('credit', '₹${totalCredit.toStringAsFixed(2)}', flex: 1, align: TextAlign.right),
          footerCell('balance', '₹${netBal.toStringAsFixed(2)}', flex: 1, align: TextAlign.right),
          footerCell('act', '', width: 60, align: TextAlign.center),
        ],
      ),
    );
  }

  void _showDeleteConfirm(String refId) async {
    if (!await PharmacyConvergenceHelper.guardOnlineMutation(
      context,
      opKey: 'delete_customer_receipt_$refId',
    )) {
      return;
    }
    if (!mounted) return;

    final provider = Provider.of<PharmacyProvider>(context, listen: false);
    final unlocked = await PinUnlockDialog.show(
      context,
      provider,
      title: "Master Password Required",
      message: "Enter Master PIN to delete customer receipt $refId.",
    );
    if (!unlocked || !mounted) return;

    final c = AppColors.of(context);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.surface,
        title: Text("Confirm Delete", style: TextStyle(color: c.primaryText)),
        content: Text("Are you sure you want to delete this receipt entry?", style: TextStyle(color: c.secondaryText)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text("CANCEL", style: TextStyle(color: c.secondaryText))),
          ElevatedButton(
            onPressed: () async {
              await provider.deletePatientPayment(refId);
              ReportCacheService.instance.invalidate();
              SyncEventBus.instance.notifyTableChanged('patient_payments');
              SyncEventBus.instance.notifyTableChanged('patients');
              if (ctx.mounted) Navigator.pop(ctx);
              if (mounted) {
                _fetchLedgerData();
                _recomputePatientCache();
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            child: const Text("DELETE"),
          ),
        ],
      ),
    );
  }

  Widget _cell(AppThemeColors c, String t, {double? width, int? flex, TextAlign align = TextAlign.left, Color? color, FontWeight? fontWeight}) {
    Widget child = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: align == TextAlign.left ? Alignment.centerLeft : Alignment.centerRight,
      child: Text(t, style: TextStyle(fontSize: 12, color: color ?? c.primaryText, fontWeight: fontWeight), overflow: TextOverflow.ellipsis),
    );
    if (width != null) return SizedBox(width: width, child: child);
    return Expanded(flex: flex ?? 1, child: child);
  }
}

class _LedgerRowData {
  final DateTime date;
  final String reference;
  final double debit;
  final double credit;
  final String type;
  final String remarks;
  final String method;
  final String invoice;
  final bool isOpening;

  _LedgerRowData({
    required this.date,
    required this.reference,
    required this.debit,
    required this.credit,
    required this.type,
    this.remarks = "",
    this.method = "",
    this.invoice = "",
    this.isOpening = false,
  });
}
