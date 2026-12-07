import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ncbi_taxonomy_explorer/data/models.dart';
import 'package:ncbi_taxonomy_explorer/data/taxonomy_database.dart';
import 'package:ncbi_taxonomy_explorer/main.dart';
import 'package:ncbi_taxonomy_explorer/state/taxonomy_controller.dart';
import 'package:ncbi_taxonomy_explorer/widgets/taxon_inspector_view.dart';
import 'package:ncbi_taxonomy_explorer/widgets/tree_pan_surface.dart';

class _RecordingSyncController extends TaxonomyController {
  _RecordingSyncController({required super.repository});

  final List<({bool force, bool? compactImport})> syncCalls = [];
  bool failNextSync = true;
  String? _mockSyncError;

  @override
  String? get syncError => _mockSyncError ?? super.syncError;

  @override
  void clearSyncError() {
    _mockSyncError = null;
    super.clearSyncError();
    notifyListeners();
  }

  @override
  Future<SyncResult> syncFromNcbi({
    bool force = false,
    bool? compactImport,
  }) async {
    syncCalls.add((force: force, compactImport: compactImport));
    if (failNextSync) {
      failNextSync = false;
      _mockSyncError = 'Simulated compact rebuild failure';
      notifyListeners();
      return const SyncResult(
        outcome: SyncOutcome.failed,
        message: 'Simulated compact rebuild failure',
      );
    }
    _mockSyncError = null;
    notifyListeners();
    return const SyncResult(
      outcome: SyncOutcome.updated,
      message: 'Database updated (3 taxa).',
      nodeCount: 3,
      nameCount: 4,
    );
  }
}

TaxonomyRepository _buildMultiBranchTallRepo() {
  final nodesLines = <String>[
    '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
    // Sibling branch A: Bacteria -> Proteobacteria -> Escherichia -> E. coli
    '2\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
    '1224\t|\t2\t|\tphylum\t|\t\t|\t0\t|',
    '561\t|\t1224\t|\tgenus\t|\t\t|\t0\t|',
    '562\t|\t561\t|\tspecies\t|\t\t|\t0\t|',
    // Selected branch B: Eukaryota -> Chordata -> Homo -> Homo sapiens + 90 species
    '2759\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
    '7711\t|\t2759\t|\tphylum\t|\t\t|\t0\t|',
    '9605\t|\t7711\t|\tgenus\t|\t\t|\t0\t|',
    '9606\t|\t9605\t|\tspecies\t|\t\t|\t0\t|',
  ];
  final namesLines = <String>[
    '1\t|\troot\t|\t\t|\tscientific name\t|',
    '2\t|\tBacteria\t|\t\t|\tscientific name\t|',
    '1224\t|\tProteobacteria\t|\t\t|\tscientific name\t|',
    '561\t|\tEscherichia\t|\t\t|\tscientific name\t|',
    '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
    '2759\t|\tEukaryota\t|\t\t|\tscientific name\t|',
    '7711\t|\tChordata\t|\t\t|\tscientific name\t|',
    '9605\t|\tHomo\t|\t\t|\tscientific name\t|',
    '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
    '9606\t|\thuman\t|\t\t|\tgenbank common name\t|',
  ];
  for (int i = 10000; i < 10090; i++) {
    nodesLines.add('$i\t|\t9605\t|\tspecies\t|\t\t|\t0\t|');
    namesLines.add('$i\t|\tHomo species_$i\t|\t\t|\tscientific name\t|');
  }

  final repo = TaxonomyRepository.openInMemory();
  TaxonomyRepository.populateFromLines(
    db: repo.db,
    nodesLines: nodesLines,
    namesLines: namesLines,
  );
  return repo;
}

void main() {
  testWidgets(
      'P5-1: scrolling tree 1000px does not rebuild TaxonInspectorView, keeps viewport height constant, and scopes active depth guides to selected subtree',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = _buildMultiBranchTallRepo();
    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    // Expand sibling Bacteria branch and reveal Homo sapiens (depth 4).
    controller.revealTaxon(562, clearSearch: false);
    controller.revealTaxon(9606, clearSearch: false);
    await tester.pumpAndSettle();

    final panSurface = tester.widget<TreePanSurface>(
      find.byType(TreePanSurface),
    );
    panSurface.verticalController.jumpTo(0);
    panSurface.horizontalController.jumpTo(0);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('tree_sticky_ancestor_bar')),
      findsNothing,
    );

    // Verify sibling Escherichia coli (depth 4) only highlights root's level 0,
    // while selected Homo sapiens (depth 4) highlights levels 0..3.
    TreeDepthGuidePainter painterForRowText(String label) {
      final rowText = find
          .descendant(
            of: find.byType(TreePanSurface),
            matching: find.text(label),
          )
          .first;
      final paints = tester.widgetList<CustomPaint>(
        find.ancestor(of: rowText, matching: find.byType(CustomPaint)),
      );
      return paints
          .map((cp) => cp.painter)
          .whereType<TreeDepthGuidePainter>()
          .first;
    }

    final homoPainter = painterForRowText('Homo sapiens');
    final ecoliPainter = painterForRowText('Escherichia coli');
    expect(homoPainter.depth, 4);
    expect(homoPainter.activeUpToLevel, 3);
    expect(ecoliPainter.depth, 4);
    expect(ecoliPainter.activeUpToLevel, 0);

    final viewportAtZero =
        panSurface.verticalController.position.viewportDimension;
    final listFinder = find.byKey(
      const PageStorageKey<String>('tree_vertical_list'),
    );
    final listHeightAtZero = tester.getSize(listFinder).height;

    final inspectorBefore = tester.widget<TaxonInspectorView>(
      find.byType(TaxonInspectorView),
    );
    final inspectorScrollBefore = tester.widget<CustomScrollView>(
      find.descendant(
        of: find.byType(TaxonInspectorView),
        matching: find.byType(CustomScrollView),
      ),
    );

    // Scroll to 3 * rowExtent (84 px -> sticky ancestor bar appears) and up to 1,000 px.
    const rowExtent = 28.0;
    panSurface.verticalController.jumpTo(3 * rowExtent);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('tree_sticky_ancestor_bar')),
      findsOneWidget,
    );
    expect(
      panSurface.verticalController.position.viewportDimension,
      viewportAtZero,
    );
    expect(tester.getSize(listFinder).height, listHeightAtZero);

    for (double offset = 200; offset <= 1000; offset += 200) {
      panSurface.verticalController.jumpTo(offset);
      await tester.pump();
    }

    expect(
      panSurface.verticalController.position.viewportDimension,
      viewportAtZero,
    );
    expect(tester.getSize(listFinder).height, listHeightAtZero);

    final inspectorAfter = tester.widget<TaxonInspectorView>(
      find.byType(TaxonInspectorView),
    );
    final inspectorScrollAfter = tester.widget<CustomScrollView>(
      find.descendant(
        of: find.byType(TaxonInspectorView),
        matching: find.byType(CustomScrollView),
      ),
    );
    expect(identical(inspectorBefore, inspectorAfter), isTrue);
    expect(identical(inspectorScrollBefore, inspectorScrollAfter), isTrue);
  });

  testWidgets(
      'P5-2: dragging desktop_split_pane_divider across 10 move events does not rebuild TaxonInspectorView',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = _buildMultiBranchTallRepo();
    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    final divider = find.byKey(const ValueKey('desktop_split_pane_divider'));
    final startDx = tester.getCenter(divider).dx;

    final inspectorBefore = tester.widget<TaxonInspectorView>(
      find.byType(TaxonInspectorView),
    );

    final gesture = await tester.startGesture(tester.getCenter(divider));
    await tester.pump();
    for (int i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        identical(
          tester.widget<TaxonInspectorView>(find.byType(TaxonInspectorView)),
          inspectorBefore,
        ),
        isTrue,
      );
    }

    expect(tester.getCenter(divider).dx, greaterThan(startDx + 70));

    await gesture.up();
    await tester.pumpAndSettle();
    expect(controller.desktopTreePaneWidth, isNotNull);
  });

  testWidgets(
      'P5-3: mobile Search -> Locate in tree -> Back to root sets PopScope.canPop to true even when query is non-empty',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = _buildMultiBranchTallRepo();
    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    // Switch to Search tab and search 'Homo'.
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('mobile_search_field')),
      'Homo',
    );
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();
    expect(controller.query, 'Homo');

    // Trigger 'Locate in tree' -> switches to Tree tab while preserving query.
    await tester.tap(find.byTooltip('Locate in tree').first);
    await tester.pumpAndSettle();
    expect(controller.query, 'Homo');
    expect(controller.canGoBack, isTrue);

    // Pop taxonomy history until !controller.canGoBack.
    var safety = 0;
    while (controller.canGoBack && safety++ < 10) {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    expect(controller.canGoBack, isFalse);
    expect(controller.query, 'Homo');
    final popScope = tester.widget<PopScope<Object?>>(
      find.byWidgetPredicate((w) => w is PopScope),
    );
    expect(popScope.canPop, isTrue);
  });

  testWidgets(
      'P5-4: focusing a clade via Shift+ArrowRight after scrolling >1500px frames the focused clade near the top of the viewport',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nodesLines = <String>['1\t|\t1\t|\tno rank\t|\t\t|\t8\t|'];
    final namesLines = <String>['1\t|\troot\t|\t\t|\tscientific name\t|'];
    // 80 leading species under root so target clade sits well past 1,500 px.
    for (int i = 100; i < 180; i++) {
      nodesLines.add('$i\t|\t1\t|\tspecies\t|\t\t|\t0\t|');
      namesLines.add('$i\t|\tA_LeadingSpecies_$i\t|\t\t|\tscientific name\t|');
    }
    // Target clade 500 with 60 child species so focused view remains tall.
    nodesLines.add('500\t|\t1\t|\tphylum\t|\t\t|\t0\t|');
    namesLines.add('500\t|\tM_TargetClade\t|\t\t|\tscientific name\t|');
    for (int i = 501; i <= 560; i++) {
      nodesLines.add('$i\t|\t500\t|\tspecies\t|\t\t|\t0\t|');
      namesLines.add('$i\t|\tM_TargetChild_$i\t|\t\t|\tscientific name\t|');
    }

    final repo = TaxonomyRepository.openInMemory();
    TaxonomyRepository.populateFromLines(
      db: repo.db,
      nodesLines: nodesLines,
      namesLines: namesLines,
    );
    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    controller.toggleExpanded(500);
    controller.selectTaxon(500);
    await tester.pumpAndSettle();

    final panSurface = tester.widget<TreePanSurface>(
      find.byType(TreePanSurface),
    );
    panSurface.verticalController.jumpTo(1750);
    await tester.pump();
    expect(panSurface.verticalController.offset, greaterThan(1500));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    expect(controller.isCladeFocused, isTrue);
    expect(controller.focusRootTaxId, 500);
    expect(
      panSurface.verticalController.position.maxScrollExtent,
      greaterThan(500),
    );
    expect(panSurface.verticalController.offset, lessThan(200));
  });

  testWidgets(
      'P5-5: failed Rebuild Compact DB followed by tapping Retry on Sync Error banner replays force: true and compactImport: true',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = _buildMultiBranchTallRepo();
    final controller = _RecordingSyncController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    // Trigger Rebuild Compact DB (force: true, compactImport: true) via Settings dialog.
    await tester.tap(
      find.byKey(const ValueKey('desktop_appbar_settings_button')),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Rebuild Compact DB'));
    await tester.pumpAndSettle();

    // Confirm in the AlertDialog.
    await tester.tap(find.widgetWithText(FilledButton, 'Rebuild Compact DB'));
    await tester.pumpAndSettle();

    expect(
      controller.syncCalls,
      [(force: true, compactImport: true)],
    );
    expect(find.text('Simulated compact rebuild failure'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    // Tapping Retry on the Sync Error banner must replay force: true & compactImport: true.
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(controller.syncCalls, [
      (force: true, compactImport: true),
      (force: true, compactImport: true),
    ]);
    expect(find.text('Simulated compact rebuild failure'), findsNothing);
  });

  testWidgets(
      'P5-6: hidden-selection arrow navigation steps from nearest visible ancestor and macOS Ctrl-drag cancel does not swallow next tap',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = TaxonomyRepository.openInMemory();
    TaxonomyRepository.populateFromLines(
      db: repo.db,
      nodesLines: const [
        '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
        '10\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
        '20\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
        '30\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
        '9605\t|\t30\t|\tgenus\t|\t\t|\t0\t|',
        '9606\t|\t9605\t|\tspecies\t|\t\t|\t0\t|',
        '40\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
      ],
      namesLines: const [
        '1\t|\troot\t|\t\t|\tscientific name\t|',
        '10\t|\tArchaea\t|\t\t|\tscientific name\t|',
        '20\t|\tBacteria\t|\t\t|\tscientific name\t|',
        '30\t|\tEukaryota\t|\t\t|\tscientific name\t|',
        '9605\t|\tHomo\t|\t\t|\tscientific name\t|',
        '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
        '40\t|\tViruses\t|\t\t|\tscientific name\t|',
      ],
    );
    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    // Reveal Homo sapiens (9606), then collapse Eukaryota (30) so 9606 is hidden.
    // Visible rows: [0: root, 1: Archaea, 2: Bacteria, 3: Eukaryota, 4: Viruses].
    controller.revealTaxon(9606, clearSearch: false);
    controller.toggleExpanded(30);
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 9606);
    expect(controller.indexOfVisibleTaxon(9606), isNull);

    // ArrowDown must step from nearest visible ancestor Eukaryota (index 3) -> Viruses (index 4).
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 40);

    // Hide 9606 under collapsed Eukaryota again and verify ArrowUp steps to Bacteria (index 2).
    controller.revealTaxon(9606, clearSearch: false);
    controller.toggleExpanded(30);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 20);

    // macOS Ctrl+pointer-down followed by pointer.cancel() must reset _ignoreNextTreeTap.
    final archaeaRow = find
        .descendant(
          of: find.byType(TreePanSurface),
          matching: find.text('Archaea'),
        )
        .first;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    final ctrlGesture = await tester.startGesture(
      tester.getCenter(archaeaRow),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(find.text('Copy scientific name'), findsOneWidget);

    await ctrlGesture.cancel();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    // Dismiss the context menu opened on pointer down.
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 20);

    // Next normal tap on Viruses must NOT be swallowed.
    final virusesRow = find
        .descendant(
          of: find.byType(TreePanSurface),
          matching: find.text('Viruses'),
        )
        .first;
    await tester.tap(virusesRow);
    await tester.pumpAndSettle();
    expect(controller.selectedTaxId, 40);
  });

  testWidgets(
      'P5-7: Clipboard.setData PlatformException shows error SnackBar and NcbiTaxonomyApp switches controllers cleanly',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(
          code: 'CLIPBOARD_ERROR',
          message: 'Clipboard unavailable',
        );
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final repoA = TaxonomyRepository.openInMemory();
    TaxonomyRepository.populateFromLines(
      db: repoA.db,
      nodesLines: const [
        '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
        '9606\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
      ],
      namesLines: const [
        '1\t|\troot\t|\t\t|\tscientific name\t|',
        '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
      ],
    );
    final controllerA = TaxonomyController(repository: repoA);
    addTearDown(controllerA.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controllerA));
    await tester.pumpAndSettle();

    controllerA.selectTaxon(9606);
    await tester.pumpAndSettle();
    expect(find.text('2 taxa'), findsOneWidget);

    // Ctrl+Shift+C copies scientific name -> fails -> shows error SnackBar.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(find.text('Could not access the clipboard'), findsOneWidget);

    // Pump a second TaxonomyController into NcbiTaxonomyApp and verify clean swap.
    final repoB = TaxonomyRepository.openInMemory();
    TaxonomyRepository.populateFromLines(
      db: repoB.db,
      nodesLines: const [
        '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
        '2\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
        '562\t|\t2\t|\tspecies\t|\t\t|\t0\t|',
        '2157\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
      ],
      namesLines: const [
        '1\t|\troot\t|\t\t|\tscientific name\t|',
        '2\t|\tBacteria\t|\t\t|\tscientific name\t|',
        '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
        '2157\t|\tArchaea\t|\t\t|\tscientific name\t|',
      ],
    );
    final controllerB = TaxonomyController(repository: repoB);
    addTearDown(controllerB.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controllerB));
    await tester.pumpAndSettle();

    expect(find.text('4 taxa'), findsOneWidget);
    expect(find.text('Bacteria'), findsWidgets);
    expect(find.text('Homo sapiens'), findsNothing);

    controllerB.revealTaxon(562, clearSearch: false);
    await tester.pumpAndSettle();
    expect(
      find.text('NCBI TaxID: 562 • 0 direct child(ren)'),
      findsOneWidget,
    );
  });

  testWidgets(
      'P5-8: TestPointer.cancel() mid-trackpad overscroll releases drag cleanly and holding Space across desktop->mobile->desktop resize clears _isSpaceHeld',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repo = _buildMultiBranchTallRepo();
    final controller = TaxonomyController(repository: repo);
    addTearDown(controller.dispose);

    await tester.pumpWidget(NcbiTaxonomyApp(controller: controller));
    await tester.pumpAndSettle();

    controller.revealTaxon(9606, clearSearch: false);
    controller.setTreeGrabPanEnabled(false);
    await tester.pumpAndSettle();

    final panSurface = tester.widget<TreePanSurface>(
      find.byType(TreePanSurface),
    );
    panSurface.verticalController.jumpTo(0);
    await tester.pump();

    // 1) Pull trackpad pan into negative BouncingScrollPhysics overscroll, then
    //    interrupt via window blur (Mission Control / Cmd+Tab) + mouse pointer cancel.
    final center = tester.getCenter(find.byType(TreePanSurface));
    final trackpad = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
      pointer: 77,
    );
    await trackpad.panZoomStart(
      center,
      timeStamp: const Duration(milliseconds: 10),
    );
    await trackpad.panZoomUpdate(
      center,
      pan: const Offset(0, 64),
      timeStamp: const Duration(milliseconds: 26),
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(panSurface.verticalController.offset, lessThan(0));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await tester.pumpAndSettle();
    expect(panSurface.verticalController.offset, closeTo(0.0, 0.5));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    // Also verify mouse PointerCancelEvent releases active mouse drag cleanly.
    controller.setTreeGrabPanEnabled(true);
    await tester.pump();
    final mouseDrag = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
    );
    await mouseDrag.moveBy(const Offset(0, -40));
    await tester.pump(const Duration(milliseconds: 16));
    await mouseDrag.cancel();
    await tester.pumpAndSettle();
    controller.setTreeGrabPanEnabled(false);
    await tester.pump();

    // 2) Hold Space on desktop (cursor becomes grab), resize desktop -> mobile -> desktop,
    //    and verify _isSpaceHeld was cleared (cursor returns to MouseCursor.defer).
    MouseCursor currentPanSurfaceCursor() {
      final mouseRegion = tester.widget<MouseRegion>(
        find
            .descendant(
              of: find.byType(TreePanSurface),
              matching: find.byType(MouseRegion),
            )
            .first,
      );
      return mouseRegion.cursor;
    }

    expect(currentPanSurfaceCursor(), MouseCursor.defer);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(currentPanSurfaceCursor(), SystemMouseCursors.grab);

    // Resize to compact mobile viewport (360x780) and back to desktop (1280x800).
    tester.view.physicalSize = const Size(360, 780);
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();

    expect(currentPanSurfaceCursor(), MouseCursor.defer);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pump();

    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
