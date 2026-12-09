import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const MethodChannel kWindowsPlatformChannel = MethodChannel(
  'phylosurf/windows_platform',
);

/// Bridge to native Windows runner capabilities (IFileSaveDialog, ShellExecute).
class WindowsPlatformBridge {
  const WindowsPlatformBridge._();

  static const String channelName = 'phylosurf/windows_platform';
  static const MethodChannel channel = kWindowsPlatformChannel;

  static bool get isWindows =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// Opens the native Windows Save File dialog configured for `.pdf` files.
  /// Returns the selected absolute file path, or `null` if cancelled or
  /// unavailable.
  static Future<String?> pickSavePdfPath({
    required String suggestedName,
    String title = 'Export Cladogram as PDF',
  }) async {
    if (!isWindows) return null;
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

  /// Opens the native Windows Save File dialog configured for `.svg` files.
  /// Returns the selected absolute file path, or `null` if cancelled or
  /// unavailable.
  static Future<String?> pickSaveSvgPath({
    required String suggestedName,
    String title = 'Export Cladogram as SVG',
  }) async {
    if (!isWindows) return null;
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

  /// Opens [path] with the user's default Windows PDF viewer.
  static Future<bool> openFile(String path) async {
    if (!isWindows || path.trim().isEmpty) return false;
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

  /// Reveals [path] in Windows File Explorer.
  static Future<bool> revealInExplorer(String path) async {
    if (!isWindows || path.trim().isEmpty) return false;
    try {
      final handled = await channel.invokeMethod<bool>('revealInExplorer', {
        'path': path,
      });
      return handled == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
