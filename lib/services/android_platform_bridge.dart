import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const MethodChannel kAndroidPlatformChannel = MethodChannel(
  'phylosurf/android_platform',
);

class AndroidPlatformBridge {
  const AndroidPlatformBridge._();

  static const String channelName = 'phylosurf/android_platform';
  static const MethodChannel channel = kAndroidPlatformChannel;

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool get isAndroid => _isAndroid;

  static Future<void> setKeepScreenOn(bool enabled) async {
    if (!_isAndroid) return;
    try {
      await channel.invokeMethod<void>('setKeepScreenOn', {
        'enabled': enabled,
      });
    } on MissingPluginException {
      // No native handler registered (e.g. tests or non-Android embedder).
    } on PlatformException {
      // Non-fatal window flag failure; ignore gracefully.
    }
  }

  static Future<bool> shareText(String text, {String? subject}) async {
    if (!_isAndroid) return false;
    try {
      final handled = await channel.invokeMethod<bool>('shareText', {
        'text': text,
        'subject': subject,
      });
      return handled == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<String?> pickSaveDocumentUri({
    required String suggestedName,
    required String mimeType,
  }) async {
    if (!_isAndroid || suggestedName.trim().isEmpty || mimeType.trim().isEmpty) {
      return null;
    }
    try {
      final uri = await channel.invokeMethod<String>('pickSaveDocumentUri', {
        'suggestedName': suggestedName,
        'mimeType': mimeType,
      });
      if (uri == null || uri.trim().isEmpty) return null;
      return uri;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> copyFileToContentUri({
    required String sourcePath,
    required String targetUri,
  }) async {
    if (!_isAndroid || sourcePath.trim().isEmpty || targetUri.trim().isEmpty) {
      return false;
    }
    try {
      final copied = await channel.invokeMethod<bool>('copyFileToContentUri', {
        'sourcePath': sourcePath,
        'targetUri': targetUri,
      });
      return copied == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> openContentUri(
    String uri, {
    required String mimeType,
  }) async {
    if (!_isAndroid || uri.trim().isEmpty || mimeType.trim().isEmpty) {
      return false;
    }
    try {
      final opened = await channel.invokeMethod<bool>('openContentUri', {
        'uri': uri,
        'mimeType': mimeType,
      });
      return opened == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> shareExportedFile({
    required String sourcePath,
    required String fileName,
    required String mimeType,
    String? subject,
  }) async {
    if (!_isAndroid ||
        sourcePath.trim().isEmpty ||
        fileName.trim().isEmpty ||
        mimeType.trim().isEmpty) {
      return false;
    }
    try {
      final shared = await channel.invokeMethod<bool>('shareExportedFile', {
        'sourcePath': sourcePath,
        'fileName': fileName,
        'mimeType': mimeType,
        'subject': subject,
      });
      return shared == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
