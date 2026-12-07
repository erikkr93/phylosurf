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
}
