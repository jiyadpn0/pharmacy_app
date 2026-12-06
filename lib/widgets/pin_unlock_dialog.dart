import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/app_provider.dart';
import '../providers/pharmacy_provider.dart';
import '../utils/theme_constants.dart';

class PinUnlockDialog {
  /// Returns [true] if the PIN is correct, [false] if canceled or incorrect.
  static Future<bool> show(
      BuildContext context,
      PharmacyProvider provider, {
        String title = "Authentication Required",
        String message = "Enter Master Password to proceed.",
      }) async {

    // If no password is set in the system yet, show a setup warning with direct navigation
    if (provider.masterPassword.isEmpty) {
      bool? goToSettings = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.lock_reset_rounded, color: Colors.orange),
              SizedBox(width: 10),
              Text("Security PIN Required"),
            ],
          ),
          content: const Text(
              "This action is protected by a Security PIN, but no Master PIN is currently set.\n\nWould you like to open Security Settings to set up a Master PIN now?"),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text("CANCEL", style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
              child: const Text("OPEN SETTINGS", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      );
      if (goToSettings == true && context.mounted) {
        Provider.of<AppProvider>(context, listen: false).openSecuritySettings();
      }
      return false;
    }

    return await showDialog<bool>(
          context: context,
          barrierDismissible: false, // Force them to enter PIN or hit Cancel
          builder: (ctx) => _PinUnlockDialogContent(
            provider: provider,
            title: title,
            message: message,
          ),
        ) ??
        false;
  }
}

class _PinUnlockDialogContent extends StatefulWidget {
  final PharmacyProvider provider;
  final String title;
  final String message;

  const _PinUnlockDialogContent({
    required this.provider,
    required this.title,
    required this.message,
  });

  @override
  State<_PinUnlockDialogContent> createState() => _PinUnlockDialogContentState();
}

class _PinUnlockDialogContentState extends State<_PinUnlockDialogContent> {
  final TextEditingController _pinCtrl = TextEditingController();
  String _errorText = "";

  @override
  void dispose() {
    _pinCtrl.dispose();
    super.dispose();
  }

  void _submit(String value) {
    if (widget.provider.verifyMasterPin(value)) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _errorText = "Incorrect password";
      });
      _pinCtrl.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          const Icon(Icons.lock_person_rounded, color: Colors.redAccent),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              widget.title,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.message,
                style: TextStyle(color: Colors.grey.shade700, fontSize: 14),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _pinCtrl,
                obscureText: true,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: "Enter PIN / Password",
                  errorText: _errorText.isNotEmpty ? _errorText : null,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  filled: true,
                  fillColor: Colors.grey.shade50,
                  prefixIcon: const Icon(Icons.key_rounded, color: Colors.blueGrey),
                ),
                onSubmitted: _submit,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text(
            "CANCEL",
            style: TextStyle(color: Colors.grey, fontWeight: FontWeight.bold),
          ),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
          onPressed: () => _submit(_pinCtrl.text),
          child: const Text(
            "UNLOCK",
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}
