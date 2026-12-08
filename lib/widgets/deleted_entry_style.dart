import 'package:flutter/material.dart';

/// Shared visual styling for Soft-Deleted entries across Entry & Report screens.
/// Guarantees:
/// - Never zeroes out totals or hides line items.
/// - Displays muted text with a thin red strikethrough + a Deleted badge (no glow).
/// - Renders PC / Terminal ID in its own separate badge/column (never inside entry_no).
class DeletedEntryStyle {
  DeletedEntryStyle._();

  static const Color redText = Color(0xFFDC2626);
  static const Color darkRedText = Color(0xFF991B1B);
  static const Color glowBg = Color(0xFFFEF2F2);
  static const Color glowBorder = Color(0xFFFCA5A5);

  /// Deleted rows read as calm grey text; the thin red line carries the "deleted" meaning.
  static const Color mutedText = Color(0xFF6B7280);

  static TextStyle textStyle({
    bool isDeleted = false,
    double fontSize = 11.5,
    FontWeight fontWeight = FontWeight.bold,
    Color? color,
  }) {
    if (!isDeleted) {
      return TextStyle(
        fontSize: fontSize,
        fontWeight: fontWeight,
        color: color ?? Colors.black87,
      );
    }
    return TextStyle(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: mutedText,
      decoration: TextDecoration.lineThrough,
      decorationColor: const Color(0xFFEF4444),
      decorationThickness: 1.0,
    );
  }

  /// Wraps a row with a soft tint when deleted (no glow, no extra line: the text itself is struck through).
  static Widget strikethroughRow({
    required Widget child,
    bool isDeleted = false,
  }) {
    if (!isDeleted) return child;
    return Container(
      color: const Color(0xFFF9FAFB),
      child: child,
    );
  }

  /// Separate PC / Terminal column badge (never merged into entry_no).
  static Widget terminalBadge(
    String? terminalId, {
    bool isDeleted = false,
    bool compact = true,
  }) {
    final t = (terminalId ?? '').trim();
    if (t.isEmpty) {
      return const SizedBox.shrink();
    }
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 4 : 6,
        vertical: compact ? 1 : 2,
      ),
      decoration: BoxDecoration(
        color: isDeleted ? const Color(0xFFFEE2E2) : Colors.blueGrey.shade50,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: isDeleted ? glowBorder : Colors.blueGrey.shade200,
          width: 0.8,
        ),
      ),
      child: Text(
        t,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: compact ? 9 : 10,
          fontWeight: FontWeight.bold,
          color: isDeleted ? darkRedText : Colors.blueGrey.shade800,
          decoration: isDeleted ? TextDecoration.lineThrough : null,
          decorationColor: const Color(0xFFEF4444),
        ),
      ),
    );
  }

  static Widget deletedBadge({bool compact = true}) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 4 : 6,
        vertical: compact ? 1 : 2,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF991B1B),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        'Deleted',
        style: TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.bold,
          fontSize: compact ? 8.5 : 10,
        ),
      ),
    );
  }

  /// Full-width entry banner when viewing a soft-deleted entry.
  /// Allows immediate Edit (no PIN) to modify and restore the entry.
  static Widget deletedEntryBanner({
    required String label,
    required String entryNo,
    String? terminalId,
    VoidCallback? onEditRestore,
  }) {
    final pcText = (terminalId != null && terminalId.trim().isNotEmpty)
        ? ' • PC: ${terminalId.trim()}'
        : '';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
      decoration: const BoxDecoration(
        color: Color(0xFF7F1D1D),
      ),
      child: Row(
        children: [
          const Icon(Icons.delete_forever_rounded, color: Colors.amberAccent, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'DELETED ENTRY: $label #$entryNo$pcText — Click Edit (no PIN required) to modify & restore. Print / PDF / Save / Delete are locked.',
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 12.5,
              ),
            ),
          ),
          const SizedBox(width: 8),
          deletedBadge(compact: false),
          if (onEditRestore != null) ...[
            const SizedBox(width: 10),
            ElevatedButton.icon(
              onPressed: onEditRestore,
              icon: const Icon(Icons.edit_document, size: 15),
              label: const Text('Edit / Restore', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange.shade600,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                minimumSize: Size.zero,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
