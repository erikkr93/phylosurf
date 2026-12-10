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

    test('isAndroid reflects defaultTargetPlatform', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(AndroidPlatformBridge.isAndroid, isTrue);

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(AndroidPlatformBridge.isAndroid, isFalse);

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(AndroidPlatformBridge.isAndroid, isFalse);
    });

    test('pickSaveDocumentUri forwards args and normalizes empty results',
        () async {
      final responses = <Object?>[
        'content://com.android.externalstorage.documents/document/cladogram.pdf',
        '   ',
        null,
      ];
      var index = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidPlatformChannel, (call) async {
        calls.add(call);
        if (call.method == 'pickSaveDocumentUri') {
          return responses[index++];
        }
        return null;
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final picked = await AndroidPlatformBridge.pickSaveDocumentUri(
        suggestedName: 'homo_sapiens.pdf',
        mimeType: 'application/pdf',
      );
      final blank = await AndroidPlatformBridge.pickSaveDocumentUri(
        suggestedName: 'homo_sapiens.svg',
        mimeType: 'image/svg+xml',
      );
      final cancelled = await AndroidPlatformBridge.pickSaveDocumentUri(
        suggestedName: 'pan.pdf',
        mimeType: 'application/pdf',
      );
      final emptyArg = await AndroidPlatformBridge.pickSaveDocumentUri(
        suggestedName: '   ',
        mimeType: 'application/pdf',
      );

      expect(
        picked,
        'content://com.android.externalstorage.documents/document/cladogram.pdf',
      );
      expect(blank, isNull);
      expect(cancelled, isNull);
      expect(emptyArg, isNull);
      expect(calls.length, 3);
      expect(calls[0].method, 'pickSaveDocumentUri');
      expect(calls[0].arguments, {
        'suggestedName': 'homo_sapiens.pdf',
        'mimeType': 'application/pdf',
      });
      expect(calls[1].arguments, {
        'suggestedName': 'homo_sapiens.svg',
        'mimeType': 'image/svg+xml',
      });
    });

    test('copyFileToContentUri forwards sourcePath and targetUri', () async {
      final responses = <Object?>[true, false, null];
      var index = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidPlatformChannel, (call) async {
        calls.add(call);
        if (call.method == 'copyFileToContentUri') {
          return responses[index++];
        }
        return null;
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final ok = await AndroidPlatformBridge.copyFileToContentUri(
        sourcePath: '/data/user/0/app/cache/stage.pdf',
        targetUri: 'content://doc/1',
      );
      final failed = await AndroidPlatformBridge.copyFileToContentUri(
        sourcePath: '/data/user/0/app/cache/stage2.pdf',
        targetUri: 'content://doc/2',
      );
      final nullRes = await AndroidPlatformBridge.copyFileToContentUri(
        sourcePath: '/data/user/0/app/cache/stage3.pdf',
        targetUri: 'content://doc/3',
      );
      final invalid = await AndroidPlatformBridge.copyFileToContentUri(
        sourcePath: '',
        targetUri: 'content://doc/4',
      );

      expect(ok, isTrue);
      expect(failed, isFalse);
      expect(nullRes, isFalse);
      expect(invalid, isFalse);
      expect(calls.length, 3);
      expect(calls[0].method, 'copyFileToContentUri');
      expect(calls[0].arguments, {
        'sourcePath': '/data/user/0/app/cache/stage.pdf',
        'targetUri': 'content://doc/1',
      });
    });

    test('openContentUri forwards uri and mimeType', () async {
      final responses = <Object?>[true, false, null];
      var index = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidPlatformChannel, (call) async {
        calls.add(call);
        if (call.method == 'openContentUri') {
          return responses[index++];
        }
        return null;
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final opened = await AndroidPlatformBridge.openContentUri(
        'content://doc/1',
        mimeType: 'application/pdf',
      );
      final failed = await AndroidPlatformBridge.openContentUri(
        'content://doc/2',
        mimeType: 'image/svg+xml',
      );
      final nullRes = await AndroidPlatformBridge.openContentUri(
        'content://doc/3',
        mimeType: 'application/pdf',
      );
      final blankUri = await AndroidPlatformBridge.openContentUri(
        '  ',
        mimeType: 'application/pdf',
      );

      expect(opened, isTrue);
      expect(failed, isFalse);
      expect(nullRes, isFalse);
      expect(blankUri, isFalse);
      expect(calls.length, 3);
      expect(calls[0].method, 'openContentUri');
      expect(calls[0].arguments, {
        'uri': 'content://doc/1',
        'mimeType': 'application/pdf',
      });
    });

    test('shareExportedFile forwards arguments and maps boolean responses',
        () async {
      final responses = <Object?>[true, false, null];
      var index = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidPlatformChannel, (call) async {
        calls.add(call);
        if (call.method == 'shareExportedFile') {
          return responses[index++];
        }
        return null;
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final shared = await AndroidPlatformBridge.shareExportedFile(
        sourcePath: '/cache/stage.pdf',
        fileName: 'cladogram.pdf',
        mimeType: 'application/pdf',
        subject: 'Homo sapiens cladogram',
      );
      final declined = await AndroidPlatformBridge.shareExportedFile(
        sourcePath: '/cache/stage.svg',
        fileName: 'cladogram.svg',
        mimeType: 'image/svg+xml',
      );
      final nullRes = await AndroidPlatformBridge.shareExportedFile(
        sourcePath: '/cache/stage2.pdf',
        fileName: 'cladogram2.pdf',
        mimeType: 'application/pdf',
      );
      final blankFile = await AndroidPlatformBridge.shareExportedFile(
        sourcePath: '/cache/stage.pdf',
        fileName: '',
        mimeType: 'application/pdf',
      );

      expect(shared, isTrue);
      expect(declined, isFalse);
      expect(nullRes, isFalse);
      expect(blankFile, isFalse);
      expect(calls.length, 3);
      expect(calls[0].method, 'shareExportedFile');
      expect(calls[0].arguments, {
        'sourcePath': '/cache/stage.pdf',
        'fileName': 'cladogram.pdf',
        'mimeType': 'application/pdf',
        'subject': 'Homo sapiens cladogram',
      });
      expect(calls[1].arguments, {
        'sourcePath': '/cache/stage.svg',
        'fileName': 'cladogram.svg',
        'mimeType': 'image/svg+xml',
        'subject': null,
      });
    });

    test('export methods are no-ops on non-Android platforms', () async {
      for (final platform in const [
        TargetPlatform.windows,
        TargetPlatform.macOS,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(
          await AndroidPlatformBridge.pickSaveDocumentUri(
            suggestedName: 'tree.pdf',
            mimeType: 'application/pdf',
          ),
          isNull,
        );
        expect(
          await AndroidPlatformBridge.copyFileToContentUri(
            sourcePath: '/tmp/tree.pdf',
            targetUri: 'content://doc/1',
          ),
          isFalse,
        );
        expect(
          await AndroidPlatformBridge.openContentUri(
            'content://doc/1',
            mimeType: 'application/pdf',
          ),
          isFalse,
        );
        expect(
          await AndroidPlatformBridge.shareExportedFile(
            sourcePath: '/tmp/tree.pdf',
            fileName: 'tree.pdf',
            mimeType: 'application/pdf',
            subject: 'Tree',
          ),
          isFalse,
        );
      }
      expect(calls, isEmpty);
    });

    test('export methods handle MissingPluginException gracefully', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidPlatformChannel, null);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(
        await AndroidPlatformBridge.pickSaveDocumentUri(
          suggestedName: 'tree.pdf',
          mimeType: 'application/pdf',
        ),
        isNull,
      );
      expect(
        await AndroidPlatformBridge.copyFileToContentUri(
          sourcePath: '/tmp/tree.pdf',
          targetUri: 'content://doc/1',
        ),
        isFalse,
      );
      expect(
        await AndroidPlatformBridge.openContentUri(
          'content://doc/1',
          mimeType: 'application/pdf',
        ),
        isFalse,
      );
      expect(
        await AndroidPlatformBridge.shareExportedFile(
          sourcePath: '/tmp/tree.pdf',
          fileName: 'tree.pdf',
          mimeType: 'application/pdf',
          subject: 'Tree',
        ),
        isFalse,
      );
    });

    test('export methods handle PlatformException gracefully', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidPlatformChannel, (call) async {
        calls.add(call);
        throw PlatformException(
          code: 'EXPORT_ERROR',
          message: 'Native export handler failed',
        );
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(
        await AndroidPlatformBridge.pickSaveDocumentUri(
          suggestedName: 'tree.pdf',
          mimeType: 'application/pdf',
        ),
        isNull,
      );
      expect(
        await AndroidPlatformBridge.copyFileToContentUri(
          sourcePath: '/tmp/tree.pdf',
          targetUri: 'content://doc/1',
        ),
        isFalse,
      );
      expect(
        await AndroidPlatformBridge.openContentUri(
          'content://doc/1',
          mimeType: 'application/pdf',
        ),
        isFalse,
      );
      expect(
        await AndroidPlatformBridge.shareExportedFile(
          sourcePath: '/tmp/tree.pdf',
          fileName: 'tree.pdf',
          mimeType: 'application/pdf',
          subject: 'Tree',
        ),
        isFalse,
      );
      expect(calls.map((c) => c.method).toList(), [
        'pickSaveDocumentUri',
        'copyFileToContentUri',
        'openContentUri',
        'shareExportedFile',
      ]);
    });
  });
}
