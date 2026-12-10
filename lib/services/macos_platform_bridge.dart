import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const MethodChannel kMacosPlatformChannel = MethodChannel(
  'phylosurf/macos_platform',
);

class MacosPlatformBridge {
  const MacosPlatformBridge._();

  static const String channelName = 'phylosurf/macos_platform';
  static const MethodChannel channel = kMacosPlatformChannel;

  static bool get _isMacOS =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  static bool get isMacOS => _isMacOS;

  static Future<void> setWindowTitle(String title) async {
    if (!_isMacOS) return;
    try {
      await channel.invokeMethod<void>('setWindowTitle', {'title': title});
    } on MissingPluginException {
      // No native handler registered (e.g. tests or non-macOS embedder).
    } on PlatformException {
      // Non-fatal window title update failure; ignore gracefully.
    }
  }

  static Future<bool> revealInFinder(String path) async {
    if (!_isMacOS || path.isEmpty) return false;
    try {
      final handled = await channel.invokeMethod<bool>('revealInFinder', {
        'path': path,
      });
      return handled == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<String?> pickSavePdfPath({
    required String suggestedName,
    String title = 'Export Cladogram as PDF',
  }) async {
    if (!_isMacOS) return null;
    try {
      final path = await channel.invokeMethod<String>('savePdfFile', {
        'suggestedName': suggestedName,
        'title': title,
      });
      if (path == null || path.trim().isEmpty) return null;
      return path;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<String?> pickSaveSvgPath({
    required String suggestedName,
    String title = 'Export Cladogram as SVG',
  }) async {
    if (!_isMacOS) return null;
    try {
      final path = await channel.invokeMethod<String>('saveSvgFile', {
        'suggestedName': suggestedName,
        'title': title,
      });
      if (path == null || path.trim().isEmpty) return null;
      return path;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> openFile(String path) async {
    if (!_isMacOS || path.trim().isEmpty) return false;
    try {
      final handled = await channel.invokeMethod<bool>('openFile', {
        'path': path,
      });
      return handled == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> closeWindow() async {
    if (!_isMacOS) return;
    try {
      await channel.invokeMethod<void>('closeWindow');
    } on MissingPluginException {
      // No native handler registered (e.g. tests or non-macOS embedder).
    } on PlatformException {
      // Non-fatal close failure; ignore gracefully.
    }
  }

  static Future<void> showWindow() async {
    if (!_isMacOS) return;
    try {
      await channel.invokeMethod<void>('showWindow');
    } on MissingPluginException {
      // No native handler registered (e.g. tests or non-macOS embedder).
    } on PlatformException {
      // Non-fatal show window failure; ignore gracefully.
    }
  }

  static Future<void> setPreventSleep(bool enabled) async {
    if (!_isMacOS) return;
    try {
      await channel.invokeMethod<void>('setPreventSleep', {'enabled': enabled});
    } on MissingPluginException {
      // No native handler registered (e.g. tests or non-macOS embedder).
    } on PlatformException {
      // Non-fatal sleep assertion failure; ignore gracefully.
    }
  }

  static Future<bool> shareText(String text, {Rect? anchorRect}) async {
    if (!_isMacOS || text.trim().isEmpty) return false;
    try {
      final args = <String, Object>{'text': text};
      if (anchorRect != null &&
          anchorRect.left.isFinite &&
          anchorRect.top.isFinite &&
          anchorRect.width.isFinite &&
          anchorRect.height.isFinite) {
        args['x'] = anchorRect.left;
        args['y'] = anchorRect.top;
        args['width'] = anchorRect.width;
        args['height'] = anchorRect.height;
      }
      final handled = await channel.invokeMethod<bool>('shareText', args);
      return handled == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
