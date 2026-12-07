import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

Future<void> copyTextWithSnackBar(
  BuildContext context,
  String text,
  String successMessage, {
  bool haptic = false,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await Clipboard.setData(ClipboardData(text: text));
    if (haptic) {
      await HapticFeedback.selectionClick();
    }
    if (messenger != null && messenger.mounted) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(successMessage)));
    }
  } catch (_) {
    if (messenger != null && messenger.mounted) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Could not access the clipboard')),
        );
    }
  }
}
