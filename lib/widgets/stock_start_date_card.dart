import 'package:flutter/material.dart';
import '../database/db_helper.dart';
import '../providers/pharmacy_provider.dart';
import '../services/supabase_sync_service.dart';
import '../utils/theme_constants.dart';
import 'inventory_baseline_flow.dart';
import 'pin_unlock_dialog.dart';

/// Owner-only card: sets the date from which entries change stock.
/// Entries dated before it are accounts-only. Setting the date rebuilds stock, so it is PIN protected,
/// shows a preview first and needs a second confirmation.
class StockStartDateCard extends StatefulWidget {
  final PharmacyProvider provider;
  const StockStartDateCard({super.key, required this.provider});

  @override
  State<StockStartDateCard> createState() => _StockStartDateCardState();
}

class _StockStartDateCardState extends State<StockStartDateCard> {
  String _current = '';
  DateTime? _picked;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _loadCurrent();
  }

  String _fmt(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _loadCurrent() async {
    try {
      await SupabaseSyncService.instance.refreshStockStartDate();
      final db = await DbHelper.instance.database;
      final rows = await db.rawQuery("SELECT value FROM app_settings WHERE key = 'stock_start_date'");
      if (!mounted) return;
      setState(() => _current = rows.isEmpty ? '' : (rows.first['value']?.toString().trim() ?? ''));
    } catch (e) {
      debugPrint('Stock start date card: could not read the setting: $e');
    }
  }

  Future<void> _pick() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _picked ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (d != null && mounted) setState(() => _picked = d);
  }

  Future<void> _change({required bool clear, bool rebuild = false}) async {
    if (_busy) return;
    final date = clear ? '' : (rebuild ? _current : (_picked == null ? null : _fmt(_picked!)));
    if (date == null) {
      setState(() => _message = 'Pick a date first.');
      return;
    }
    final ok = await PinUnlockDialog.show(
      context,
      widget.provider,
      title: 'Owner PIN required',
      message: 'Changing the stock start date rebuilds stock quantities.',
    );
    if (!ok || !mounted) return;
    setState(() {
      _busy = true;
      _message = 'Checking what would change...';
    });
    final svc = SupabaseSyncService.instance;
    final prev = await svc.stockStartDateRpc('fn_stock_rebase_preview', date);
    if (!mounted) return;
    if (prev['success'] != true) {
      setState(() {
        _busy = false;
        _message = 'Could not preview: ${prev['error']}';
      });
      return;
    }
    final neg = (prev['negative_after'] ?? 0) as num;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(clear ? 'Clear stock start date?' : 'Set stock start date to $date?'),
        content: Text(
          'Batches: ${prev['batches_total']}\n'
          'Batches whose stock will change: ${prev['batches_changed']}\n'
          'Total units now: ${prev['units_now']}  ->  after: ${prev['units_after']}\n'
          '${neg > 0 ? '\n$neg batches would go below zero. Enter opening stock (stock adjustments dated on/after the start date) first; the change will be refused.\n' : ''}'
          '\nEntries dated before the date become accounts-only. Do this only after counting the shelves. '
          'A log of every old and new quantity is kept in the cloud.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('CANCEL')),
          ElevatedButton(
            onPressed: neg > 0 ? null : () => Navigator.pop(ctx, true),
            child: const Text('APPLY'),
          ),
        ],
      ),
    );
    if (go != true || !mounted) {
      setState(() {
        _busy = false;
        _message = null;
      });
      return;
    }
    setState(() => _message = 'Applying and rebuilding stock...');
    final res = await svc.stockStartDateRpc('fn_apply_stock_start_date', date, by: 'owner');
    if (res['success'] == true) {
      widget.provider.logAudit('STOCK_START_DATE', 'Stock start date set to ${date.isEmpty ? 'not set' : date} (${res['batches_changed']} batches rebuilt, run ${res['run_id']})');
      await svc.refreshStockStartDate();
      await _loadCurrent();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _picked = null;
        _message = 'Done. ${res['batches_changed']} batches rebuilt.';
      });
    } else {
      setState(() {
        _busy = false;
        _message = 'Not applied: ${res['error']}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return Container(
      width: 624,
      padding: const EdgeInsets.all(32),
      decoration: AppStyles.cardDecorationOf(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('STOCK START DATE',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: c.secondaryText, letterSpacing: 1.5)),
          const SizedBox(height: 12),
          Text(
            _current.isEmpty
                ? 'Not set: every entry changes stock.'
                : 'Entries dated before $_current are accounts-only and never change stock.',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: c.primaryText),
          ),
          const SizedBox(height: 16),
          Row(children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : _pick,
              icon: const Icon(Icons.event, size: 16),
              label: Text(_picked == null ? 'PICK DATE' : _fmt(_picked!)),
            ),
            const SizedBox(width: 12),
            ElevatedButton(
              onPressed: _busy ? null : () => _change(clear: false),
              child: const Text('SET', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 11)),
            ),
            const SizedBox(width: 12),
            if (_current.isNotEmpty)
              TextButton(
                onPressed: _busy ? null : () => _change(clear: true),
                child: const Text('CLEAR', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 11)),
              ),
          ]),
          const SizedBox(height: 12),
          Wrap(spacing: 12, runSpacing: 8, children: [
            OutlinedButton(
              onPressed: _busy
                  ? null
                  : () async {
                      setState(() => _busy = true);
                      await InventoryBaselineFlow.offer(context, widget.provider, afterImport: false);
                      if (!mounted) return;
                      setState(() => _busy = false);
                      await _loadCurrent();
                    },
              child: const Text('USE CURRENT STOCK AS BASELINE', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 11)),
            ),
            if (_current.isNotEmpty)
              OutlinedButton(
                onPressed: _busy ? null : () => _change(clear: false, rebuild: true),
                child: const Text('REBUILD STOCK', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 11)),
              ),
          ]),
          if (_message != null) ...[
            const SizedBox(height: 12),
            Text(_message!, style: TextStyle(fontSize: 12, color: c.secondaryText)),
          ],
        ],
      ),
    );
  }
}
