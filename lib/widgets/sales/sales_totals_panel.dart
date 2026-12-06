import 'package:flutter/material.dart';
import '../../utils/theme_constants.dart';

/// Clean, responsive widget displaying invoice totals, tax summaries, and grand total.
class SalesTotalsPanel extends StatelessWidget {
  final double subTotal;
  final double gstAmount;
  final double discountAmount;
  final double roundOff;
  final double grandTotal;
  final int itemCount;

  const SalesTotalsPanel({
    super.key,
    required this.subTotal,
    required this.gstAmount,
    required this.discountAmount,
    required this.roundOff,
    required this.grandTotal,
    required this.itemCount,
  });

  Widget _buildSummaryRow(AppThemeColors c, String label, String value, {bool isBold = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: isBold ? 14 : 12,
              fontWeight: isBold ? FontWeight.bold : FontWeight.w500,
              color: color ?? c.secondaryText,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: isBold ? 14 : 12,
              fontWeight: isBold ? FontWeight.bold : FontWeight.w600,
              color: color ?? c.primaryText,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.cardBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: c.isDark ? 0.25 : 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                "BILL SUMMARY",
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.secondaryText, letterSpacing: 0.5),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: c.isDark ? Colors.blue.withValues(alpha: 0.2) : Colors.blue.shade50,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  "$itemCount Items",
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: c.isDark ? Colors.lightBlueAccent : Colors.blueAccent,
                  ),
                ),
              ),
            ],
          ),
          Divider(height: 16, color: c.border),
          _buildSummaryRow(c, "Subtotal", "₹${subTotal.toStringAsFixed(2)}"),
          _buildSummaryRow(c, "GST Tax", "₹${gstAmount.toStringAsFixed(2)}"),
          if (discountAmount > 0)
            _buildSummaryRow(
              c,
              "Discount",
              "-₹${discountAmount.toStringAsFixed(2)}",
              color: c.isDark ? Colors.greenAccent : Colors.green.shade700,
            ),
          if (roundOff != 0)
            _buildSummaryRow(c, "Round Off", "₹${roundOff.toStringAsFixed(2)}"),
          Divider(height: 16, color: c.border),
          _buildSummaryRow(
            c,
            "GRAND TOTAL",
            "₹${grandTotal.toStringAsFixed(2)}",
            isBold: true,
            color: c.isDark ? Colors.lightBlueAccent : Colors.blue.shade900,
          ),
        ],
      ),
    );
  }
}
