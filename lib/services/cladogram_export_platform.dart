import '../export/cladogram_models.dart';
import 'android_platform_bridge.dart';
import 'macos_platform_bridge.dart';
import 'windows_platform_bridge.dart';

/// Unified cross-platform adapter for native cladogram save, open, reveal,
/// share, and keep-awake actions across Windows, macOS, and Android.
class CladogramExportPlatform {
  const CladogramExportPlatform._();

  static bool get isWindows => WindowsPlatformBridge.isWindows;

  static bool get isMacOS => MacosPlatformBridge.isMacOS;

  static bool get isAndroid => AndroidPlatformBridge.isAndroid;

  static bool get isSupported => isWindows || isMacOS || isAndroid;

  static bool get supportsShareFile => isAndroid;

  static bool get usesContentUriSave => isAndroid;

  static String mimeTypeFor(CladogramExportFormat format) {
    switch (format) {
      case CladogramExportFormat.svg:
        return 'image/svg+xml';
      case CladogramExportFormat.pdf:
        return 'application/pdf';
    }
  }

  static Future<String?> pickSaveTarget({
    required CladogramExportFormat format,
    required String suggestedName,
    required String title,
  }) async {
    if (isWindows) {
      return format == CladogramExportFormat.svg
          ? WindowsPlatformBridge.pickSaveSvgPath(
              suggestedName: suggestedName,
              title: title,
            )
          : WindowsPlatformBridge.pickSavePdfPath(
              suggestedName: suggestedName,
              title: title,
            );
    }
    if (isMacOS) {
      return format == CladogramExportFormat.svg
          ? MacosPlatformBridge.pickSaveSvgPath(
              suggestedName: suggestedName,
              title: title,
            )
          : MacosPlatformBridge.pickSavePdfPath(
              suggestedName: suggestedName,
              title: title,
            );
    }
    if (isAndroid) {
      return AndroidPlatformBridge.pickSaveDocumentUri(
        suggestedName: suggestedName,
        mimeType: mimeTypeFor(format),
      );
    }
    return null;
  }

  static Future<bool> copyFileToContentUri({
    required String sourcePath,
    required String targetUri,
  }) {
    return AndroidPlatformBridge.copyFileToContentUri(
      sourcePath: sourcePath,
      targetUri: targetUri,
    );
  }

  static Future<bool> shareExportedFile({
    required String sourcePath,
    required String fileName,
    required CladogramExportFormat format,
    String? subject,
  }) {
    return AndroidPlatformBridge.shareExportedFile(
      sourcePath: sourcePath,
      fileName: fileName,
      mimeType: mimeTypeFor(format),
      subject: subject,
    );
  }

  static Future<bool> openExportedFile(
    String pathOrUri, {
    required CladogramExportFormat format,
  }) async {
    if (isWindows) {
      return WindowsPlatformBridge.openFile(pathOrUri);
    }
    if (isMacOS) {
      return MacosPlatformBridge.openFile(pathOrUri);
    }
    if (isAndroid) {
      return AndroidPlatformBridge.openContentUri(
        pathOrUri,
        mimeType: mimeTypeFor(format),
      );
    }
    return false;
  }

  static Future<bool> revealExportedFile(String path) async {
    if (isWindows) {
      return WindowsPlatformBridge.revealInExplorer(path);
    }
    if (isMacOS) {
      return MacosPlatformBridge.revealInFinder(path);
    }
    return false;
  }

  static String get postExportActionLabel {
    if (isWindows) return 'Show in Folder';
    if (isMacOS) return 'Show in Finder';
    if (isAndroid) return 'Open';
    return '';
  }

  static Future<void> setKeepAwake(bool enabled) async {
    if (isAndroid) {
      await AndroidPlatformBridge.setKeepScreenOn(enabled);
    } else if (isMacOS) {
      await MacosPlatformBridge.setPreventSleep(enabled);
    }
  }
}
