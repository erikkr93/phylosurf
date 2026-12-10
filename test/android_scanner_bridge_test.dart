import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ncbi_taxonomy_explorer/scanner/ocr_models.dart';
import 'package:ncbi_taxonomy_explorer/services/android_scanner_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AndroidScannerBridge', () {
    late AndroidScannerBridge bridge;
    late List<MethodCall> calls;

    setUp(() {
      bridge = const AndroidScannerBridge();
      calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidScannerControlChannel, (call) async {
        calls.add(call);
        return null;
      });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidScannerControlChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(kAndroidScannerFramesChannel, null);
    });

    test('exposes channel and view type constants', () {
      expect(
        AndroidScannerBridge.previewViewType,
        'phylosurf/scanner_preview',
      );
      expect(
        AndroidScannerBridge.controlChannelName,
        'phylosurf/scanner_control',
      );
      expect(
        AndroidScannerBridge.framesChannelName,
        'phylosurf/scanner_frames',
      );
      expect(
        kAndroidScannerControlChannel.name,
        AndroidScannerBridge.controlChannelName,
      );
      expect(
        kAndroidScannerFramesChannel.name,
        AndroidScannerBridge.framesChannelName,
      );
    });

    test('isAndroidScannerSupported reflects target platform', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(isAndroidScannerSupported, isTrue);

      for (final platform in const [
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
        TargetPlatform.iOS,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(isAndroidScannerSupported, isFalse);
      }
    });

    test('parses permission states including unknown and null fallback', () {
      expect(
        AndroidScannerBridge.parsePermissionState('granted'),
        CameraPermissionState.granted,
      );
      expect(
        AndroidScannerBridge.parsePermissionState('denied'),
        CameraPermissionState.denied,
      );
      expect(
        AndroidScannerBridge.parsePermissionState('permanentlyDenied'),
        CameraPermissionState.permanentlyDenied,
      );
      expect(
        AndroidScannerBridge.parsePermissionState('unavailable'),
        CameraPermissionState.unavailable,
      );
      expect(
        AndroidScannerBridge.parsePermissionState('unexpected'),
        CameraPermissionState.unavailable,
      );
      expect(
        AndroidScannerBridge.parsePermissionState(null),
        CameraPermissionState.unavailable,
      );
    });

    test('checkPermission and requestPermission dispatch and map responses',
        () async {
      final checkResponses = <String?>[
        'granted',
        'denied',
        'permanentlyDenied',
        'unavailable',
        null,
      ];
      final requestResponses = <String?>[
        'granted',
        'denied',
        'permanentlyDenied',
      ];
      var checkIdx = 0;
      var requestIdx = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidScannerControlChannel, (call) async {
        calls.add(call);
        if (call.method == 'checkCameraPermission') {
          return checkResponses[checkIdx++];
        }
        if (call.method == 'requestCameraPermission') {
          return requestResponses[requestIdx++];
        }
        return null;
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(await bridge.checkPermission(), CameraPermissionState.granted);
      expect(await bridge.checkPermission(), CameraPermissionState.denied);
      expect(
        await bridge.checkPermission(),
        CameraPermissionState.permanentlyDenied,
      );
      expect(
        await bridge.checkPermission(),
        CameraPermissionState.unavailable,
      );
      expect(
        await bridge.checkPermission(),
        CameraPermissionState.unavailable,
      );

      expect(await bridge.requestPermission(), CameraPermissionState.granted);
      expect(await bridge.requestPermission(), CameraPermissionState.denied);
      expect(
        await bridge.requestPermission(),
        CameraPermissionState.permanentlyDenied,
      );

      expect(calls.map((c) => c.method).toList(), [
        'checkCameraPermission',
        'checkCameraPermission',
        'checkCameraPermission',
        'checkCameraPermission',
        'checkCameraPermission',
        'requestCameraPermission',
        'requestCameraPermission',
        'requestCameraPermission',
      ]);
    });

    test('openAppSettings and setTorch map boolean results cleanly', () async {
      final openResults = <Object?>[true, false, null];
      final torchResults = <Object?>[true, false, null];
      var openIdx = 0;
      var torchIdx = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidScannerControlChannel, (call) async {
        calls.add(call);
        if (call.method == 'openAppSettings') {
          return openResults[openIdx++];
        }
        if (call.method == 'setTorch') {
          return torchResults[torchIdx++];
        }
        return null;
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(await bridge.openAppSettings(), isTrue);
      expect(await bridge.openAppSettings(), isFalse);
      expect(await bridge.openAppSettings(), isFalse);

      expect(await bridge.setTorch(true), isTrue);
      expect(await bridge.setTorch(false), isFalse);
      expect(await bridge.setTorch(true), isFalse);

      expect(calls[3].method, 'setTorch');
      expect(calls[3].arguments, {'enabled': true});
      expect(calls[4].method, 'setTorch');
      expect(calls[4].arguments, {'enabled': false});
      expect(calls[5].method, 'setTorch');
      expect(calls[5].arguments, {'enabled': true});
    });

    test('setPaused, focusAt, and setZoomRatio dispatch expected payloads',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await bridge.setPaused(true);
      await bridge.setPaused(false);
      await bridge.focusAt(0.25, 0.75);
      await bridge.focusAt(-0.4, 1.8);
      await bridge.focusAt(double.nan, 0.5);
      await bridge.setZoomRatio(2.5);
      await bridge.setZoomRatio(0.0);
      await bridge.setZoomRatio(double.infinity);

      expect(calls.map((c) => c.method).toList(), [
        'setPaused',
        'setPaused',
        'focusAt',
        'focusAt',
        'setZoom',
      ]);
      expect(calls[0].arguments, {'paused': true});
      expect(calls[1].arguments, {'paused': false});
      expect(calls[2].arguments, {'x': 0.25, 'y': 0.75});
      expect(calls[3].arguments, {'x': 0.0, 'y': 1.0});
      expect(calls[4].arguments, {'zoomRatio': 2.5});
    });

    test('frames stream deserializes OcrFrame hierarchy from EventChannel',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
        kAndroidScannerFramesChannel,
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            events.success('ignored-non-map-event');
            events.success(<String, Object?>{
              'timestampMs': 1700000123456,
              'blocks': <Object?>[
                <String, Object?>{
                  'text': 'Homo sapiens',
                  'box': <String, Object?>{
                    'left': 0.1,
                    'top': 0.2,
                    'right': 0.6,
                    'bottom': 0.35,
                  },
                  'lines': <Object?>[
                    <String, Object?>{
                      'text': 'Homo sapiens',
                      'box': <String, Object?>{
                        'left': 0.1,
                        'top': 0.2,
                        'right': 0.6,
                        'bottom': 0.35,
                      },
                      'tokens': <Object?>[
                        <String, Object?>{
                          'text': 'Homo',
                          'box': <String, Object?>{
                            'left': 0.1,
                            'top': 0.2,
                            'right': 0.3,
                            'bottom': 0.35,
                          },
                        },
                        <String, Object?>{
                          'text': 'sapiens',
                          'box': <String, Object?>{
                            'left': 0.32,
                            'top': 0.2,
                            'right': 0.6,
                            'bottom': 0.35,
                          },
                        },
                      ],
                    },
                  ],
                },
              ],
            });
            events.endOfStream();
          },
        ),
      );

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final emitted = await bridge.frames.toList();

      expect(emitted, hasLength(1));
      final frame = emitted.single;
      expect(frame.timestampMs, 1700000123456);
      expect(frame.blocks, hasLength(1));

      final block = frame.blocks.single;
      expect(block.text, 'Homo sapiens');
      expect(
        block.box,
        NormalizedRect(left: 0.1, top: 0.2, right: 0.6, bottom: 0.35),
      );
      expect(block.lines, hasLength(1));

      final line = block.lines.single;
      expect(line.text, 'Homo sapiens');
      expect(line.tokens, hasLength(2));
      expect(line.tokens[0].text, 'Homo');
      expect(
        line.tokens[0].box,
        NormalizedRect(left: 0.1, top: 0.2, right: 0.3, bottom: 0.35),
      );
      expect(line.tokens[1].text, 'sapiens');
      expect(
        line.tokens[1].box,
        NormalizedRect(left: 0.32, top: 0.2, right: 0.6, bottom: 0.35),
      );
    });

    test('frames stream suppresses PlatformException and MissingPluginException',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      // Unmocked EventChannel produces MissingPluginException on listen.
      final missingPluginFrames = await bridge.frames.toList().timeout(
            const Duration(seconds: 1),
            onTimeout: () => <OcrFrame>[],
          );
      expect(missingPluginFrames, isEmpty);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
        kAndroidScannerFramesChannel,
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            events.error(code: 'CAMERA_ERROR', message: 'Camera unavailable');
            events.endOfStream();
          },
        ),
      );

      final platformErrorFrames = await bridge.frames.toList();
      expect(platformErrorFrames, isEmpty);
    });

    test('is a safe no-op on non-Android platforms without invoking channels',
        () async {
      var streamListened = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
        kAndroidScannerFramesChannel,
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            streamListened = true;
            events.endOfStream();
          },
        ),
      );

      for (final platform in const [
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
        TargetPlatform.iOS,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(
          await bridge.checkPermission(),
          CameraPermissionState.unavailable,
        );
        expect(
          await bridge.requestPermission(),
          CameraPermissionState.unavailable,
        );
        expect(await bridge.openAppSettings(), isFalse);
        expect(await bridge.setTorch(true), isFalse);
        await bridge.setPaused(true);
        await bridge.focusAt(0.5, 0.5);
        await bridge.setZoomRatio(2.0);
        expect(await bridge.frames.toList(), isEmpty);
      }

      expect(calls, isEmpty);
      expect(streamListened, isFalse);
    });

    test('handles MissingPluginException gracefully across all control calls',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidScannerControlChannel, null);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(
        await bridge.checkPermission(),
        CameraPermissionState.unavailable,
      );
      expect(
        await bridge.requestPermission(),
        CameraPermissionState.unavailable,
      );
      expect(await bridge.openAppSettings(), isFalse);
      expect(await bridge.setTorch(true), isFalse);
      await bridge.setPaused(true);
      await bridge.focusAt(0.5, 0.5);
      await bridge.setZoomRatio(1.5);
    });

    test('handles PlatformException gracefully across all control calls',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kAndroidScannerControlChannel, (call) async {
        calls.add(call);
        throw PlatformException(
          code: 'SCANNER_ERROR',
          message: 'Simulated failure',
        );
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(
        await bridge.checkPermission(),
        CameraPermissionState.unavailable,
      );
      expect(
        await bridge.requestPermission(),
        CameraPermissionState.unavailable,
      );
      expect(await bridge.openAppSettings(), isFalse);
      expect(await bridge.setTorch(true), isFalse);
      await bridge.setPaused(true);
      await bridge.focusAt(0.5, 0.5);
      await bridge.setZoomRatio(1.5);

      expect(calls.map((c) => c.method).toList(), [
        'checkCameraPermission',
        'requestCameraPermission',
        'openAppSettings',
        'setTorch',
        'setPaused',
        'focusAt',
        'setZoom',
      ]);
    });

    testWidgets('buildPreviewWidget renders SizedBox on non-Android',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        const previewKey = Key('scanner_preview');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: bridge.buildPreviewWidget(key: previewKey),
            ),
          ),
        );

        expect(find.byKey(previewKey), findsOneWidget);
        expect(find.byType(AndroidView), findsNothing);
        expect(find.byType(SizedBox), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('buildPreviewWidget renders AndroidView on Android',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        const previewKey = Key('scanner_preview_android');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: bridge.buildPreviewWidget(key: previewKey),
            ),
          ),
        );

        final androidViewFinder = find.byType(AndroidView);
        expect(androidViewFinder, findsOneWidget);
        final androidView = tester.widget<AndroidView>(androidViewFinder);
        expect(androidView.key, previewKey);
        expect(androidView.viewType, 'phylosurf/scanner_preview');
        expect(androidView.creationParamsCodec, isA<StandardMessageCodec>());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}
