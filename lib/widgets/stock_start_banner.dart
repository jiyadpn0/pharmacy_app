import 'package:flutter/material.dart';
import '../services/supabase_sync_service.dart';

/// Shown on entry windows when the entry date is before the stock start date:
/// the entry is saved for accounts only and stock quantities will not change.
class StockStartBanner extends StatefulWidget {
  final DateTime date;
  const StockStartBanner({super.key, required this.date});

  @override
  State<StockStartBanner> createState() => _StockStartBannerState();
}

class _StockStartBannerState extends State<StockStartBanner> {
  @override
  void initState() {
    super.initState();
    SupabaseSyncService.loadStockStartDateLocal();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: SupabaseSyncService.stockStartDate,
      builder: (context, start, _) {
        if (start.isEmpty) return const SizedBox.shrink();
        final d = widget.date;
        final entry = '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
        if (entry.compareTo(start) >= 0) return const SizedBox.shrink();
        return Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.orange.withValues(alpha: 0.15),
            border: Border.all(color: Colors.orange),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(children: [
            const Icon(Icons.info_outline, size: 16, color: Colors.orange),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Accounts only: this entry is dated before the stock start date ($start). Stock will not change.',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Colors.orange),
              ),
            ),
          ]),
        );
      },
    );
  }
}
