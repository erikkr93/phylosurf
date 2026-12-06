import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class AndroidPlatformBridge {
  const AndroidPlatformBridge._();

  static const String channelName = 'phylosurf/android_platform';
  static const MethodChannel _channel = MethodChannel(channelName);

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<void> setKeepScreenOn(bool enabled) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('setKeepScreenOn', {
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
      final handled = await _channel.invokeMethod<bool>('shareText', {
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
}
