import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/services/android_platform_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AndroidPlatformBridge', () {
    late List<MethodCall> calls;

    setUp(() {
      calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidPlatformChannel, (call) async {
        calls.add(call);
        if (call.method == 'shareText') {
          return true;
        }
        return null;
      });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidPlatformChannel, null);
    });

    test('exposes top-level and class channel constants', () {
      expect(AndroidPlatformBridge.channelName, 'phylosurf/android_platform');
      expect(AndroidPlatformBridge.channel, same(kAndroidPlatformChannel));
      expect(kAndroidPlatformChannel.name, AndroidPlatformBridge.channelName);
    });

    test('dispatches setKeepScreenOn(true) and setKeepScreenOn(false) on Android',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await AndroidPlatformBridge.setKeepScreenOn(true);
        await AndroidPlatformBridge.setKeepScreenOn(false);

        expect(calls.map((c) => c.method).toList(), [
          'setKeepScreenOn',
          'setKeepScreenOn',
        ]);
        expect(calls[0].arguments, {'enabled': true});
        expect(calls[1].arguments, {'enabled': false});
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test('shareText forwards text and subject and maps boolean responses',
        () async {
      final nextResult = <Object?>[true, false, null];
      var resultIndex = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidPlatformChannel, (call) async {
        calls.add(call);
        if (call.method == 'shareText') {
          return nextResult[resultIndex++];
        }
        return null;
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final sharedWithSubject = await AndroidPlatformBridge.shareText(
          'Homo sapiens (human) — TaxID 9606',
          subject: 'Homo sapiens',
        );
        final sharedDeclined = await AndroidPlatformBridge.shareText(
          'Pan troglodytes',
        );
        final sharedNullResponse = await AndroidPlatformBridge.shareText(
          'Gorilla gorilla',
          subject: 'Western gorilla',
        );

        expect(sharedWithSubject, isTrue);
        expect(sharedDeclined, isFalse);
        expect(sharedNullResponse, isFalse);
        expect(calls.length, 3);
        expect(calls[0].method, 'shareText');
        expect(calls[0].arguments, {
          'text': 'Homo sapiens (human) — TaxID 9606',
          'subject': 'Homo sapiens',
        });
        expect(calls[1].method, 'shareText');
        expect(calls[1].arguments, {
          'text': 'Pan troglodytes',
          'subject': null,
        });
        expect(calls[2].method, 'shareText');
        expect(calls[2].arguments, {
          'text': 'Gorilla gorilla',
          'subject': 'Western gorilla',
        });
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test('is a no-op on non-Android platforms without invoking channel',
        () async {
      for (final platform in const [
        TargetPlatform.windows,
        TargetPlatform.macOS,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        try {
          await AndroidPlatformBridge.setKeepScreenOn(true);
          await AndroidPlatformBridge.setKeepScreenOn(false);
          final shared = await AndroidPlatformBridge.shareText(
            'Homo sapiens',
            subject: 'Human',
          );
          expect(shared, isFalse);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      }
      expect(calls, isEmpty);
    });

    test('handles MissingPluginException gracefully without throwing',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidPlatformChannel, null);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await AndroidPlatformBridge.setKeepScreenOn(true);
        final shared = await AndroidPlatformBridge.shareText(
          'Homo sapiens',
          subject: 'Human',
        );
        expect(shared, isFalse);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test('handles PlatformException gracefully without throwing', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidPlatformChannel, (call) async {
        calls.add(call);
        throw PlatformException(
          code: 'UNAVAILABLE',
          message: 'Native share handler failed',
        );
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await AndroidPlatformBridge.setKeepScreenOn(true);
        final shared = await AndroidPlatformBridge.shareText(
          'Homo sapiens',
          subject: 'Human',
        );
        expect(shared, isFalse);
        expect(calls.map((c) => c.method).toList(), [
          'setKeepScreenOn',
          'shareText',
        ]);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}
