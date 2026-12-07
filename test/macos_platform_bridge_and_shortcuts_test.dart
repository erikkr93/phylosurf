import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ncbi_taxonomy_explorer/data/taxonomy_database.dart';
import 'package:ncbi_taxonomy_explorer/main.dart';
import 'package:ncbi_taxonomy_explorer/services/macos_platform_bridge.dart';
import 'package:ncbi_taxonomy_explorer/state/taxonomy_controller.dart';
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
      await MacosPlatformBridge.showWindow();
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
        'showWindow',
        'setPreventSleep',
        'setPreventSleep',
        'shareText',
      ]);
      expect(calls[0].arguments, {'title': 'Homo sapiens — PhyloSurf'});
      expect(calls[1].arguments, {
        'path':
            '/Users/test/Library/Application Support/phylosurf/taxonomy.sqlite',
      });
      expect(calls[3].arguments, isNull);
      expect(calls[4].arguments, {'enabled': true});
      expect(calls[5].arguments, {'enabled': false});
      expect(calls[6].arguments, {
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
      await MacosPlatformBridge.showWindow();
      await MacosPlatformBridge.setPreventSleep(true);
      expect(await MacosPlatformBridge.shareText('Homo sapiens'), isFalse);
      expect(calls, isEmpty);
    });

    test('swallows MissingPluginException and PlatformException gracefully',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      // 1) MissingPluginException (no handler registered).
      messenger.setMockMethodCallHandler(kMacosPlatformChannel, null);
      await MacosPlatformBridge.showWindow();
      await MacosPlatformBridge.closeWindow();
      await MacosPlatformBridge.setWindowTitle('PhyloSurf');
      await MacosPlatformBridge.setPreventSleep(true);
      expect(await MacosPlatformBridge.revealInFinder('/tmp/db.sqlite'), isFalse);
      expect(await MacosPlatformBridge.shareText('Homo sapiens'), isFalse);

      // 2) PlatformException from native handler.
      messenger.setMockMethodCallHandler(kMacosPlatformChannel, (call) async {
        throw PlatformException(code: 'ERR', message: 'Native error');
      });
      await MacosPlatformBridge.showWindow();
      await MacosPlatformBridge.closeWindow();
      await MacosPlatformBridge.setWindowTitle('PhyloSurf');
      await MacosPlatformBridge.setPreventSleep(false);
      expect(await MacosPlatformBridge.revealInFinder('/tmp/db.sqlite'), isFalse);
      expect(await MacosPlatformBridge.shareText('Homo sapiens'), isFalse);
    });
  });

  testWidgets(
      'macOS Window menu exposes Main Window (⌘N) and menu dialogs reopen window via showWindow',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final menuSetCalls = <dynamic>[];
    final macBridgeCalls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.menu, (call) async {
      if (call.method == 'Menu.setMenus') {
        menuSetCalls.add(call.arguments);
      }
      return null;
    });
    messenger.setMockMethodCallHandler(kMacosPlatformChannel, (call) async {
      macBridgeCalls.add(call);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.menu, null);
      messenger.setMockMethodCallHandler(kMacosPlatformChannel, null);
    });

    final repo = TaxonomyRepository.openInMemory();
    TaxonomyRepository.populateFromLines(
      db: repo.db,
      nodesLines: const [
        '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
        '9606\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
      ],
      namesLines: const [
        '1\t|\troot\t|\t\t|\tscientific name\t|',
        '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
      ],
    );
    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    expect(menuSetCalls, isNotEmpty);
    final payload = menuSetCalls.last as Map<Object?, Object?>;
    final topMenus =
        (payload['0'] as List<Object?>).cast<Map<Object?, Object?>>();

    Map<Object?, Object?> findMenuItemByLabel(
      String topMenuLabel,
      String itemLabel,
    ) {
      final topMenu = topMenus.firstWhere((m) => m['label'] == topMenuLabel);
      final children =
          (topMenu['children'] as List<Object?>).cast<Map<Object?, Object?>>();
      return children.firstWhere((m) => m['label'] == itemLabel);
    }

    Future<void> invokeMenuItem(Map<Object?, Object?> item) async {
      final encoded = SystemChannels.menu.codec.encodeMethodCall(
        MethodCall('Menu.selectedCallback', item['id']),
      );
      await messenger.handlePlatformMessage(
        SystemChannels.menu.name,
        encoded,
        (_) {},
      );
      await tester.pumpAndSettle();
    }

    final mainWindowItem = findMenuItemByLabel('Window', 'Main Window');
    expect(mainWindowItem['enabled'], isTrue);

    macBridgeCalls.clear();
    await invokeMenuItem(mainWindowItem);
    expect(macBridgeCalls.map((c) => c.method), contains('showWindow'));

    // Selecting Settings… from the macOS menu bar also calls showWindow first.
    final settingsItem = findMenuItemByLabel('PhyloSurf', 'Settings…');
    macBridgeCalls.clear();
    await invokeMenuItem(settingsItem);
    expect(macBridgeCalls.map((c) => c.method), contains('showWindow'));
    expect(find.byKey(const ValueKey('desktop_settings_dialog')), findsOneWidget);
  });
}
