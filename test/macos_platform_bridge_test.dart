import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/services/macos_platform_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MacosPlatformBridge', () {
    late List<MethodCall> calls;

    setUp(() {
      calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kMacosPlatformChannel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'savePdfFile':
            return '/Users/test/Desktop/cladogram.pdf';
          case 'saveSvgFile':
            return '/Users/test/Desktop/cladogram.svg';
          case 'openFile':
          case 'revealInFinder':
          case 'shareText':
            return true;
          default:
            return null;
        }
      });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kMacosPlatformChannel, null);
    });

    test('exposes top-level and class channel constants and isMacOS', () {
      expect(MacosPlatformBridge.channelName, 'phylosurf/macos_platform');
      expect(MacosPlatformBridge.channel, same(kMacosPlatformChannel));
      expect(kMacosPlatformChannel.name, MacosPlatformBridge.channelName);

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(MacosPlatformBridge.isMacOS, isTrue);

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(MacosPlatformBridge.isMacOS, isFalse);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(MacosPlatformBridge.isMacOS, isFalse);
    });

    test('pickSavePdfPath and pickSaveSvgPath forward args and handle empty',
        () async {
      final pdfResponses = <Object?>[
        '/Users/test/cladogram.pdf',
        '   ',
        null,
      ];
      var pdfIdx = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kMacosPlatformChannel, (call) async {
        calls.add(call);
        if (call.method == 'savePdfFile') {
          return pdfResponses[pdfIdx++];
        }
        if (call.method == 'saveSvgFile') {
          return '/Users/test/cladogram.svg';
        }
        return null;
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final pdfPath = await MacosPlatformBridge.pickSavePdfPath(
        suggestedName: 'homo_sapiens.pdf',
      );
      final blankPdf = await MacosPlatformBridge.pickSavePdfPath(
        suggestedName: 'homo_sapiens.pdf',
        title: 'Save Cladogram PDF',
      );
      final cancelledPdf = await MacosPlatformBridge.pickSavePdfPath(
        suggestedName: 'pan.pdf',
      );
      final svgPath = await MacosPlatformBridge.pickSaveSvgPath(
        suggestedName: 'homo_sapiens.svg',
      );

      expect(pdfPath, '/Users/test/cladogram.pdf');
      expect(blankPdf, isNull);
      expect(cancelledPdf, isNull);
      expect(svgPath, '/Users/test/cladogram.svg');
      expect(calls.length, 4);
      expect(calls[0].method, 'savePdfFile');
      expect(calls[0].arguments, {
        'suggestedName': 'homo_sapiens.pdf',
        'title': 'Export Cladogram as PDF',
      });
      expect(calls[1].arguments, {
        'suggestedName': 'homo_sapiens.pdf',
        'title': 'Save Cladogram PDF',
      });
      expect(calls[3].method, 'saveSvgFile');
      expect(calls[3].arguments, {
        'suggestedName': 'homo_sapiens.svg',
        'title': 'Export Cladogram as SVG',
      });
    });

    test('openFile and revealInFinder forward path and guard empty paths',
        () async {
      final openResponses = <Object?>[true, false, null];
      var openIdx = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kMacosPlatformChannel, (call) async {
        calls.add(call);
        if (call.method == 'openFile') {
          return openResponses[openIdx++];
        }
        if (call.method == 'revealInFinder') {
          return true;
        }
        return null;
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(await MacosPlatformBridge.openFile('/tmp/tree.pdf'), isTrue);
      expect(await MacosPlatformBridge.openFile('/tmp/missing.pdf'), isFalse);
      expect(await MacosPlatformBridge.openFile('/tmp/null.pdf'), isFalse);
      expect(await MacosPlatformBridge.openFile('   '), isFalse);

      expect(
        await MacosPlatformBridge.revealInFinder('/tmp/tree.pdf'),
        isTrue,
      );
      expect(await MacosPlatformBridge.revealInFinder(''), isFalse);

      expect(calls.map((c) => c.method).toList(), [
        'openFile',
        'openFile',
        'openFile',
        'revealInFinder',
      ]);
      expect(calls[0].arguments, {'path': '/tmp/tree.pdf'});
      expect(calls[3].arguments, {'path': '/tmp/tree.pdf'});
    });

    test('setWindowTitle, setPreventSleep, and shareText dispatch on macOS',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;

      await MacosPlatformBridge.setWindowTitle('PhyloSurf — Mammalia');
      await MacosPlatformBridge.setPreventSleep(true);
      await MacosPlatformBridge.setPreventSleep(false);
      final sharedWithAnchor = await MacosPlatformBridge.shareText(
        'Homo sapiens',
        anchorRect: const Rect.fromLTWH(10, 20, 100, 40),
      );
      final sharedBlank = await MacosPlatformBridge.shareText('   ');

      expect(sharedWithAnchor, isTrue);
      expect(sharedBlank, isFalse);
      expect(calls.map((c) => c.method).toList(), [
        'setWindowTitle',
        'setPreventSleep',
        'setPreventSleep',
        'shareText',
      ]);
      expect(calls[0].arguments, {'title': 'PhyloSurf — Mammalia'});
      expect(calls[1].arguments, {'enabled': true});
      expect(calls[2].arguments, {'enabled': false});
      expect(calls[3].arguments, {
        'text': 'Homo sapiens',
        'x': 10.0,
        'y': 20.0,
        'width': 100.0,
        'height': 40.0,
      });
    });

    test('is a no-op on non-macOS platforms without invoking channel',
        () async {
      for (final platform in const [
        TargetPlatform.windows,
        TargetPlatform.android,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(
          await MacosPlatformBridge.pickSavePdfPath(suggestedName: 'tree.pdf'),
          isNull,
        );
        expect(
          await MacosPlatformBridge.pickSaveSvgPath(suggestedName: 'tree.svg'),
          isNull,
        );
        expect(await MacosPlatformBridge.openFile('/tmp/tree.pdf'), isFalse);
        expect(
          await MacosPlatformBridge.revealInFinder('/tmp/tree.pdf'),
          isFalse,
        );
        await MacosPlatformBridge.setWindowTitle('Title');
        await MacosPlatformBridge.setPreventSleep(true);
        expect(await MacosPlatformBridge.shareText('Homo sapiens'), isFalse);
      }
      expect(calls, isEmpty);
    });

    test('handles MissingPluginException gracefully without throwing',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kMacosPlatformChannel, null);

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(
        await MacosPlatformBridge.pickSavePdfPath(suggestedName: 'tree.pdf'),
        isNull,
      );
      expect(
        await MacosPlatformBridge.pickSaveSvgPath(suggestedName: 'tree.svg'),
        isNull,
      );
      expect(await MacosPlatformBridge.openFile('/tmp/tree.pdf'), isFalse);
      expect(
        await MacosPlatformBridge.revealInFinder('/tmp/tree.pdf'),
        isFalse,
      );
      await MacosPlatformBridge.setWindowTitle('Title');
      await MacosPlatformBridge.setPreventSleep(true);
      expect(await MacosPlatformBridge.shareText('Homo sapiens'), isFalse);
    });

    test('handles PlatformException gracefully without throwing', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kMacosPlatformChannel, (call) async {
        calls.add(call);
        throw PlatformException(
          code: 'MACOS_ERROR',
          message: 'Native macOS handler failed',
        );
      });

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(
        await MacosPlatformBridge.pickSavePdfPath(suggestedName: 'tree.pdf'),
        isNull,
      );
      expect(
        await MacosPlatformBridge.pickSaveSvgPath(suggestedName: 'tree.svg'),
        isNull,
      );
      expect(await MacosPlatformBridge.openFile('/tmp/tree.pdf'), isFalse);
      expect(
        await MacosPlatformBridge.revealInFinder('/tmp/tree.pdf'),
        isFalse,
      );
      await MacosPlatformBridge.setWindowTitle('Title');
      await MacosPlatformBridge.setPreventSleep(true);
      expect(await MacosPlatformBridge.shareText('Homo sapiens'), isFalse);
      expect(calls.map((c) => c.method).toList(), [
        'savePdfFile',
        'saveSvgFile',
        'openFile',
        'revealInFinder',
        'setWindowTitle',
        'setPreventSleep',
        'shareText',
      ]);
    });
  });
}
