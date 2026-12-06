import 'package:flutter/foundation.dart';

bool get isMacOSPlatform =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

bool get isDesktopPlatform =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux);

String get monospaceFontFamily => isMacOSPlatform ? 'Menlo' : 'monospace';

const List<String> kMonospaceFontFamilyFallback = [
  'SF Mono',
  'Menlo',
  'Monaco',
  'Consolas',
  'Courier New',
  'monospace',
];

String escapeKeyLabel({bool? isMacOverride}) =>
    (isMacOverride ?? isMacOSPlatform) ? '⎋' : 'Esc';

String formatPlatformShortcut(
  String key, {
  bool primary = false,
  bool shift = false,
  bool alt = false,
  bool control = false,
  bool? isMacOverride,
}) {
  final isMac = isMacOverride ?? isMacOSPlatform;
  if (isMac) {
    final macKey = switch (key.toLowerCase()) {
      'enter' || 'return' => '↩',
      'esc' || 'escape' => '⎋',
      'left' => '←',
      'right' => '→',
      'up' => '↑',
      'down' => '↓',
      'backspace' => '⌫',
      'delete' => '⌦',
      'tab' => '⇥',
      _ => key,
    };
    final buffer = StringBuffer();
    if (control) buffer.write('⌃');
    if (alt) buffer.write('⌥');
    if (shift) buffer.write('⇧');
    if (primary) buffer.write('⌘');
    buffer.write(macKey);
    return buffer.toString();
  }

  final parts = <String>[
    if (primary || control) 'Ctrl',
    if (alt) 'Alt',
    if (shift) 'Shift',
    key,
  ];
  return parts.join('+');
}
