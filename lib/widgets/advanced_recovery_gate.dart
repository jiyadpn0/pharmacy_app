import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/pharmacy_provider.dart';
import 'pin_unlock_dialog.dart';

/// Keeps rarely needed, high-impact tools (full export / import / purge) out of sight.
/// Collapsed by default; opening it asks for the owner's Master PIN.
class AdvancedRecoveryGate extends StatefulWidget {
  final Widget child;
  const AdvancedRecoveryGate({super.key, required this.child});

  @override
  State<AdvancedRecoveryGate> createState() => _AdvancedRecoveryGateState();
}

class _AdvancedRecoveryGateState extends State<AdvancedRecoveryGate> {
  bool _open = false;

  Future<void> _unlock() async {
    final provider = Provider.of<PharmacyProvider>(context, listen: false);
    final ok = await PinUnlockDialog.show(
      context,
      provider,
      title: 'Advanced recovery tools',
      message: 'These tools can overwrite shared data. Enter the Master PIN to continue.',
    );
    if (ok && mounted) setState(() => _open = true);
  }

  @override
  Widget build(BuildContext context) {
    if (_open) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => setState(() => _open = false),
              icon: const Icon(Icons.lock_outline_rounded, size: 16),
              label: const Text('HIDE ADVANCED RECOVERY TOOLS'),
            ),
          ),
          widget.child,
        ],
      );
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade400),
      ),
      child: Row(
        children: [
          const Icon(Icons.lock_outline_rounded, size: 20),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Advanced recovery tools (full export / import). Not needed for daily work: the app syncs automatically.',
              style: TextStyle(fontSize: 12),
            ),
          ),
          const SizedBox(width: 10),
          OutlinedButton(onPressed: _unlock, child: const Text('SHOW (PIN)')),
        ],
      ),
    );
  }
}
