import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../utils/theme_constants.dart';

/// Single row widget for shortcut cheat sheet
class ShortcutRowWidget extends StatelessWidget {
  final String keyCombo;
  final String description;

  const ShortcutRowWidget(this.keyCombo, this.description, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: c.isDark ? Colors.blue.withValues(alpha: 0.18) : Colors.blue.shade50,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: c.isDark ? Colors.blue.shade400 : Colors.blue.shade200),
            ),
            child: Text(
              keyCombo,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 12,
                color: c.isDark ? Colors.lightBlueAccent : Colors.blue.shade800,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              description,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: c.primaryText),
            ),
          ),
        ],
      ),
    );
  }
}

/// Dialog presenting all POS keyboard shortcuts matching actual SalesScreen bindings
class SalesShortcutCheatSheetDialog extends StatelessWidget {
  const SalesShortcutCheatSheetDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => const SalesShortcutCheatSheetDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
          Navigator.of(context).maybePop();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Dialog(
        backgroundColor: c.cardBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: c.border),
        ),
        child: Container(
          width: 480,
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.keyboard_outlined, size: 28, color: Colors.blueAccent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      "POS Hotkeys & Shortcuts Cheat-Sheet",
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: c.primaryText),
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close, color: c.secondaryText),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              Divider(height: 16, color: c.border),
              SizedBox(
                height: 380,
                child: ListView(
                  children: const [
                    ShortcutRowWidget("F1", "New Invoice / Reset Form"),
                    ShortcutRowWidget("Shift + F1 / Ctrl + F1", "Show Hotkeys Cheat-Sheet"),
                    ShortcutRowWidget("F2 / F7", "Focus Patient / Customer Name"),
                    ShortcutRowWidget("F3", "Wholesale Stock Directory"),
                    ShortcutRowWidget("F4", "Jump to Product Item Grid"),
                    ShortcutRowWidget("F5 / Shift + F2", "Substitute Generic Salt Finder"),
                    ShortcutRowWidget("F6 / F10", "Save Invoice (New Record)"),
                    ShortcutRowWidget("F8", "Focus Cash Received Amount"),
                    ShortcutRowWidget("F9", "Invoice PDF Preview & Export"),
                    ShortcutRowWidget("F11", "Hold Billing Session & Switch Workspace"),
                    ShortcutRowWidget("F12", "Express Save & Print Bill"),
                    ShortcutRowWidget("Ctrl + Q", "Dynamic UPI Payment QR Checkout"),
                    ShortcutRowWidget("Ctrl + D", "Quick Repeat Previous Bill (Clone Items)"),
                    ShortcutRowWidget("Ctrl + 1", "Product Purchase History"),
                    ShortcutRowWidget("Ctrl + 2", "Product Sales History"),
                    ShortcutRowWidget("Ctrl + L", "Product Stock Movement Ledger"),
                    ShortcutRowWidget("Ctrl + Z", "Undo Last Grid Action"),
                    ShortcutRowWidget("Ctrl + Del", "Delete Selected Grid Row"),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text("Close (Esc)"),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
