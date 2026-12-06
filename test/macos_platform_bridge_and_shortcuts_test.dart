import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/services/macos_platform_bridge.dart';
import 'package:ncbi_taxonomy_explorer/utils/platform_shortcuts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('platform_shortcuts', () {
    test('formats Apple HIG modifier order on macOS and Ctrl/Alt/Shift on non-macOS',
        () {
      expect(
        formatPlatformShortcut('B', primary: true, shift: true, isMacOverride: true),
        '⇧⌘B',
      );
      expect(
        formatPlatformShortcut('E', primary: true, shift: true, isMacOverride: true),
        '⇧⌘E',
      );
      expect(
        formatPlatformShortcut(
          'Left',
          alt: true,
          shift: true,
          isMacOverride: true,
        ),
        '⌥⇧←',
      );
      expect(
        formatPlatformShortcut('Enter', primary: true, isMacOverride: true),
        '⌘↩',
      );
      expect(
        formatPlatformShortcut('0', primary: true, isMacOverride: true),
        '⌘0',
      );
      expect(escapeKeyLabel(isMacOverride: true), '⎋');

      expect(
        formatPlatformShortcut('B', primary: true, shift: true, isMacOverride: false),
        'Ctrl+Shift+B',
      );
      expect(
        formatPlatformShortcut(
          'Left',
          alt: true,
          shift: true,
          isMacOverride: false,
        ),
        'Alt+Shift+Left',
      );
      expect(escapeKeyLabel(isMacOverride: false), 'Esc');
    });

    test('resolves Menlo monospace font family on macOS and monospace elsewhere',
        () {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(isMacOSPlatform, isTrue);
      expect(isDesktopPlatform, isTrue);
      expect(monospaceFontFamily, 'Menlo');

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(isMacOSPlatform, isFalse);
      expect(isDesktopPlatform, isTrue);
      expect(monospaceFontFamily, 'monospace');
    });
  });

  group('MacosPlatformBridge', () {
    late List<MethodCall> calls;

    setUp(() {
      calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kMacosPlatformChannel, (call) async {
        calls.add(call);
        if (call.method == 'revealInFinder' || call.method == 'shareText') {
          return true;
        }
        return null;
      });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kMacosPlatformChannel, null);
    });

    test('dispatches all native methods on macOS', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;

      await MacosPlatformBridge.setWindowTitle('Homo sapiens — PhyloSurf');
      final revealed = await MacosPlatformBridge.revealInFinder(
        '/Users/test/Library/Application Support/phylosurf/taxonomy.sqlite',
      );
      final emptyRevealed = await MacosPlatformBridge.revealInFinder('');
      await MacosPlatformBridge.closeWindow();
      await MacosPlatformBridge.setPreventSleep(true);
      await MacosPlatformBridge.setPreventSleep(false);
      final shared = await MacosPlatformBridge.shareText(
        'Homo sapiens (human)',
        anchorRect: const Rect.fromLTWH(100, 200, 88, 32),
      );

      expect(revealed, isTrue);
      expect(emptyRevealed, isFalse);
      expect(shared, isTrue);
      expect(calls.map((c) => c.method).toList(), [
        'setWindowTitle',
        'revealInFinder',
        'closeWindow',
        'setPreventSleep',
        'setPreventSleep',
        'shareText',
      ]);
      expect(calls[0].arguments, {'title': 'Homo sapiens — PhyloSurf'});
      expect(calls[1].arguments, {
        'path':
            '/Users/test/Library/Application Support/phylosurf/taxonomy.sqlite',
      });
      expect(calls[3].arguments, {'enabled': true});
      expect(calls[4].arguments, {'enabled': false});
      expect(calls[5].arguments, {
        'text': 'Homo sapiens (human)',
        'x': 100.0,
        'y': 200.0,
        'width': 88.0,
        'height': 32.0,
      });
    });

    test('is a no-op on non-macOS platforms', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;

      await MacosPlatformBridge.setWindowTitle('Homo sapiens — PhyloSurf');
      expect(await MacosPlatformBridge.revealInFinder('/tmp/db.sqlite'), isFalse);
      await MacosPlatformBridge.closeWindow();
      await MacosPlatformBridge.setPreventSleep(true);
      expect(await MacosPlatformBridge.shareText('Homo sapiens'), isFalse);
      expect(calls, isEmpty);
    });
  });
}
